import SwiftUI
import AppKit
import Foundation
import WebKit

// MARK: - 内核封装：所有网络与账号逻辑交给 BaiduPCS-Go，本层只做调用与展示

final class PanCore {
    static let shared = PanCore()

    /// 正在跑的流式任务（下载/上传），供「停止」按钮 terminate
    private var streaming: Process?

    func cancelStreaming() {
        streaming?.terminate()
    }

    private var kernelURL: URL {
        let bundle = Bundle.main.bundleURL
        let inApp = bundle.appendingPathComponent("Contents/MacOS/BaiduPCS-Go")
        if FileManager.default.fileExists(atPath: inApp.path) { return inApp }
        let beside = bundle.deletingLastPathComponent().appendingPathComponent("BaiduPCS-Go")
        if FileManager.default.fileExists(atPath: beside.path) { return beside }
        return inApp
    }

    /// 同步执行一条命令，返回合并输出
    func run(_ args: [String]) -> String {
        let task = Process()
        task.executableURL = kernelURL
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
        } catch {
            return "启动内核失败: \(error.localizedDescription)"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// 同一进程内按序执行多条命令（保持工作目录等内存态）
    func runInteractive(_ lines: [String]) -> String {
        let task = Process()
        task.executableURL = kernelURL
        let input = Pipe()
        let output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = output
        do {
            try task.run()
        } catch {
            return "启动内核失败: \(error.localizedDescription)"
        }
        for line in lines {
            input.fileHandleForWriting.write((line + "\n").data(using: .utf8)!)
        }
        input.fileHandleForWriting.write("quit\n".data(using: .utf8)!)
        input.fileHandleForWriting.closeFile()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// 流式执行（下载/上传等长任务），实时回调输出。
    /// 注意：不能用 waitUntilExit()——它会阻塞当前线程的 run loop，
    /// 导致 readabilityHandler 无法排空管道，输出一多就死锁（界面 busy 永久卡住）。
    /// 改为用 run loop 轮询驱动读取。
    @discardableResult
    func runStream(_ args: [String], onChunk: @escaping (String) -> Void) -> String {
        let task = Process()
        task.executableURL = kernelURL
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
            } else {
                onChunk(String(data: data, encoding: .utf8) ?? "")
            }
        }
        do {
            try task.run()
        } catch {
            handle.readabilityHandler = nil
            return "启动内核失败: \(error.localizedDescription)"
        }
        streaming = task
        defer { streaming = nil }
        // 用 run loop 驱动，保持在后台线程、但让 readabilityHandler 有机会执行
        let deadline = Date().addingTimeInterval(24 * 3600)
        while task.isRunning && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        handle.readabilityHandler = nil
        let rest = handle.readDataToEndOfFile()
        if !rest.isEmpty { onChunk(String(data: rest, encoding: .utf8) ?? "") }
        return "退出码: \(task.terminationStatus)"
    }
}

// MARK: - 数据模型与解析

struct PanItem: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let size: String
    let date: String
    let isDir: Bool
}

/// 跨线程取消标志：后台串行循环只读一个 Bool，竞态可接受
final class CancelFlag: @unchecked Sendable {
    var value = false
}

/// 下载队列的一项。远端路径在入队时就固化——否则切了目录再点开始，
/// 拼出来的路径会指向新目录下的同名文件（内核只认绝对路径）。
struct DownloadJob: Identifiable {
    let id = UUID()
    let name: String
    let size: String
    let remotePath: String
    /// 0 等待 / 1 下载中 / 2 完成 / 3 失败
    var status = 0
}

/// 解析内核 ls 输出。真实输出是空格分列（无表格边框）：
///   #    文件大小    修改日期                 文件(目录)
///   0        -     2018-05-23 12:54:08   2016 真田丸/
/// 目录名末尾带 `/`。
func parseLS(_ text: String) -> [PanItem] {
    var result: [PanItem] = []
    let pattern = #"^\s*(\d+)\s+(\S+)\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})\s+(.+?)\s*$"#
    guard let re = try? NSRegularExpression(pattern: pattern) else { return result }
    for rawLine in text.split(separator: "\n") {
        let line = String(rawLine)
        let ns = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let m = re.firstMatch(in: line, range: ns), m.numberOfRanges >= 5 else { continue }
        func grp(_ i: Int) -> String {
            let r = m.range(at: i)
            guard r.location != NSNotFound, let s = Range(r, in: line) else { return "" }
            return String(line[s]).trimmingCharacters(in: .whitespaces)
        }
        var name = grp(4)
        if name.isEmpty { continue }
        let isDir = name.hasSuffix("/")
        if isDir { name = String(name.dropLast()) }
        result.append(PanItem(name: name, size: grp(2), date: grp(3), isDir: isDir))
    }
    return result
}

// MARK: - 全局状态

@MainActor
final class AppModel: ObservableObject {
    @Published var selectedTab = 0
    @Published var busy = false
    @Published var message = ""
    @Published var accountText = "未登录"
    @Published var quotaText = ""
    @Published var loggedIn = false
    @Published var cookie = ""
    @Published var currentPath = "/"
    /// 目录加载的请求序号：后台 ls 回来时若序号已过期就丢弃，防止连点目录后旧结果盖掉新结果
    var loadSeq = 0
    @Published var items: [PanItem] = []
    /// 文件页多选：用名字作键而不是 UUID——列表每次刷新都会重建 PanItem，UUID 每次都变
    @Published var selectedNames: Set<String> = []
    /// 下载队列：内核本身单线程，串行一项一项下，队列解决的是"一次只能选一个"的手工成本
    @Published var downloadQueue: [DownloadJob] = []
    @Published var queueRunning = false
    /// 内核实际落点（会多一层「账号ID_用户名」目录），从下载日志里解析出来给用户看
    @Published var lastSavedPath = ""
    /// 取消请求（后台循环读，主线程写）
    let cancelFlag = CancelFlag()
    @Published var downloadLog = ""
    @Published var shareURL = ""
    @Published var shareCode = ""
    /// 转存目标目录（记住上次真正用过的，与下载保存目录同一套做法）
    @Published var transferDir =
        UserDefaults.standard.string(forKey: "panlite.transferDir") ?? "/"
    @Published var transferLog = ""
    @Published var uploadPaths: [String] = []
    /// 上传目标目录（同上，记住上次用过的）
    @Published var uploadDir =
        UserDefaults.standard.string(forKey: "panlite.uploadDir") ?? "/"
    @Published var uploadLog = ""
    @Published var uploadOverwrite = false
    @Published var showWebLogin = false
    @Published var webViewRef: WKWebView? = nil
    @Published var webLoginStatus = ""

    // MARK: v1.6.0 交互调整
    /// 登录不再是标签页：改为窗口内覆盖层，尺寸随窗口（旧版 sheet 固定 940×700，比窗口本身还大）
    @Published var showLogin = false
    /// 覆盖层里是否展开「手工粘贴 Cookie」兜底区
    @Published var loginCookieBox = false
    /// 文件页显示方式：0 列表 / 1 图标
    @Published var fileLayout = 0
    /// 下载保存目录（可选，记住上次选择）
    @Published var downloadDir: String =
        UserDefaults.standard.string(forKey: "panlite.downloadDir")
        ?? NSString(string: "~/Downloads").expandingTildeInPath
    /// 云目录选择器：0 转存 / 1 上传；-1 表示关闭
    @Published var dirPickerFor = -1
    /// 选择器的浏览状态（这台机器的 swiftc 缺 SwiftUIMacros 插件，@State 编译不过，状态统一放模型）
    @Published var pickCur = "/"
    @Published var pickDirs: [String] = []
    @Published var pickBusy = false
    @Published var pickErr = ""

    func openDirPicker(_ which: Int, start: String) {
        let s = start.trimmingCharacters(in: .whitespacesAndNewlines)
        pickCur = s.isEmpty ? "/" : s
        pickDirs = []
        pickErr = ""
        dirPickerFor = which
        pickRefresh()
    }

    func pickGoUp() {
        guard pickCur != "/" else { return }
        let parent = (pickCur as NSString).deletingLastPathComponent
        pickCur = parent.isEmpty ? "/" : parent
        pickRefresh()
    }

    func pickEnter(_ name: String) {
        pickCur = pickCur == "/" ? "/\(name)" : "\(pickCur)/\(name)"
        pickRefresh()
    }

    /// 只列子文件夹，供选择器逐层浏览
    func pickRefresh() {
        pickBusy = true
        pickErr = ""
        let target = pickCur
        DispatchQueue.global(qos: .userInitiated).async {
            let out = PanCore.shared.run(["ls", target])
            let failed = out.contains("请重新登录") || out.contains("遇到错误")
            let list = parseLS(out).filter { $0.isDir }.map { $0.name }
            DispatchQueue.main.async {
                self.pickBusy = false
                self.pickDirs = list
                self.pickErr = failed ? "读取失败：请先完成登录" : ""
            }
        }
    }

    /// 顶部登录按钮显示的名字（从 accountText 里取用户名）
    var accountLabel: String {        guard let r = accountText.range(of: "用户名：") else { return loggedIn ? "已登录" : "登录" }
        let name = String(accountText[r.upperBound...])
            .components(separatedBy: "\n").first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? "已登录" : name
    }

    /// 统一置 busy 并排看门狗：任何操作 5 分钟后自动解锁，避免界面永久卡死。
    private var busyGeneration = 0
    func startBusy() {
        busyGeneration += 1
        let gen = busyGeneration
        busy = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let s = self, s.busyGeneration == gen, s.busy else { return }
            s.busy = false
            s.message = "操作超时（5 分钟），界面已自动解锁；请查看日志确认实际结果"
        }
    }
    func stopBusy() {
        busyGeneration += 1
        busy = false
    }

    /// who 输出只留用户名，丢掉 uid / 性别 / 年龄等无关字段
    private func tidyAccount(_ raw: String) -> String {
        let first = raw.split(separator: "\n").first.map(String.init) ?? raw
        if let r = first.range(of: "用户名: ") {
            let tail = String(first[r.upperBound...])
            // 内核实际输出是英文逗号，两种都要认
            let name = tail.components(separatedBy: CharacterSet(charactersIn: "，,"))
                .first?.trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { return "用户名：\(name)" }
        }
        return first
    }

    /// quota 输出压成一句人话，比率取整
    private func tidyQuota(_ raw: String) -> String {
        func field(_ key: String) -> String? {
            guard let r = raw.range(of: key) else { return nil }
            return String(raw[r.upperBound...])
                .components(separatedBy: CharacterSet(charactersIn: "，,"))
                .first?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func short(_ v: String) -> String {
            let unit = v.contains("TB") ? "TB" : (v.contains("GB") ? "GB" : "")
            guard !unit.isEmpty,
                  let d = Double(v.replacingOccurrences(of: unit, with: "")) else { return v }
            return unit == "TB" ? String(format: "%.2f TB", d) : String(format: "%.0f GB", d)
        }
        guard let total = field("总空间: "), let used = field("已用空间: "),
              let ratio = field("比率: ") else { return raw }
        let pct = Int(Double(ratio.replacingOccurrences(of: "%", with: "")) ?? 0)
        return "空间：已用 \(short(used)) / 共 \(short(total))（\(pct)%）"
    }

    func checkLogin() {
        let out = PanCore.shared.run(["who"])
        accountText = tidyAccount(out)
        let first = out.split(separator: "\n").first.map(String.init) ?? ""
        let hasAccount = first.contains("uid:") && !first.contains("uid: 0,")
        // who 只要有 BDUSS 就显示账号，STOKEN 缺失/失效照样"已登录"。
        // 必须再跑一次 ls 才能确认凭证真的可用（文件页能不能出内容）。
        let probe = hasAccount ? PanCore.shared.run(["ls", "/"]) : ""
        let usable = hasAccount && !probe.contains("请重新登录") && !probe.contains("遇到错误")
        loggedIn = usable
        if usable {
            quotaText = tidyQuota(PanCore.shared.run(["quota"]))
            accountText += "\n✓ 凭证已验证可用，文件列表可正常加载"
        } else if hasAccount {
            quotaText = ""
            accountText += "\n⚠ 账号信息存在，但凭证不配套/已失效，文件页会报错。请重新登录（BDUSS 与 STOKEN 需来自同一处）"
        } else {
            quotaText = ""
        }
    }

    /// 内核交互输出里混着 shell 横幅和提示，取最后一段人话，避免把横幅怼到界面上
    private func tailLine(_ out: String, limit: Int = 160) -> String {
        let lines = out.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .filter { !$0.hasPrefix("提示:") && !$0.hasPrefix("提示：") }
            .filter { !$0.contains("BaiduPCS-Go:") }
        let joined = lines.joined(separator: " ")
        return String(joined.suffix(limit))
    }

    func login() {
        let cleaned = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: " ")
        guard !cleaned.isEmpty else { message = "请先粘贴 Cookie"; return }
        startBusy()
        // 通过 stdin 会话传递，避免 cookie 出现在进程命令行参数中。
        // 必须给值加引号：cookies 串含分号，不加引号会被交互 shell 当成命令分隔符，
        // 导致 STOKEN 段被吞掉——表现为"登录成功但文件页报 -6"。
        let out = PanCore.shared.runInteractive(["login -cookies=\"\(cleaned)\""])
        checkLogin()
        // 登录成功不等于凭证可用：再跑一次 ls 验证 BDUSS/STOKEN 是否配套
        let probe = PanCore.shared.run(["ls", "/"])
        let usable = !probe.contains("请重新登录") && !probe.contains("遇到错误")
        message = loggedIn
            ? (usable ? "登录成功，凭证已保存且验证可用" : "登录成功但凭证不配套（BDUSS 与 STOKEN 不是同一次会话）：文件页会报“请重新登录”。请在获取这两个值的同一浏览器重新登录后再粘贴")
            : "登录未成功：\(tailLine(out))"
        stopBusy()
    }

    /// 从内置浏览器登录后，读取 BDUSS/STOKEN 并交给内核登录。
    /// STOKEN 是在进入网盘文件页（disk/home）后才写入的，需轮询等待，不能只读一次。
    func loginFromWebView() {
        guard let webView = webViewRef else {
            webLoginStatus = "浏览器尚未就绪，请稍候重试"
            return
        }
        webLoginStatus = "正在读取登录凭证…"
        readWebCookies(from: webView, attempt: 0)
    }

    private func readWebCookies(from webView: WKWebView, attempt: Int) {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            let bduss = cookies.first { $0.name == "BDUSS" }?.value ?? ""
            // 百度会同时下发三个不同值的 STOKEN：.passport / .pan / .pcs。
            // 网盘接口只认 pan.baidu.com 那一个；取第一个会拿到 passport 的，
            // 表现为「登录成功、who 正常，但 ls 报 -6 请重新登录」。
            let stokenCookie = cookies.first { $0.name == "STOKEN" && $0.domain.contains("pan.baidu.com") }
                ?? cookies.first { $0.name == "STOKEN" && $0.domain.contains("pcs.baidu.com") }
                ?? cookies.first { $0.name == "STOKEN" }
            let stoken = stokenCookie?.value ?? ""
            let watched = ["BDUSS", "STOKEN", "BAIDUID", "PTOKEN", "PANWEB", "PANPSC"]
            let found = watched.filter { name in cookies.contains { $0.name == name } }
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 最多等 15 秒：STOKEN 常在跳到文件页后才由页面脚本写入
                if (bduss.isEmpty || stoken.isEmpty) && attempt < 15 {
                    if bduss.isEmpty {
                        self.webLoginStatus = "等待登录…（第 \(attempt + 1)/15 次，已见 cookie：\(found.joined(separator: ", "))）"
                    } else {
                        self.webLoginStatus = "已读到 BDUSS，等待 STOKEN 写入…（第 \(attempt + 1)/15 次，已见 cookie：\(found.joined(separator: ", "))）"
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        self.readWebCookies(from: webView, attempt: attempt + 1)
                    }
                    return
                }
                guard !bduss.isEmpty else {
                    self.webLoginStatus = "未读到 BDUSS。请在窗口内登录并看到文件列表，再点“登录”。已见 cookie：\(found.joined(separator: ", "))"
                    return
                }
                var parts = ["BDUSS=\(bduss)"]
                if !stoken.isEmpty { parts.append("STOKEN=\(stoken)") }
                self.cookie = parts.joined(separator: "; ")
                self.showWebLogin = false
                self.webLoginStatus = ""
                self.login()
                if stoken.isEmpty {
                    self.message += "（未读到 STOKEN，文件列表会报“请重新登录”。请重新打开内置浏览器，确认进入文件页后稍等 2 秒再点登录；或用 Safari 存储标签手工补 STOKEN）"
                }
            }
        }
    }

    /// 加载目录。内核调用是同步阻塞的（实测 0.34 秒，弱网或多子目录时更久），
    /// 放在主线程会把界面连同滚动一起冻住——所以丢后台跑，回来再更新。
    /// loadSeq 防乱序：连点几个目录时先发的请求可能后回来，只认最后一次。
    func load(path: String) {
        loadSeq += 1
        let seq = loadSeq
        startBusy()
        message = "正在加载…"
        DispatchQueue.global(qos: .userInitiated).async {
            let out = PanCore.shared.run(["ls", path])
            DispatchQueue.main.async { [self] in
                guard seq == loadSeq else { return }
                applyLS(out, requested: path)
            }
        }
    }

    /// 解析 ls 结果并更新界面状态（已回到主线程）
    private func applyLS(_ out: String, requested path: String) {
        // 内核出错时不显示空白列表，直接把错误摆出来（否则用户以为没文件）
        if let errLine = out.split(separator: "\n").first(where: { $0.contains("遇到错误") || $0.contains("请重新登录") }) {
            items = []
            message = "加载失败：\(String(errLine).trimmingCharacters(in: .whitespaces))｜若提示请重新登录，多为 STOKEN 缺失，请回登录页重新登录"
            stopBusy()
            return
        }
        // 换目录才清空选择；同目录刷新保留（名字为键，选中的文件还在就仍选中）
        if path != currentPath { selectedNames.removeAll() }
        items = parseLS(out)
        if let line = out.split(separator: "\n").first(where: { $0.contains("当前目录:") }) {
            let value = String(line).replacingOccurrences(of: "当前目录:", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { currentPath = value }
        }
        message = "已加载 \(items.count) 项"
        stopBusy()
    }

    func goUp() {
        let parent = (currentPath as NSString).deletingLastPathComponent
        load(path: parent.isEmpty ? "/" : parent)
    }

    func fullPath(_ item: PanItem) -> String {
        currentPath == "/" ? "/\(item.name)" : "\(currentPath)/\(item.name)"
    }

    func startDownload(_ item: PanItem) {
        // 旧入口保留：把一个文件排进队列（入队即固化远端路径）
        let p = fullPath(item)
        if !downloadQueue.contains(where: { $0.remotePath == p }) {
            downloadQueue.append(DownloadJob(name: item.name, size: item.size, remotePath: p))
        }
        downloadLog = ""
        selectedTab = 1
    }

    // MARK: - 多选与下载队列

    /// 单击 = 切换选中，文件夹也能选中（视觉与文件一致）。
    /// 进入文件夹改为双击——之前单击就进去，多选时手滑点到文件夹会跳走，且把已选的都清空。
    func toggleSelect(_ item: PanItem) {
        if selectedNames.contains(item.name) { selectedNames.remove(item.name) }
        else { selectedNames.insert(item.name) }
    }

    /// 双击文件夹进入（双击文件无动作，避免误触）
    func enter(_ item: PanItem) {
        guard item.isDir else { return }
        load(path: fullPath(item))
    }

    /// 文件数（选中集合里可能混着文件夹，计数与入队都只算文件）
    var selectedFileCount: Int {
        items.filter { !$0.isDir && selectedNames.contains($0.name) }.count
    }

    func selectAllFiles() {
        let names = items.filter { !$0.isDir }.map { $0.name }
        selectedNames = Set(names)
        message = names.isEmpty ? "当前目录没有可下载的文件" : "已全选 \(names.count) 个文件"
    }

    func clearSelection() {
        selectedNames.removeAll()
        message = "已清空选择"
    }

    var selectedItems: [PanItem] {
        items.filter { !$0.isDir && selectedNames.contains($0.name) }
    }

    /// 选中项排进队列并开跑。同一远端路径不重复入队。
    func enqueueSelected() {
        let picked = selectedItems
        guard !picked.isEmpty else {
            message = selectedNames.isEmpty
                ? "请先点选文件（可多选；双击文件夹进入）"
                : "选中的是文件夹——双击进去，再选里面的文件"
            return
        }
        var existing = Set(downloadQueue.map { $0.remotePath })
        var added = 0
        for it in picked {
            let p = fullPath(it)
            if existing.contains(p) { continue }
            downloadQueue.append(DownloadJob(name: it.name, size: it.size, remotePath: p))
            existing.insert(p)
            added += 1
        }
        selectedTab = 1
        if queueRunning {
            // 正在下的这一项不会被打断；本轮跑完后会自动接着下（见 runQueue 结尾）
            message = added > 0
                ? "已排入 \(added) 项，当前这项下完后自动接着下（队列共 \(downloadQueue.count) 项）"
                : "这些文件已在队列中，当前正在下载"
        } else {
            message = added > 0 ? "已排入 \(added) 项，队列共 \(downloadQueue.count) 项" : "这些文件已在队列中"
            if added > 0 { runQueue() }
        }
    }

    /// 串行跑队列：内核本身单线程，一项接一项下。
    /// autoOnly=true 时只跑从未开始过的项——本轮跑完自动接续新排入的项时用它，
    /// 否则失败项会被无限重试。
    func runQueue(autoOnly: Bool = false) {
        guard !queueRunning else { return }
        let pendingIdx = downloadQueue.indices.filter {
            let st = downloadQueue[$0].status
            return autoOnly ? st == 0 : (st == 0 || st == 3 || st == 4)
        }
        guard !pendingIdx.isEmpty else {
            if !autoOnly { message = "队列里没有待下载项" }
            return
        }
        // 先把路径快照出来：后台线程不碰 @Published 数组，避免边改边读
        let paths = pendingIdx.map { downloadQueue[$0].remotePath }
        let total = pendingIdx.count
        cancelFlag.value = false
        queueRunning = true
        if !autoOnly {
            downloadLog = ""
            lastSavedPath = ""
        }
        let saveDir = downloadDir
        DispatchQueue.global(qos: .userInitiated).async {
            // 用 --saveto 直接把目录交给这一次下载，文件就落在所选的目录里。
            // 不能只靠 config set -savedir：那样内核会在目录下再套一层「账号ID_用户名」
            // （多账号共用 savedir 的隔离设计），而且会改写全局配置文件。
            var ok = 0, failed = 0, interrupted = 0
            var userStopped = false
            for (seq, idx) in pendingIdx.enumerated() {
                if self.cancelFlag.value { userStopped = true; break }
                let path = paths[seq]
                let label = (path as NSString).lastPathComponent
                DispatchQueue.main.async {
                    if idx < self.downloadQueue.count { self.downloadQueue[idx].status = 1 }
                    self.message = "正在下载 \(seq + 1)/\(total)：\(label)"
                    self.downloadLog += "\n──── [\(seq + 1)/\(total)] \(path) ────\n"
                }
                // 参数顺序有讲究：--saveto 必须放在远端路径之前，Go 的 flag 解析
                // 一旦碰到第一个位置参数就停止，写在后面会被当成文件名
                let result = PanCore.shared.runStream(["download", "--saveto", saveDir, path]) { chunk in
                    DispatchQueue.main.async {
                        self.downloadLog += chunk
                        if self.downloadLog.count > 20000 {
                            self.downloadLog = String(self.downloadLog.suffix(20000))
                        }
                        // 从日志抓实际落点：下之前打印「将会下载到路径: ...」，
                        // 下完打印「保存位置: ...」，两个都认
                        for key in ["将会下载到路径: ", "保存位置: "] {
                            if let r = self.downloadLog.range(of: key, options: .backwards),
                               let line = self.downloadLog[r.upperBound...].split(separator: "\n").first {
                                let p = line.trimmingCharacters(in: .whitespaces)
                                if !p.isEmpty { self.lastSavedPath = p; break }
                            }
                        }
                    }
                }
                // 点“停止”会 terminate 内核，退出码非 0——那不是失败，是用户叫停
                let wasCancelled = self.cancelFlag.value
                let bad = !result.contains("退出码: 0")
                DispatchQueue.main.async {
                    if idx < self.downloadQueue.count {
                        self.downloadQueue[idx].status = wasCancelled ? 4 : (bad ? 3 : 2)
                    }
                }
                if wasCancelled { interrupted += 1; userStopped = true; break }
                if bad { failed += 1 } else { ok += 1 }
            }
            let cancelled = userStopped || self.cancelFlag.value
            DispatchQueue.main.async {
                self.queueRunning = false
                self.cancelFlag.value = false
                if cancelled {
                    var s = "已停止：完成 \(ok) 项"
                    if interrupted > 0 { s += "，1 项中断（点“开始 / 继续”可续下）" }
                    if failed > 0 { s += "，失败 \(failed) 项" }
                    self.message = s
                } else {
                    // 不跨轮累加计数（自动续跑会分轮、内核还会跳过已存在的文件，
                    // 累加容易对不上）。直接数队列里各项的最终状态，与界面显示永远一致。
                    let doneCount = self.downloadQueue.filter { $0.status == 2 }.count
                    let failCount = self.downloadQueue.filter { $0.status == 3 }.count
                    // 下载途中又点过“下载选中”，这里自动接着下，不用再手点
                    let newlyAdded = self.downloadQueue.filter { $0.status == 0 }.count
                    if newlyAdded > 0 {
                        self.message = "本轮完成 \(ok) 项，接着下新排入的 \(newlyAdded) 项…"
                        self.runQueue(autoOnly: true)
                    } else {
                        var s = "队列完成：成功 \(doneCount) 项"
                        if failCount > 0 {
                            s += "，失败 \(failCount) 项（可点“开始 / 继续”重试）"
                        }
                        self.message = s
                    }
                }
            }
        }
    }

    /// 停止当前下载并让队列停在剩余项上（中断的文件由内核留 .downloading 残留）
    func cancelQueue() {
        guard queueRunning else { return }
        cancelFlag.value = true
        PanCore.shared.cancelStreaming()
        message = "正在停止…"
    }

    func clearQueue() {
        guard !queueRunning else { message = "正在下载，等这一项结束再清空"; return }
        downloadQueue.removeAll()
        downloadLog = ""
        message = "队列已清空"
    }

    /// 选本地保存目录（默认 ~/Downloads）
    func chooseDownloadDir() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择下载文件保存到哪个文件夹"
        panel.directoryURL = URL(fileURLWithPath: downloadDir)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        downloadDir = url.path
        UserDefaults.standard.set(url.path, forKey: "panlite.downloadDir")
        message = "下载目录已改为 \(url.path)"
    }

    /// 单个下载已并入队列逻辑（runQueue），这里不再保留独立实现

    /// 选择本地文件或目录（可多选）
    func chooseUploadPaths() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "选择"
        panel.message = "选择要上传到百度网盘的文件或文件夹（可多选）"
        guard panel.runModal() == .OK else { return }
        let picked = panel.urls.map { $0.path }
        if uploadPaths.isEmpty { uploadPaths = picked } else { uploadPaths += picked.filter { !uploadPaths.contains($0) } }
        message = "已选 \(uploadPaths.count) 项待上传"
    }

    func performUpload() {
        guard !uploadPaths.isEmpty else { message = "请先选择本地文件或文件夹"; return }
        startBusy()
        uploadLog = ""
        let dir = uploadDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/" : uploadDir
        UserDefaults.standard.set(dir, forKey: "panlite.uploadDir")
        var args = ["upload"]
        if uploadOverwrite { args.append("--policy=overwrite") }
        args += uploadPaths
        args.append(dir)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = PanCore.shared.runStream(args) { chunk in
                DispatchQueue.main.async {
                    self.uploadLog += chunk
                    if self.uploadLog.count > 12000 {
                        self.uploadLog = String(self.uploadLog.suffix(12000))
                    }
                }
            }
            DispatchQueue.main.async {
                self.message = "上传结束（\(result)）；可用“文件”页刷新查看"
                self.stopBusy()
            }
        }
    }

    /// 处理 panlite:// 协议拉起：只填参数、切到转存页，不自动执行
    func handleIncomingURL(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "panlite" else { return }
        // 兼容 panlite://transfer?... 和 panlite://open?...
        let query = Dictionary(uniqueKeysWithValues:
            (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") })
        let share = query["url"] ?? query["share"] ?? ""
        guard !share.isEmpty else {
            message = "网页传来的链接为空，未做任何操作"
            return
        }
        shareURL = share
        shareCode = query["code"] ?? query["pwd"] ?? ""
        if let dir = query["dir"], !dir.isEmpty { transferDir = dir }
        transferLog = ""
        selectedTab = 3
        message = "已接收网页传来的转存参数，请核对后点“转存”"
        NSApp.activate(ignoringOtherApps: true)
    }

    func performTransfer() {
        let url = shareURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { message = "请粘贴分享链接"; return }
        startBusy()
        let dir = transferDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "/" : transferDir
        // 只在实际转存时落盘：手敲的和目录树选的都会被记住，中途反悔不影响上次的选择
        UserDefaults.standard.set(dir, forKey: "panlite.transferDir")
        let code = shareCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let cmd = code.isEmpty ? "transfer \(url)" : "transfer \(url) \(code)"
        DispatchQueue.global(qos: .userInitiated).async {
            // 目录名可能带空格（比如从网页 panlite://?dir= 传进来的），
            // 内核按空格切参数，所以这里必须给 cd 的路径加引号
            let quotedDir = "\"" + dir.replacingOccurrences(of: "\"", with: "\\\"") + "\""
            let out = PanCore.shared.runInteractive(["cd \(quotedDir)", cmd])
            let cleaned = out.split(separator: "\n")
                .map(String.init)
                .map { line -> String in
                    // 交互式提示符 `BaiduPCS-Go:目录 用户名$ ` 不带换行，会跟输出挤在同一行，先切掉
                    guard line.hasPrefix("BaiduPCS-Go"), let r = line.range(of: "$ ") else { return line }
                    return String(line[r.upperBound...])
                }
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("BaiduPCS-Go >") }
                .filter { !$0.contains("提示:") }
                .joined(separator: "\n")
            DispatchQueue.main.async {
                self.transferLog = cleaned
                // 内核实际只给三种整句（2026-11-29 实测）：
                //   分享链接转存到网盘成功, 保存了X到当前目录
                //   分享链接转存到网盘失败: 文件重复
                //   分享链接转存到网盘失败: <原因>
                if cleaned.contains("文件重复") {
                    self.message = "文件已在网盘里（内核判定重复），无需再转存"
                } else if cleaned.contains("转存到网盘失败")
                            || cleaned.contains("遇到错误") || cleaned.contains("错误代码") {
                    var line = cleaned.split(separator: "\n").first {
                        $0.contains("失败") || $0.contains("遇到错误") || $0.contains("错误代码")
                    }.map(String.init) ?? "转存出错"
                    if let rng = line.range(of: "失败:") ?? line.range(of: "失败：") {
                        line = String(line[rng.upperBound...])
                    }
                    self.message = "转存失败：\(line.trimmingCharacters(in: .whitespaces).prefix(140))"
                } else if cleaned.contains("成功") {
                    self.message = "转存成功，可到“文件”页点“刷新”查看"
                } else {
                    self.message = "转存命令已执行，请查看下方输出"
                }
                self.stopBusy()
            }
        }
    }

    /// 整段粘贴后自动拆出链接与提取码。返回是否认出链接。
    /// 认得出就改写 shareURL / shareCode，认不出保持原样（比如用户正在手打一半）。
    @discardableResult
    func absorbShareText(_ raw: String) -> Bool {
        guard let parsed = ShareText.split(raw) else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if shareURL != parsed.url { shareURL = parsed.url }
        if !parsed.code.isEmpty && shareCode != parsed.code {
            shareCode = parsed.code
            message = "已自动识别提取码：\(parsed.code)"
        } else if trimmed != parsed.url && shareURL == parsed.url && parsed.code.isEmpty {
            message = "已自动拆出分享链接"
        }
        if !parsed.dir.isEmpty && transferDir != parsed.dir { transferDir = parsed.dir }
        return true
    }
}

// MARK: - 分享文本识别

/// 把「链接： https://… 提取码：6u8h」这类整段文本拆成链接 + 提取码（+ 目录）。
/// 纯函数、不碰界面，便于单独验证。
enum ShareText {
    static func split(_ raw: String) -> (url: String, code: String, dir: String)? {
        let text = raw.replacingOccurrences(of: "\u{3000}", with: " ")
        // 1. 链接：先找带协议的，再退一步认裸的 pan.baidu.com/...
        let urlOpt = group1(text, #"https?://[^\s，,；;、）)】」\"'<>]+"#)
            ?? group1(text, #"pan\.baidu\.com/[^\s，,；;、）)】」\"'<>]+"#).map { "https://" + $0 }
        guard let url = urlOpt else { return nil }
        let found = url.trimmingCharacters(in: CharacterSet(charactersIn: "，,。.;；、)）】」\"'"))
        // 2. 提取码：关键词式 → 链接里的 pwd= → 末尾孤立四位
        let code = group1(text, #"(?:提取码|提取密码|密码|访问码|pwd)\s*[:：=]?\s*([0-9A-Za-z]{4})"#)
            ?? group1(text, #"[?&]pwd=([0-9A-Za-z]{4})"#)
            ?? group1(text, #"(?:^|\s)([0-9A-Za-z]{4})\s*$"#)
            ?? ""
        // 3. 可选目录：目录：/我的资源
        let dir = group1(text, #"目录\s*[:：]\s*(\/[^\s，,；;]*)"#) ?? ""
        return (found, code, dir)
    }

    /// 取第 1 个捕获组（没有分组时取整段）
    private static func group1(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        let g = m.numberOfRanges > 1 ? m.range(at: 1) : m.range(at: 0)
        guard g.location != NSNotFound, let r = Range(g, in: s) else { return nil }
        return String(s[r])
    }
}

// MARK: - 界面

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                header
                Divider()
                Group {
                    switch model.selectedTab {
                    case 1: DownloadView()
                    case 2: UploadView()
                    case 3: TransferView()
                    default: FilesView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // 登录覆盖层：宽高由窗口决定（留 30 边距），永远不可能超出窗口
            if model.showLogin {
                LoginOverlay().environmentObject(model)
                    .transition(.opacity)
            }
        }
        .frame(minWidth: 760, minHeight: 540)
        .animation(.easeInOut(duration: 0.15), value: model.showLogin)
        // 启动时确认一次账号：顶部按钮能直接显示用户名，也顺手验证凭证是否还可用
        .onAppear { if !model.loggedIn { model.checkLogin() } }
        .onOpenURL { url in model.handleIncomingURL(url) }
    }

    /// 顶部：四个功能标签 + 右侧账号入口（登录只是动作，不占一屏）
    private var header: some View {
        HStack(spacing: 6) {
            ForEach(Array(Self.tabs.enumerated()), id: \.offset) { idx, tab in
                Button {
                    model.selectedTab = idx
                    // 视图切换会触发 SwiftUI 延迟补菜单（实测几十 ms），
                    // 同步 + 20/50/100ms 三次清理，覆盖补回窗口，避免闪一下
                    MenuGuard.cleanNow()
                    for d in [0.02, 0.05, 0.10] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                            MenuGuard.cleanNow()
                        }
                    }
                } label: {
                    Label(tab.title, systemImage: tab.icon)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(model.selectedTab == idx ? .accentColor : .secondary)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(model.selectedTab == idx ? Color.accentColor.opacity(0.14) : Color.clear)
                )
            }

            Divider().frame(height: 18).padding(.horizontal, 2)

            Button {
                model.showLogin = true
                model.checkLogin()
            } label: {
                Label(model.accountLabel,
                      systemImage: model.loggedIn ? "person.crop.circle.fill" : "person.crop.circle.badge.questionmark")
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(model.loggedIn ? .secondary : .accentColor)
            .help(model.loggedIn ? "已登录，点此查看账号或更换账号" : "未登录，点此登录")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private static let tabs: [(title: String, icon: String)] = [
        ("文件", "folder"),
        ("下载", "arrow.down.to.line"),
        ("上传", "square.and.arrow.up"),
        ("转存", "square.and.arrow.down.on.square"),
    ]
}

/// WKWebView 的 SwiftUI 包装：在独立窗口中打开百度网盘让用户自己登录
struct WebLoginView: NSViewRepresentable {
    @Binding var webViewRef: WKWebView?

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        webViewRef = webView
        // 直达文件页：STOKEN 由该页写入 cookie，首页拿不到。
        // （试过把内核的 BDUSS 注入 WebKit，百度会在页面加载时清除该 cookie，故仍需在窗口内正常登录）
        if let url = URL(string: "https://pan.baidu.com/disk/home") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// 登录覆盖层：嵌在主窗口内，宽高跟随窗口（旧版 sheet 写死 940×700，比窗口本身还大，会溢出）
struct LoginOverlay: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("登录百度网盘").font(.headline)
                    Text("在下面窗口里登录，看到文件列表后点右下角「已登录，读取凭证」")
                        .font(.system(size: 11)).foregroundColor(.secondary)
                    Spacer()
                    Button("关闭") { m.showLogin = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

                Divider()

                WebLoginView(webViewRef: $m.webViewRef)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()
                bottomBar
            }
            // 通栏铺满窗口内容区：不可能超出窗口，也不留半截标签在外
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .onAppear { m.checkLogin() }
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if m.loginCookieBox {
                TextEditor(text: $m.cookie)
                    .frame(height: 62)
                    .font(.system(size: 11, design: .monospaced))
                    .overlay(RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.secondary.opacity(0.3)))
                HStack {
                    Button("用粘贴的 Cookie 登录") { m.login(); m.loginCookieBox = false }
                        .disabled(m.busy)
                    Text("需同时含 BDUSS 与 STOKEN，且来自同一次登录会话")
                        .font(.system(size: 10)).foregroundColor(.secondary)
                    Spacer()
                }
            }
            HStack(spacing: 10) {
                Text(m.webLoginStatus.isEmpty
                     ? (m.loggedIn ? "已登录，可直接使用" : "未登录")
                     : m.webLoginStatus)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                Spacer()
                if m.busy { ProgressView().scaleEffect(0.6) }
                Button(m.loginCookieBox ? "收起手工输入" : "手工粘贴 Cookie") {
                    m.loginCookieBox.toggle()
                }
                Button("已登录，读取凭证") { m.loginFromWebView() }
                    .buttonStyle(.borderedProminent)
                    .disabled(m.busy)
            }
        }
        .padding(12)
    }
}

struct FilesView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("← 上级") { m.goUp() }
                Button("刷新") { m.load(path: m.currentPath) }
                Text(m.currentPath)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Picker("显示方式", selection: $m.fileLayout) {
                    Image(systemName: "list.bullet").tag(0)
                    Image(systemName: "square.grid.2x2").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 84)
                .help("列表 / 图标")
                if m.busy { ProgressView().scaleEffect(0.6) }
            }

            // 动作行放在列表上方，避免按钮压在滚动的文件名上
            HStack(spacing: 10) {
                Button("下载选中（\(m.selectedFileCount)）") { m.enqueueSelected() }
                    .disabled(m.selectedFileCount == 0)
                Button("全选文件") { m.selectAllFiles() }
                if !m.selectedNames.isEmpty {
                    Button("清空选择") { m.clearSelection() }
                }
                Text(m.selectedNames.isEmpty
                     ? "单击选中（可多选），双击文件夹进入"
                     : m.selectedFileCount > 0
                        ? "已选 \(m.selectedFileCount) 个文件，点“下载选中”排队"
                        : "选中的是文件夹，双击进入后再选文件")
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
                Spacer()
            }

            if m.fileLayout == 0 { listBody } else { gridBody }

            Text(m.message).font(.caption).foregroundColor(.secondary)
        }
        .padding(12)
        .onAppear { if m.items.isEmpty { m.load(path: m.currentPath) } }
    }

    private var listBody: some View {
        List(m.items) { item in
            HStack(spacing: 8) {
                Image(systemName: selIcon(item))
                    .font(.system(size: 12))
                    .foregroundColor(isSel(item) ? .accentColor : .secondary.opacity(0.6))
                    .frame(width: 14)
                Image(systemName: item.isDir ? "folder.fill" : "doc.fill")
                    .foregroundColor(item.isDir ? .accentColor : .secondary)
                Text(item.name)
                Spacer()
                Text(item.size).foregroundColor(.secondary).font(.caption)
                Text(item.date).foregroundColor(.secondary).font(.caption)
            }
            .contentShape(Rectangle())
            .onTapGesture { m.toggleSelect(item) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { m.enter(item) })
            .listRowBackground(isSel(item) ? Color.accentColor.opacity(0.14) : Color.clear)
            .help(item.isDir ? "单击选中 / 双击进入文件夹" : "单击选中 / 取消，可多选后排队下载")
        }
    }

    private var gridBody: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 12) {
                ForEach(m.items) { item in
                    VStack(spacing: 5) {
                        Image(systemName: iconName(item))
                            .font(.system(size: 32))
                            .foregroundColor(item.isDir ? .accentColor : .secondary)
                        Text(item.name)
                            .font(.system(size: 11))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(width: 96, height: 84)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(isSel(item) ? Color.accentColor.opacity(0.16) : Color.clear))
                    .overlay(alignment: .topTrailing) {
                        if isSel(item) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundColor(.accentColor)
                                .padding(4)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { m.toggleSelect(item) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { m.enter(item) })
                    .help("\(item.name)\n\(item.isDir ? "文件夹 · 单击选中 / 双击进入" : item.size + " · 单击选中") · \(item.date)")
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// 图标模式按扩展名给不同图标，全部用系统符号，不占体积
    private func iconName(_ item: PanItem) -> String {
        guard !item.isDir else { return "folder.fill" }
        switch (item.name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "heic", "webp", "bmp": return "photo.fill"
        case "mp4", "mov", "mkv", "avi": return "film.fill"
        case "mp3", "flac", "m4a", "wav": return "music.note"
        case "pdf": return "doc.richtext"
        case "zip", "rar", "7z", "tar", "gz": return "archivebox.fill"
        case "txt", "md": return "doc.text.fill"
        default: return "doc.fill"
        }
    }

    /// 文件夹也可以选中（视觉与文件一致）；下载时只算文件，所以选了文件夹不会误下
    private func isSel(_ item: PanItem) -> Bool {
        m.selectedNames.contains(item.name)
    }

    /// 未选中的文件夹用右箭头暗示「双击可进」
    private func selIcon(_ item: PanItem) -> String {
        if item.isDir { return isSel(item) ? "checkmark.circle.fill" : "chevron.right" }
        return isSel(item) ? "checkmark.circle.fill" : "circle"
    }
}

struct DownloadView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("下载").font(.title2).bold()
            HStack(spacing: 8) {
                Text("保存到").font(.caption).foregroundColor(.secondary)
                Text(m.downloadDir)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("更改…") { m.chooseDownloadDir() }
                    .font(.caption)
                    .fixedSize()
                Spacer()
                if m.queueRunning {
                    ProgressView().scaleEffect(0.5)
                    Button("停止") { m.cancelQueue() }
                        .font(.caption)
                        .help("停止当前文件；已完成的不重下，未开始的留在队列")
                } else {
                    Button("开始 / 继续") { m.runQueue() }
                        .font(.caption)
                        .disabled(m.downloadQueue.isEmpty)
                }
                Button("清空队列") { m.clearQueue() }
                    .font(.caption)
                    .disabled(m.downloadQueue.isEmpty || m.queueRunning)
            }
            // 把真实落点摆出来：--saveto 之后文件就在所选目录里，但下载文件夹时
            // 内核仍会保留一层子目录结构，照着这行找最省事
            if !m.lastSavedPath.isEmpty {
                HStack(spacing: 6) {
                    Text("上次落点").font(.caption).foregroundColor(.secondary)
                    Text(m.lastSavedPath)
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer()
                }
            }
            Text("在“文件”页单击选中（可多选），点“下载选中”自动排队；下载中再选会自动接着下；内核串行逐项下载。")
                .font(.caption).foregroundColor(.secondary)
            if m.downloadQueue.isEmpty {
                Text("队列为空").foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(m.downloadQueue.enumerated()), id: \.element.id) { i, job in
                            HStack(spacing: 8) {
                                Text("\(i + 1)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .frame(width: 22, alignment: .trailing)
                                Image(systemName: statusIcon(job.status))
                                    .font(.system(size: 12))
                                    .foregroundColor(statusColor(job.status))
                                Text(job.name).lineLimit(1)
                                Spacer()
                                Text(job.size).font(.caption).foregroundColor(.secondary)
                                Text(statusText(job.status))
                                    .font(.caption)
                                    .foregroundColor(statusColor(job.status))
                                    .frame(width: 46, alignment: .trailing)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 60, maxHeight: 170)
            }
            // 日志随进度增长，但固定高度只有那么几行——不自动滚到底的话，
            // 用户看到的永远是第一项的开头，会误以为卡住了
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(m.downloadLog.isEmpty ? "下载日志显示在这里" : m.downloadLog)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("logEnd")
                    }
                }
                .onChange(of: m.downloadLog) { _ in
                    proxy.scrollTo("logEnd", anchor: .bottom)
                }
            }
            Text(m.message).font(.caption).foregroundColor(.secondary)
        }
        .padding(16)
    }

    private func statusText(_ s: Int) -> String {
        switch s {
        case 1: return "下载中"
        case 2: return "完成"
        case 3: return "失败"
        case 4: return "已停止"
        default: return "等待"
        }
    }

    private func statusIcon(_ s: Int) -> String {
        switch s {
        case 1: return "arrow.down.circle"
        case 2: return "checkmark.circle.fill"
        case 3: return "exclamationmark.circle.fill"
        case 4: return "pause.circle.fill"
        default: return "clock"
        }
    }

    private func statusColor(_ s: Int) -> Color {
        switch s {
        case 1: return .accentColor
        case 2: return .green
        case 3: return .red
        case 4: return .orange
        default: return .secondary
        }
    }
}

/// 云目录选择器：用内核 ls 逐层浏览，只列文件夹，选中即回填。
/// 浏览状态放在 AppModel（本机 swiftc 缺宏插件，@State 编译不过）
struct CloudDirPicker: View {
    let title: String
    @Binding var path: String
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("取消") { dismiss() }
            }
            HStack(spacing: 8) {
                Button("← 上级") { model.pickGoUp() }
                Text(model.pickCur)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if model.pickBusy { ProgressView().scaleEffect(0.6) }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(model.pickDirs, id: \.self) { d in
                        Button {
                            model.pickEnter(d)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "folder.fill")
                                    .foregroundColor(.accentColor)
                                    .font(.system(size: 12))
                                Text(d).font(.system(size: 12))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if model.pickDirs.isEmpty && !model.pickBusy {
                        Text(model.pickErr.isEmpty ? "此目录下没有子文件夹" : model.pickErr)
                            .font(.caption).foregroundColor(.secondary)
                            .padding(.top, 6)
                    }
                }
            }
            Divider()
            HStack {
                Text("将使用：\(model.pickCur)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("选择此目录") {
                    path = model.pickCur
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 480, height: 460)
    }
}

struct TransferView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("转存分享链接").font(.title2).bold()
            HStack(spacing: 8) {
                TextField("整段粘贴也行：链接 + 提取码", text: $m.shareURL)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                    .onChange(of: m.shareURL) { v in _ = m.absorbShareText(v) }
                Button("粘贴并识别") {
                    guard let s = NSPasteboard.general.string(forType: .string),
                          !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        m.message = "剪贴板是空的"
                        return
                    }
                    if !m.absorbShareText(s) { m.message = "剪贴板里没找到网盘分享链接" }
                }
                .fixedSize()
            }
            TextField("提取码（没有可留空；粘贴整段时自动填）", text: $m.shareCode)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 300, alignment: .leading)
            HStack(spacing: 8) {
                TextField("转存到网盘目录（默认 /）", text: $m.transferDir)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                Button("选择目录…") { m.openDirPicker(0, start: m.transferDir) }
                    .fixedSize()
            }
            .sheet(isPresented: Binding(get: { m.dirPickerFor == 0 },
                                        set: { if !$0 { m.dirPickerFor = -1 } })) {
                CloudDirPicker(title: "选择转存目录", path: $m.transferDir, model: m)
            }
            Button("转存") { m.performTransfer() }.disabled(m.busy)
            ScrollView {
                Text(m.transferLog.isEmpty ? "转存结果显示在这里" : m.transferLog)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Text(m.message)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct UploadView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("上传到百度网盘").font(.title2).bold()
            Text("选择本地文件或文件夹，上传到指定网盘目录。上传不受非会员限速，支持 4 并发与秒传。")
                .font(.caption).foregroundColor(.secondary)

            HStack {
                Button("选择文件/文件夹…") { m.chooseUploadPaths() }
                Button("清空") { m.uploadPaths = [] }
                Spacer()
                if m.busy { ProgressView().scaleEffect(0.6) }
            }
            if m.uploadPaths.isEmpty {
                Text("尚未选择本地文件").foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(m.uploadPaths, id: \.self) { p in
                        HStack(spacing: 6) {
                            Image(systemName: "doc.fill").font(.caption)
                            Text(p).font(.system(size: 11, design: .monospaced))
                            Spacer()
                            Button("移除") { m.uploadPaths.removeAll { $0 == p } }
                                .font(.caption)
                        }
                    }
                }
            }

            HStack {
                TextField("上传到网盘目录（默认 /）", text: $m.uploadDir)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                Button("选择目录…") { m.openDirPicker(1, start: m.uploadDir) }
                    .fixedSize()
                Toggle("同名覆盖", isOn: $m.uploadOverwrite)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .help("默认跳过同名文件；勾选后覆盖")
            }
            .sheet(isPresented: Binding(get: { m.dirPickerFor == 1 },
                                        set: { if !$0 { m.dirPickerFor = -1 } })) {
                CloudDirPicker(title: "选择上传目标目录", path: $m.uploadDir, model: m)
            }
            Button("开始上传") { m.performUpload() }.disabled(m.busy || m.uploadPaths.isEmpty)
                .buttonStyle(.borderedProminent)

            ScrollView {
                Text(m.uploadLog.isEmpty ? "上传进度显示在这里" : m.uploadLog)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Text(m.message)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 拦截型菜单：SwiftUI 补 View/Window/Help 走 addItem / insertItem，
/// 在这三个入口直接拒绝，菜单项根本不会进入菜单树 → 零闪烁（无需等巡检）。
private let menuJunk = ["File", "Edit", "Format", "View", "Window", "Help",
                        "文件", "编辑", "格式", "显示", "窗口", "帮助"]

final class GuardedMenu: NSMenu {
    override func addItem(_ newItem: NSMenuItem) {
        if menuJunk.contains(newItem.title) { return }
        super.addItem(newItem)
    }
    override func addItem(withTitle string: String, action selector: Selector?, keyEquivalent char: String) -> NSMenuItem {
        if menuJunk.contains(string) {
            return NSMenuItem(title: string, action: selector, keyEquivalent: char)
        }
        return super.addItem(withTitle: string, action: selector, keyEquivalent: char)
    }
    override func insertItem(_ newItem: NSMenuItem, at index: Int) {
        if menuJunk.contains(newItem.title) { return }
        super.insertItem(newItem, at: index)
    }
}

/// 由 AppKit 接管菜单栏：整体替换 mainMenu，只保留「应用名」一项。
/// GuardedMenu 在 addItem 入口拦掉 SwiftUI 补回的英文菜单（零闪烁）；
/// 10ms 巡检只作兜底，防 SwiftUI 直接整体替换 mainMenu 对象。
enum MenuGuard {
    static func cleanNow() { (NSApp.delegate as? MenuCleaner)?.installMenu() }
}

/// 自定义「关于」窗口：比系统标准面板多列作者与开源内核，版本不带 build 号
struct AboutView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private func row(_ key: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .font(.system(size: 12)).foregroundColor(.secondary)
                .frame(width: 44, alignment: .leading)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: mono ? .monospaced : .default))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 88, height: 88)

            VStack(spacing: 4) {
                Text("网盘轻应用").font(.system(size: 20, weight: .semibold))
                Text("浏览 / 下载 / 上传 / 转存")
                    .font(.system(size: 12)).foregroundColor(.secondary)
                Text("版本 \(version)")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }

            Divider().frame(width: 300)

            VStack(alignment: .leading, spacing: 9) {
                row("作者", "MA Bin (nannanpa)")

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("项目")
                        .font(.system(size: 12)).foregroundColor(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Link("macos-apps / netdisk-lite",
                         destination: URL(string: "https://github.com/nannanpa/macos-apps/tree/main/netdisk-lite")!)
                        .font(.system(size: 12))
                    Spacer(minLength: 0)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("内核")
                        .font(.system(size: 12)).foregroundColor(.secondary)
                        .frame(width: 44, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("BaiduPCS-Go v4.0.2")
                            .font(.system(size: 12, weight: .medium))
                        Text("作者 qjfoidnh · Apache-2.0 许可")
                            .font(.system(size: 11)).foregroundColor(.secondary)
                        Link("github.com/qjfoidnh/BaiduPCS-Go",
                             destination: URL(string: "https://github.com/qjfoidnh/BaiduPCS-Go")!)
                            .font(.system(size: 11))
                    }
                    Spacer(minLength: 0)
                }
            }

            Divider().frame(width: 300)

            Text("仅封装百度网盘官方网页登录与上述开源内核，\n不含会员破解或限速绕过；与百度官方无关。")
                .font(.system(size: 10)).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}

class MenuCleaner: NSObject, NSApplicationDelegate {
    private let junk = ["File", "Edit", "Format", "View", "Window", "Help",
                        "文件", "编辑", "格式", "显示", "窗口", "帮助"]
    private var menuTimer: Timer?
    private var menuTracking = false
    private var aboutWindow: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        installMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        // SwiftUI 补菜单的时机不可预测，10ms 巡检（< 一帧）兜住，点标签时不再有可见闪烁
        menuTimer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in
            self?.installMenu()
        }
        if let timer = menuTimer { RunLoop.main.add(timer, forMode: .common) }
        NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.menuTracking = true }
        NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.menuTracking = false }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.installMenu() }

        // 自检入口：带 --about 或环境变量 PANLITE_SHOW_ABOUT=1 时直接打开关于窗口
        let wantAbout = CommandLine.arguments.contains("--about")
            || ProcessInfo.processInfo.environment["PANLITE_SHOW_ABOUT"] == "1"
        if wantAbout {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.showAbout()
            }
        }

        // 自检入口：PANLITE_DUMP_MENU=1 打印菜单结构后退出，用于确认「关于」挂在自己的 action 上
        if ProcessInfo.processInfo.environment["PANLITE_DUMP_MENU"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if let main = NSApp.mainMenu {
                    Self.log("[DUMP] 顶层 \(main.items.count) 项")
                    for (i, item) in main.items.enumerated() {
                        Self.log("[DUMP] #\(i) title=\(item.title)")
                        guard let sub = item.submenu else { continue }
                        for (j, s) in sub.items.enumerated() where !s.isSeparatorItem {
                            let act = s.action.map { NSStringFromSelector($0) } ?? "nil"
                            let tgt = s.target.map { String(describing: type(of: $0)) } ?? "nil"
                            Self.log("[DUMP]    #\(j) \(s.title) -> \(act) target=\(tgt)")
                        }
                    }
                }
                exit(0)
            }
        }
    }

    static func log(_ s: String) {
        if let d = (s + "\n").data(using: .utf8) { FileHandle.standardError.write(d) }
    }

    /// 自绘「关于」窗口（系统标准面板只能显示名字+版本，塞不下作者与开源信息）
    @objc func showAbout() {
        if aboutWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 430),
                             styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.title = "关于 网盘轻应用"
            w.isReleasedWhenClosed = false
            let hosting = NSHostingController(rootView: AboutView())
            if #available(macOS 13.0, *) { hosting.sizingOptions = [.preferredContentSize] }
            w.contentViewController = hosting
            w.center()
            aboutWindow = w
        }
        aboutWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func installMenu() {
        // 菜单正展开时不替换，否则会打断用户点击
        guard !menuTracking else { return }
        guard let menu = NSApp.mainMenu else {
            buildMenu()
            return
        }
        // 干净菜单只有「应用名」一项；有 junk、多项，或「关于」没挂在自己手上，都视为被污染
        if menu.items.count != 1
            || menu.items.contains(where: { junk.contains($0.title) })
            || !aboutItemIsMine(menu) {
            buildMenu()
        }
    }

    /// 应用菜单里那条「关于」必须挂在本类的 showAbout 上。
    /// 只判顶层项数会漏：菜单被清干净后恰好只剩应用菜单一项，内部却仍是 SwiftUI 原版，
    /// 点开走的是系统标准面板（只有名字+版本+build 号，装不下作者与开源内核信息）。
    private func aboutItemIsMine(_ menu: NSMenu) -> Bool {
        guard let appMenu = menu.items.first?.submenu else { return false }
        return appMenu.items.contains {
            $0.action == #selector(showAbout) && $0.target === self
        }
    }

    private func buildMenu() {
        let main = GuardedMenu()
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "网盘轻应用"

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let aboutItem = NSMenuItem(title: "关于 \(appName)",
                                   action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "隐藏 \(appName)",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "隐藏其他",
                        action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 \(appName)",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        NSApp.mainMenu = main
    }
}

@main
struct BaiduPanLiteApp: App {
    @NSApplicationDelegateAdaptor(MenuCleaner.self) var menuCleaner
    @StateObject private var model = AppModel()

    init() {
#if SMOKE
        // 冒烟测试入口：从 init 触发，不依赖窗口是否建出来（SmokeDriver 在 测试/SmokeTest.swift）
        SmokeDriver.schedule(model: _model.wrappedValue)
#endif
    }

    var body: some Scene {
        // 功能入口全部在窗口内（登录/文件/下载/转存/上传 + 刷新/上级）。
        // 不加 .commands：那会让 SwiftUI 更积极地重建菜单，反而闪得更厉害。
        // 用 Window 而不是 WindowGroup：每收到一次 panlite:// 拉起，WindowGroup 都会新开一个场景窗，
        // 连点两次网页链接就变成三个窗口叠在一起。Window 是单窗场景，重复拉起只切标签。
        Window("网盘轻应用", id: "main") {
            ContentView().environmentObject(model)
        }
    }
}

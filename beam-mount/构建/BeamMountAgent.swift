// BeamMountAgent.swift — 非空挂菜单栏常驻壳
// 只做界面与状态显示，业务逻辑全部复用 Resources/beammount 脚本
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var timer: Timer?
    var busy = false            // 挂载/推出动作进行中，防重复点击
    var stateItem: NSMenuItem?
    var actItem: NSMenuItem?

    let mnt = "/Users/mabin/mnt/android"
    var beamPath: String { Bundle.main.resourcePath! + "/beammount" }

    func applicationDidFinishLaunching(_ n: Notification) {
        // 单实例：已有本 app 在跑则退出
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.nannanpa.beammount").count > 1 {
            NSApp.terminate(nil); return
        }
        statusItem.button?.image = beamIcon()
        statusItem.button?.image?.isTemplate = true
        buildMenu()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in self.refresh() }
        refresh()
    }

    // 与 app 图标同款：手机机身 + 顶部信号波（template：只画 alpha，明暗菜单栏自动适配）
    // 画布 22×22（Apple 状态栏模板图标准尺寸）：18×18 时外圈弧顶 13.5+4.6+0.7=18.8 超界被裁。
    func beamIcon() -> NSImage {
        let s = CGFloat(22)
        let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { rect in
            NSColor.black.setStroke()
            // 手机机身（圆角矩形）
            let phone = NSBezierPath(roundedRect: NSRect(x: 7.5, y: 2.5, width: 7, height: 11.5),
                                     xRadius: 1.8, yRadius: 1.8)
            phone.lineWidth = 1.5; phone.stroke()
            // 顶部两道信号弧
            for r in [2.2 as CGFloat, 4.6 as CGFloat] {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: 11, y: 14.5), radius: r,
                              startAngle: 40, endAngle: 140)
                arc.lineWidth = 1.4; arc.lineCapStyle = .round; arc.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    func buildMenu() {
        let m = NSMenu()
        let state = NSMenuItem(title: "检查中…", action: nil, keyEquivalent: "")
        m.addItem(state); self.stateItem = state
        m.addItem(.separator())
        let act = NSMenuItem(title: "挂载", action: #selector(toggleMount), keyEquivalent: "m")
        act.target = self
        m.addItem(act); self.actItem = act
        let finder = NSMenuItem(title: "在访达中显示", action: #selector(openFinder), keyEquivalent: "f")
        finder.target = self
        m.addItem(finder)
        let log = NSMenuItem(title: "查看运行日志", action: #selector(showLog), keyEquivalent: "l")
        log.target = self
        m.addItem(log)
        m.addItem(.separator())
        let about = NSMenuItem(title: "关于 BeamMount", action: #selector(about), keyEquivalent: "")
        about.target = self
        m.addItem(about)
        let quit = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(quit)
        m.autoenablesItems = false
        statusItem.menu = m
    }

    // —— 状态检测（轻量，不进业务脚本）——
    func mountVolume() -> String? {
        let out = run("/sbin/mount", [])
        for line in out.split(separator: "\n") {
            if line.contains("on \(mnt) "), let r = line.range(of: "fuse-t:/") {
                let after = line[r.upperBound...]   // "S24 Ultra on /Users/…"（从匹配终点切，勿用 index(after:lowerBound)——那会只吃掉一个字符）
                if let on = after.range(of: " on ") { return String(after[..<on.lowerBound]) }
            }
        }
        return nil
    }
    func watchdogAlive() -> Bool {
        let out = run("/usr/bin/pgrep", ["-f", "beammount __supervise"])
        return !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func refresh() {
        guard !busy, let state = stateItem, let act = actItem else { return }
        if let vol = mountVolume() {
            state.title = "● \(vol) 已挂载"
            act.title = "推出"
        } else {
            state.title = watchdogAlive() ? "○ 守护运行中" : "○ 未挂载"
            act.title = "挂载"
        }
    }

    func setBusy(_ b: Bool) {
        busy = b
        actItem?.isEnabled = !b
        if b { stateItem?.title = "…处理中" }
    }

    // —— 动作 ——
    @objc func toggleMount() {
        guard !busy else { return }
        let mounting = mountVolume() != nil
        setBusy(true)
        DispatchQueue.global().async {
            _ = self.run(self.beamPath, mounting ? ["disconnect"] : ["gui"])
            DispatchQueue.main.async { self.setBusy(false); self.refresh() }
        }
    }
    @objc func openFinder() {
        if mountVolume() != nil { NSWorkspace.shared.open(URL(fileURLWithPath: mnt)) }
        else { _ = run("/usr/bin/open", ["-a", "Finder"]) }
    }
    @objc func showLog() {
        let wd = NSHomeDirectory() + "/Library/Application Support/BeamMount/watchdog.log"
        let sv = NSHomeDirectory() + "/Library/Application Support/BeamMount/serve.log"
        let tail = { (p: String) -> String in
            guard let s = try? String(contentsOfFile: p, encoding: .utf8) else { return "（暂无）" }
            return String(s.split(separator: "\n").suffix(6).joined(separator: "\n"))
        }
        let alert = NSAlert()
        alert.messageText = "运行日志（守护 / serve 各最近 6 行）"
        alert.informativeText = "【守护】\n\(tail(wd))\n\n【serve】\n\(tail(sv))"
        alert.runModal()
    }
    @objc func about() {
        // 系统标准关于面板：图标/名称/版本自动取自 Info.plist，
        // 标语与来源说明走 Credits.rtf（与行程助手同款风格）
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(self)
    }

    func run(_ path: String, _ args: [String]) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return "" }
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // 双保险：无 Dock 图标
app.run()

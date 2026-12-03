// BeamMountAgent.swift — 非空挂菜单栏常驻壳
// 只做界面与状态显示，业务逻辑全部复用 Resources/beammount 脚本
// 面板为自绘 NSPanel（无边框、无三角凸起、窄缝贴菜单栏、左对齐图标），
// 原右键菜单全部并入面板底部设置区（参照"系统数据"的交互）
import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var timer: Timer?
    var busy = false            // 挂载/推出动作进行中，防重复点击
    var panel: NSPanel?
    var monitor: Any?           // 全局点击监听：点外面自动收面板
    lazy var panelVC = StatusPanelVC()
    var deviceModel: String?
    var connType: String?

    let mnt = "/Users/mabin/mnt/android"
    let projectURL = "https://github.com/nannanpa/macos-apps/tree/main/beam-mount"
    var beamPath: String { Bundle.main.resourcePath! + "/beammount" }
    var adbPath: String { Bundle.main.resourcePath! + "/adb" }

    func applicationDidFinishLaunching(_ n: Notification) {
        // 单实例：已有本 app 在跑则退出
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.nannanpa.beammount").count > 1 {
            NSApp.terminate(nil); return
        }
        statusItem.button?.image = AppDelegate.beamIcon()
        statusItem.button?.image?.isTemplate = true
        setupPanel()
        statusItem.button?.sendAction(on: [.leftMouseUp])
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.target = self
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in self.refresh() }
        refresh()
    }

    // 与 app 图标同款：手机机身 + 顶部信号波（template：只画 alpha，明暗菜单栏自动适配）
    // 画布 22×22（Apple 状态栏模板图标准尺寸）：18×18 时外圈弧顶 13.5+4.6+0.7=18.8 超界被裁。
    static func beamIcon() -> NSImage {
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

    // —— 状态面板（自绘 NSPanel）——
    func setupPanel() {
        panelVC.delegate = self
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 360),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.contentView = panelVC.view
        self.panel = p
    }

    var panelShown: Bool { panel?.isVisible == true }

    @objc func statusClicked() { togglePanel() }

    func togglePanel() { panelShown ? hidePanel() : showPanel() }

    func showPanel() {
        guard let p = panel, let btn = statusItem.button, let win = btn.window else { return }
        refreshPanelData()
        panelVC.setAutoStart(autoStartEnabled())
        let size = panelVC.view.frame.size   // 340 × 360
        // 左缘对齐状态栏图标；靠右溢出时向内收（留 8px 边距）
        var x = win.frame.origin.x
        if let s = win.screen ?? NSScreen.main {
            x = min(x, s.frame.maxX - size.width - 8)
            x = max(x, s.frame.minX + 8)
        }
        // 顶部窄缝 6px：面板顶 = 菜单栏下沿 - 6
        let y = win.frame.minY - 6 - size.height
        p.setFrameOrigin(NSPoint(x: x, y: y))
        p.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hidePanel()
        }
    }

    func hidePanel() {
        panel?.orderOut(nil)
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }

    // 面板数据：状态走同步快查，设备信息走异步（adb 子进程 ~百毫秒，不能卡主线程）
    func refreshPanelData() {
        let mounted = mountVolume() != nil
        let wd = watchdogAlive()
        panelVC.update(mounted: mounted, vol: mountVolume(), watchdog: wd,
                       device: deviceModel, conn: connType, busy: busy)
        fetchRecentEvent()
        DispatchQueue.global().async {
            let dev = self.run(self.adbPath, ["devices", "-l"])
            var model: String?; var conn: String?
            for line in dev.split(separator: "\n") where line.contains("model:") {
                let serial = line.split(separator: " ").first.map(String.init) ?? ""
                // 无线两种形态：IP:端口 直连，或 mDNS 服务名（adb-xxx._adb-tls-connect._tcp）
                conn = (serial.contains(":") || serial.contains("._adb-tls")) ? "无线调试" : "USB"
                if let r = line.range(of: "model:") {
                    model = line[r.upperBound...].split(separator: " ").first.map(String.init)
                }
                break
            }
            DispatchQueue.main.async {
                self.deviceModel = model; self.connType = conn
                if self.panelShown {
                    self.panelVC.update(mounted: mounted, vol: self.mountVolume(), watchdog: wd,
                                        device: model, conn: conn, busy: self.busy)
                }
            }
        }
    }

    func fetchRecentEvent() {
        let wd = NSHomeDirectory() + "/Library/Application Support/BeamMount/watchdog.log"
        var last = "暂无事件"
        if let s = try? String(contentsOfFile: wd, encoding: .utf8) {
            if let line = s.split(separator: "\n").last { last = String(line) }
        }
        panelVC.setEvent(last)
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
        guard !busy else { return }
        // 面板开着时随主循环一起刷
        if panelShown { refreshPanelData() }
    }

    func setBusy(_ b: Bool) { busy = b }

    // —— 动作 ——
    @objc func toggleMount() {
        guard !busy else { return }
        let mounting = mountVolume() != nil
        setBusy(true)
        DispatchQueue.global().async {
            let log = self.run(self.beamPath, mounting ? ["disconnect"] : ["gui"])
            DispatchQueue.main.async {
                self.setBusy(false)
                let ok = mounting || self.mountVolume() != nil
                self.refresh()
                if !ok {
                    // 失败必须出声：静默失败=用户以为点了没反应
                    NSApp.activate(ignoringOtherApps: true)
                    let a = NSAlert()
                    a.messageText = mounting ? "推出失败" : "挂载失败"
                    a.informativeText = log.isEmpty ? "脚本无输出" : String(log.suffix(400))
                    a.runModal()
                }
            }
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

    // —— 配对向导（手机端清了配对/首次使用时用）——
    @objc func startPairing() {
        hidePanel()
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "配对手机"
        a.informativeText = "手机端：设置 → 开发者选项 → 无线调试 → 「使用配对码配对设备」\n屏幕会显示「IP 地址:端口」和 6 位配对码，分别填入下面两栏。\n配对只需一次；日后断连重连都不用再配。"
        let addr = NSTextField(frame: NSRect(x: 0, y: 32, width: 260, height: 24))
        addr.placeholderString = "192.168.x.x:配对端口"
        let code = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        code.placeholderString = "6 位配对码"
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        acc.addSubview(addr); acc.addSubview(code)
        a.accessoryView = acc
        a.addButton(withTitle: "配对")
        a.addButton(withTitle: "取消")
        a.window.initialFirstResponder = addr
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let pa = addr.stringValue.trimmingCharacters(in: .whitespaces)
        let pc = code.stringValue.trimmingCharacters(in: .whitespaces)
        guard !pa.isEmpty, !pc.isEmpty else { return }

        setBusy(true)
        DispatchQueue.global().async {
            let log = self.run(self.beamPath, ["pair", pa, pc])
            DispatchQueue.main.async {
                self.setBusy(false); self.refresh()
                if log.contains("PAIR_OK") {
                    self.askConnectAddr(pairIP: pa)
                } else {
                    let e = NSAlert()
                    e.messageText = "配对失败"
                    e.informativeText = log.isEmpty ? "脚本无输出（配对码 30 秒内有效，重开配对页再试）" : log
                    e.runModal()
                }
            }
        }
    }

    // 配对成功 → 引导填连接地址（端口在无线调试主页面，与配对端口不同）→ 连上即挂载
    func askConnectAddr(pairIP: String) {
        let a = NSAlert()
        a.messageText = "配对成功！最后一步：连接"
        a.informativeText = "回到手机「无线调试」主页面（不是配对页），看「IP 地址和端口」——\n端口与刚才的配对端口不同。补全地址后点连接："
        let addr = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        let ipPrefix = pairIP.components(separatedBy: ":").first ?? ""
        addr.stringValue = ipPrefix.isEmpty ? "" : "\(ipPrefix):"
        a.accessoryView = addr
        a.addButton(withTitle: "连接并挂载")
        a.addButton(withTitle: "稍后再说")
        a.window.initialFirstResponder = addr
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let ca = addr.stringValue.trimmingCharacters(in: .whitespaces)
        guard ca.contains(":") else { return }

        setBusy(true)
        DispatchQueue.global().async {
            var log = self.run(self.beamPath, ["connect", ca])
            if log.contains("connected to") {
                log += self.run(self.beamPath, ["gui"])
            }
            DispatchQueue.main.async {
                self.setBusy(false); self.refresh()
                let ok = log.contains("connected to") || self.mountVolume() != nil
                let r = NSAlert()
                r.messageText = ok ? "已连接并挂载" : "连接失败"
                r.informativeText = ok ? "手机已挂载，访达里可见。" : String(log.suffix(400))
                r.runModal()
            }
        }
    }

    // —— 开机自启（SMAppService，登录项注册）——
    func autoStartEnabled() -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    @objc func toggleAutoStart() {
        guard #available(macOS 13.0, *) else {
            let a = NSAlert()
            a.messageText = "此 macOS 版本不支持登录项注册（需 macOS 13+）"
            a.runModal(); return
        }
        let s = SMAppService.mainApp
        do {
            if s.status == .enabled { try s.unregister() } else { try s.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "开机自启设置失败"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
        panelVC.setAutoStart(autoStartEnabled())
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

// —— 状态面板视图 ——
protocol PanelDelegate: AnyObject {
    func mountToggle()
    func openFinder()
    func showLogPanel()
    func startPairing()
    func toggleAutoStart()
}

final class StatusPanelVC: NSViewController {
    weak var delegate: PanelDelegate?

    let verLabel = NSTextField(labelWithString: "")
    let dot = NSView()
    let statusLabel = NSTextField(labelWithString: "检查中…")
    let connLabel = NSTextField(labelWithString: "")
    let pathLabel = NSTextField(labelWithString: "")
    let devValue = NSTextField(labelWithString: "—")
    let beatValue = NSTextField(labelWithString: "—")
    let eventLabel = NSTextField(labelWithString: "暂无事件")
    let actionBtn = NSButton(title: "挂载", target: nil, action: nil)
    let autoSwitch = NSSwitch()
    let pairBtn = NSButton(title: "配对手机…", target: nil, action: nil)
    let pairHint = NSTextField(labelWithString: "设备失联时用")

    override func loadView() {
        // 根视图用毛玻璃材质 + 圆角描边，做出系统弹层质感
        let v = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 340, height: 360))
        v.material = .popover
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 12
        v.layer?.masksToBounds = true
        v.layer?.borderWidth = 0.5
        v.layer?.borderColor = NSColor.separatorColor.cgColor
        view = v

        // 头部：图标 + 名称 + 版本
        let icon = NSImageView(image: AppDelegate.beamIcon())
        icon.frame = NSRect(x: 16, y: 308, width: 36, height: 36)
        icon.image?.isTemplate = false
        let title = NSTextField(labelWithString: "非空挂 BeamMount")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 62, y: 326, width: 200, height: 20)
        verLabel.font = .systemFont(ofSize: 12)
        verLabel.textColor = .secondaryLabelColor
        verLabel.stringValue = "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · MA Bin (nannanpa)"
        verLabel.frame = NSRect(x: 62, y: 308, width: 240, height: 16)
        v.addSubview(icon); v.addSubview(title); v.addSubview(verLabel)

        // 状态卡：圆点 + 状态 + 连接方式 + 挂载路径
        let card1 = cardView(frame: NSRect(x: 16, y: 244, width: 308, height: 56))
        dot.frame = NSRect(x: 14, y: 36, width: 8, height: 8)
        dot.wantsLayer = true; dot.layer?.cornerRadius = 4; dot.layer?.backgroundColor = NSColor.systemGray.cgColor
        dot.setFrameOrigin(NSPoint(x: 14, y: 36))
        card1.addSubview(dot)
        statusLabel.font = .systemFont(ofSize: 14, weight: .medium)
        statusLabel.frame = NSRect(x: 30, y: 32, width: 180, height: 18)
        card1.addSubview(statusLabel)
        connLabel.font = .systemFont(ofSize: 11)
        connLabel.textColor = .tertiaryLabelColor
        connLabel.alignment = .right
        connLabel.frame = NSRect(x: 200, y: 34, width: 94, height: 14)
        card1.addSubview(connLabel)
        pathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.frame = NSRect(x: 14, y: 12, width: 280, height: 14)
        card1.addSubview(pathLabel)
        v.addSubview(card1)

        // 两格信息：设备 / 守护
        let card2 = cardView(frame: NSRect(x: 16, y: 188, width: 149, height: 48))
        addKV(card: card2, k: "设备", val: devValue)
        let card3 = cardView(frame: NSRect(x: 175, y: 188, width: 149, height: 48))
        addKV(card: card3, k: "守护", val: beatValue)
        v.addSubview(card2); v.addSubview(card3)

        // 最近事件卡
        let card4 = cardView(frame: NSRect(x: 16, y: 136, width: 308, height: 44))
        let evk = NSTextField(labelWithString: "最近事件")
        evk.font = .systemFont(ofSize: 11); evk.textColor = .secondaryLabelColor
        evk.frame = NSRect(x: 12, y: 26, width: 80, height: 14)
        eventLabel.font = .systemFont(ofSize: 11)
        eventLabel.textColor = .labelColor
        eventLabel.lineBreakMode = .byTruncatingTail
        eventLabel.frame = NSRect(x: 12, y: 8, width: 284, height: 14)
        card4.addSubview(evk); card4.addSubview(eventLabel)
        v.addSubview(card4)

        // 主按钮行：挂载/推出（主）、访达、日志
        actionBtn.bezelStyle = .rounded
        actionBtn.target = self; actionBtn.action = #selector(tapMount)
        actionBtn.frame = NSRect(x: 16, y: 102, width: 100, height: 26)
        actionBtn.keyEquivalent = "\r"
        v.addSubview(actionBtn)
        let finder = NSButton(title: "访达", target: self, action: #selector(tapFinder))
        finder.bezelStyle = .rounded; finder.frame = NSRect(x: 124, y: 102, width: 100, height: 26)
        v.addSubview(finder)
        let logBtn = NSButton(title: "日志", target: self, action: #selector(tapLog))
        logBtn.bezelStyle = .rounded; logBtn.frame = NSRect(x: 232, y: 102, width: 92, height: 26)
        v.addSubview(logBtn)

        // —— 设置区（原右键菜单并入）——
        let sep = NSView(frame: NSRect(x: 16, y: 94, width: 308, height: 1))
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.separatorColor.cgColor
        v.addSubview(sep)

        // 开机自启：开关行
        let autoLabel = NSTextField(labelWithString: "开机自启")
        autoLabel.font = .systemFont(ofSize: 13)
        autoLabel.frame = NSRect(x: 18, y: 64, width: 120, height: 18)
        autoSwitch.frame = NSRect(x: 282, y: 62, width: 40, height: 24)
        autoSwitch.target = self; autoSwitch.action = #selector(tapAutoStart)
        v.addSubview(autoLabel); v.addSubview(autoSwitch)

        // 配对手机…：列表行（未挂载时标橙提醒）
        pairBtn.isBordered = false
        pairBtn.alignment = .left
        pairBtn.target = self; pairBtn.action = #selector(tapPair)
        pairBtn.frame = NSRect(x: 16, y: 36, width: 160, height: 20)
        v.addSubview(pairBtn)
        pairHint.font = .systemFont(ofSize: 11)
        pairHint.textColor = .tertiaryLabelColor
        pairHint.alignment = .right
        pairHint.frame = NSRect(x: 180, y: 38, width: 140, height: 14)
        v.addSubview(pairHint)

        // 底部行：项目地址（左） / 退出（右）
        let projBtn = NSButton(title: "项目主页", target: self, action: #selector(tapProject))
        projBtn.isBordered = false
        projBtn.alignment = .left
        projBtn.font = .systemFont(ofSize: 13)
        projBtn.frame = NSRect(x: 16, y: 10, width: 160, height: 20)
        v.addSubview(projBtn)
        let quitBtn = NSButton(title: "退出 BeamMount", target: self, action: #selector(tapQuit))
        quitBtn.isBordered = false
        quitBtn.alignment = .right
        quitBtn.font = .systemFont(ofSize: 13)
        quitBtn.frame = NSRect(x: 180, y: 10, width: 144, height: 20)
        v.addSubview(quitBtn)
    }

    func cardView(frame: NSRect) -> NSView {
        let c = NSView(frame: frame)
        c.wantsLayer = true
        c.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.12).cgColor
        c.layer?.cornerRadius = 8
        return c
    }

    func addKV(card: NSView, k: String, val: NSTextField) {
        let key = NSTextField(labelWithString: k)
        key.font = .systemFont(ofSize: 11); key.textColor = .secondaryLabelColor
        key.frame = NSRect(x: 12, y: 28, width: 100, height: 14)
        val.font = .systemFont(ofSize: 13, weight: .medium)
        val.frame = NSRect(x: 12, y: 10, width: 125, height: 16)
        card.addSubview(key); card.addSubview(val)
    }

    func setAutoStart(_ on: Bool) { autoSwitch.state = on ? .on : .off }

    func update(mounted: Bool, vol: String?, watchdog: Bool, device: String?, conn: String?, busy: Bool) {
        if mounted {
            dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusLabel.stringValue = "\(vol ?? "") 已挂载"
            connLabel.stringValue = conn ?? ""
            pathLabel.stringValue = "fuse-t:/\(vol ?? "") → ~/mnt/android"
            actionBtn.title = "推出"
            actionBtn.layer?.backgroundColor = nil
        } else {
            dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusLabel.stringValue = watchdog ? "守护运行中" : "未挂载"
            connLabel.stringValue = ""
            pathLabel.stringValue = watchdog ? "等待手机上线…" : "点击「挂载」或等守护自动接力"
            actionBtn.title = "挂载"
        }
        devValue.stringValue = device ?? (mounted ? "已连接" : "未连接")
        beatValue.stringValue = watchdog ? "运行中" : "已停止"
        beatValue.textColor = watchdog ? .systemGreen : .systemOrange
        actionBtn.isEnabled = !busy
        // 未挂载（含守护在跑但手机失联）时，配对入口标橙提醒
        pairBtn.attributedTitle = NSAttributedString(
            string: "配对手机…",
            attributes: [.font: NSFont.systemFont(ofSize: 13),
                         .foregroundColor: mounted ? NSColor.labelColor : NSColor.systemOrange])
    }

    func setEvent(_ s: String) { eventLabel.stringValue = s }

    @objc func tapMount() { delegate?.mountToggle() }
    @objc func tapFinder() { delegate?.openFinder() }
    @objc func tapLog() { delegate?.showLogPanel() }
    @objc func tapPair() { delegate?.startPairing() }
    @objc func tapAutoStart() { delegate?.toggleAutoStart() }
    @objc func tapProject() {
        if let u = URL(string: "https://github.com/nannanpa/macos-apps/tree/main/beam-mount") {
            NSWorkspace.shared.open(u)
        }
    }
    @objc func tapQuit() { NSApp.terminate(nil) }
}

extension AppDelegate: PanelDelegate {
    func mountToggle() { toggleMount(); refreshPanelData() }
    func showLogPanel() { showLog() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // 双保险：无 Dock 图标
app.run()

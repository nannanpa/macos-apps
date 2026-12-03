// BeamMountAgent.swift — 非空挂菜单栏常驻壳
// 只做界面与状态显示，业务逻辑全部复用 Resources/beammount 脚本
import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var timer: Timer?
    var busy = false            // 挂载/推出动作进行中，防重复点击
    var stateItem: NSMenuItem?
    var actItem: NSMenuItem?
    var menu: NSMenu?
    var popover: NSPopover?
    lazy var panelVC = StatusPanelVC()
    var deviceModel: String?
    var connType: String?
    var autoStartItem: NSMenuItem?

    let mnt = "/Users/mabin/mnt/android"
    var beamPath: String { Bundle.main.resourcePath! + "/beammount" }
    var adbPath: String { Bundle.main.resourcePath! + "/adb" }

    func applicationDidFinishLaunching(_ n: Notification) {
        // 单实例：已有本 app 在跑则退出
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.nannanpa.beammount").count > 1 {
            NSApp.terminate(nil); return
        }
        statusItem.button?.image = AppDelegate.beamIcon()
        statusItem.button?.image?.isTemplate = true
        buildMenu()
        setupPopover()
        // 左键弹状态面板，右键弹菜单
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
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

    func buildMenu() {
        let m = NSMenu()
        let state = NSMenuItem(title: "检查中…", action: nil, keyEquivalent: "")
        m.addItem(state); self.stateItem = state
        m.addItem(.separator())
        let act = NSMenuItem(title: "挂载", action: #selector(toggleMount), keyEquivalent: "m")
        act.target = self
        m.addItem(act); self.actItem = act
        let pair = NSMenuItem(title: "配对手机…", action: #selector(startPairing), keyEquivalent: "p")
        pair.target = self
        m.addItem(pair)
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
        let auto = NSMenuItem(title: "开机自启", action: #selector(toggleAutoStart), keyEquivalent: "")
        auto.target = self
        auto.state = autoStartEnabled() ? .on : .off
        m.addItem(auto); self.autoStartItem = auto
        let quit = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(quit)
        m.autoenablesItems = false
        self.menu = m
    }

    // —— 状态面板（popover）——
    func setupPopover() {
        let p = NSPopover()
        p.behavior = .transient          // 点外面自动收
        p.contentSize = NSSize(width: 340, height: 0)
        panelVC.delegate = self
        p.contentViewController = panelVC
        self.popover = p
    }

    @objc func statusClicked() {
        guard let ev = NSApp.currentEvent else { togglePanel(); return }
        if ev.type == .rightMouseUp || (ev.type == .leftMouseUp && ev.modifierFlags.contains(.control)),
           let m = menu, let btn = statusItem.button {
            popover?.performClose(nil)
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: btn.bounds.maxY + 6), in: btn)
        } else {
            togglePanel()
        }
    }

    func togglePanel() {
        guard let p = popover, let btn = statusItem.button else { return }
        if p.isShown { p.performClose(nil) }
        else {
            refreshPanelData()
            p.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
        }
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
                conn = (serial.contains(":") && serial.contains(".")) ? "无线调试" : "USB"
                if let r = line.range(of: "model:") {
                    model = line[r.upperBound...].split(separator: " ").first.map(String.init)
                }
                break
            }
            DispatchQueue.main.async {
                self.deviceModel = model; self.connType = conn
                if self.popover?.isShown == true {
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
        guard !busy, let state = stateItem, let act = actItem else { return }
        if let vol = mountVolume() {
            state.title = "● \(vol) 已挂载"
            act.title = "推出"
        } else {
            state.title = watchdogAlive() ? "○ 守护运行中" : "○ 未挂载"
            act.title = "挂载"
        }
        // 面板开着时随主循环一起刷
        if popover?.isShown == true { refreshPanelData() }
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

    // —— 配对向导（手机端清了配对/首次使用时用）——
    @objc func startPairing() {
        popover?.performClose(nil)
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
        autoStartItem?.state = autoStartEnabled() ? .on : .off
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

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 268))
        view = v

        // 头部：图标 + 名称 + 版本
        let icon = NSImageView(image: AppDelegate.beamIcon())
        icon.frame = NSRect(x: 16, y: 216, width: 36, height: 36)
        icon.image?.isTemplate = false
        let title = NSTextField(labelWithString: "非空挂 BeamMount")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 62, y: 234, width: 200, height: 20)
        verLabel.font = .systemFont(ofSize: 12)
        verLabel.textColor = .secondaryLabelColor
        verLabel.stringValue = "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · 守护状态见下"
        verLabel.frame = NSRect(x: 62, y: 216, width: 240, height: 16)
        v.addSubview(icon); v.addSubview(title); v.addSubview(verLabel)

        // 状态卡：圆点 + 状态 + 连接方式 + 挂载路径
        let card1 = cardView(frame: NSRect(x: 16, y: 152, width: 308, height: 56))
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
        let card2 = cardView(frame: NSRect(x: 16, y: 96, width: 149, height: 48))
        addKV(card: card2, k: "设备", val: devValue)
        let card3 = cardView(frame: NSRect(x: 175, y: 96, width: 149, height: 48))
        addKV(card: card3, k: "守护", val: beatValue)
        v.addSubview(card2); v.addSubview(card3)

        // 最近事件卡
        let card4 = cardView(frame: NSRect(x: 16, y: 44, width: 308, height: 44))
        let evk = NSTextField(labelWithString: "最近事件")
        evk.font = .systemFont(ofSize: 11); evk.textColor = .secondaryLabelColor
        evk.frame = NSRect(x: 12, y: 26, width: 80, height: 14)
        eventLabel.font = .systemFont(ofSize: 11)
        eventLabel.textColor = .labelColor
        eventLabel.lineBreakMode = .byTruncatingTail
        eventLabel.frame = NSRect(x: 12, y: 8, width: 284, height: 14)
        card4.addSubview(evk); card4.addSubview(eventLabel)
        v.addSubview(card4)

        // 底部按钮：挂载/推出（主）、访达、日志
        actionBtn.bezelStyle = .rounded
        actionBtn.target = self; actionBtn.action = #selector(tapMount)
        actionBtn.frame = NSRect(x: 16, y: 10, width: 100, height: 26)
        actionBtn.keyEquivalent = "\r"
        v.addSubview(actionBtn)
        let finder = NSButton(title: "访达", target: self, action: #selector(tapFinder))
        finder.bezelStyle = .rounded; finder.frame = NSRect(x: 124, y: 10, width: 100, height: 26)
        v.addSubview(finder)
        let logBtn = NSButton(title: "日志", target: self, action: #selector(tapLog))
        logBtn.bezelStyle = .rounded; logBtn.frame = NSRect(x: 232, y: 10, width: 92, height: 26)
        v.addSubview(logBtn)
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
    }

    func setEvent(_ s: String) { eventLabel.stringValue = s }

    @objc func tapMount() { delegate?.mountToggle() }
    @objc func tapFinder() { delegate?.openFinder() }
    @objc func tapLog() { delegate?.showLogPanel() }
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

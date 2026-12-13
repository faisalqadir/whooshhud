import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = HUDModel()
    let log = RawLog(enabled: UserDefaults.standard.object(forKey: "rawLog") as? Bool ?? true)
    lazy var link = LinkServer(log: log)
    var panel: HUDPanel!
    var statusItem: NSStatusItem!
    var timer: Timer?
    var linkScanTimer: Timer?
    /// The address MyWhoosh is trying to reach for Link (the one the Link app last registered).
    var detectedLinkIP: String? {
        get { UserDefaults.standard.string(forKey: "lastLinkIP") }
        set { UserDefaults.standard.set(newValue, forKey: "lastLinkIP") }
    }
    /// The address we have added to this Mac's loopback, so MyWhoosh's Link calls land here.
    var routedIP: String? {
        get { UserDefaults.standard.string(forKey: "routedIP") }
        set { UserDefaults.standard.set(newValue, forKey: "routedIP") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)

        panel = HUDPanel(model: model)
        panel.ignoresMouseEvents = UserDefaults.standard.bool(forKey: "clickThrough")
        panel.orderFrontRegardless()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "bicycle", accessibilityDescription: "WhooshHUD")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        let barMenu = NSMenu()
        barMenu.delegate = self
        panel.contextMenu = barMenu

        link.onMessage = { [weak self] json in self?.model.ingest(json) }
        link.onStatus = { [weak self] connected, text in
            guard let self else { return }
            self.model.connected = connected
            self.model.statusText = text
        }
        link.start()
        model.onRoute = { [weak self] in self?.routeLink() }
        model.linkIP = detectedLinkIP ?? routedIP
        model.routed = routedIP != nil && routedIP == model.linkIP

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.model.tick() }
        linkScanTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.scanForLinkTarget() }
        scanForLinkTarget()

        // Test hook: --show-help opens the "How to connect" steps at launch.
        if CommandLine.arguments.contains("--show-help") { model.showHelp = true }
        // Test hook: --demo-ip <ip> shows that address in the steps as not yet routed.
        if let i = CommandLine.arguments.firstIndex(of: "--demo-ip"), i + 1 < CommandLine.arguments.count {
            model.linkIP = CommandLine.arguments[i + 1]; model.routed = false
        }
        // Test hook: --snapshot <path> <seconds> writes a PNG of the bar after a delay.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let path = args[i + 1]
            let delay = i + 2 < args.count ? Double(args[i + 2]) ?? 5 : 5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.snapshot(to: path) }
        }
    }

    private func snapshot(to path: String) {
        guard let view = panel.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        log.note("snapshot written to \(path)")
    }

    // MARK: finding and routing MyWhoosh's Link connection

    /// MyWhoosh connects (TCP 21587) to whatever address the Link app last registered
    /// with MyWhoosh's servers. While it's not connected to us, look at the address
    /// it keeps trying, so it can be routed to this Mac.
    private func scanForLinkTarget() {
        guard !model.connected else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            p.arguments = ["-nP", "-a", "-iTCP:21587", "-sTCP:SYN_SENT", "-c", "MyWhoosh"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            guard let r = out.range(of: #"->\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}:21587"#, options: .regularExpression)
            else { return }
            let ip = String(out[r].dropFirst(2).dropLast(6))
            DispatchQueue.main.async {
                guard let self, !self.model.connected else { return }
                if self.detectedLinkIP != ip { self.log.note("MyWhoosh is calling Link at \(ip):21587") }
                self.detectedLinkIP = ip
                self.model.linkIP = ip
                self.model.routed = self.routedIP == ip
                self.model.statusText = self.routedIP == ip
                    ? "MyWhoosh is calling \(ip) but not getting through yet"
                    : "MyWhoosh is calling Link at \(ip): not routed to this Mac yet"
            }
        }
    }

    @objc func routeLink() {
        guard let ip = detectedLinkIP ?? routedIP, isIPv4(ip) else { return }
        // Adds the address to the loopback interface only: nothing is announced on the
        // network, and a restart removes it.
        if runAsAdmin("/sbin/ifconfig lo0 alias \(ip) 255.255.255.255") {
            routedIP = ip
            model.routed = true
            log.note("routed \(ip) to this Mac (lo0 alias)")
            model.statusText = "Routed \(ip) to this Mac. Waiting for MyWhoosh to retry…"
        }
    }

    @objc func unrouteLink() {
        guard let ip = routedIP, isIPv4(ip) else { return }
        if runAsAdmin("/sbin/ifconfig lo0 -alias \(ip)") {
            log.note("removed route for \(ip)")
            routedIP = nil
            model.routed = false
        }
    }

    private func isIPv4(_ s: String) -> Bool {
        s.range(of: #"^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$"#, options: .regularExpression) != nil
    }

    /// Runs one command through macOS's own administrator password dialog.
    private func runAsAdmin(_ command: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(command)\" with administrator privileges")?
            .executeAndReturnError(&err)
        if let err {
            log.note("admin command failed: \(err)")
            return false
        }
        return true
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: model.connected ? model.statusText : "Not connected: \(model.statusText)",
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if let ip = detectedLinkIP ?? routedIP {
            add(menu, "Route MyWhoosh Link to this Mac… (\(ip))", #selector(routeLink))
        }
        if let ip = routedIP {
            add(menu, "Undo Link route (\(ip))…", #selector(unrouteLink))
        }
        menu.addItem(.separator())

        add(menu, panel.isVisible ? "Hide HUD" : "Show HUD", #selector(toggleHUD))
        add(menu, "Click-through (can't drag)", #selector(toggleClickThrough)).state = panel.ignoresMouseEvents ? .on : .off
        let size = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        for (title, value) in [("Small", 0.8), ("Medium", 1.0), ("Large", 1.25)] {
            let item = add(sizes, title, #selector(setSize(_:)))
            item.representedObject = value
            item.state = abs(model.scale - value) < 0.01 ? .on : .off
        }
        size.submenu = sizes
        menu.addItem(size)
        add(menu, "Reset position", #selector(resetPosition))
        menu.addItem(.separator())

        add(menu, "Set FTP… (\(model.ftp > 0 ? "\(Int(model.ftp)) W" : "not set"))", #selector(setFTP))
        add(menu, "Set max heart rate… (\(model.maxHR > 0 ? "\(Int(model.maxHR)) bpm" : "not set"))", #selector(setMaxHR))
        add(menu, "Set ride distance… (\(model.targetKm > 0 ? String(format: "%.1f km", model.targetKm) : "off"))", #selector(setTarget))
        menu.addItem(.separator())

        add(menu, "Log raw messages", #selector(toggleRawLog)).state = log.enabled ? .on : .off
        add(menu, "Show raw log in Finder", #selector(revealLog))
        menu.addItem(.separator())
        add(menu, "Quit WhooshHUD", #selector(quit))
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc func toggleHUD() { panel.isVisible ? panel.orderOut(nil) : panel.orderFrontRegardless() }
    @objc func toggleClickThrough() {
        panel.ignoresMouseEvents.toggle()
        UserDefaults.standard.set(panel.ignoresMouseEvents, forKey: "clickThrough")
    }
    @objc func setSize(_ item: NSMenuItem) {
        model.scale = item.representedObject as? Double ?? 1
        model.save()
    }
    @objc func resetPosition() { panel.resetPosition() }
    @objc func toggleRawLog() {
        log.enabled.toggle()
        UserDefaults.standard.set(log.enabled, forKey: "rawLog")
    }
    @objc func revealLog() {
        if !FileManager.default.fileExists(atPath: log.url.path) { log.note("log opened") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSWorkspace.shared.activateFileViewerSelecting([self.log.url])
        }
    }
    @objc func quit() { NSApp.terminate(nil) }

    @objc func setFTP() {
        if let v = ask("FTP in watts", "Used for the power zone. MyWhoosh shows yours under Profile.", model.ftp) {
            model.ftp = v; model.save()
        }
    }
    @objc func setMaxHR() {
        if let v = ask("Max heart rate (bpm)", "Used for the heart-rate zone.", model.maxHR) {
            model.maxHR = v; model.save()
        }
    }
    @objc func setTarget() {
        if let v = ask("Ride distance (km)",
                       "Only used for \"km left\" when MyWhoosh doesn't send the route length. Enter 0 to turn off.",
                       model.targetKm) {
            model.targetKm = v; model.save()
        }
    }

    private func ask(_ title: String, _ info: String, _ current: Double) -> Double? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.stringValue = current > 0 ? String(format: current == current.rounded() ? "%.0f" : "%.1f", current) : ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn,
              let v = Double(field.stringValue.trimmingCharacters(in: .whitespaces)), v >= 0 else { return nil }
        return v
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

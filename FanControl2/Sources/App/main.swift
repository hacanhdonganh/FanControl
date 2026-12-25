import ServiceManagement
import AppKit

/// Menu-bar item (two-line temp/rpm) and its menu, structured like Macs Fan Control's.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item: NSStatusItem = {
        // First launch: place the item right of the battery icon (Macs Fan Control uses ~380pt from
        // the right edge). Afterwards macOS remembers wherever the user ⌘-drags it.
        let key = "NSStatusItem Preferred Position FanControlItem"
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(379, forKey: key) }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        i.autosaveName = "FanControlItem"
        return i
    }()

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        AppState.shared.start()
        AppState.shared.observe { [weak self] in self?.updateLabel() }
        updateLabel()
        let args = CommandLine.arguments
        if args.contains("--show") { Sync.show("--window") }
        #if DEBUG
        if Snapshot.path != nil { let m = MainWindow(); m.show(); Snapshot.run(main: m) }
        #endif
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppState.shared.daemon.restoreAutoSync()      // fans back to macOS on quit
        return .terminateNow
    }

    private var lastLabel = ""
    private func updateLabel() {
        let st = AppState.shared, p = st.prefs
        let hot = st.menuHot
        let temp = st.cpuText, rpm = st.rpmText
        let key = "\(temp)|\(rpm)|\(p.twoLines)|\(p.menuIcon)|\(hot)"
        guard key != lastLabel else { return }
        lastLabel = key
        item.button?.image = p.twoLines ? Self.twoLine(temp, rpm, hot: hot) : nil
        if p.twoLines { item.button?.title = "" } else {
            let s = NSMutableAttributedString(string: temp, attributes: hot ? [.foregroundColor: Theme.hot] : [:])
            s.append(NSAttributedString(string: " " + rpm))
            item.button?.attributedTitle = s
        }
        if p.menuIcon == 1 {
            let fan = NSImage(systemSymbolName: "fan", accessibilityDescription: nil)
            if p.twoLines, let img = item.button?.image, let fan { item.button?.image = Self.withIcon(fan, img) }
            else { item.button?.image = fan; item.button?.imagePosition = .imageLeading }
        }
        // Template images don't depend on the menu-bar appearance: bake them into a bitmap once,
        // so the status item's redraws (one per display/Space) don't re-run the text layout.
        if let img = item.button?.image, img.isTemplate { item.button?.image = Self.rasterized(img) }
    }

    /// Two small centred lines, template image so it follows the menu-bar colour.
    /// When `hot`, the temperature is drawn red; the image is then not a template, so the rpm line
    /// uses labelColor (resolved for the menu bar's appearance at draw time).
    static func twoLine(_ top: String, _ bottom: String, hot: Bool = false) -> NSImage {
        let font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        let plain: NSColor = hot ? .labelColor : .black
        let a = NSAttributedString(string: top, attributes: [.font: font, .foregroundColor: hot ? Theme.hot : plain])
        let b = NSAttributedString(string: bottom, attributes: [.font: font, .foregroundColor: plain])
        let w = ceil(max(a.size().width, b.size().width)) + 2
        let img = NSImage(size: NSSize(width: w, height: 22), flipped: false) { r in
            a.draw(at: NSPoint(x: (r.width - a.size().width) / 2, y: 10.5))
            b.draw(at: NSPoint(x: (r.width - b.size().width) / 2, y: 0.5))
            return true
        }
        img.isTemplate = !hot
        return img
    }

    /// Bitmap copy of a template image, drawn once at the highest screen scale.
    static func rasterized(_ img: NSImage) -> NSImage {
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(img.size.width * scale), pixelsHigh: Int(img.size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return img }
        rep.size = img.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(origin: .zero, size: img.size))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: img.size)
        out.addRepresentation(rep)
        out.isTemplate = true
        return out
    }

    /// Fan symbol followed by the two-line text image.
    static func withIcon(_ icon: NSImage, _ text: NSImage) -> NSImage {
        let img = NSImage(size: NSSize(width: 16 + 3 + text.size.width, height: 22), flipped: false) { _ in
            icon.draw(in: NSRect(x: 0, y: 3, width: 16, height: 16))
            text.draw(at: NSPoint(x: 19, y: 0), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        img.isTemplate = text.isTemplate
        return img
    }

    /// Menu closed: give the freed malloc pages back to the system.
    func menuDidClose(_ menu: NSMenu) {
        // Items are left in place (menuNeedsUpdate rebuilds them): removing them here could empty
        // a menu that was reopened in the meantime.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { _ = malloc_zone_pressure_relief(nil, 0) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let st = AppState.shared
        st.daemon.refreshStatus()
        menu.removeAllItems()
        menu.minimumWidth = 269          // same width as Macs Fan Control's menu
        menu.addItem(withTitle: "Show FanControl", action: #selector(showMain), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(header("Fans:"))
        for fan in st.fans {
            let sub = NSMenu()
            let change = NSMenuItem(title: "Change control…", action: #selector(changeControl(_:)), keyEquivalent: "")
            change.target = self; change.tag = fan.id
            sub.addItem(change)
            let it = NSMenuItem(title: "\(fan.name) - \(st.label(fan.id))", action: nil, keyEquivalent: "")
            it.submenu = sub
            it.isEnabled = st.daemon.isReady
            menu.addItem(it)
        }
        menu.addItem(.separator())
        menu.addItem(header("Fan preset:"))
        let auto = NSMenuItem(title: "Auto", action: #selector(presetAuto), keyEquivalent: ""); auto.target = self
        auto.state = st.allAuto ? .on : .off
        let full = NSMenuItem(title: "Full blast", action: #selector(presetFull), keyEquivalent: ""); full.target = self
        full.state = st.allMax ? .on : .off
        menu.addItem(auto); menu.addItem(full)
        let active = st.activePreset
        for (i, p) in st.presets.enumerated() {
            let it = NSMenuItem(title: p.name, action: #selector(presetUser(_:)), keyEquivalent: ""); it.target = self
            it.tag = i; it.state = active == i ? .on : .off
            menu.addItem(it)
        }
        if !st.daemon.isReady {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Allow FanControl helper…", action: #selector(allowHelper), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Options…", action: #selector(openOptions), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let more = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
        let moreMenu = NSMenu()
        moreMenu.addItem(withTitle: "Check for updates…", action: #selector(checkUpdates), keyEquivalent: "").target = self
        moreMenu.addItem(withTitle: "About FanControl", action: #selector(showAbout), keyEquivalent: "").target = self
        more.submenu = moreMenu
        menu.addItem(more)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FanControl", action: #selector(quit), keyEquivalent: "").target = self
    }

    private func header(_ t: String) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false; return i
    }

    @objc private func showMain() { Sync.show("--window") }
    @objc private func changeControl(_ i: NSMenuItem) { Sync.show("--custom=\(i.tag)") }
    @objc private func presetAuto() { AppState.shared.setAllAuto() }
    @objc private func presetFull() { AppState.shared.setAllMax() }
    @objc private func presetUser(_ i: NSMenuItem) { AppState.shared.apply(preset: i.tag) }
    @objc private func openOptions() { Sync.show("--options") }
    @objc private func allowHelper() { AppState.shared.daemon.register(); AppState.shared.daemon.openApproval() }
    @objc private func showAbout() { Sync.show("--about") }
    /// There is no update server: this is always the latest version. Have a laugh instead.
    @objc private func checkUpdates() {
        let sites = ["https://cat-bounce.com/", "https://neal.fun/", "https://theuselessweb.com/"]
        NSWorkspace.shared.open(URL(string: sites.randomElement()!)!)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

#if DEBUG
// Developer option: unregister the daemon (used before moving the app to another folder).
if CommandLine.arguments.contains("--unregister") {
    let sem = DispatchSemaphore(value: 0)
    SMAppService.daemon(plistName: Ident.daemonPlist).unregister { @Sendable e in print("unregister:", e.map { "\($0)" } ?? "ok"); sem.signal() }
    _ = sem.wait(timeout: .now() + 10)
    exit(0)
}

// Developer option: print the daemon's SMAppService status (0 notRegistered, 1 enabled, 2 requiresApproval, 3 notFound).
if CommandLine.arguments.contains("--daemon-status") {
    MainActor.assumeIsolated {
        let d = Daemon(); d.register()
        print("daemon status:", d.status.rawValue)
    }
    exit(0)
}

// Developer option: ask the daemon to answer over XPC.
if CommandLine.arguments.contains("--ping") {
    let c = NSXPCConnection(machServiceName: Ident.daemonLabel, options: .privileged)
    c.remoteObjectInterface = NSXPCInterface(with: FanDaemonXPC.self)
    c.resume()
    let sem = DispatchSemaphore(value: 0)
    let p = c.remoteObjectProxyWithErrorHandler { @Sendable e in print("xpc error:", e); sem.signal() } as? FanDaemonXPC
    p?.ping { @Sendable r in print("reply:", r); sem.signal() }
    print(sem.wait(timeout: .now() + 5) == .timedOut ? "timeout" : "done")
    exit(0)
}

// Developer option: unregister + register the daemon again (after re-signing a new build).
if CommandLine.arguments.contains("--reregister") {
    let svc = SMAppService.daemon(plistName: Ident.daemonPlist)
    let sem = DispatchSemaphore(value: 0)
    svc.unregister { @Sendable e in print("unregister:", e.map { "\($0)" } ?? "ok"); sem.signal() }
    _ = sem.wait(timeout: .now() + 10)
    do { try svc.register(); print("register: ok, status", svc.status.rawValue) } catch { print("register error:", error) }
    exit(0)
}

// Developer option: drive fan 0 to 3500 rpm through the daemon, read it back, restore Auto.
if CommandLine.arguments.contains("--fan-test") {
    let c = NSXPCConnection(machServiceName: Ident.daemonLabel, options: .privileged)
    c.remoteObjectInterface = NSXPCInterface(with: FanDaemonXPC.self)
    c.resume()
    let p = c.remoteObjectProxyWithErrorHandler { @Sendable e in print("xpc error:", e) } as? FanDaemonXPC
    let s = Sensors()
    var settings = (0..<s.fanCount).map { _ in FanSetting() }
    settings[0].mode = .constant; settings[0].rpm = 3500
    p?.apply(try! JSONEncoder().encode(settings)) { @Sendable ok in print("apply:", ok) }
    for i in 1...6 { sleep(2); print("t=\(i * 2)s fan0", s.fans()[0].rpm, "rpm") }
    let sem = DispatchSemaphore(value: 0)
    p?.restoreAuto { @Sendable in sem.signal() }
    _ = sem.wait(timeout: .now() + 5)
    sleep(4); print("after restore fan0", s.fans()[0].rpm, "rpm, mode", SMC.shared.value("F0md") ?? -1)
    exit(0)
}

// Developer option: tell the daemon to restore Auto and exit; launchd restarts it from the current binary.
if CommandLine.arguments.contains("--restart-daemon") {
    let c = NSXPCConnection(machServiceName: Ident.daemonLabel, options: .privileged)
    c.remoteObjectInterface = NSXPCInterface(with: FanDaemonXPC.self)
    c.resume()
    (c.remoteObjectProxyWithErrorHandler { @Sendable e in print("xpc error:", e) } as? FanDaemonXPC)?.shutdown()
    sleep(1)
    exit(0)
}

#endif

let app = NSApplication.shared
let delegate: NSObject & NSApplicationDelegate
if Sync.isWindowProcess { delegate = WindowApp() } else { delegate = AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

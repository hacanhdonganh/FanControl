import AppKit

/// The menu-bar process stays tiny; every window (main, Options, Custom…) lives in a second
/// short-lived process (`FanControl --window`, `--options`, `--custom=N`) that exits when its last
/// window closes, so all of its memory goes back to the system.
/// Both share settings through UserDefaults and nudge each other with a distributed notification.
@MainActor enum Sync {
    static let isWindowProcess = CommandLine.arguments.contains { $0 == "--window" || $0 == "--options" || $0 == "--about" || $0.hasPrefix("--custom=") }

    private static let changed = Notification.Name("local.fancontrol.changed")
    private static let open = Notification.Name("local.fancontrol.open")
    private nonisolated static let me = "\(getpid())"

    static func post() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: me, userInfo: nil, deliverImmediately: true)
    }

    static func listen() {
        DistributedNotificationCenter.default().addObserver(forName: changed, object: nil, queue: .main) { n in
            guard (n.object as? String) != me else { return }
            MainActor.assumeIsolated { AppState.shared.adoptExternalChange() }
        }
        guard isWindowProcess else { return }
        // The menu asked for another window while this process is already running.
        DistributedNotificationCenter.default().addObserver(forName: open, object: nil, queue: .main) { n in
            guard let arg = n.object as? String else { return }
            MainActor.assumeIsolated { WindowApp.shared?.open(arg) }
        }
    }

    /// From the menu-bar process: show a window in the window process, launching it if needed.
    static func show(_ arg: String) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != getpid() }
        if let other = others.first {
            NSApp.yieldActivation(to: other)
            DistributedNotificationCenter.default().postNotificationName(open, object: arg, userInfo: nil, deliverImmediately: true)
            return
        }
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = [arg]
        try? p.run()
    }
}

/// App delegate of the window process.
@MainActor final class WindowApp: NSObject, NSApplicationDelegate {
    static var shared: WindowApp?
    private var main: MainWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        WindowApp.shared = self
        NSApp.appearance = NSAppearance(named: .darkAqua)
        AppState.shared.startWindowProcess()
        open(CommandLine.arguments.first { $0.hasPrefix("--") } ?? "--window")
    }

    func open(_ arg: String) {
        let st = AppState.shared
        if arg == "--about" { AboutWindow.shared.show() }
        else if arg == "--options" { st.ensureTemps(); OptionsWindow.shared.show() }
        else if arg.hasPrefix("--custom="), let id = Int(arg.dropFirst(9)), st.fans.indices.contains(id) {
            st.ensureTemps()
            CustomDialog.show(fan: st.fans[id], setting: st.settings[id], sensorNames: st.temps.map(\.name)) {
                AppState.shared.settings[id] = $0
            }
        } else {
            if main == nil { main = MainWindow() }
            main?.show()
        }
        // A background (accessory) app can't take focus on its own on recent macOS: bring the
        // newest window to the front regardless, then ask for activation.
        if let w = NSApp.windows.last(where: { $0.isVisible && $0.canBecomeKey }) ?? NSApp.windows.first(where: \.isVisible) {
            w.orderFrontRegardless(); w.makeKey()
        }
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

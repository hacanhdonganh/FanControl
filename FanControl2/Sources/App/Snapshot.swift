#if DEBUG
import AppKit

/// Developer option: `FanControl --snapshot out.png [--dialog constant|sensor]`
/// Opens the window at its minimum size (or the Custom… dialog), renders it to PNG, prints the
/// window size and exits. Lets the UI be checked without screen-recording permission.
@MainActor enum Snapshot {
    static let path: String? = arg("--snapshot")
    static let dialog: String? = arg("--dialog")

    private static func arg(_ name: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static func run(main: MainWindow) {
        main.window.setContentSize(main.window.contentMinSize)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            var target = main.window
            if let tab = arg("--options") {
                OptionsWindow.shared.show()
                if let w = NSApp.windows.first(where: { $0.contentViewController is NSTabViewController }),
                   let tabs = w.contentViewController as? NSTabViewController {
                    tabs.selectedTabViewItemIndex = tab == "menubar" ? 1 : 0
                    target = w
                }
            } else if let mode = dialog, let fan = AppState.shared.fans.first {
                var s = FanSetting(); s.mode = mode == "sensor" ? .sensor : .constant
                CustomDialog.show(fan: fan, setting: s, sensorNames: AppState.shared.temps.map(\.name)) { _ in }
                target = NSApp.windows.first { $0.title.hasPrefix("Fan control for") } ?? target
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { capture(target) }
        }
    }

    private static func capture(_ w: NSWindow) {
        guard let path, let v = w.contentView?.superview else { exit(1) }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("window \(Int(w.frame.width))x\(Int(w.frame.height)) pt -> \(path)")
        exit(0)
    }
}
#endif

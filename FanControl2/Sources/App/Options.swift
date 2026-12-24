import AppKit

/// User preferences shown in the Options window.
struct Prefs: Codable, Equatable {
    var fahrenheit = false
    var decimals = false
    var menuIcon = 0                 // 0 none, 1 fan
    var menuFan = 0                  // fan whose rpm is shown
    var menuSensor = "CPU Core Average"
    var twoLines = true
    // Warning limits in °C (fixed, no UI). Above these a temperature turns red.
    var warnChip = 90.0       // CPU / GPU
    var warnBattery = 50.0
    var warnSSD = 70.0

    init() {}
    /// Tolerates prefs saved by older builds (missing keys keep their defaults).
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        let base = Prefs()
        fahrenheit = v(.fahrenheit, base.fahrenheit); decimals = v(.decimals, base.decimals)
        menuIcon = v(.menuIcon, base.menuIcon); menuFan = v(.menuFan, base.menuFan)
        menuSensor = v(.menuSensor, base.menuSensor); twoLines = v(.twoLines, base.twoLines)
        warnChip = v(.warnChip, base.warnChip); warnBattery = v(.warnBattery, base.warnBattery); warnSSD = v(.warnSSD, base.warnSSD)
    }

    /// Limit for a sensor, or nil if it has none (airflow, trackpad, power, wireless).
    func limit(for s: Sensor) -> Double? {
        switch s.kind {
        case .cpu, .gpu: return warnChip
        case .drive: return warnSSD
        default: return s.name.hasPrefix("Battery") ? warnBattery : nil
        }
    }
    func isHot(_ s: Sensor) -> Bool { guard let v = s.value, let l = limit(for: s) else { return false }; return v >= l }


    static func load() -> Prefs {
        UserDefaults.standard.data(forKey: "prefs").flatMap { try? JSONDecoder().decode(Prefs.self, from: $0) } ?? Prefs()
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "prefs") } }

    var unit: String { fahrenheit ? "°F" : "°C" }
    /// "–" for a sensor that has no valid reading yet.
    func format(_ celsius: Double?) -> String { celsius.map(format) ?? "–" }

    func format(_ celsius: Double) -> String {
        let v = fahrenheit ? celsius * 9 / 5 + 32 : celsius
        return decimals ? String(format: "%.1f", v) : String(Int(v.rounded()))
    }
}

/// Options window with two toolbar tabs (like Macs Fan Control's preferences):
/// "T° Sensors" and "Show in Menubar".
@MainActor final class OptionsWindow: NSObject {
    static let shared = OptionsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let tabs = OptionsTabs()
            tabs.tabStyle = .toolbar
            tabs.addTabViewItem(item("T° Sensors", "thermometer.medium", SensorsPane()))
            tabs.addTabViewItem(item("Show in Menubar", "character", MenubarPane()))
            let w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable]
            w.backgroundColor = Theme.windowBG
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func item(_ title: String, _ symbol: String, _ vc: NSViewController) -> NSTabViewItem {
        let i = NSTabViewItem(viewController: vc)
        i.label = title
        i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        vc.title = title
        return i
    }
}

/// Resizes the window to each pane's height when switching tabs (top edge stays put).
final class OptionsTabs: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        guard let w = view.window, let vc = item?.viewController else { return }
        let content = NSSize(width: 500, height: vc.preferredContentSize.height)
        var f = w.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        f.origin = NSPoint(x: w.frame.minX, y: w.frame.maxY - f.height)
        w.setFrame(f, display: true, animate: w.isVisible)
    }
}

@MainActor private func checkbox(_ title: String, _ on: Bool, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = NSButton(checkboxWithTitle: title, target: target, action: action)
    b.state = on ? .on : .off
    return b
}

/// "T° Sensors": the two temperature-display options.
@MainActor final class SensorsPane: NSViewController {
    private var fahrenheit: NSButton!, decimals: NSButton!

    override func loadView() {
        let p = AppState.shared.prefs
        fahrenheit = checkbox("Use Fahrenheit", p.fahrenheit, self, #selector(changed))
        decimals = checkbox("Show decimal part of temperature when possible (e.g. 45.4)", p.decimals, self, #selector(changed))
        let stack = NSStackView(views: [fahrenheit, decimals])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        view = stack
        preferredContentSize = NSSize(width: 500, height: stack.fittingSize.height)
    }

    @objc private func changed() {
        AppState.shared.prefs.fahrenheit = fahrenheit.state == .on
        AppState.shared.prefs.decimals = decimals.state == .on
    }
}

/// "Show in Menubar": icon, which fan and sensor to show, one or two lines.
@MainActor final class MenubarPane: NSViewController {
    private let icon = NSPopUpButton(), fan = NSPopUpButton(), sensor = NSPopUpButton()
    private var twoLines: NSButton!

    override func loadView() {
        let st = AppState.shared, p = st.prefs
        icon.addItems(withTitles: ["None", "Fan"])
        icon.selectItem(at: p.menuIcon)
        fan.addItems(withTitles: st.fans.map(\.name))
        fan.selectItem(at: min(p.menuFan, max(0, st.fans.count - 1)))
        sensor.addItems(withTitles: st.allSensorNames)
        sensor.selectItem(withTitle: p.menuSensor)
        for b in [icon, fan, sensor] { b.target = self; b.action = #selector(changed); b.widthAnchor.constraint(equalToConstant: 300).isActive = true }
        twoLines = checkbox("Show only fan/sensor values in two lines to save space", p.twoLines, self, #selector(changed))

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Icon:"), icon],
            [NSTextField(labelWithString: "Fan:"), fan],
            [NSTextField(labelWithString: "Sensor:"), sensor],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 12
        grid.columnSpacing = 10
        let stack = NSStackView(views: [grid, twoLines])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        view = stack
        preferredContentSize = NSSize(width: 500, height: stack.fittingSize.height)
    }

    @objc private func changed() {
        var p = AppState.shared.prefs
        p.menuIcon = icon.indexOfSelectedItem
        p.menuFan = max(0, fan.indexOfSelectedItem)
        p.menuSensor = sensor.titleOfSelectedItem ?? p.menuSensor
        p.twoLines = twoLines.state == .on
        AppState.shared.prefs = p
    }
}

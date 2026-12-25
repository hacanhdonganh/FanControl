import AppKit
import ServiceManagement

/// Colours measured from Macs Fan Control. macOS draws our colours ~13–19 levels brighter than
/// written while Macs Fan Control paints raw values, so each constant is pre-darkened; the comment
/// is the value it shows on screen (= Macs Fan Control's).
enum Theme {
    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(deviceRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
    static let windowBG = rgb(0x333333)     // -> #414141
    static let rowOdd = rgb(0x1D1D1D)       // -> #282828
    static let rowEven = rgb(0x292929)      // -> #363636
    static let tableBorder = rgb(0x181818)  // -> #232323
    static let headerSepLight = rgb(0xB9B9B9)   // -> #C8C8C8
    static let headerSepDark = rgb(0x6C6C6C)    // -> #7F7F7F
    static let segSelected = rgb(0x5F5F5F)  // -> #727272
    static let text = rgb(0xE5E5EA)
    static let dimText = rgb(0x8A8A8A)
    static let rpmAuto = rgb(0xFF8C1A)
    static let hot = rgb(0xC24242)          // -> ~#D65050, muted red (systemRed was too bright)

    static let windowTitle: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return "FanControl \(ver) (\(String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)))"
    }()
}

/// Talks to the root daemon (registered with SMAppService, reached over XPC).
@MainActor final class Daemon {
    private let service = SMAppService.daemon(plistName: Ident.daemonPlist)
    private var connection: NSXPCConnection?

    var status: SMAppService.Status { service.status }
    /// Cached: asking SMAppService is an IPC round-trip to smd, far costlier than reading sensors.
    /// Refreshed at launch, after (re)registering, and when the menu or window opens.
    private(set) var isReady = false
    func refreshStatus() { isReady = service.status == .enabled }

    /// Registers the daemon; macOS then asks the user to allow it in Login Items once.
    /// If a different build of fand is running (the app was rebuilt), re-register so launchd loads ours.
    func register() {
        defer { refreshStatus() }
        if service.status != .enabled { try? service.register(); return }
        let mine = fandBuildID(at: Bundle.main.bundlePath + "/Contents/MacOS/fand")
        proxy()?.ping { @Sendable running in
            guard running != mine else { return }
            Task { @MainActor in AppState.shared.daemon.reload() }
        }
    }

    /// Ask the old daemon to exit; launchd restarts it from the new binary, then resend settings.
    private func reload() {
        proxy()?.shutdown()
        connection?.invalidate(); connection = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                AppState.shared.daemon.refreshStatus()
                AppState.shared.daemon.apply(AppState.shared.settings)
            }
        }
    }

    func openApproval() { SMAppService.openSystemSettingsLoginItems() }
    func dropConnection() { connection = nil }

    private func proxy() -> FanDaemonXPC? {
        if connection == nil {
            let c = NSXPCConnection(machServiceName: Ident.daemonLabel, options: .privileged)
            c.remoteObjectInterface = NSXPCInterface(with: FanDaemonXPC.self)
            c.invalidationHandler = { @Sendable in Task { @MainActor in AppState.shared.daemon.dropConnection() } }
            c.resume()
            connection = c
        }
        return connection?.remoteObjectProxyWithErrorHandler { @Sendable _ in } as? FanDaemonXPC
    }

    func apply(_ settings: [FanSetting]) {
        guard isReady, let data = try? JSONEncoder().encode(settings) else { return }
        proxy()?.apply(data) { @Sendable _ in }
    }

    /// Blocks briefly so fans are back on Auto before the app exits.
    func restoreAutoSync() {
        guard isReady, let c = connection ?? { _ = proxy(); return connection }() else { return }
        let sem = DispatchSemaphore(value: 0)
        (c.remoteObjectProxyWithErrorHandler { @Sendable _ in sem.signal() } as? FanDaemonXPC)?.restoreAuto { @Sendable in sem.signal() }
        _ = sem.wait(timeout: .now() + 2)
    }
}

/// App state: latest readings and the user's settings. Views subscribe through `observers`.
@MainActor final class AppState {
    static let shared = AppState()
    private let sensors = Sensors()
    let daemon = Daemon()
    private(set) var fans: [FanInfo] = []
    private(set) var temps: [Sensor] = []
    private var observers: [Int: () -> Void] = [:]
    private var nextObserver = 0
    private let readQueue = DispatchQueue(label: "sensors", qos: .utility)
    private var timer: DispatchSourceTimer?
    /// Signature of the last readings published to the UI; only touched on `readQueue`.
    private nonisolated(unsafe) static var lastSignature = ""

    /// Set while adopting a change made by the other process: no save, no daemon call, no re-broadcast.
    private var syncing = false

    var prefs = Prefs.load() {
        didSet {
            if !syncing { prefs.save(); Sync.post() }
            if prefs.menuSensor != oldValue.menuSensor { schedule(); refresh() }
            notify()
        }
    }
    /// Every sensor name (for the Options popups), captured from the first full read.
    private(set) var allSensorNames: [String] = []

    var settings: [FanSetting] {
        didSet {
            if !syncing {
                if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "settings") }
                daemon.apply(settings)
                Sync.post()
            }
            notify()
        }
    }

    /// User presets (Auto and Full blast are built in and not stored). Saved like `settings`.
    var presets: [Preset] = [] {
        didSet {
            if !syncing {
                if let d = try? JSONEncoder().encode(presets) { UserDefaults.standard.set(d, forKey: "presets") }
                Sync.post()
            }
            notify()
        }
    }

    /// Saved presets; first run gets the editable "Minimum" preset (every fan at its lowest speed).
    private static func savedPresets(_ fans: [FanInfo]) -> [Preset] {
        if let d = UserDefaults.standard.data(forKey: "presets"), let p = try? JSONDecoder().decode([Preset].self, from: d) { return p }
        return [Preset(name: "Minimum", settings: fans.map { f in var s = FanSetting(); s.mode = .constant; s.rpm = Double(f.min); return s })]
    }

    private static func savedSettings(_ count: Int) -> [FanSetting] {
        let saved = UserDefaults.standard.data(forKey: "settings")
            .flatMap { try? JSONDecoder().decode([FanSetting].self, from: $0) } ?? []
        return (0..<count).map { $0 < saved.count ? saved[$0] : FanSetting() }
    }

    /// The other process changed settings or prefs: reload them from UserDefaults.
    func adoptExternalChange() {
        syncing = true; defer { syncing = false }
        let s = Self.savedSettings(sensors.fanCount), p = Prefs.load()
        if s != settings { settings = s }
        if p != prefs { prefs = p }
        let ps = Self.savedPresets(fans)
        if ps != presets { presets = ps }
    }

    private init() {
        settings = Self.savedSettings(sensors.fanCount)
        fans = sensors.fans()
        presets = Self.savedPresets(fans)
        // The menu-bar process normally needs only the CPU average: skip HID and the full table.
        // The window process shows its window first; the full read follows on the read queue.
        if Sync.isWindowProcess {
            temps = []
        } else if prefs.menuSensor != "CPU Core Average" {
            temps = sensors.read()
            allSensorNames = temps.map(\.name)
        } else {
            temps = sensors.readCPUOnly()
        }
    }

    /// Blocking full read, for a dialog that needs the sensor list before it can be built.
    func ensureTemps() {
        guard temps.isEmpty else { return }
        temps = sensors.read()
        allSensorNames = temps.map(\.name)
    }

    /// Window process: no login item / daemon registration, just status and readings.
    func startWindowProcess() {
        daemon.refreshStatus()
        Sync.listen()
        schedule()
    }

    func start() {
        Sync.listen()
        // Start at login (shows under System Settings › General › Login Items).
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        daemon.register()
        daemon.apply(settings)
        schedule()
        watchForgottenFans()
    }

    /// Since when the CPU has stayed below `coolLimit` with a fan off Auto.
    private var coolSince: Date?
    private var coolTimer: Timer?
    private static let coolLimit = 49.0
    private static let coolDelay: TimeInterval = 5 * 60

    /// Hands the fans back to macOS when the user has left or no longer needs them: on sleep,
    /// screen lock, or after the CPU has been cool for a while. Menu-bar process only.
    private func watchForgottenFans() {
        let revert: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { AppState.shared.revertToAuto() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: revert)
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: revert)
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: revert)
        let t = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { AppState.shared.checkCool() }
        }
        t.tolerance = 10
        coolTimer = t
    }

    private func revertToAuto() {
        coolSince = nil
        if !allAuto { setAllAuto() }
    }

    private func checkCool() {
        guard !allAuto, let cpu = temps.first(where: { $0.name == "CPU Core Average" })?.value,
              cpu < Self.coolLimit else { coolSince = nil; return }
        guard let since = coolSince else { coolSince = Date(); return }
        if Date().timeIntervalSince(since) >= Self.coolDelay { revertToAuto() }
    }

    /// True while the main window is on screen; otherwise only the menu-bar values are read.
    var fullRead = false {
        didSet {
            guard fullRead != oldValue else { return }
            schedule()
            if fullRead { refresh() }
        }
    }

    /// 2 s while the window is open, 5 s for the menu-bar label alone. The timer fires straight on
    /// the read queue, and the main thread is only woken when a displayed value changed.
    private func schedule() {
        timer?.cancel()
        let interval: Double = fullRead ? 2 : 5
        let s = sensors, full = needsFullRead
        let t = DispatchSource.makeTimerSource(queue: readQueue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * 250)))
        t.setEventHandler(handler: Self.tick(s, full: full))
        t.resume()
        timer = t
    }

    /// The cheap CPU-only read is enough unless the window is open or the menu bar shows another sensor.
    private var needsFullRead: Bool { fullRead || prefs.menuSensor != "CPU Core Average" }

    /// One read now, always published (window just opened, menu sensor changed).
    private func refresh() {
        let s = sensors, full = needsFullRead
        readQueue.async { Self.read(s, full: full, force: true) }
    }

    /// Built outside the main actor so the timer handler isn't main-actor isolated (it runs on `readQueue`).
    private nonisolated static func tick(_ s: Sensors, full: Bool) -> @Sendable () -> Void {
        { read(s, full: full, force: false) }
    }

    /// Runs on `readQueue`.
    private nonisolated static func read(_ s: Sensors, full: Bool, force: Bool) {
        let f = s.fans(), t = full ? s.read() : s.readCPUOnly()
        // Rounded to what the UI can show (0.1°, whole rpm), so sensor noise doesn't redraw anything.
        let sig = f.map { "\($0.rpm)" }.joined(separator: ",") + "|"
            + t.map { s -> String in "\(s.name)=" + (s.value.map { String(Int(($0 * 10).rounded())) } ?? "-") }.joined(separator: ",")
        guard force || sig != lastSignature else { return }
        lastSignature = sig
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                AppState.shared.fans = f
                AppState.shared.temps = t
                if t.count > AppState.shared.allSensorNames.count { AppState.shared.allSensorNames = t.map(\.name) }
                AppState.shared.notify()
            }
        }
    }

    @discardableResult func observe(_ f: @escaping () -> Void) -> Int {
        nextObserver += 1; observers[nextObserver] = f; return nextObserver
    }
    func unobserve(_ id: Int) { observers[id] = nil }
    private func notify() { observers.values.forEach { $0() } }

    // Convenience
    /// Menu-bar values, per the "Show in Menubar" options.
    /// Without decimals the shown integer only moves once the reading is a full degree away from
    /// it, so a value hovering around x.5 doesn't flip and redraw the menu bar.
    var cpuText: String {
        let c = temps.first { $0.name == prefs.menuSensor }?.value
        guard !prefs.decimals, let c else { shownTemp = nil; return prefs.format(c) + prefs.unit }
        let v = prefs.fahrenheit ? c * 9 / 5 + 32 : c
        if shownTemp.map({ abs(v - Double($0)) >= 1 }) ?? true { shownTemp = Int(v.rounded()) }
        return "\(shownTemp!)" + prefs.unit
    }
    private var shownTemp: Int?
    /// True when the menu-bar sensor is above its warning limit.
    var menuHot: Bool { temps.first { $0.name == prefs.menuSensor }.map { prefs.isHot($0) } ?? false }
    /// Rounded to 50 rpm, so small fan jitter doesn't redraw the menu bar.
    var rpmText: String {
        let r = fans.first { $0.id == prefs.menuFan }?.rpm ?? fans.first?.rpm ?? 0
        return "\(Int((Double(r) / 50).rounded()) * 50)rpm"
    }
    var allAuto: Bool { settings.allSatisfy { $0.mode == .auto } }
    var allMax: Bool { !fans.isEmpty && fans.allSatisfy { settings[$0.id].mode == .constant && Int(settings[$0.id].rpm) == $0.max } }
    /// Index of the user preset matching the current settings, if any.
    var activePreset: Int? {
        guard !allAuto, !allMax else { return nil }
        return presets.firstIndex { p in settings.indices.allSatisfy { Preset.same(p.setting(for: $0), settings[$0]) } }
    }
    var presetName: String { allAuto ? "Auto" : allMax ? "Full blast" : activePreset.map { presets[$0].name } ?? "Custom" }

    func setAuto(_ id: Int) { settings[id].mode = .auto }
    func setAllAuto() { for i in settings.indices { settings[i].mode = .auto } }
    func setAllMax() {
        var s = settings
        for f in fans { s[f.id].mode = .constant; s[f.id].rpm = Double(f.max) }
        settings = s
    }
    func apply(preset i: Int) {
        guard presets.indices.contains(i) else { return }
        var s = settings
        for id in s.indices {
            var v = presets[i].setting(for: id)
            if let f = fans.first(where: { $0.id == id }) { v.rpm = f.clamp(v.rpm) }
            s[id] = v
        }
        settings = s
    }
    func label(_ id: Int) -> String {
        switch settings[id].mode {
        case .auto: return "Auto"
        case .constant: return "Constant value \(Int(settings[id].rpm))"
        case .sensor: return "Sensor-based (\(settings[id].sensor))"
        }
    }
}

/// A named set of fan settings, one per fan.
struct Preset: Codable, Equatable {
    var name: String
    var settings: [FanSetting]
    func setting(for id: Int) -> FanSetting { id < settings.count ? settings[id] : FanSetting() }
    mutating func pad(to count: Int) { while settings.count < count { settings.append(FanSetting()) } }
    /// Equal as far as the fan's behaviour goes (ignores fields the mode doesn't use).
    static func same(_ a: FanSetting, _ b: FanSetting) -> Bool {
        guard a.mode == b.mode else { return false }
        switch a.mode {
        case .auto: return true
        case .constant: return Int(a.rpm) == Int(b.rpm)
        case .sensor: return a.sensor == b.sensor && a.tempLow == b.tempLow && a.tempHigh == b.tempHigh
        }
    }
}

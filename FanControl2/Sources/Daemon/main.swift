import Darwin
import Foundation

// fand — root daemon registered by the app through SMAppService.
// Owns fan control: holds the user's settings, re-evaluates sensor curves, and is the
// only process that writes to the SMC. On start every fan is handed back to macOS (Auto), so a
// crash/restart never leaves a fan stuck at a manual speed.

final class Controller: @unchecked Sendable {
    private let queue = DispatchQueue(label: "fand.control")
    private let smc = SMC.shared
    private lazy var sensors = Sensors()
    private var settings: [FanSetting] = []
    private var lastSent: [Int: Int] = [:]
    private var timer: DispatchSourceTimer?

    func start() {
        queue.sync { smc.setAuto(Array(0..<smc.fanCount)) }
    }

    /// Wake only as often as needed: never while every fan is Auto, every 2 s while a fan follows
    /// a sensor, every 10 s to re-assert constant speeds.
    private func reschedule() {
        let interval: Double? = settings.contains { $0.mode == .sensor } ? 2
            : settings.contains { $0.mode == .constant } ? 10 : nil
        timer?.cancel(); timer = nil
        guard let interval else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * 250)))
        t.setEventHandler { [weak self] in self?.tick(force: interval >= 10) }
        t.resume()
        timer = t
    }

    func apply(_ new: [FanSetting]) {
        queue.async {
            self.settings = new
            self.tick()
            self.reschedule()
        }
    }

    func restoreAuto() {
        queue.sync {
            settings = []
            lastSent = [:]
            reschedule()
            smc.setAuto(Array(0..<smc.fanCount))
        }
    }

    /// `force` re-sends unchanged targets (in case the SMC dropped manual mode).
    private func tick(force: Bool = false) {
        guard !settings.isEmpty else { return }
        let fans = sensors.fans()
        let needsSensors = settings.contains { $0.mode == .sensor }
        let temps = needsSensors ? sensors.read() : []
        var autoIDs: [Int] = []
        for fan in fans where fan.id < settings.count {
            guard let rpm = settings[fan.id].target(fan: fan, sensors: temps) else {
                if lastSent[fan.id] != nil { autoIDs.append(fan.id); lastSent[fan.id] = nil }
                continue
            }
            if !force, let last = lastSent[fan.id], abs(last - rpm) < 50 { continue }
            if smc.setFan(fan.id, rpm: rpm) { lastSent[fan.id] = rpm }
        }
        if !autoIDs.isEmpty { smc.setAuto(autoIDs) }
    }
}

final class Service: NSObject, FanDaemonXPC, NSXPCListenerDelegate, @unchecked Sendable {
    let controller = Controller()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = NSXPCInterface(with: FanDaemonXPC.self)
        c.exportedObject = self
        c.resume()
        return true
    }

    func apply(_ data: Data, reply: @escaping (Bool) -> Void) {
        guard let s = try? JSONDecoder().decode([FanSetting].self, from: data) else { return reply(false) }
        controller.apply(s)
        reply(true)
    }

    func restoreAuto(reply: @escaping () -> Void) {
        controller.restoreAuto()
        reply()
    }

    /// Build ID of the code that is actually running, captured at launch (the file on disk may
    /// already have been replaced by a newer build).
    static let buildID: String = {
        var buf = [CChar](repeating: 0, count: 4096)
        proc_pidpath(getpid(), &buf, UInt32(buf.count))
        return fandBuildID(at: String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }()

    func ping(reply: @escaping (String) -> Void) { reply(Service.buildID) }

    func shutdown() {
        controller.restoreAuto()
        exit(0)
    }
}

let service = Service()
_ = Service.buildID
service.controller.start()
let listener = NSXPCListener(machServiceName: Ident.daemonLabel)
// Only our own signed app may talk to the daemon.
listener.setConnectionCodeSigningRequirement(
    "anchor apple generic and identifier \"\(Ident.appID)\" and certificate leaf[subject.OU] = \"\(Ident.teamID)\"")
listener.delegate = service
listener.resume()
dispatchMain()

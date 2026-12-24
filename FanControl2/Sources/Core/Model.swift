import Foundation

public enum FanMode: String, Codable, Sendable { case auto, constant, sensor }

/// What the user chose for one fan. Sent to the daemon, which applies it.
public struct FanSetting: Codable, Equatable, Sendable {
    public var mode: FanMode = .auto
    public var rpm: Double = 3000
    public var sensor: String = "CPU Core Average"
    public var tempLow: Double = 50     // at or below: fan minimum
    public var tempHigh: Double = 85    // at or above: fan maximum
    public init() {}

    /// Target RPM for this setting, or nil for Auto.
    public func target(fan: FanInfo, sensors: [Sensor]) -> Int? {
        switch mode {
        case .auto: return nil
        case .constant: return Int(fan.clamp(rpm))
        case .sensor:
            let t = sensors.first { $0.name == sensor }?.value ?? tempHigh
            let x = min(max((t - tempLow) / max(tempHigh - tempLow, 1), 0), 1)
            return fan.min + Int(x * Double(fan.max - fan.min))
        }
    }
}

public struct FanInfo: Sendable {
    public let id: Int
    public let name: String
    public var rpm: Int
    public let min: Int
    public let max: Int
    /// `rpm` limited to this fan's range.
    public func clamp(_ rpm: Double) -> Double { Swift.min(Swift.max(rpm, Double(min)), Double(max)) }
}

public enum SensorKind: Sendable { case cpu, gpu, power, wireless, drive, other }

public struct Sensor: Sendable {
    public let name: String
    public let kind: SensorKind
    /// nil until the sensor has given a valid reading; the row is shown anyway, so the list never changes.
    public var value: Double?
}

/// XPC interface of the root daemon.
@objc public protocol FanDaemonXPC {
    /// JSON-encoded [FanSetting], one per fan.
    func apply(_ settings: Data, reply: @escaping (Bool) -> Void)
    func restoreAuto(reply: @escaping () -> Void)
    /// Returns the daemon's build ID (see fandBuildID).
    func ping(reply: @escaping (String) -> Void)
    /// Restore Auto and exit; launchd (KeepAlive) restarts the daemon from the current binary.
    func shutdown()
}

/// Identifies a build of fand: its executable's modification time. The app compares the running
/// daemon's value with the binary inside its own bundle and re-registers on mismatch.
public func fandBuildID(at path: String) -> String {
    let d = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
    return String(Int(d?.timeIntervalSince1970 ?? 0))
}

public enum Ident {
    public static let teamID = "22URLK6S43"
    public static let appID = "local.fancontrol"
    public static let daemonLabel = "local.fancontrol.fand"
    public static let daemonPlist = "local.fancontrol.fand.plist"
}

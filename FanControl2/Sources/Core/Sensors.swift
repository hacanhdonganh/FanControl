import Foundation
import IOKit

/// Reads fans and named temperature sensors. Used by both the app (display) and the daemon (curves).
public final class Sensors: @unchecked Sendable {   // used from one queue at a time
    private let smc = SMC.shared
    private lazy var hid = HIDSensors()   // only created once something needs a HID sensor
    public let fanCount: Int
    private var limits: [(Int, Int)] = []

    private enum Source { case smc([String]), hid([String]), average(SensorKind) }

    // Rows whose keys don't exist on this Mac are dropped. CPU and GPU keys come from `ChipSensors`.
    private lazy var table: [(String, SensorKind, Source)] = {
        let chip = ChipSensors.detect(brand: ChipSensors.brand, has: smc.has, allKeys: smc.allKeys)
        var t: [(String, SensorKind, Source)] = [
            ("Airflow Left", .other, .smc(["TaLP"])),
            ("Airflow Right", .other, .smc(["TaRF"])),
            ("Airport Proximity", .wireless, .smc(["TW0P"])),
            ("Battery", .other, .smc(["TB0T", "TB1T", "TB2T"])),
            ("Battery Gas Gauge", .other, .hid(["gas gauge battery"])),
            ("CPU Core Average", .cpu, .smc(chip.cores.flatMap(\.keys))),
        ]
        for (name, keys) in chip.cores {
            for (i, k) in keys.enumerated() { t.append(("\(name) \(i + 1)", .cpu, .smc([k]))) }
        }
        for (i, k) in chip.gpu.enumerated() { t.append(("GPU Cluster \(i + 1)", .gpu, .smc([k]))) }
        t += [
            ("GPU Cluster Average", .gpu, .average(.gpu)),
            ("Power Manager Die Average", .power, .hid(["PMU tdie"])),
            ("Power Supply Proximity", .power, .smc(["TPMP"])),
            ("Trackpad", .other, .smc(["Ts0P"])),
            ("Trackpad Actuator", .other, .smc(["Ts1P"])),
            (Sensors.ssdName, .drive, .hid(["NAND CH0"])),
        ]
        return t
    }()

    /// Internal drive model, e.g. "APPLE SSD AP0512Z".
    public static let ssdName: String = {
        // Read from the IORegistry (no `diskutil` subprocess): the first solid-state block device.
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"), &it) == KERN_SUCCESS else { return "SSD" }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let c = IORegistryEntryCreateCFProperty(s, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  c["Medium Type"] as? String == "Solid State",
                  let name = (c["Product Name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            return name
        }
        return "SSD"
    }()

    public init() {
        fanCount = smc.fanCount
        for i in 0..<fanCount {
            limits.append((Int(smc.value("F\(i)Mn") ?? 0), Int(smc.value("F\(i)Mx") ?? 6000)))
        }
    }

    private func valid(_ v: Double?) -> Double? {
        guard let v, v > 15, v < 130 else { return nil }   // idle core clusters report junk (4–7)
        return v
    }

    public func fans() -> [FanInfo] {
        (0..<fanCount).map { i in
            let name = fanCount == 2 ? (i == 0 ? "Left side" : "Right side") : "Fan \(i + 1)"
            return FanInfo(id: i, name: name, rpm: Int(max(0, smc.value("F\(i)Ac") ?? 0)), min: limits[i].0, max: limits[i].1)
        }
    }

    private static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    /// Just "CPU Core Average" (a few SMC reads, no HID): all the menu-bar label needs.
    public func readCPUOnly() -> [Sensor] {
        for (name, kind, src) in table where name == "CPU Core Average" {
            guard case .smc(let keys) = src else { break }
            let present = keys.filter(smc.has)
            guard !present.isEmpty else { break }
            let v = Self.mean(present.compactMap { valid(smc.value($0)) }) ?? last[name]
            if let v { last[name] = v }
            return [Sensor(name: name, kind: kind, value: v)]
        }
        return []
    }

    /// The rows this Mac has, fixed on the first read: decided by whether the sensor exists,
    /// never by what it reads, so a sensor that reads junk for a moment doesn't drop out of the list.
    private struct Row { let name: String; let kind: SensorKind; let src: Source }
    private lazy var rows: [Row] = {
        let hidNames = table.contains { if case .hid = $0.2 { true } else { false } } ? hid.names : []
        return table.compactMap { name, kind, src in
            switch src {
            case .smc(let keys):
                let present = keys.filter(smc.has)
                return present.isEmpty ? nil : Row(name: name, kind: kind, src: .smc(present))
            case .hid(let pre):
                return hidNames.contains { n in pre.contains { n.hasPrefix($0) } } ? Row(name: name, kind: kind, src: src) : nil
            case .average(let k):
                return table.contains { $0.1 == k && $0.0 != name } ? Row(name: name, kind: kind, src: src) : nil
            }
        }
    }()
    private lazy var smcKeys: [String] = Array(Set(rows.flatMap { r -> [String] in if case .smc(let k) = r.src { return k }; return [] }))
    private lazy var usesHID = rows.contains { if case .hid = $0.src { true } else { false } }
    private var last: [String: Double] = [:]   // last good value per row

    public func read() -> [Sensor] {
        // Each SMC key once per poll (the CPU average shares its keys with the per-core rows).
        var raw: [String: Double] = [:]
        for k in smcKeys { if let v = valid(smc.value(k)) { raw[k] = v } }
        let h = usesHID ? hid.read() : [:]

        func live(_ kind: SensorKind) -> Double? {
            Self.mean(rows.flatMap { r -> [Double] in
                guard r.kind == kind, case .smc(let keys) = r.src else { return [] }
                return keys.compactMap { raw[$0] }
            })
        }
        let cpuLive = live(.cpu), gpuLive = live(.gpu)

        var out: [Sensor] = []
        out.reserveCapacity(rows.count)
        for r in rows {
            var v: Double?
            switch r.src {
            case .smc(let keys): v = Self.mean(keys.compactMap { raw[$0] })
            case .hid(let pre): v = Self.mean(h.filter { k, _ in pre.contains { k.hasPrefix($0) } }.map(\.value))
            case .average(let k): v = Self.mean(out.filter { $0.kind == k }.compactMap(\.value))
            }
            // A powered-down CPU core or idle GPU cluster shows the average of its live siblings;
            // any other missed reading keeps the last good value.
            if v == nil { v = (r.kind == .cpu ? cpuLive : r.kind == .gpu ? gpuLive : nil) ?? last[r.name] }
            if let v { last[r.name] = v }
            out.append(Sensor(name: r.name, kind: r.kind, value: v))
        }
        return out
    }
}

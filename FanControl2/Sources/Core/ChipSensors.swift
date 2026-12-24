import Darwin

/// CPU and GPU temperature keys differ between chip generations. The M2 Pro set was matched against
/// Macs Fan Control on a real Mac; the others follow Stats (github.com/exelban/stats, MIT licence).
struct ChipSensors {
    /// Core rows in display order, e.g. ("CPU Efficiency Core", keys).
    var cores: [(name: String, keys: [String])]
    var gpu: [String]

    static let brand: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }()

    /// The keys that exist on this Mac. If none of the chip's CPU (or GPU) keys do, or the chip is
    /// newer than this table, falls back to every key with the usual CPU (or GPU) prefix.
    static func detect(brand: String, has: (String) -> Bool, allKeys: () -> [String]) -> ChipSensors {
        var s = known(brand) ?? ChipSensors(cores: [], gpu: [])
        s.cores = s.cores.map { ($0.name, $0.keys.filter(has)) }.filter { !$0.keys.isEmpty }
        s.gpu = s.gpu.filter(has)
        if s.cores.isEmpty || s.gpu.isEmpty {
            let all = allKeys()
            if s.cores.isEmpty {
                let found = all.filter { $0.hasPrefix("Te") || $0.hasPrefix("Tp") }
                if !found.isEmpty { s.cores = [("CPU Sensor", found)] }
            }
            if s.gpu.isEmpty { s.gpu = all.filter { $0.hasPrefix("Tg") } }
        }
        return s
    }

    /// `brand` is e.g. "Apple M2 Pro".
    static func known(_ brand: String) -> ChipSensors? {
        let words = brand.split(separator: " ")
        guard words.count >= 2, words[0] == "Apple" else { return nil }
        let eff = "CPU Efficiency Core", perf = "CPU Performance Core", sup = "CPU Super Core"
        switch words[1] {
        case "M1":
            return .init(cores: [(eff, ["Tp09", "Tp0T"]),
                                 (perf, ["Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"])],
                         gpu: ["Tg05", "Tg0D", "Tg0L", "Tg0T"])
        case "M2" where words.count > 2 && words[2] == "Pro":
            return .init(cores: [(eff, ["Te05", "Tp0b", "Tp0j", "Tp17"]),
                                 (perf, ["Tp00", "Tp0f", "Tf04", "Tf09", "Tf0E", "Tf0A"])],
                         gpu: ["Tg0f", "Tg0j", "Tg1h", "Tg1l"])
        case "M2":
            return .init(cores: [(eff, ["Tp1h", "Tp1t", "Tp1p", "Tp1l"]),
                                 (perf, ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"])],
                         gpu: ["Tg0f", "Tg0j"])
        case "M3":
            return .init(cores: [(eff, ["Te05", "Te0L", "Te0P", "Te0S"]),
                                 (perf, ["Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
                                         "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E"])],
                         gpu: ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"])
        case "M4":
            return .init(cores: [(eff, ["Te05", "Te0S", "Te09", "Te0H"]),
                                 (perf, ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"])],
                         gpu: (words.count == 2 ? ["Tg0G", "Tg0H"] : ["Tg1U", "Tg1k"])
                             + ["Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"])
        case "M5":
            return .init(cores: [(sup, ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K"]),
                                 (perf, ["Tp0O", "Tp0R", "Tp0U", "Tp0X", "Tp0a", "Tp0d",
                                         "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"])],
                         gpu: ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j", "Tg1Y", "Tg1c", "Tg1g"])
        case "M6":
            return .init(cores: [(sup, ["Tp0j", "Tp0g", "Tp09", "Tp07"]),
                                 (perf, ["Tp0m", "Tp0L", "Tp0I", "Tp0d", "Tp0E", "Tp0G", "Tp0b", "Tp05"]),
                                 (eff, ["Te07", "Te08", "Te09", "Te0c", "Te0h", "Te0i"])],
                         gpu: ["Tg1e", "Tg0d", "Tg0c", "Tg0b", "Tg1c", "Tg1d", "Tg07", "Tg1f", "Tg09", "Tg0a", "Tg1g", "Tg1h"])
        case "A18":
            return .init(cores: [(eff, ["Te05", "Te0S"]), (perf, ["Tp05", "Tp0D"])],
                         gpu: ["Tg05", "Tg0D", "Tg0L", "Tg0e"])
        default: return nil
        }
    }
}

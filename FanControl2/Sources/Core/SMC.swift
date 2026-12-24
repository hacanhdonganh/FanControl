import Foundation
import IOKit

// Minimal Apple SMC access for Apple Silicon.
// Struct layout and the Ftst fan-unlock sequence follow Stats (github.com/exelban/stats, MIT licence).

private struct SMCKeyData {
    struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
    struct PLimit { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0, dataAttributes: UInt8 = 0 }
    typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                       UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
    var key: UInt32 = 0
    var vers = Version()
    var pLimit = PLimit()
    var keyInfo = KeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: Bytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

private func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
private func fourCCString(_ v: UInt32) -> String {
    String(bytes: [24, 16, 8, 0].map { UInt8(v >> $0 & 0xff) }, encoding: .ascii) ?? "????"
}

public struct SMCValue {
    public let key: String
    public let type: String
    public var bytes: [UInt8]

    /// Numeric value for the common SMC data types.
    public var double: Double? {
        func be(_ n: Int) -> UInt64 { bytes.prefix(n).reduce(0) { $0 << 8 | UInt64($1) } }
        switch type {
        case "flt ": return Double(Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24))
        case "fpe2": return Double(be(2)) / 4
        case "sp78": return Double(Int16(bitPattern: UInt16(be(2)))) / 256
        case "ui8 ": return Double(bytes[0])
        case "ui16": return Double(be(2))
        case "ui32": return Double(be(4))
        case "ioft": return Double(bytes.prefix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * $1.offset) }) / 65536
        default: return nil
        }
    }
}

public final class SMC: @unchecked Sendable {
    public static let shared = SMC()
    private var conn: io_connect_t = 0
    private let lock = NSLock()
    private var infoCache: [UInt32: SMCKeyData.KeyInfo] = [:]

    private init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        IOServiceOpen(service, mach_task_self_, 0, &conn)
        IOObjectRelease(service)
    }

    private func call(_ input: inout SMCKeyData) -> SMCKeyData? {
        var output = SMCKeyData()
        var size = MemoryLayout<SMCKeyData>.stride
        let r = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCKeyData>.stride, &output, &size)
        return r == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    private func info(_ key: UInt32) -> SMCKeyData.KeyInfo? {
        if let i = infoCache[key] { return i }
        var input = SMCKeyData(); input.key = key; input.data8 = 9
        guard let out = call(&input) else { return nil }
        infoCache[key] = out.keyInfo
        return out.keyInfo
    }

    public func read(_ key: String) -> SMCValue? {
        lock.lock(); defer { lock.unlock() }
        let k = fourCC(key)
        guard let i = info(k), i.dataSize > 0 else { return nil }
        var input = SMCKeyData(); input.key = k; input.keyInfo.dataSize = i.dataSize; input.data8 = 5
        guard let out = call(&input) else { return nil }
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(i.dataSize))) }
        return SMCValue(key: key, type: fourCCString(i.dataType), bytes: bytes)
    }

    public func value(_ key: String) -> Double? { read(key)?.double }

    /// True if this Mac's SMC has the key (cached after the first lookup).
    public func has(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return info(fourCC(key)).map { $0.dataSize > 0 } ?? false
    }

    @discardableResult
    public func write(_ v: SMCValue) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var input = SMCKeyData()
        input.key = fourCC(v.key)
        input.keyInfo.dataSize = UInt32(v.bytes.count)
        input.data8 = 6
        withUnsafeMutableBytes(of: &input.bytes) { buf in
            for (i, b) in v.bytes.prefix(32).enumerated() { buf[i] = b }
        }
        return call(&input) != nil
    }

    /// All key names (used once to discover temperature keys).
    public func allKeys() -> [String] {
        let n = Int(value("#KEY") ?? 0)
        var keys: [String] = []
        lock.lock(); defer { lock.unlock() }
        for i in 0..<n {
            var input = SMCKeyData(); input.data8 = 8; input.data32 = UInt32(i)
            if let out = call(&input) { keys.append(fourCCString(out.key)) }
        }
        return keys
    }

    // MARK: Fans (needs root)

    public var fanCount: Int { Int(value("FNum") ?? 0) }

    private func modeKey(_ id: Int) -> String { read("F\(id)md") != nil ? "F\(id)md" : "F\(id)Md" }

    private func writeRetry(_ v: SMCValue, attempts: Int, delay: UInt32 = 50_000) -> Bool {
        for _ in 0..<attempts { if write(v) { return true }; usleep(delay) }
        return false
    }

    /// Put a fan in manual mode. On M1–M4 the SMC test mode (Ftst) must be on first.
    private func unlock(_ id: Int) -> Bool {
        guard var mode = read(modeKey(id)) else { return false }
        if mode.bytes[0] == 1 { return true }
        mode.bytes[0] = 1
        if write(mode) { return true }
        guard var ftst = read("Ftst") else { return false }
        if ftst.bytes[0] != 1 {
            ftst.bytes[0] = 1
            guard writeRetry(ftst, attempts: 100) else { return false }
            usleep(3_000_000)   // let thermalmonitord hand over control
        }
        return writeRetry(mode, attempts: 300, delay: 100_000)
    }

    @discardableResult
    public func setFan(_ id: Int, rpm: Int) -> Bool {
        guard unlock(id), var target = read("F\(id)Tg") else { return false }
        switch target.type {
        case "flt ": withUnsafeBytes(of: Float(rpm).bitPattern.littleEndian) { target.bytes = Array($0) }
        case "fpe2": let v = UInt16(rpm << 2); target.bytes = [UInt8(v >> 8), UInt8(v & 0xff)]
        default: return false
        }
        return writeRetry(target, attempts: 10)
    }

    /// Give fans back to macOS.
    public func setAuto(_ ids: [Int]) {
        for id in ids {
            if var mode = read(modeKey(id)), mode.bytes[0] != 0 { mode.bytes[0] = 0; _ = writeRetry(mode, attempts: 10) }
        }
        if var ftst = read("Ftst"), ftst.bytes.first == 1,
           (0..<fanCount).allSatisfy({ read(modeKey($0))?.bytes.first == 0 }) {
            ftst.bytes[0] = 0
            _ = writeRetry(ftst, attempts: 10)
        }
    }
}

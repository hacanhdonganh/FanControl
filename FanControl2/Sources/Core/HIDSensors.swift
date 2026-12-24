import Foundation
import IOKit.hid

// Apple Silicon temperature sensors exposed through the (private) IOHIDEventSystem API.
// Same approach Stats uses: match page 0xff00 / usage 5, read temperature events (type 15).
@_silgen_name("IOHIDEventSystemClientCreate")
private func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventSystemClientSetMatching")
private func IOHIDEventSystemClientSetMatching(_ client: AnyObject, _ match: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func IOHIDEventSystemClientCopyServices(_ client: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func IOHIDServiceClientCopyProperty(_ service: AnyObject, _ key: CFString) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDServiceClientCopyEvent")
private func IOHIDServiceClientCopyEvent(_ service: AnyObject, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetFloatValue")
private func IOHIDEventGetFloatValue(_ event: AnyObject, _ field: Int32) -> Double

final class HIDSensors {
    private let client: AnyObject?
    private var services: [(name: String, service: AnyObject)] = []

    init() {
        client = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue()
        guard let client else { return }
        _ = IOHIDEventSystemClientSetMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        // Names never change: read them once instead of on every poll.
        services = ((IOHIDEventSystemClientCopyServices(client)?.takeRetainedValue() as? [AnyObject]) ?? []).compactMap { s in
            (IOHIDServiceClientCopyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String).map { ($0, s) }
        }
    }

    /// Product names of every temperature service on this Mac.
    var names: [String] { services.map(\.name) }

    /// Product name -> °C. Several sensors can share a name; they are averaged.
    func read() -> [String: Double] {
        var sums: [String: (Double, Int)] = [:]
        for (name, s) in services {
            guard let ev = IOHIDServiceClientCopyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }
            let v = IOHIDEventGetFloatValue(ev, 15 << 16)
            guard v > 0, v < 150 else { continue }
            let cur = sums[name] ?? (0, 0)
            sums[name] = (cur.0 + v, cur.1 + 1)
        }
        return sums.mapValues { $0.0 / Double($0.1) }
    }
}

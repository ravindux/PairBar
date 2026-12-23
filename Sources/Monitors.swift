import AppKit
import IOKit

/// DDC/CI messages for brightness. This file knows no other setting on purpose.
enum DDC {
    static let brightness: UInt8 = 0x10

    /// Length, content and checksum, as sent to address 0x37 with data address 0x51.
    static func packet(_ data: [UInt8]) -> [UInt8] {
        let body = [0x80 | UInt8(data.count + 1), UInt8(data.count)] + data
        let seed: UInt8 = data.count == 1 ? 0x6E : 0x6E ^ 0x51
        return body + [body.reduce(seed, ^)]
    }

    static let readRequest = packet([brightness])

    static func writeRequest(_ value: Int, max: Int) -> [UInt8] {
        let value = Swift.min(Swift.max(value, 0), max)
        return packet([brightness, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    /// nil unless it is an intact answer about brightness.
    static func parse(_ r: [UInt8]) -> (current: Int, max: Int)? {
        guard r.count == 11, r[2] == 0x02, r[3] == 0, r[4] == brightness,
              r[0..<10].reduce(0x50, ^) == r[10] else { return nil }
        let max = Int(r[6]) << 8 | Int(r[7]), current = Int(r[8]) << 8 | Int(r[9])
        return max > 0 ? (Swift.min(current, max), max) : nil
    }
}

/// Private macOS calls, looked up while running. If one is missing, the feature stays hidden.
private struct DisplayCalls {
    typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias Info = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    let create: Create, read: Transfer, write: Transfer, info: Info

    static let shared: DisplayCalls? = {
        func find<T>(_ name: String, in framework: String, as type: T.Type) -> T? {
            guard let library = dlopen("/System/Library/Frameworks/\(framework).framework/\(framework)", RTLD_LAZY),
                  let symbol = dlsym(library, name) else { return nil }
            return unsafeBitCast(symbol, to: type)
        }
        guard let create = find("IOAVServiceCreateWithService", in: "IOKit", as: Create.self),
              let read = find("IOAVServiceReadI2C", in: "IOKit", as: Transfer.self),
              let write = find("IOAVServiceWriteI2C", in: "IOKit", as: Transfer.self),
              let info = find("CoreDisplay_DisplayCreateInfoDictionary", in: "CoreDisplay", as: Info.self)
        else { return nil }
        return DisplayCalls(create: create, read: read, write: write, info: info)
    }()
}

/// What identifies a monitor. Kept in memory only.
struct MonitorIdentity: Equatable {
    var path: String?
    var vendor, product, serial: Int?
}

/// Index of the one connection that belongs to each display, or nil if that isn't certain.
func matchMonitors(_ displays: [MonitorIdentity], to connections: [MonitorIdentity]) -> [Int?] {
    let found = displays.map { d -> Int? in
        let samePath = connections.indices.filter { d.path != nil && connections[$0].path == d.path }
        if !samePath.isEmpty { return samePath.count == 1 ? samePath[0] : nil }
        let same = connections.indices.filter {
            let c = connections[$0]
            return d.vendor != nil && d.product != nil && c.vendor == d.vendor && c.product == d.product && c.serial == d.serial
        }
        return same.count == 1 ? same[0] : nil
    }
    return found.map { i in i != nil && found.filter { $0 == i }.count == 1 ? i : nil }
}

/// A monitor that answered.
struct Monitor {
    struct Label: Equatable {
        var id: CGDirectDisplayID
        var name: String
    }

    var label: Label
    var current: Int
    var max: Int
    fileprivate var service: CFTypeRef

    var percent: Int { Monitor.percent(current, of: max) }

    static func percent(_ value: Int, of max: Int) -> Int { Int((Double(value) * 100 / Double(max)).rounded()) }
    static func value(_ percent: Int, of max: Int) -> Int { Int((Double(percent) * Double(max) / 100).rounded()) }

    /// Sent twice, because some monitors answer "no data" to a single message.
    private static func send(_ message: [UInt8], to service: CFTypeRef, _ calls: DisplayCalls) -> Bool {
        var worked = false
        for _ in 0..<2 {
            var message = message
            if calls.write(service, 0x37, 0x51, &message, UInt32(message.count)) == kIOReturnSuccess { worked = true }
            usleep(10_000)
        }
        return worked
    }

    /// Blocks for up to half a second.
    fileprivate static func read(_ service: CFTypeRef) -> (current: Int, max: Int)? {
        guard let calls = DisplayCalls.shared else { return nil }
        for _ in 0..<4 {
            if send(DDC.readRequest, to: service, calls) {
                usleep(50_000)
                var reply = [UInt8](repeating: 0, count: 11)
                if calls.read(service, 0x37, 0, &reply, UInt32(reply.count)) == kIOReturnSuccess,
                   let answer = DDC.parse(reply) { return answer }
            }
            usleep(40_000)
        }
        return nil
    }

    /// The current value. Blocks like `read`.
    func readAgain() -> Int? { Monitor.read(service)?.current }

    func write(_ value: Int) -> Bool {
        guard let calls = DisplayCalls.shared else { return false }
        for _ in 0..<3 {
            if Monitor.send(DDC.writeRequest(value, max: max), to: service, calls) { return true }
            usleep(20_000)
        }
        return false
    }

    /// External displays with their names. Main thread only.
    static func connected() -> [Label] {
        var labels: [Label] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID, !screen.isBuiltIn else { continue }
            let same = labels.filter { $0.name == screen.localizedName || $0.name.hasPrefix(screen.localizedName + " (") }.count
            labels.append(Label(id: id, name: screen.localizedName + (same > 0 ? " (\(same + 1))" : "")))
        }
        return labels
    }

    /// Reads every monitor that can be told apart and answers. Never writes a setting.
    static func scan(_ labels: [Label]) -> [Monitor] {
        guard let calls = DisplayCalls.shared, !labels.isEmpty else { return [] }
        let connections = Monitor.connections(calls)
        let displays = labels.map { label -> MonitorIdentity in
            let info = calls.info(label.id)?.takeRetainedValue() as? [String: Any] ?? [:]
            return MonitorIdentity(path: info["IODisplayLocation"] as? String, vendor: info["DisplayVendorID"] as? Int,
                                   product: info["DisplayProductID"] as? Int, serial: info["DisplaySerialNumber"] as? Int)
        }
        return zip(labels, matchMonitors(displays, to: connections.map { $0.identity })).compactMap { label, index in
            guard let index, let answer = read(connections[index].service) else { return nil }
            return Monitor(label: label, current: answer.current, max: answer.max, service: connections[index].service)
        }
    }

    /// Each display output is followed in the registry by the link to its monitor.
    private static func connections(_ calls: DisplayCalls) -> [(identity: MonitorIdentity, service: CFTypeRef)] {
        var iterator = io_iterator_t()
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                       &iterator) == kIOReturnSuccess else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [(MonitorIdentity, CFTypeRef)] = []
        var output: MonitorIdentity?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            var buffer = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(entry, &buffer) == kIOReturnSuccess else { continue }
            let name = String(cString: buffer)
            if name == "AppleCLCD2" || name == "IOMobileFramebufferShim" {
                let product = (property("DisplayAttributes") as? [String: Any])?["ProductAttributes"] as? [String: Any]
                output = MonitorIdentity(path: IORegistryEntryCopyPath(entry, kIOServicePlane)?.takeRetainedValue() as String?,
                                         vendor: product?["LegacyManufacturerID"] as? Int,
                                         product: product?["ProductID"] as? Int, serial: product?["SerialNumber"] as? Int)
            } else if name == "DCPAVServiceProxy", let identity = output {
                output = nil
                if property("Location") as? String == "External",
                   let service = calls.create(kCFAllocatorDefault, entry)?.takeRetainedValue() { found.append((identity, service)) }
            }
        }
        return found
    }
}

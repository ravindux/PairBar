import Foundation
import IOKit.hid

struct Reading: Codable, Equatable {
    var id: String          // dongle location + slot on the dongle
    var name: String
    var isKeyboard: Bool
    var percent: Int?       // nil when the device only reports a rough level
    var level: String       // "full", "good", "low", "critical" or ""
    var state: String       // "charging", "fully charged" or ""
    var date: Date
    // Where the device keeps the features that send events.
    var batteryIndex: UInt8?
    var buttonIndex: UInt8?
    var wirelessIndex: UInt8?
    var controls: Controls? // nil when the device fell silent
}

/// Settings read from a device. A nil field means the device doesn't have it.
struct Controls: Codable, Equatable {
    var dpi: Int?
    var dpiChoices: [Int]?
    var wheel: WheelMode?
    var reversed: Bool?
    var backlight: Backlight?
    var backlightChoices: [Backlight]?
    var mediaKeys: Bool?    // true: media keys without Fn. false: standard F1-F12.
    var computers: [Computer]?
    var buttons: [Button]?  // only those that can be given an action
    var brightnessKeys: [Button]?
}

enum WheelMode: String, Codable { case auto, ratchet, free }

enum Backlight: Codable, Equatable {
    case off, automatic
    case level(Int)
    case temporary(Int)     // set from the keyboard's own keys
}

struct Computer: Codable, Equatable {
    var slot: UInt8
    var name: String
    var current: Bool
}

enum Change {
    case dpi(Int), wheel(WheelMode), reversed(Bool), backlight(Backlight), mediaKeys(Bool), computer(UInt8)
    case button(UInt16, diverted: Bool)
}

enum ScanResult {
    case noReceiver
    case openFailed(IOReturn)
    case ok([Reading])      // devices that answered just now
}

let receiverKinds: [Int: String] = [0xC548: "Bolt", 0xC52B: "Unifying", 0xC532: "Unifying"]

/// The report with its ID in front, whether or not macOS included it.
func reportBytes(_ id: UInt32, _ report: UnsafeMutablePointer<UInt8>, _ length: CFIndex) -> [UInt8] {
    let bytes = Array(UnsafeBufferPointer(start: report, count: length))
    let id = UInt8(truncatingIfNeeded: id)
    return bytes.first == id ? bytes : [id] + bytes
}

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
}

/// One Logitech USB receiver, open for the length of a scan.
///
/// Talks HID++ 2.0. `apply` writes the settings listed in `Change`; everything
/// else is a getter. Nothing in this file pairs, unpairs or touches firmware.
private final class Receiver {
    enum Reply {
        case data([UInt8])
        case error(UInt8)
        case timeout
    }

    private static let shortReport: UInt8 = 0x10   // 7 bytes
    private static let longReport: UInt8 = 0x11    // 20 bytes
    private static let mode = CFRunLoopMode.defaultMode!

    private let device: IOHIDDevice
    private let verbose: Bool
    private let bufferSize = 64
    private let buffer: UnsafeMutablePointer<UInt8>
    private var inbox: [[UInt8]] = []
    private var softwareID: UInt8 = 0x0A
    private var silent = false   // a request timed out, so don't wait for the rest

    init(_ device: IOHIDDevice, verbose: Bool) {
        self.device = device
        self.verbose = verbose
        buffer = .allocate(capacity: bufferSize)
        buffer.initialize(repeating: 0, count: bufferSize)
    }

    deinit { buffer.deallocate() }

    /// Shared (non-exclusive) open, so Logi Options+ can keep running.
    func open() -> IOReturn {
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else { return result }
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), Self.mode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferSize, { context, _, _, _, reportID, report, length in
            guard let context else { return }
            let receiver = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
            receiver.inbox.append(reportBytes(reportID, report, length))
        }, Unmanaged.passUnretained(self).toOpaque())
        return result
    }

    func close() {
        IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferSize, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), Self.mode.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Sends one request and waits for the reply carrying the same slot,
    /// feature index, function and software ID.
    func request(slot: UInt8, feature: UInt8, function: UInt8, _ params: [UInt8] = [],
                 timeout: TimeInterval = 2) -> Reply {
        // Rotating the software ID keeps a late reply from matching a new request.
        softwareID = softwareID == 0x0F ? 0x0A : softwareID + 1
        let call = function << 4 | softwareID
        let long = params.count > 3
        var message = [long ? Self.longReport : Self.shortReport, slot, feature, call] + params.prefix(16)
        message += Array(repeating: 0, count: (long ? 20 : 7) - message.count)

        inbox.removeAll()
        if verbose { print("  > \(hex(message))") }
        let sent = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(message[0]),
                                        message, message.count)
        guard sent == kIOReturnSuccess else {
            if verbose { print("  ! send failed: \(String(format: "%08x", UInt32(bitPattern: sent)))") }
            return .timeout
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            CFRunLoopRunInMode(Self.mode, 0.05, true)
            while !inbox.isEmpty {
                let r = inbox.removeFirst()
                guard r.count >= 7, r[1] == slot else { continue }
                // Software ID 0 means an event, such as a key press. Those are never printed.
                if verbose, r[3] & 0x0F != 0 || r[2] == 0x8F || r[2] == 0xFF { print("  < \(hex(r))") }
                if r[2] == feature, r[3] == call { return .data(Array(r[4...])) }
                // 0x8F: error from the dongle. 0xFF: error from the device.
                if r[2] == 0x8F || r[2] == 0xFF, r[3] == feature, r[4] == call { return .error(r[5]) }
            }
        }
        return .timeout
    }

    private func call(_ slot: UInt8, _ feature: UInt8, _ function: UInt8, _ params: [UInt8] = []) -> [UInt8]? {
        guard !silent else { return nil }
        switch request(slot: slot, feature: feature, function: function, params) {
        case .data(let d): return d
        case .error: return nil
        case .timeout:
            silent = true
            return nil
        }
    }

    /// Empty slots and sleeping devices give an error or no reply.
    private func ping(_ slot: UInt8) -> Bool {
        silent = false
        guard let version = call(slot, 0, 1, [0, 0, 0x5A]) else { return false }
        return version[0] >= 2
    }

    /// Asks the root feature where a feature lives on this device.
    private func index(of feature: UInt16, slot: UInt8) -> UInt8? {
        guard let d = call(slot, 0, 0, [UInt8(feature >> 8), UInt8(feature & 0xFF)]), d[0] != 0 else { return nil }
        return d[0]
    }

    func read(slot: UInt8, id: String) -> Reading? {
        guard ping(slot) else { return nil }

        var name = "Logitech device"
        var isKeyboard = false
        if let feature = index(of: 0x0005, slot: slot) {   // DEVICE_NAME
            if let length = call(slot, feature, 0)?.first.map(Int.init), length > 0 {
                var bytes: [UInt8] = []
                while bytes.count < length,
                      let part = call(slot, feature, 1, [UInt8(bytes.count)]), !part.isEmpty {
                    bytes += part.prefix(length - bytes.count)
                }
                let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                if !text.isEmpty { name = text }
            }
            isKeyboard = call(slot, feature, 2)?.first == 0
        }

        var reading = Reading(id: id, name: name, isKeyboard: isKeyboard, percent: nil,
                              level: "", state: "", date: Date())

        if let feature = index(of: 0x1004, slot: slot), let d = call(slot, feature, 1) {   // UNIFIED_BATTERY
            reading.batteryIndex = feature
            reading.percent = d[0] > 0 ? Int(d[0]) : nil
            reading.level = [8: "full", 4: "good", 2: "low", 1: "critical"][d[1]] ?? ""
            reading.state = [1: "charging", 2: "charging", 3: "fully charged"][d[2]] ?? ""
        } else if let feature = index(of: 0x1000, slot: slot), let d = call(slot, feature, 0) {   // BATTERY_STATUS
            reading.batteryIndex = feature
            // This older feature reports 0 while charging, when the level is unknown.
            reading.percent = d[0] > 0 ? Int(d[0]) : nil
            reading.state = [1: "charging", 2: "charging", 3: "fully charged", 4: "charging"][d[2]] ?? ""
        } else {
            return nil
        }
        reading.wirelessIndex = index(of: 0x1D4B, slot: slot)   // WIRELESS_DEVICE_STATUS
        var controls = controls(slot)
        if let feature = index(of: 0x1B04, slot: slot) {   // REPROG_CONTROLS_V4
            reading.buttonIndex = feature
            let offered = allButtons(slot, feature)?
                .filter { isKeyboard ? BrightnessKey.canOffer($0.id, flags: $0.flags) : Button.canOffer($0.id, flags: $0.flags) }
                .compactMap { b in isDiverted(slot, feature, b.id).map { Button(id: b.id, diverted: $0) } }
            if isKeyboard { controls.brightnessKeys = offered } else { controls.buttons = offered }
        }
        reading.controls = silent ? nil : controls
        return reading
    }

    private func controls(_ slot: UInt8) -> Controls {
        var c = Controls()
        if let f = index(of: 0x2201, slot: slot), let dpi = dpi(slot, f) {
            c.dpi = dpi
            let supported = dpiValues(slot, f)
            let presets = [800, 1000, 1200, 1600, 2000, 2400, 3200, 4000].filter(supported.contains)
            c.dpiChoices = Set(presets + [dpi]).sorted()
        }
        if let f = index(of: 0x2110, slot: slot) { c.wheel = wheel(slot, f) }
        if let f = index(of: 0x2121, slot: slot), let info = call(slot, f, 0), info[1] & 0x08 != 0 {
            c.reversed = call(slot, f, 1).map { $0[0] & 0x04 != 0 }
        }
        if let f = index(of: 0x1982, slot: slot), let d = call(slot, f, 0) {
            c.backlight = backlight(slot, f)
            var choices: [Backlight] = [.off]
            if d[2] & 0x08 != 0 { choices.append(.automatic) }
            if d[2] & 0x20 != 0, let info = call(slot, f, 2), info[0] > 1 {
                choices += (1..<Int(info[0])).map { .level($0) }
            }
            c.backlightChoices = choices
        }
        if let f = index(of: 0x40A3, slot: slot), let host = currentHost(slot) {
            c.mediaKeys = call(slot, f, 0, [host]).map { $0[1] != 0 }
        }
        c.computers = computers(slot)
        return c
    }

    private func dpi(_ slot: UInt8, _ f: UInt8) -> Int? {
        guard let d = call(slot, f, 2, [0]) else { return nil }
        let current = Int(d[1]) << 8 | Int(d[2])
        return current != 0 ? current : Int(d[3]) << 8 | Int(d[4])
    }

    private func dpiValues(_ slot: UInt8, _ f: UInt8) -> [Int] {
        guard let d = call(slot, f, 1, [0]) else { return [] }
        var values: [Int] = []
        var step = 0
        for i in stride(from: 1, to: d.count - 1, by: 2) {
            let value = Int(d[i]) << 8 | Int(d[i + 1])
            if value == 0 { break }
            if value >> 13 == 7 {   // a step between its neighbours
                step = value & 0x1FFF
            } else if step > 0, let last = values.last {
                values += stride(from: last + step, through: value, by: step)
                step = 0
            } else {
                values.append(value)
            }
        }
        return values
    }

    private func wheel(_ slot: UInt8, _ f: UInt8) -> WheelMode? {
        guard let d = call(slot, f, 0) else { return nil }
        return d[0] == 1 ? .free : d[1] >= 50 ? .ratchet : .auto
    }

    private func backlight(_ slot: UInt8, _ f: UInt8) -> Backlight? {
        guard let d = call(slot, f, 0) else { return nil }
        if d[0] == 0 { return .off }
        switch d[1] >> 3 & 3 {
        case 1: return .automatic
        case 2: return call(slot, f, 2).map { .temporary(Int($0[1])) }
        case 3: return .level(Int(d[5]))
        default: return nil
        }
    }

    private func currentHost(_ slot: UInt8) -> UInt8? {
        index(of: 0x1814, slot: slot).flatMap { call(slot, $0, 0) }?[1]
    }

    /// Only the computers this device is paired with.
    private func computers(_ slot: UInt8) -> [Computer]? {
        guard let change = index(of: 0x1814, slot: slot), let hosts = call(slot, change, 0),
              let info = index(of: 0x1815, slot: slot) else { return nil }
        var found: [Computer] = []
        for h in 0..<hosts[0] {
            guard let d = call(slot, info, 1, [h]), d[1] == 1 else { continue }
            let length = Int(d[4])
            var bytes: [UInt8] = []
            while bytes.count < length, let part = call(slot, info, 3, [h, UInt8(bytes.count)]) {
                bytes += part.dropFirst(2).prefix(length - bytes.count)
            }
            let name = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            found.append(Computer(slot: h, name: name.isEmpty ? "Computer \(h + 1)" : name, current: h == hosts[1]))
        }
        return found
    }

    private func allButtons(_ slot: UInt8, _ f: UInt8) -> [(id: UInt16, flags: UInt8)]? {
        guard let count = call(slot, f, 0)?.first else { return nil }
        return (0..<count).compactMap { i in
            call(slot, f, 1, [i]).map { (UInt16($0[0]) << 8 | UInt16($0[1]), $0[4]) }
        }
    }

    private func isDiverted(_ slot: UInt8, _ f: UInt8, _ button: UInt16) -> Bool? {
        call(slot, f, 2, [UInt8(button >> 8), UInt8(button & 0xFF)]).map { $0[2] & 0x01 != 0 }
    }

    /// Every button with its flags and state, for `--buttons`.
    func describeButtons(slot: UInt8) -> [String]? {
        guard ping(slot), let f = index(of: 0x1B04, slot: slot), let all = allButtons(slot, f) else { return nil }
        return all.map { id, flags in
            let state = call(slot, f, 2, [UInt8(id >> 8), UInt8(id & 0xFF)])
            let raw = state.map { $0[2...4].map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "no answer"
            let use = Button.canOffer(id, flags: flags) ? "can be changed" : "left alone"
            return "\(String(format: "%04x", id)) \(Button.name(id)): \(use), "
                + "\(state.map { $0[2] & 0x01 != 0 } ?? false ? "diverted" : "not diverted") "
                + "(flags \(String(format: "%02x", flags)), state \(raw))"
        }
    }

    /// Writes one setting and reads it back. Returns what went wrong, or nil.
    func apply(_ change: Change, slot: UInt8) -> String? {
        guard ping(slot) else { return "The device didn't answer. Press a key or move the mouse, then try again." }
        let ok: Bool
        switch change {
        case .dpi(let value):
            guard let f = index(of: 0x2201, slot: slot), dpiValues(slot, f).contains(value) else {
                return "The device doesn't support \(value) DPI."
            }
            _ = call(slot, f, 3, [0, UInt8(value >> 8), UInt8(value & 0xFF)])
            ok = dpi(slot, f) == value
        case .wheel(let mode):
            guard let f = index(of: 0x2110, slot: slot), let d = call(slot, f, 0) else { return Self.missing }
            // A zero byte leaves that value unchanged.
            _ = call(slot, f, 1, mode == .free ? [1, 0, 0] : [2, mode == .ratchet ? 0xFF : d[2], 0])
            ok = wheel(slot, f) == mode
        case .reversed(let on):
            guard let f = index(of: 0x2121, slot: slot), let d = call(slot, f, 1) else { return Self.missing }
            let wanted = on ? d[0] | 0x04 : d[0] & ~0x04
            _ = call(slot, f, 2, [wanted])
            ok = call(slot, f, 1)?[0] == wanted
        case .backlight(let wanted):
            guard let f = index(of: 0x1982, slot: slot), let d = call(slot, f, 0) else { return Self.missing }
            var enabled: UInt8 = 1, mode = d[1] >> 3 & 3, level: UInt8 = 0
            switch wanted {
            case .off:
                enabled = 0
                if mode == 3 { level = d[5] }
            case .automatic: mode = 1
            case .level(let n):
                guard let info = call(slot, f, 2), n >= 1, n < Int(info[0]) else {
                    return "The keyboard doesn't have backlight level \(n)."
                }
                mode = 3
                level = UInt8(n)
            case .temporary: return Self.missing
            }
            _ = call(slot, f, 1, [enabled, d[1] & 7 | mode << 3, 0xFF, level] + d[6..<12])
            ok = backlight(slot, f) == wanted
        case .mediaKeys(let on):
            guard let f = index(of: 0x40A3, slot: slot), let host = currentHost(slot) else { return Self.missing }
            _ = call(slot, f, 1, [host, on ? 1 : 0])
            ok = call(slot, f, 0, [host]).map { $0[1] != 0 } == on
        case .button(let id, let on):
            // Checked here again, so that no caller can ever take over typing or the main mouse buttons.
            guard let kind = index(of: 0x0005, slot: slot).flatMap({ call(slot, $0, 2) })?.first,
                  kind == 0 ? BrightnessKey.all.contains(id) : id != Button.left && id != Button.right,
                  let f = index(of: 0x1B04, slot: slot) else { return Self.missing }
            // 1 is the new value, 2 says to change it. Only until the mouse is turned off; zeros keep the rest.
            _ = call(slot, f, 3, [UInt8(id >> 8), UInt8(id & 0xFF), on ? 3 : 2, 0, 0])
            ok = isDiverted(slot, f, id) == on
        case .computer(let host):
            guard let f = index(of: 0x1814, slot: slot) else { return Self.missing }
            // The device leaves at once, so silence means it worked.
            if case .error = request(slot: slot, feature: f, function: 1, [host], timeout: 0.3) { ok = false } else { ok = true }
        }
        return ok ? nil : "The device didn't keep the new setting."
    }

    private static let missing = "The device doesn't support this setting."
}

/// Opens each Bolt or Unifying dongle in turn. Returns nil if at least one opened.
private func eachReceiver(verbose: Bool, _ body: (Receiver, Int) -> Void) -> ScanResult? {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    // Match the dongle's vendor-defined interface only, never its keyboard or mouse interfaces.
    IOHIDManagerSetDeviceMatching(manager, [
        kIOHIDVendorIDKey: 0x046D,
        kIOHIDDeviceUsagePageKey: 0xFF00,
    ] as CFDictionary)
    let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []

    var failure: IOReturn?
    var opened = false
    for device in devices {
        func number(_ key: String) -> Int { IOHIDDeviceGetProperty(device, key as CFString) as? Int ?? 0 }
        guard let kind = receiverKinds[number(kIOHIDProductIDKey)] else { continue }
        let location = number(kIOHIDLocationIDKey)
        if verbose { print("\(kind) dongle at \(String(location, radix: 16))") }

        let receiver = Receiver(device, verbose: verbose)
        let result = receiver.open()
        guard result == kIOReturnSuccess else {
            failure = result
            continue
        }
        opened = true
        defer { receiver.close() }
        body(receiver, location)
    }
    if opened { return nil }
    return failure.map { .openFailed($0) } ?? .noReceiver
}

/// Reads every device paired to the dongles.
/// Blocks for up to a few seconds, so call it off the main thread.
func scan(verbose: Bool = false) -> ScanResult {
    var readings: [Reading] = []
    let problem = eachReceiver(verbose: verbose) { receiver, location in
        for slot in UInt8(1)...6 {
            if let reading = receiver.read(slot: slot, id: "\(location)-\(slot)") { readings.append(reading) }
        }
    }
    return problem ?? .ok(readings.sorted { $0.id < $1.id })
}

/// The buttons of every mouse that answers, as text.
func describeButtons(verbose: Bool) -> (problem: ScanResult?, mice: [(name: String, lines: [String])]) {
    var mice: [(String, [String])] = []
    let problem = eachReceiver(verbose: verbose) { receiver, location in
        for slot in UInt8(1)...6 {
            guard let r = receiver.read(slot: slot, id: "\(location)-\(slot)"), !r.isKeyboard,
                  let lines = receiver.describeButtons(slot: slot) else { continue }
            mice.append((r.name, lines))
        }
    }
    return (problem, mice)
}

/// Changes one setting on the device with this reading ID. Returns what went wrong, or nil.
func apply(_ change: Change, to id: String, verbose: Bool = false) -> String? {
    var result: String? = "The dongle wasn't found, or macOS blocked access to it."
    _ = eachReceiver(verbose: verbose) { receiver, location in
        for slot in UInt8(1)...6 where id == "\(location)-\(slot)" {
            result = receiver.apply(change, slot: slot)
        }
    }
    return result
}

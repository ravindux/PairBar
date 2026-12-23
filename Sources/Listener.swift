import Foundation
import IOKit.hid

/// Where one device keeps the features that send events.
struct Indexes {
    var battery, buttons, wireless: UInt8?
    var isKeyboard = false
}

enum Event: Equatable {
    case changed                    // a battery or a connection changed
    case pressed(String, UInt16)    // reading ID and button
    case released(String, UInt16)
}

/// Turns raw reports into events. Remembers which buttons are held, so each press counts once.
struct Events {
    /// By reading ID.
    var indexes: [String: Indexes] = [:]
    private var held: [String: Set<UInt16>] = [:]

    mutating func handle(_ r: [UInt8], location: Int) -> [Event] {
        guard r.count >= 7 else { return [] }
        let id = "\(location)-\(r[1])"
        if r[0] == 0x10, r[2] == 0x41 {   // a device connected or disconnected
            return letGo(id) + [.changed]
        }
        // Events carry software ID 0. Replies, ours included, carry the ID of the request.
        guard r[3] & 0x0F == 0, let known = indexes[id] else { return [] }
        if r[2] == known.battery { return [.changed] }
        guard r[3] == 0 else { return [] }
        if r[2] == known.wireless {   // the mouse restarted and forgot its diverted buttons
            return letGo(id) + [.changed]
        }
        guard r[2] == known.buttons, r[0] == 0x11, r.count >= 12 else { return [] }
        // Up to four buttons held now, padded with zeros. From a keyboard, anything but the
        // brightness keys is dropped at once, even if another app diverted it.
        let now = stride(from: 4, to: 12, by: 2).map { UInt16(r[$0]) << 8 | UInt16(r[$0 + 1]) }.filter { $0 != 0 && (!known.isKeyboard || BrightnessKey.all.contains($0)) }
        let before = held[id] ?? []
        held[id] = Set(now)
        return before.subtracting(now).sorted().map { .released(id, $0) }
            + now.filter { !before.contains($0) }.map { .pressed(id, $0) }
    }

    private mutating func letGo(_ id: String) -> [Event] {
        (held.removeValue(forKey: id) ?? []).sorted().map { .released(id, $0) }
    }
}

/// Listens to the dongles, for diverted buttons and so a cable going in or out shows up without polling.
/// Never sends anything. Main thread only.
final class Listener {
    var events = Events()
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private let handle: (Event) -> Void

    init(handle: @escaping (Event) -> Void) { self.handle = handle }

    /// The manager also picks up dongles that are plugged in later.
    func start() {
        IOHIDManagerSetDeviceMatchingMultiple(manager, receiverKinds.keys.map {
            [kIOHIDVendorIDKey: 0x046D, kIOHIDProductIDKey: $0, kIOHIDDeviceUsagePageKey: 0xFF00]
        } as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let plugged: IOHIDDeviceCallback = { context, _, _, _ in
            guard let context else { return }
            Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue().handle(.changed)
        }
        IOHIDManagerRegisterDeviceMatchingCallback(manager, plugged, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, plugged, context)
        IOHIDManagerRegisterInputReportCallback(manager, { context, _, sender, _, reportID, report, length in
            guard let context, let sender else { return }
            let listener = Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue()
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            let location = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int ?? 0
            listener.events.handle(reportBytes(reportID, report, length), location: location).forEach(listener.handle)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }
}

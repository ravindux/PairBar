import Foundation
import IOKit.hid

/// True for a report that means a battery or a connection changed.
/// `batteryIndexes` maps a reading ID to where that device keeps its battery feature.
func meansChange(_ r: [UInt8], location: Int, batteryIndexes: [String: UInt8]) -> Bool {
    guard r.count >= 7 else { return false }
    if r[0] == 0x10, r[2] == 0x41 { return true }   // a device connected or disconnected
    // Events carry software ID 0. Replies, ours included, carry the ID of the request.
    return r[3] & 0x0F == 0 && batteryIndexes["\(location)-\(r[1])"] == r[2]
}

/// Listens to the dongles, so a cable going in or out shows up without polling.
/// Never sends anything. Main thread only.
final class Listener {
    var batteryIndexes: [String: UInt8] = [:]
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private let changed: () -> Void

    init(changed: @escaping () -> Void) { self.changed = changed }

    /// The manager also picks up dongles that are plugged in later.
    func start() {
        IOHIDManagerSetDeviceMatchingMultiple(manager, receiverKinds.keys.map {
            [kIOHIDVendorIDKey: 0x046D, kIOHIDProductIDKey: $0, kIOHIDDeviceUsagePageKey: 0xFF00]
        } as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let plugged: IOHIDDeviceCallback = { context, _, _, _ in
            guard let context else { return }
            Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue().changed()
        }
        IOHIDManagerRegisterDeviceMatchingCallback(manager, plugged, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, plugged, context)
        IOHIDManagerRegisterInputReportCallback(manager, { context, _, sender, _, reportID, report, length in
            guard let context, let sender else { return }
            let listener = Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue()
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            let location = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int ?? 0
            if meansChange(reportBytes(reportID, report, length), location: location,
                           batteryIndexes: listener.batteryIndexes) { listener.changed() }
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }
}

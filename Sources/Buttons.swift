import AppKit
import Carbon.HIToolbox

/// One button that the mouse can hand over to this app instead of macOS.
struct Button: Codable, Equatable {
    var id: UInt16
    var diverted: Bool

    static let left: UInt16 = 0x50, right: UInt16 = 0x51

    /// Left and right are never offered, so the mouse always stays usable.
    static func canOffer(_ id: UInt16, flags: UInt8) -> Bool {
        id != left && id != right && flags & 0x80 == 0 && flags & 0x20 != 0   // not virtual, can be diverted
    }

    static func name(_ id: UInt16) -> String {
        [0x50: "Left Button", 0x51: "Right Button", 0x52: "Wheel Click", 0x53: "Back Button",
         0x56: "Forward Button", 0xC3: "Thumb Button", 0xC4: "Button Behind the Wheel"][id]
            ?? "Button \(String(id, radix: 16, uppercase: true))"
    }
}

enum Action: String, CaseIterable {
    case missionControl, appWindows, showDesktop, previousSpace, nextSpace, back, forward
    case middleClick, copy, paste, undo, playPause, mute, screenshot, nothing

    var title: String {
        switch self {
        case .missionControl: return "Mission Control"
        case .appWindows: return "App Windows"
        case .showDesktop: return "Show Desktop"
        case .previousSpace: return "Previous Space"
        case .nextSpace: return "Next Space"
        case .back: return "Back"
        case .forward: return "Forward"
        case .middleClick: return "Middle Click"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .undo: return "Undo"
        case .playPause: return "Play/Pause"
        case .mute: return "Mute"
        case .screenshot: return "Take Screenshot"
        case .nothing: return "Do Nothing"
        }
    }

    /// True for actions that send a key or a click.
    var needsPermission: Bool {
        ![.missionControl, .appWindows, .showDesktop, .screenshot, .nothing].contains(self)
    }

    func run() {
        guard !needsPermission || AXIsProcessTrusted() else { return NSSound.beep() }
        switch self {
        // The Mission Control app only passes a message to the Dock: 1 is Show Desktop, 2 is App Windows.
        case .missionControl: openMissionControl([])
        case .showDesktop: openMissionControl(["1"])
        case .appWindows: openMissionControl(["2"])
        case .previousSpace: pressSystemShortcut(79, key: kVK_LeftArrow)
        case .nextSpace: pressSystemShortcut(81, key: kVK_RightArrow)
        case .back: pressCommand("[", orClick: 3)
        case .forward: pressCommand("]", orClick: 4)
        case .middleClick: click(2)
        case .copy: pressCommand("c")
        case .paste: pressCommand("v")
        case .undo: pressCommand("z")
        case .playPause: pressMediaKey(16)
        case .mute: pressMediaKey(7)
        case .screenshot:
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app"))
        case .nothing: break
        }
    }
}

/// Opened as an app, because macOS kills its executable when another app runs it directly.
private func openMissionControl(_ arguments: [String]) {
    let options = NSWorkspace.OpenConfiguration()
    options.arguments = arguments
    options.createsNewApplicationInstance = true   // or the arguments could be dropped
    options.addsToRecentItems = false
    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                       configuration: options) { _, error in
        if error != nil { DispatchQueue.main.async { NSSound.beep() } }
    }
}

private func press(_ key: Int, _ flags: CGEventFlags) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

/// Presses a shortcut from System Settings > Keyboard, as set there. Beeps if it is off.
private func pressSystemShortcut(_ id: Int, key: Int) {
    let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                        "com.apple.symbolichotkeys" as CFString) as? [String: Any]
    let entry = all?["\(id)"] as? [String: Any]
    if entry?["enabled"] as? Bool == false { return NSSound.beep() }
    // Unless it was changed, only "enabled" is saved. Arrow keys always carry the Fn flag.
    let saved = (entry?["value"] as? [String: Any])?["parameters"] as? [Int] ?? []
    if saved.count == 3 {
        press(saved[1], CGEventFlags(rawValue: UInt64(saved[2])))
    } else {
        press(key, [.maskControl, .maskSecondaryFn])
    }
}

/// Finds the key by its character, because Z is not in the same place on every keyboard.
func keyCode(for character: String) -> Int? {
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    return data.withUnsafeBytes { bytes -> Int? in
        guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
        return (0..<128).first { key in
            var dead: UInt32 = 0, length = 0
            var text = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(key), UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8),
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                        &dead, text.count, &length, &text)
            return status == noErr && String(utf16CodeUnits: text, count: length) == character
        }
    }
}

private func pressCommand(_ character: String, orClick button: Int64? = nil) {
    if let key = keyCode(for: character) {
        press(key, .maskCommand)
    } else if let button {
        click(button)
    } else {
        NSSound.beep()
    }
}

private func click(_ button: Int64) {
    guard let place = CGEvent(source: nil)?.location else { return }
    for type in [CGEventType.otherMouseDown, .otherMouseUp] {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: .center)
        e?.setIntegerValueField(.mouseEventButtonNumber, value: button)
        e?.setIntegerValueField(.mouseEventClickState, value: 1)
        e?.post(tap: .cghidEventTap)
    }
}

private func pressMediaKey(_ key: Int) {
    for state in [0xA, 0xB] {   // down, up
        NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state << 8)),
                           timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                           data1: key << 16 | state << 8, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
    }
}

/// The saved actions, and which buttons this app has diverted.
///
/// Diverting is temporary: the mouse forgets it when it is turned off. It outlives
/// this app, though, so what we diverted is saved before the mouse is told.
final class ButtonMap {
    private let defaults: UserDefaults

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ mouse: String, _ button: UInt16) -> String { "\(mouse)/\(button)" }

    func action(_ mouse: String, _ button: UInt16) -> Action? {
        (defaults.dictionary(forKey: "buttonActions")?[key(mouse, button)] as? String).flatMap(Action.init)
    }

    /// nil means Default: the button works as if this app weren't there.
    func set(_ action: Action?, _ mouse: String, _ button: UInt16) {
        var all = defaults.dictionary(forKey: "buttonActions") ?? [:]
        all[key(mouse, button)] = action?.rawValue
        defaults.set(all, forKey: "buttonActions")
    }

    var usesPermission: Bool {
        (defaults.dictionary(forKey: "buttonActions") ?? [:]).values
            .contains { ($0 as? String).flatMap(Action.init)?.needsPermission == true }
    }

    // From here on: scan queue only.

    private func isOurs(_ key: String) -> Bool { (defaults.stringArray(forKey: "divertedButtons") ?? []).contains(key) }

    private func setOurs(_ key: String, _ on: Bool) {
        var all = Set(defaults.stringArray(forKey: "divertedButtons") ?? [])
        if on { all.insert(key) } else { all.remove(key) }
        defaults.set(all.sorted(), forKey: "divertedButtons")
    }

    /// Makes a device match the saved actions, given what was just read from it.
    /// Leaves alone what another app diverted. `divert` returns whether it worked.
    func sync(_ r: Reading, brightness: Bool = false, releaseAll: Bool = false, divert: (UInt16, Bool) -> Bool) -> Reading {
        var r = r
        sync(r.name, &r.controls, \.buttons, divert) { !releaseAll && action(r.name, $0) != nil }
        sync(r.name, &r.controls, \.brightnessKeys, divert) { _ in !releaseAll && brightness }
        return r
    }

    private func sync(_ name: String, _ controls: inout Controls?, _ list: WritableKeyPath<Controls, [Button]?>,
                      _ divert: (UInt16, Bool) -> Bool, wanted: (UInt16) -> Bool) {
        for (i, button) in (controls?[keyPath: list] ?? []).enumerated() {
            let key = key(name, button.id)
            if wanted(button.id) {
                guard !button.diverted else { continue }
                setOurs(key, true)
                if divert(button.id, true) { controls?[keyPath: list]?[i].diverted = true }
            } else if isOurs(key) {
                if !button.diverted {
                    setOurs(key, false)
                } else if divert(button.id, false) {
                    setOurs(key, false)
                    controls?[keyPath: list]?[i].diverted = false
                }
            }
        }
    }
}

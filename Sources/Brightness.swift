import AppKit

/// The keyboard's brightness keys. No other key is ever taken over.
enum BrightnessKey {
    static let down: UInt16 = 0xC7, up: UInt16 = 0xC8
    static let all: Set<UInt16> = [down, up]

    static func canOffer(_ id: UInt16, flags: UInt8) -> Bool { all.contains(id) && Button.canOffer(id, flags: flags) }
}

/// One of 16 steps up or down, landing on the same marks from any starting value.
func brightnessStep(from current: Int, max: Int, up: Bool) -> Int {
    let mark = (Double(current) * 16 / Double(max)).rounded() + (up ? 1 : -1)
    var value = Int((mark * Double(max) / 16).rounded())
    if value == current { value += up ? 1 : -1 }
    return Swift.min(Swift.max(value, 0), max)
}

/// Decides when a held key acts again. The first step is up to the caller.
struct Hold {
    static let delay = 0.4, interval = 0.125, limit = 5.0
    private(set) var key: UInt16?
    private var start = 0.0
    private var next = 0.0

    mutating func press(_ key: UInt16, at time: Double) {
        self.key = key
        start = time
        next = time + Self.delay
    }

    mutating func release(_ key: UInt16) { if self.key == key { self.key = nil } }

    mutating func tick(at time: Double) -> UInt16? {
        guard let key else { return nil }
        if time - start >= Self.limit {   // the release got lost
            self.key = nil
            return nil
        }
        guard time >= next else { return nil }
        next = time + Self.interval
        return key
    }
}

/// The Mac's own screen, through a private macOS call. If it is missing, the keys are left to macOS.
enum BuiltInScreen {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let calls: (get: Get, set: Set)? = {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let library = dlopen(path, RTLD_LAZY), let get = dlsym(library, "DisplayServicesGetBrightness"),
              let set = dlsym(library, "DisplayServicesSetBrightness") else { return nil }
        return (unsafeBitCast(get, to: Get.self), unsafeBitCast(set, to: Set.self))
    }()

    static func read(_ id: CGDirectDisplayID) -> Double? {
        var value: Float = 0
        guard let calls, calls.get(id, &value) == 0 else { return nil }
        return Double(value)
    }

    static func write(_ value: Double, _ id: CGDirectDisplayID) -> Bool { calls?.set(id, Float(value)) == 0 }

    /// Returns the new level from 0 to 1.
    static func step(_ id: CGDirectDisplayID, up: Bool) -> Double? {
        guard let old = read(id) else { return nil }
        let new = Double(brightnessStep(from: Int((old * 1600).rounded()), max: 1600, up: up)) / 1600
        return write(new, id) ? new : nil
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
    var isBuiltIn: Bool { displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false }
}

/// Turns key presses into brightness changes. Never changes anything by itself. Main thread only.
final class Brightness {
    /// Called when the keys should be taken over or given back.
    var changed: () -> Void = {}

    private let defaults = UserDefaults.standard
    private let queue = DispatchQueue(label: "monitors")   // slow monitors must not delay anything else
    private let indicator = Indicator()
    private var monitors: [Monitor] = []
    private var readAt: [CGDirectDisplayID: Date] = [:]
    private var steps: [CGDirectDisplayID: [Bool]] = [:]   // waiting for a fresh value
    private var unsent: [CGDirectDisplayID: Int] = [:]
    private var confirmed: [CGDirectDisplayID: Int] = [:]
    private var sending: Set<CGDirectDisplayID> = []
    private var scanning = false
    private var scannedAt = Date.distantPast
    private var failures = 0
    private var asleep = false
    private var soon: Timer?
    private var hold = Hold()
    private var ticker: Timer?

    var isOn: Bool {
        get { defaults.bool(forKey: "brightnessKeys") }
        set {
            defaults.set(newValue, forKey: "brightnessKeys")
            changed()
        }
    }

    var hasMonitor: Bool { !monitors.isEmpty }

    /// Once the keys are taken over, macOS doesn't see them, so its own screen must work through us.
    var canServeBuiltIn: Bool {
        NSScreen.screens.allSatisfy { !$0.isBuiltIn || $0.displayID.flatMap(BuiltInScreen.read) != nil }
    }

    var wantsKeys: Bool { isOn && !asleep && hasMonitor && canServeBuiltIn }

    func start() {
        CGDisplayRegisterReconfigurationCallback({ _, flags, context in
            guard let context, !flags.contains(.beginConfigurationFlag) else { return }
            let me = Unmanaged<Brightness>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { me.scanSoon(after: 2) }
        }, Unmanaged.passUnretained(self).toOpaque())
        scan()
    }

    func willSleep() {
        asleep = true
        hold = Hold()
    }

    func didWake() {
        asleep = false
        readAt = [:]
        changed()
        scanSoon(after: 3)
    }

    // MARK: Finding monitors

    func menuOpened() {
        if Date().timeIntervalSince(scannedAt) > 5 { scanSoon(after: 0) }
    }

    func scanSoon(after delay: Double) {
        failures = 0
        schedule(delay)
    }

    private func schedule(_ delay: Double) {
        soon?.invalidate()
        soon = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.scan() }
        RunLoop.main.add(soon!, forMode: .common)
    }

    /// Only reads. A monitor that was just connected or woken can take a while to answer.
    private func scan() {
        guard !scanning else { return schedule(1) }
        scanning = true
        scannedAt = Date()
        let labels = Monitor.connected()
        queue.async {
            let found = Monitor.scan(labels)
            DispatchQueue.main.async { self.finish(found, labels) }
        }
    }

    private func finish(_ found: [Monitor], _ labels: [Monitor.Label]) {
        scanning = false
        let had = hasMonitor
        let missing = labels.filter { label in !found.contains { $0.label == label } }
        failures = missing.isEmpty ? 0 : failures + 1
        // Keeps one that answered before until it has failed three times.
        let kept = failures < 3 ? monitors.filter { missing.contains($0.label) } : []
        monitors = found.map { new in
            let id = new.label.id
            // A key pressed meanwhile knows better.
            if unsent[id] != nil || sending.contains(id), let old = monitors.first(where: { $0.label.id == id }) { return old }
            readAt[id] = Date()
            confirmed[id] = new.current
            return new
        } + kept
        if !missing.isEmpty, failures < 3 { schedule(5) }
        if had != hasMonitor { changed() }
    }

    // MARK: Keys

    func pressed(_ key: UInt16) {
        hold.press(key, at: ProcessInfo.processInfo.systemUptime)
        step(up: key == BrightnessKey.up)
        guard ticker == nil else { return }
        let ticker = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] ticker in
            guard let self else { return ticker.invalidate() }
            if let key = self.hold.tick(at: ProcessInfo.processInfo.systemUptime) { self.step(up: key == BrightnessKey.up) }
            if self.hold.key == nil {
                ticker.invalidate()
                self.ticker = nil
            }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    func released(_ key: UInt16) { hold.release(key) }

    /// Changes the screen the pointer is on.
    private func step(up: Bool) {
        let place = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(place, $0.frame, false) }) ?? NSScreen.main,
              let id = screen.displayID else { return }
        if screen.isBuiltIn {
            return indicator.show(BuiltInScreen.step(id, up: up), on: screen)
        }
        if let monitor = monitors.first(where: { $0.label.id == id }) ?? (monitors.count == 1 ? monitors[0] : nil) {
            step(monitor, up: up)
        } else {
            indicator.show(nil, on: screen)
        }
    }

    private func screen(_ id: CGDirectDisplayID) -> NSScreen? { NSScreen.screens.first { $0.displayID == id } }

    private func step(_ monitor: Monitor, up: Bool) {
        let id = monitor.label.id
        if steps[id] != nil {   // being read
            steps[id]?.append(up)
        } else if let read = readAt[id], Date().timeIntervalSince(read) < 180 {
            apply([up], to: id)
        } else {
            // Its own buttons may have changed it since.
            steps[id] = [up]
            queue.async {
                let answer = monitor.readAgain()
                DispatchQueue.main.async {
                    let waiting = self.steps.removeValue(forKey: id) ?? []
                    guard let answer, let i = self.monitors.firstIndex(where: { $0.label.id == id }) else {
                        self.screen(id).map { self.indicator.show(nil, on: $0) }
                        return
                    }
                    self.monitors[i].current = answer
                    self.confirmed[id] = answer
                    self.readAt[id] = Date()
                    self.apply(waiting, to: id)
                }
            }
        }
    }

    private func apply(_ steps: [Bool], to id: CGDirectDisplayID) {
        guard let i = monitors.firstIndex(where: { $0.label.id == id }) else { return }
        let old = monitors[i].current
        for up in steps { monitors[i].current = brightnessStep(from: monitors[i].current, max: monitors[i].max, up: up) }
        if monitors[i].current != old {
            unsent[id] = monitors[i].current
            readAt[id] = Date()
            send(id)
        }
        show(id)
    }

    private func show(_ id: CGDirectDisplayID) {
        guard let monitor = monitors.first(where: { $0.label.id == id }), let screen = screen(id) else { return }
        indicator.show(Double(monitor.current) / Double(monitor.max), on: screen)
    }

    /// One write at a time, at most ten a second. Values in between are skipped, the last one never is.
    private func send(_ id: CGDirectDisplayID) {
        guard !sending.contains(id), let monitor = monitors.first(where: { $0.label.id == id }),
              let value = unsent.removeValue(forKey: id) else { return }
        sending.insert(id)
        queue.async {
            let worked = monitor.write(value)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.sending.remove(id)
                if worked {
                    self.confirmed[id] = value
                } else if self.unsent[id] == nil, let last = self.confirmed[id],
                          let i = self.monitors.firstIndex(where: { $0.label.id == id }) {
                    self.monitors[i].current = last
                    self.readAt[id] = nil
                    self.show(id)
                }
                self.send(id)
            }
        }
    }
}

/// The level shown on the screen that changed. Never takes focus or clicks.
final class Indicator {
    private var panel: NSPanel?
    private var hide: Timer?

    /// `level` runs from 0 to 1. nil says that the screen can't be controlled.
    func show(_ level: Double?, on screen: NSScreen) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let content = IndicatorView(level: level)
        let background = NSVisualEffectView(frame: content.frame)
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 18
        background.layer?.masksToBounds = true
        background.addSubview(content)
        panel.contentView = background
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.midX - content.frame.width / 2, y: area.minY + area.height * 0.1,
                              width: content.frame.width, height: content.frame.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hide?.invalidate()
        let hide = Timer(timeInterval: 1.1, repeats: false) { [weak panel] _ in panel?.orderOut(nil) }
        RunLoop.main.add(hide, forMode: .common)
        self.hide = hide
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: content.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        return panel
    }
}

final class IndicatorView: NSView {
    private let level: Double?

    init(level: Double?) {
        self.level = level
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 52))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var text: String { level.map { "Brightness \(Int(($0 * 100).rounded()))%" } ?? "Brightness not supported" }

    override func draw(_ dirtyRect: NSRect) {
        let style = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium).applying(.init(paletteColors: [.labelColor]))
        if let sun = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: nil)?.withSymbolConfiguration(style) {
            sun.draw(in: NSRect(x: 30 - sun.size.width / 2, y: bounds.midY - sun.size.height / 2,
                                width: sun.size.width, height: sun.size.height))
        }
        guard let level else {
            let words = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                                      .foregroundColor: NSColor.labelColor])
            return words.draw(at: NSPoint(x: 52, y: bounds.midY - words.size().height / 2))
        }
        let track = NSRect(x: 54, y: bounds.midY - 4, width: bounds.width - 54 - 24, height: 8)
        NSColor.labelColor.withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
        guard level > 0 else { return }
        NSColor.labelColor.setFill()
        let filled = NSRect(x: track.minX, y: track.minY, width: Swift.max(track.width * level, 8), height: 8)
        NSBezierPath(roundedRect: filled, xRadius: 4, yRadius: 4).fill()
    }
}

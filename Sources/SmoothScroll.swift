import AppKit

/// Marks the events this app posts, so they are never smoothed twice.
private let marker: Int64 = 0x50424152

/// True only for a plain mouse wheel. Trackpads, Magic Mouse and other smoothers
/// send continuous events or phases; Control and Command mean zoom.
func shouldSmooth(_ e: CGEvent) -> Bool {
    e.type == .scrollWheel
        && e.getIntegerValueField(.eventSourceUserData) != marker
        && e.getIntegerValueField(.scrollWheelEventIsContinuous) == 0
        && e.getIntegerValueField(.scrollWheelEventScrollPhase) == 0
        && e.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0
        && e.flags.isDisjoint(with: [.maskControl, .maskCommand])
}

func smoothEvent(vertical: Int, horizontal: Int, flags: CGEventFlags) -> CGEvent? {
    let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                    wheel1: Int32(clamping: vertical), wheel2: Int32(clamping: horizontal), wheel3: 0)
    e?.flags = flags
    e?.setIntegerValueField(.eventSourceUserData, value: marker)
    return e
}

/// The distance still to scroll on one axis, handed out in whole pixels.
struct Glide {
    /// A slow wheel click reports only a few pixels, so each one counts as at least this many.
    static let minimumStep = 35.0
    private(set) var rest = 0.0
    private var fraction = 0.0

    var isDone: Bool { rest == 0 }

    mutating func add(_ delta: Double, speed: Double) {
        guard delta != 0 else { return }
        if delta * rest < 0 { self = Glide() }
        rest += (delta < 0 ? -1 : 1) * max(abs(delta), Self.minimumStep) * speed
    }

    mutating func step(_ dt: Double, tau: Double) -> Int {
        guard !isDone else { return 0 }
        var move = rest * (1 - exp(-dt / tau))
        let ending = abs(rest - move) < 0.5
        if ending { move = rest }
        rest -= move
        fraction += move
        let pixels = ending ? fraction.rounded() : fraction.rounded(.towardZero)
        fraction = ending ? 0 : fraction - pixels
        return Int(pixels)
    }
}

/// One active event tap for wheel events, on its own thread.
///
/// If Accessibility is revoked while an active tap exists, macOS can block all
/// input. So the tap exists only while smoothing is on, and once a second a
/// throwaway tap checks that the permission is still there.
private final class ScrollTap {
    private static let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)

    private let tau: Double
    private let speed: Double
    private let lost: () -> Void
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    // The rest is used only on the tap's thread.
    private var vertical = Glide()
    private var horizontal = Glide()
    private var flags: CGEventFlags = []
    private var ticker: Timer?
    private var lastTick = 0.0

    init(tau: Double, speed: Double, lost: @escaping () -> Void) {
        self.tau = tau
        self.speed = speed
        self.lost = lost
    }

    func start() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return Unmanaged<ScrollTap>.fromOpaque(context).takeUnretainedValue().handle(type, event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: Self.mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.port = port
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in   // keeps self alive until the run loop ends
            runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            let check = Timer(timeInterval: 1, repeats: true) { [unowned self] _ in checkPermission() }
            RunLoop.current.add(check, forMode: .common)
            ready.signal()
            CFRunLoopRun()
            check.invalidate()
            ticker?.invalidate()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    /// Safe from any thread. The tap is gone when this returns.
    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        // As a block, so it also works if the run loop hasn't started yet.
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
        CFRunLoopWakeUp(runLoop)
    }

    private func checkPermission() {
        guard let port, CFMachPortIsValid(port) else { return }
        let test = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
                                     eventsOfInterest: Self.mask,
                                     callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil)
        guard let test else {
            stop()
            DispatchQueue.main.async(execute: lost)
            return
        }
        CGEvent.tapEnable(tap: test, enable: false)
        CFMachPortInvalidate(test)
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            checkPermission()   // turns the tap on again if that is still allowed
            return Unmanaged.passUnretained(event)
        }
        let dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let dx = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        guard shouldSmooth(event), dy != 0 || dx != 0 else { return Unmanaged.passUnretained(event) }
        // macOS already applied the scroll direction, so the sign stays as it is.
        vertical.add(dy, speed: speed)
        horizontal.add(dx, speed: speed)
        flags = event.flags
        if ticker == nil {
            lastTick = ProcessInfo.processInfo.systemUptime
            let ticker = Timer(timeInterval: 1.0 / 120, repeats: true) { [unowned self] _ in tick() }
            RunLoop.current.add(ticker, forMode: .common)
            self.ticker = ticker
        }
        return nil
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(now - lastTick, 0.05)
        lastTick = now
        let y = vertical.step(dt, tau: tau), x = horizontal.step(dt, tau: tau)
        if y != 0 || x != 0 {
            smoothEvent(vertical: y, horizontal: x, flags: flags)?.post(tap: .cgSessionEventTap)
        }
        if vertical.isDone, horizontal.isDone {
            ticker?.invalidate()
            ticker = nil
        }
    }
}

/// The saved choice, and the tap while it is on and allowed. Main thread only.
final class SmoothScroll {
    enum Length: String, CaseIterable {
        case off, short, medium, long

        /// Seconds in which about two thirds of the distance is covered.
        var tau: Double { [.short: 0.06, .medium: 0.115, .long: 0.2][self] ?? 0 }
    }

    static let speeds = [1, 2, 3, 4, 5]

    private let defaults = UserDefaults.standard
    private var tap: ScrollTap?
    private var retry: Timer?

    var length: Length { Length(rawValue: defaults.string(forKey: "smoothLength") ?? "") ?? .off }
    var speed: Int {
        let saved = defaults.integer(forKey: "smoothSpeed")
        return Self.speeds.contains(saved) ? saved : 3
    }
    var needsPermission: Bool { length != .off && tap == nil }

    /// Starts if it is on and allowed. If it is on but not allowed, waits for permission.
    func update(asking: Bool = false) {
        stop()
        guard length != .off else { return }
        start()
        guard tap == nil else { return }
        if asking {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.start() }
    }

    func stop() {
        retry?.invalidate()
        retry = nil
        tap?.stop()
        tap = nil
    }

    private func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        var new: ScrollTap?
        new = ScrollTap(tau: length.tau, speed: Double(speed)) { [weak self] in
            // Permission is gone. The tap has already removed itself.
            guard let self, self.tap === new else { return }
            self.update()
        }
        guard new?.start() == true else { return }
        tap = new
        retry?.invalidate()
        retry = nil
    }

    func setSpeed(_ speed: Int) {
        defaults.set(speed, forKey: "smoothSpeed")
        update()
    }

    func setLength(_ new: Length) {
        let turnedOn = length == .off && new != .off
        defaults.set(new.rawValue, forKey: "smoothLength")
        update(asking: turnedOn)
        if turnedOn { warnAboutOthers() }
    }

    private func warnAboutOthers() {
        let others = [("com.caldis.Mos", "Mos"), ("com.lujjjh.LinearMouse", "LinearMouse")]
            .filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.0).isEmpty }
            .map { $0.1 }
        guard !others.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "\(others.joined(separator: " and ")) \(others.count == 1 ? "is" : "are") also running"
        alert.informativeText = "Two apps smoothing the same wheel will clash. If smooth scrolling is on in "
            + "\(others.joined(separator: " or ")), turn it off there. Other features can stay on."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

import AppKit
import ServiceManagement
import UserNotifications

/// Turns "dpi=1200" into a change, plus a test for devices that have the control.
func parse(_ setting: String) -> (Change, (Controls) -> Bool)? {
    let parts = setting.split(separator: "=", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    let value = parts[1]
    switch parts[0] {
    case "dpi":
        return Int(value).flatMap { (1...0xFFFF).contains($0) ? (.dpi($0), { $0.dpi != nil }) : nil }
    case "wheel":
        return WheelMode(rawValue: value).map { (.wheel($0), { $0.wheel != nil }) }
    case "reverse":
        return ["on": true, "off": false][value].map { (.reversed($0), { $0.reversed != nil }) }
    case "backlight":
        let wanted = value == "off" ? Backlight.off : value == "auto" ? .automatic : Int(value).map { .level($0) }
        return wanted.map { (.backlight($0), { $0.backlight != nil }) }
    case "fkeys":
        return ["media": true, "standard": false][value].map { (.mediaKeys($0), { $0.mediaKeys != nil }) }
    default:
        return nil
    }
}

func notificationStatus() -> String {
    let done = DispatchSemaphore(value: 0)
    var text = "unknown"
    UNUserNotificationCenter.current().getNotificationSettings {
        text = [.authorized: "allowed", .provisional: "allowed", .denied: "not allowed",
                .notDetermined: "not decided yet"][$0.authorizationStatus] ?? "unknown"
        done.signal()
    }
    _ = done.wait(timeout: .now() + 2)
    return text
}

let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "App"

// `--print [--verbose]` reads once in the terminal and exits.
// `--set name=value` changes one setting and exits.
// `--buttons [--verbose]` lists the buttons of each mouse and exits.
// `--monitors` lists the external monitors that answer and exits. `--set brightness=N` takes percent.
// `--open-at-login on|off` does the same as the menu item.
let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--open-at-login") {
    do {
        switch arguments.dropFirst(i + 1).first {
        case "on": try SMAppService.mainApp.register()
        case "off": try SMAppService.mainApp.unregister()
        default:
            print("Use --open-at-login on or --open-at-login off.")
            exit(4)
        }
    } catch {
        print("Couldn't change it: \(error.localizedDescription)")
        exit(5)
    }
    let status = SMAppService.mainApp.status
    print("Open at login: \(status == .enabled ? "on" : status == .requiresApproval ? "needs approval in System Settings" : "off")")
    exit(0)
}
if arguments.contains("--buttons") {
    let found = describeButtons(verbose: arguments.contains("--verbose"))
    if found.problem != nil || found.mice.isEmpty {
        print(found.problem == nil ? "No mouse with changeable buttons answered." : "The dongle wasn't found, or macOS blocked access to it.")
        exit(found.problem == nil ? 3 : 1)
    }
    for mouse in found.mice {
        print(mouse.name)
        for line in mouse.lines { print("  \(line)") }
    }
    exit(0)
}
if arguments.contains("--monitors") || arguments.contains(where: { $0.hasPrefix("brightness=") }) {
    let monitors = Monitor.scan(Monitor.connected())
    if monitors.isEmpty {
        print("No external monitor answered.")
        exit(3)
    }
    if let setting = arguments.first(where: { $0.hasPrefix("brightness=") }) {
        guard arguments.contains("--set"), let percent = Int(setting.dropFirst(11)), (0...100).contains(percent) else {
            print("Use --set brightness=N with N from 0 to 100.")
            exit(4)
        }
        guard monitors.count == 1 else {
            print("More than one monitor answered, so nothing was changed.")
            exit(3)
        }
        let value = Monitor.value(percent, of: monitors[0].max)
        let worked = monitors[0].write(value)
        usleep(100_000)
        let now = monitors[0].readAgain()
        print("\(monitors[0].label.name): \(worked && now == value ? "changed" : "the monitor didn't keep the new value")")
        exit(worked && now == value ? 0 : 5)
    }
    for m in monitors { print("\(m.label.name): brightness \(m.current) of \(m.max)") }
    exit(0)
}
if arguments.contains("--print") || arguments.contains("--set") {
    let verbose = arguments.contains("--verbose")
    var change: (Change, (Controls) -> Bool)?
    if let i = arguments.firstIndex(of: "--set") {
        change = i + 1 < arguments.count ? parse(arguments[i + 1]) : nil
        if change == nil {
            print("Use --set with dpi=N, wheel=auto|ratchet|free, reverse=on|off, backlight=off|auto|N or fkeys=standard|media.")
            exit(4)
        }
    }
    switch scan(verbose: verbose) {
    case .noReceiver:
        print("No Logi Bolt or Unifying dongle found.")
        exit(1)
    case .openFailed(let code):
        print("macOS refused access to the dongle (\(String(format: "%08x", UInt32(bitPattern: code)))).")
        exit(2)
    case .ok(let readings):
        if let (change, has) = change {
            guard let r = readings.first(where: { $0.controls.map(has) ?? false }) else {
                print("No device with this setting answered.")
                exit(3)
            }
            if let problem = apply(change, to: r.id, verbose: verbose) {
                print("\(r.name): \(problem)")
                exit(5)
            }
            print("\(r.name): changed")
            exit(0)
        }
        if readings.isEmpty { print("Dongle found, but no device answered.") }
        for r in readings {
            print("\(r.name): \(describe(r))")
            for line in r.controls.map(describe) ?? ["controls: no answer"] { print("  \(line)") }
        }
        print("Notifications: \(notificationStatus())")
        exit(readings.isEmpty ? 3 : 0)
    }
}

final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, checked: Bool = false, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    /// What the menu shows, to tell whether a scan changed anything.
    private struct Shown: Equatable {
        var readings: [Reading]
        var answered: Set<String>
        var problem: String?
        var scanned: Bool
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let queue = DispatchQueue(label: "scan")
    private let defaults = UserDefaults.standard
    private let smooth = SmoothScroll()
    private lazy var listener = Listener { [weak self] event in
        switch event {
        case .changed: self?.refreshSoon()
        case .pressed(let id, let button): self?.pressed(button, on: id)
        case .released(_, let button): self?.brightness.released(button)
        }
    }
    private let buttons = ButtonMap()
    private let brightness = Brightness()
    private var refreshAgain = false
    private var terminated: DispatchSourceSignal?
    private var soon: Timer?
    private var timer: Timer?
    private var scanning = false
    private var scanned = false
    private var shown: Shown?
    private var problem: String?
    private var answered: Set<String> = []
    /// Last reading per device, kept so a sleeping device still shows its charge.
    private var readings: [String: Reading] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        importOldSettings()
        defaults.register(defaults: ["showPercentage": true, "brightnessKeys": true])
        if let data = defaults.data(forKey: "readings"),
           let saved = try? JSONDecoder().decode([String: Reading].self, from: data) {
            readings = saved
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            DispatchQueue.main.async { self.notify() }
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        rebuild()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 60
        updateListener()
        listener.start()
        smooth.update(asking: true)
        if buttons.usesPermission { askForPermission() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            self?.brightness.didWake()
            self?.refreshSoon()
        }
        // The monitor may be gone when the Mac wakes, so the keyboard gets its keys back first.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            guard let self else { return }
            self.brightness.willSleep()
            self.release(self.readings.values.filter { $0.isKeyboard }, keepActions: true)
        }
        brightness.changed = { [weak self] in
            self?.sync()
            self?.rebuildIfClosed()
        }
        brightness.start()
        // So that `killall PairBar` also gives the buttons back.
        signal(SIGTERM, SIG_IGN)
        terminated = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminated?.setEventHandler { NSApp.terminate(nil) }
        terminated?.resume()
    }

    func applicationWillTerminate(_ notification: Notification) {
        smooth.stop()
        release(Array(readings.values))
    }

    /// Waits for a scan under way, then gives buttons and keys back to macOS.
    private func release(_ devices: [Reading], keepActions: Bool = false) {
        queue.sync {
            for var r in devices {
                // They may have been taken over since this was read.
                var controls = r.controls ?? Controls()
                controls.buttons = controls.buttons?.map { Button(id: $0.id, diverted: true) }
                controls.brightnessKeys = controls.brightnessKeys?.map { Button(id: $0.id, diverted: true) }
                r.controls = controls
                var answers = true
                _ = buttons.sync(r, releaseAll: !keepActions) { button, on in
                    guard answers else { return false }
                    answers = apply(.button(button, diverted: on), to: r.id) == nil
                    return answers
                }
            }
        }
    }

    /// The app was called LogiBattery before 0.4. Copies its settings once.
    private func importOldSettings() {
        guard !defaults.bool(forKey: "importedOldSettings") else { return }
        defaults.set(true, forKey: "importedOldSettings")
        guard let old = UserDefaults(suiteName: "local.logibattery") else { return }
        for key in ["readings", "notified", "showPercentage", "smoothLength", "smoothSpeed"] {
            // Reads only what the old app saved, not values from other domains.
            if let value = old.persistentDomain(forName: "local.logibattery")?[key] { defaults.set(value, forKey: key) }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        brightness.menuOpened()
        rebuild()
    }

    private func refresh() {
        guard !scanning else { return }
        scanning = true
        let brightness = brightness.wantsKeys
        queue.async {
            var result = scan()
            if case .ok(let fresh) = result {
                result = .ok(fresh.map { r in
                    self.buttons.sync(r, brightness: brightness) { apply(.button($0, diverted: $1), to: r.id) == nil }
                })
            }
            DispatchQueue.main.async { self.finish(result) }
        }
    }

    /// Reads again a second after the last change the dongle reported.
    private func refreshSoon() {
        soon?.invalidate()
        soon = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            guard let self else { return }
            // A scan under way may have read the old state already.
            if self.scanning { self.refreshSoon() } else { self.refresh() }
        }
    }

    private func updateListener() {
        listener.events.indexes = readings.mapValues {
            Indexes(battery: $0.batteryIndex, buttons: $0.buttonIndex, wireless: $0.wirelessIndex,
                    isKeyboard: $0.isKeyboard)
        }
    }

    private func finish(_ result: ScanResult) {
        scanning = false
        scanned = true
        problem = nil
        answered = []
        switch result {
        case .noReceiver:
            problem = "Logitech dongle not found"
        case .openFailed:
            problem = "macOS blocked access to the dongle"
        case .ok(let fresh):
            for var r in fresh {
                r.controls = r.controls ?? readings[r.id]?.controls
                // Drop an older entry for the same device after the dongle moves to another port.
                readings = readings.filter { $0.value.name != r.name || answeredNow($0.key, fresh) }
                readings[r.id] = r
                answered.insert(r.id)
            }
            readings = readings.filter { $0.value.date.timeIntervalSinceNow > -30 * 86400 }
            if readings.isEmpty { problem = "No device answered. Press a key or move the mouse." }
            if let data = try? JSONEncoder().encode(readings) {
                defaults.set(data, forKey: "readings")
            }
            notify()
        }
        updateListener()
        updateIcon()
        if shown != current() { rebuildIfClosed() }
        if refreshAgain {
            refreshAgain = false
            refresh()
        }
    }

    /// Rebuilding would close a submenu that is open.
    private func rebuildIfClosed() {
        if menu.highlightedItem?.submenu == nil { rebuild() }
    }

    // MARK: Buttons

    /// The scan tells the devices. One under way may have passed the buttons already.
    private func sync() {
        if scanning { refreshAgain = true } else { refresh() }
    }

    private func pressed(_ button: UInt16, on id: String) {
        guard let r = readings[id] else { return }
        if r.isKeyboard {
            if BrightnessKey.all.contains(button) { brightness.pressed(button) }
            return
        }
        buttons.action(r.name, button)?.run()
    }

    private func setAction(_ action: Action?, for button: UInt16, on r: Reading) {
        buttons.set(action, r.name, button)
        if action?.needsPermission == true { askForPermission() }
        sync()
    }

    private func askForPermission() {
        guard !AXIsProcessTrusted() else { return }
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    private func buttonItem(_ offered: [Button], for r: Reading) -> NSMenuItem {
        var items = offered.map { button -> NSMenuItem in
            let chosen = buttons.action(r.name, button.id)
            var choices: [NSMenuItem] = [ActionItem("Default", checked: chosen == nil) { [weak self] in
                self?.setAction(nil, for: button.id, on: r)
            }, .separator()]
            choices += Action.allCases.map { action in
                ActionItem(action.title, checked: chosen == action) { [weak self] in
                    self?.setAction(action, for: button.id, on: r)
                }
            }
            var title = Button.name(button.id)
            if let chosen {
                title += ": \(chosen.title)"
                if chosen.needsPermission, !AXIsProcessTrusted() {
                    choices.insert(disabled("Needs Accessibility Permission"), at: 0)
                    title += " (Needs Permission)"
                } else if !button.diverted {
                    title += " (Waiting for the Mouse)"
                }
            }
            return submenu(title, choices)
        }
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        if running.contains(where: { ["com.logi.optionsplus", "com.logi.cp-dev-mgr"].contains($0) }) {
            items += [.separator(), disabled("Logi Options+ is running and may override this")]
        }
        return submenu("Buttons", items)
    }

    private func answeredNow(_ id: String, _ fresh: [Reading]) -> Bool {
        fresh.contains { $0.id == id }
    }

    /// Changes one setting, then reads everything again.
    private func change(_ change: Change, on r: Reading) {
        queue.async {
            let problem = apply(change, to: r.id)
            DispatchQueue.main.async {
                if let problem {
                    let alert = NSAlert()
                    alert.messageText = "Couldn't change \(r.name)"
                    alert.informativeText = problem
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
                self.refresh()
            }
        }
    }

    // MARK: Notifications

    /// Notifies once when a device becomes low, and again only after it stopped being low.
    private func notify() {
        for r in readings.values where answered.contains(r.id) {
            guard isLow(r) else {
                setNotified(r.name, false)
                continue
            }
            guard !(defaults.stringArray(forKey: "notified") ?? []).contains(r.name) else { continue }
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                guard [.authorized, .provisional].contains(settings.authorizationStatus) else { return }
                let content = UNMutableNotificationContent()
                content.title = "\(r.name) battery is low"
                content.body = "\(describe(r)). Charge it soon."
                content.sound = .default
                center.add(UNNotificationRequest(identifier: r.name, content: content, trigger: nil)) { error in
                    guard error == nil else { return }
                    DispatchQueue.main.async { self.setNotified(r.name, true) }
                }
            }
        }
    }

    private func setNotified(_ name: String, _ on: Bool) {
        var names = Set(defaults.stringArray(forKey: "notified") ?? [])
        if on { names.insert(name) } else { names.remove(name) }
        defaults.set(names.sorted(), forKey: "notified")
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    // MARK: Menu

    /// Mouse first, then keyboard.
    private func sorted() -> [Reading] {
        readings.values.sorted { ($0.isKeyboard ? 1 : 0, $0.name) < ($1.isKeyboard ? 1 : 0, $1.name) }
    }

    private func current() -> Shown {
        let undated = sorted().map { r -> Reading in
            var r = r
            if answered.contains(r.id) { r.date = .distantPast }
            return r
        }
        return Shown(readings: undated, answered: answered, problem: problem, scanned: scanned)
    }

    private func rebuild() {
        shown = current()
        menu.removeAllItems()
        for r in sorted() {
            var title = "\(r.name)   \(describe(r))"
            if !answered.contains(r.id), scanned {
                let age = RelativeDateTimeFormatter().localizedString(for: r.date, relativeTo: Date())
                title += "  (asleep or away, read \(age))"
            }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol(r), accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [color(r)]))
            menu.addItem(item)
            for control in r.controls.map({ controlItems($0, for: r) }) ?? [] {
                control.indentationLevel = 1
                control.isEnabled = answered.contains(r.id)
                menu.addItem(control)
            }
            menu.addItem(.separator())
        }
        if let problem {
            menu.addItem(disabled(problem))
        } else if readings.isEmpty {
            menu.addItem(disabled("Reading…"))
        }

        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        menu.addItem(smoothItem())
        let showPercent = defaults.bool(forKey: "showPercentage")
        menu.addItem(ActionItem("Show Percentage in Menu Bar", checked: showPercent) { [weak self] in
            self?.defaults.set(!showPercent, forKey: "showPercentage")
            self?.updateIcon()
        })
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        updateIcon()
    }

    private func controlItems(_ c: Controls, for r: Reading) -> [NSMenuItem] {
        func item(_ title: String, _ checked: Bool, _ change: Change) -> NSMenuItem {
            ActionItem(title, checked: checked) { [weak self] in self?.change(change, on: r) }
        }
        var items: [NSMenuItem] = []
        if let dpi = c.dpi {
            items.append(submenu("Pointer Speed", (c.dpiChoices ?? []).map { item("\($0) DPI", $0 == dpi, .dpi($0)) }))
        }
        if let wheel = c.wheel {
            let modes: [(String, WheelMode)] = [("Ratchet, Free When Spun Fast", .auto),
                                                ("Always Ratchet", .ratchet), ("Always Free Spin", .free)]
            items.append(submenu("Scroll Wheel", modes.map { item($0.0, $0.1 == wheel, .wheel($0.1)) }))
        }
        if let reversed = c.reversed {
            items.append(item("Reverse Scroll Direction", reversed, .reversed(!reversed)))
        }
        if let buttons = c.buttons, !buttons.isEmpty { items.append(buttonItem(buttons, for: r)) }
        if let backlight = c.backlight {
            var choices = (c.backlightChoices ?? []).map { choice -> NSMenuItem in
                var title = "Level \(describe(choice))"
                if choice == .off { title = "Off" }
                if choice == .automatic { title = "Automatic" }
                return item(title, choice == backlight, .backlight(choice))
            }
            if case .temporary(let level) = backlight {
                let note = disabled("Level \(level), Set from the Keyboard")
                note.state = .on
                choices.append(note)
            }
            items.append(submenu("Backlight", choices))
        }
        if let media = c.mediaKeys {
            items.append(item("Use F1–F12 as Standard Function Keys", !media, .mediaKeys(!media)))
        }
        if let keys = c.brightnessKeys, !keys.isEmpty, brightness.hasMonitor {
            let usable = brightness.canServeBuiltIn
            let title = "Brightness Keys Control External Monitor" + (usable ? "" : " (Not Available)")
            items.append(ActionItem(title, checked: brightness.isOn && usable) { [weak self] in self?.brightness.isOn.toggle() })
        }
        if let computers = c.computers, computers.contains(where: { !$0.current }) {
            items.append(submenu("Switch Computer", computers.map {
                guard $0.current else { return item($0.name, false, .computer($0.slot)) }
                let here = disabled("This Mac")
                here.state = .on
                return here
            }))
        }
        return items
    }

    private func smoothItem() -> NSMenuItem {
        let names: [(String, SmoothScroll.Length)] = [("Off", .off), ("Short Glide", .short),
                                                     ("Medium Glide", .medium), ("Long Glide", .long)]
        var items: [NSMenuItem] = names.map { name, length in
            ActionItem(name, checked: smooth.length == length) { [weak self] in self?.smooth.setLength(length) }
        }
        items.append(.separator())
        items += SmoothScroll.speeds.map { speed in
            ActionItem("Speed \(speed)×", checked: smooth.speed == speed) { [weak self] in self?.smooth.setSpeed(speed) }
        }
        if smooth.needsPermission { items.insert(disabled("Needs Accessibility Permission"), at: 0) }
        return submenu(smooth.needsPermission ? "Smooth Scrolling (Needs Permission)" : "Smooth Scrolling", items)
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        items.forEach(submenu.addItem)
        item.submenu = submenu
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func updateIcon() {
        // An old reading can't tell whether the device is still on power.
        let devices = sorted().map { r -> Reading in
            var r = r
            if !answered.contains(r.id) { r.state = "" }
            return r
        }
        statusItem.button?.image = devices.isEmpty
            ? NSImage(systemSymbolName: "battery.100", accessibilityDescription: "Logitech battery") : nil
        statusItem.button?.attributedTitle = menuBarTitle(devices, showPercent: defaults.bool(forKey: "showPercentage"))
        let summary = devices.map { "\($0.name): \(describe($0))" }
        statusItem.button?.toolTip = summary.joined(separator: "\n")
        statusItem.button?.setAccessibilityLabel(summary.isEmpty ? "Logitech battery" : summary.joined(separator: ", "))
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

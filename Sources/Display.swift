import AppKit

func describe(_ r: Reading) -> String {
    var text = r.percent.map { "\($0)%" } ?? (r.level.isEmpty ? "level unknown" : r.level)
    if !r.state.isEmpty { text += ", \(r.state)" }
    return text
}

private func isLowCharge(_ r: Reading) -> Bool {
    ["low", "critical"].contains(r.level) || (r.percent ?? 100) <= 20
}

/// Decides the notification: a low device that isn't charging.
func isLow(_ r: Reading) -> Bool { r.state.isEmpty && isLowCharge(r) }

/// Red when low, orange up to 50%, green above that, even while charging.
/// Falls back to the reported level, then to the normal menu bar color.
func color(_ r: Reading) -> NSColor {
    if isLowCharge(r) { return .systemRed }
    if let percent = r.percent { return percent <= 50 ? .systemOrange : .systemGreen }
    return ["full": .systemGreen, "good": .systemOrange][r.level] ?? .labelColor
}

func symbol(_ r: Reading) -> String { r.isKeyboard ? "keyboard.fill" : "computermouse.fill" }

private func attach(_ name: String, _ size: CGFloat, _ color: NSColor, _ description: String,
                    to title: NSMutableAttributedString, font: NSFont) {
    let style = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(paletteColors: [color]))
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
        .withSymbolConfiguration(style) else { return }
    let icon = NSTextAttachment()
    icon.image = image
    icon.bounds = NSRect(x: 0, y: (font.capHeight - image.size.height) / 2,
                         width: image.size.width, height: image.size.height)
    title.append(NSAttributedString(attachment: icon))
}

/// One colored icon per device, with a bolt while it is on power, and its own percentage if wanted.
func menuBarTitle(_ readings: [Reading], showPercent: Bool) -> NSAttributedString {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    let title = NSMutableAttributedString()
    for r in readings {
        if title.length > 0 { title.append(NSAttributedString(string: "  ", attributes: [.font: font])) }
        attach(symbol(r), 13, color(r), r.name, to: title, font: font)
        if !r.state.isEmpty { attach("bolt.fill", 9, .labelColor, r.state, to: title, font: font) }
        if showPercent, let percent = r.percent {
            title.append(NSAttributedString(string: " \(percent)%",
                                            attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        }
    }
    return title
}

func describe(_ b: Backlight) -> String {
    switch b {
    case .off: return "off"
    case .automatic: return "auto"
    case .level(let n): return "\(n)"
    case .temporary(let n): return "\(n) (set from the keyboard)"
    }
}

/// The control lines of `--print`, named as `--set` expects them.
func describe(_ c: Controls) -> [String] {
    var lines: [String] = []
    if let v = c.dpi { lines.append("dpi: \(v)") }
    if let v = c.wheel { lines.append("wheel: \(v.rawValue)") }
    if let v = c.reversed { lines.append("reverse: \(v ? "on" : "off")") }
    if let v = c.backlight { lines.append("backlight: \(describe(v))") }
    if let v = c.mediaKeys { lines.append("fkeys: \(v ? "media" : "standard")") }
    for v in c.computers ?? [] { lines.append("computer \(v.slot + 1): \(v.name)\(v.current ? " (this Mac)" : "")") }
    return lines
}

import SwiftUI

/// One full set of app colors (hex). Same values as Android's ui/Theme.kt Palettes.
struct Palette {
    let id: String, name: String, light: Bool
    let ground, surface, surface2, line, outline, text, text2, text3, icon: UInt32
    let accent, accentText, accentContainer, onAccentContainer, onAccent: UInt32
    let rain, bolt, warnSub, danger, spc0: UInt32
    let swatch: [UInt32]
}

enum Palettes {
    private static func dark(_ id: String, _ name: String, _ g: UInt32, _ s: UInt32, _ s2: UInt32, _ line: UInt32, _ outline: UInt32,
                             _ t: UInt32, _ t2: UInt32, _ t3: UInt32, _ icon: UInt32, _ acc: UInt32, _ accT: UInt32, _ cont: UInt32, _ onCont: UInt32, _ onAcc: UInt32,
                             _ swatch: [UInt32]) -> Palette {
        Palette(id: id, name: name, light: false, ground: g, surface: s, surface2: s2, line: line, outline: outline, text: t, text2: t2, text3: t3, icon: icon,
                accent: acc, accentText: accT, accentContainer: cont, onAccentContainer: onCont, onAccent: onAcc,
                rain: 0x7DB8E8, bolt: 0xF2D04A, warnSub: 0xEBB8B3, danger: 0xE5484D, spc0: 0x2A313B, swatch: swatch)
    }
    static let dark = dark("dark", "Dark", 0x0F1318, 0x171C23, 0x1E242C, 0x20262E, 0x49525E, 0xE6E9ED, 0x9AA4B1, 0x8A94A1, 0xC4CBD3,
                           0x7CC4F5, 0x9CCFF5, 0x1E3A52, 0xD3EAFB, 0x0F2A3D, [0x0F1318, 0x1E242C, 0x7CC4F5])
    static let light = Palette(id: "light", name: "Light", light: true, ground: 0xF2F4F7, surface: 0xFFFFFF, surface2: 0xE9EDF2, line: 0xE1E5EA, outline: 0xB4BCC6,
                               text: 0x15191E, text2: 0x56606C, text3: 0x6A737F, icon: 0x3D4651, accent: 0x1C77BD, accentText: 0x16639E,
                               accentContainer: 0xD5E8F7, onAccentContainer: 0x0B3555, onAccent: 0xFFFFFF, rain: 0x2271B3, bolt: 0xB98900,
                               warnSub: 0x8E3833, danger: 0xD12F35, spc0: 0xDDE2E8, swatch: [0xF2F4F7, 0xFFFFFF, 0x1C77BD])
    static let storm = dark("storm", "Storm Mode", 0x120607, 0x1D0B0D, 0x281013, 0x34161A, 0x6A3A3F, 0xF5E9EA, 0xC9A9AC, 0xAD8C90, 0xE3C9CC,
                            0xFF5A5A, 0xFF8A85, 0x5A1218, 0xFFD9D7, 0x2A0306, [0x1A0508, 0x7A0710, 0xE5281E])
    static let sunset = dark("sunset", "Sunset Drive", 0x170F1C, 0x221629, 0x2C1D35, 0x33223D, 0x66506F, 0xF7ECF3, 0xC8AFC2, 0xAD95A8, 0xE6D2E0,
                             0xFF8A3D, 0xFFA86E, 0x55283A, 0xFFE2CF, 0x2E1205, [0xFF8A3D, 0xFF4F8B, 0x6B3FD1])
    static let ice = dark("ice", "Ice Blue", 0x06131F, 0x0C1E2F, 0x12293D, 0x173148, 0x3F6282, 0xE8F6FF, 0x9DC0D8, 0x85A8C0, 0xC8E2F2,
                          0x4FB8FF, 0x8FD2FF, 0x123F63, 0xDFF6FF, 0x03253D, [0x0B2A4A, 0x4FB8FF, 0xDFF6FF])
    static let christmas = dark("christmas", "Christmas", 0x0C1411, 0x13201A, 0x1A2A22, 0x20322A, 0x4B6357, 0xF1F6F2, 0xA8BBAF, 0x8FA597, 0xD3E2D8,
                                0xE8574D, 0xF08A80, 0x4E1D1B, 0xFFE1DD, 0x2B0604, [0x13201A, 0xE8574D, 0xE9C46A])
    static let all = [dark, light, storm, sunset, ice, christmas]
    static func byId(_ id: String) -> Palette? { all.first { $0.id == id } }
}

/// Which palettes are on screen. The app sets these from the user's choice (ThemeChoice); the widgets keep the defaults.
/// Colors are dynamic: light-mode screens use [light], dark-mode screens use [dark], so the always-dark radar stays dark.
enum ThemeState {
    static var dark = Palettes.dark
    static var light = Palettes.light
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// The WeatherPower palette: one ground, one accent, and official colors only where they mean something.
enum Wp {
    private static func dyn(_ k: KeyPath<Palette, UInt32>) -> Color {
        let d = ThemeState.dark[keyPath: k], l = ThemeState.light[keyPath: k]
        return Color(UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: l) : UIColor(hex: d) })
    }
    static var ground: Color { dyn(\.ground) }
    static var surface: Color { dyn(\.surface) }
    static var surface2: Color { dyn(\.surface2) }
    static var line: Color { dyn(\.line) }
    static var outline: Color { dyn(\.outline) }
    static var text: Color { dyn(\.text) }
    static var text2: Color { dyn(\.text2) }
    static var text3: Color { dyn(\.text3) }
    static var icon: Color { dyn(\.icon) }
    static var accent: Color { dyn(\.accent) }
    static var accentText: Color { dyn(\.accentText) }
    static var accentContainer: Color { dyn(\.accentContainer) }
    static var onAccentContainer: Color { dyn(\.onAccentContainer) }
    static var onAccent: Color { dyn(\.onAccent) }
    static var rain: Color { dyn(\.rain) }
    static var bolt: Color { dyn(\.bolt) }
    static var warnSub: Color { dyn(\.warnSub) }
    static var danger: Color { dyn(\.danger) }
    static var good: Color { Color(UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: 0x1E8A4C) : UIColor(hex: 0x4ADE80) }) }
    static var caution: Color { Color(UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: 0xB36B00) : UIColor(hex: 0xFFB547) }) }

    static func alertColor(_ event: String) -> Color {
        let e = event
        if e.hasPrefix("Tornado Emergency") || e.hasPrefix("Tornado Warning") { return Color(hex: 0xFF4D4D) }
        if e.hasPrefix("Extreme Wind") { return Color(hex: 0xFF8C00) }
        if e.hasPrefix("Severe Thunderstorm Warning") { return Color(hex: 0xF5A524) }
        if e.hasPrefix("Flash Flood") && !e.contains("Watch") { return Color(hex: 0x3DDC84) }
        if e.hasPrefix("Tornado Watch") { return Color(hex: 0xF2D04A) }
        if e.hasPrefix("Severe Thunderstorm Watch") { return Color(hex: 0xDB7093) }
        if e.contains("Flood Watch") { return Color(hex: 0x2E8B57) }
        if e.contains("Flood") { return Color(hex: 0x00C853) }
        if e.hasPrefix("Special Weather Statement") { return Color(hex: 0xFFE4B5) }
        if e.contains("Winter Storm Warning") || e.contains("Blizzard") || e.contains("Ice Storm") { return Color(hex: 0xFF69B4) }
        if e.contains("Winter") || e.contains("Snow") || e.contains("Freez") || e.contains("Frost") { return Color(hex: 0x8A7CF0) }
        if e.contains("Heat") { return Color(hex: 0xE0457B) }
        if e.contains("Wind") { return Color(hex: 0xD2B48C) }
        if e.contains("Fog") { return Color(hex: 0x8A9AA8) }
        if e.contains("Fire") || e.contains("Red Flag") { return Color(hex: 0xFF6A3D) }
        if e.contains("Warning") { return Color(hex: 0xFF7A59) }
        if e.contains("Watch") { return Color(hex: 0xE0C341) }
        return Color(hex: 0x8AA4C0)
    }

    static var spc: [Color] { [dyn(\.spc0), Color(hex: 0xC1E9C1), Color(hex: 0x66A366), Color(hex: 0xFFE066), Color(hex: 0xFFA366), Color(hex: 0xE06666), Color(hex: 0xEE99EE)] }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
    init?(css: String) {
        let s = css.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

extension UIColor {
    convenience init(css: String, alpha: CGFloat = 1) {
        let s = css.replacingOccurrences(of: "#", with: "")
        let v = UInt32(s, radix: 16) ?? 0x888888
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}

/// A rounded card on the dark ground.
struct WpCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Wp.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 16)
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 6)
    }
}

struct Pill: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 3).background(color.opacity(0.16), in: Capsule())
    }
}

struct ChipRow: View {
    let items: [(String, String)]
    let selected: String
    let pick: (String) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.0) { id, label in
                    Button { pick(id) } label: {
                        Text(label).font(.subheadline).foregroundStyle(id == selected ? Wp.onAccentContainer : Wp.text2)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(id == selected ? Wp.accentContainer : Wp.surface2, in: Capsule())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 16)
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.medium)).foregroundStyle(Wp.onAccent)
            .frame(maxWidth: .infinity, minHeight: 50).background(Wp.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Wp.text)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Capsule().strokeBorder(Wp.outline, lineWidth: 1).background(Capsule().fill(configuration.isPressed ? Wp.surface2 : .clear)))
    }
}

// MARK: - formatting

enum Fmt {
    static func time(_ d: Date, _ f: String = "h:mm a", zone: TimeZone = .current) -> String {
        let x = DateFormatter(); x.dateFormat = f; x.timeZone = zone; return x.string(from: d)
    }
    static func deg(_ v: Double) -> String { v.isNaN ? "--" : "\(Int(v.rounded()))°" }
    static func ago(_ d: Date) -> String {
        let m = Int(-d.timeIntervalSinceNow / 60)
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        if m < 1440 { return "\(m / 60) h ago" }
        return "\(m / 1440) d ago"
    }
    static func left(_ d: Date) -> String {
        let m = Int(d.timeIntervalSinceNow / 60)
        if m <= 0 { return "ending" }
        if m < 60 { return "\(m) min left" }
        return "\(m / 60) h \(m % 60) min left"
    }
}

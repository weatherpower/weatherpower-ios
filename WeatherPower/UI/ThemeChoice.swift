import SwiftUI

/// Appearance: phone setting / light / dark, a color theme, and the Christmas theme in December. Same rules as Android.
/// Shop themes (Storm Mode, Sunset Drive, Ice Blue) need the unlock on the account; themes are dark, so they're used
/// instead of Light. The Radar tab always stays dark.
@MainActor final class ThemeChoice: ObservableObject {
    static let shared = ThemeChoice()
    /// Shop title for each paid theme.
    static let shopTitles = ["storm": "Storm Mode", "sunset": "Sunset Drive Theme", "ice": "Ice Blue Theme"]

    @Published var mode: String { didSet { Prefs.shared.d.set(mode, forKey: "themeMode"); apply() } }
    @Published var color: String { didSet { Prefs.shared.d.set(color, forKey: "colorTheme"); apply() } }
    @Published var holiday: Bool { didSet { Prefs.shared.d.set(holiday, forKey: "holidayTheme"); apply() } }
    @Published private(set) var owned: Set<String> = []
    /// Changes whenever the colors change, so the app can redraw with the new palette.
    @Published private(set) var version = 0

    private init() {
        let d = Prefs.shared.d
        mode = d.string(forKey: "themeMode") ?? "system"
        color = d.string(forKey: "colorTheme") ?? ""
        holiday = d.object(forKey: "holidayTheme") as? Bool ?? true
        apply()
    }

    /// nil follows the phone.
    var scheme: ColorScheme? {
        if picked != nil { return .dark }
        return mode == "light" ? .light : mode == "dark" ? .dark : nil
    }
    /// The Christmas palette is the dark palette right now (falling snow in the Today sky).
    var christmas: Bool { ThemeState.dark.id == "christmas" }

    private var picked: Palette? { Palettes.byId(color).flatMap { $0.light || !usable($0.id) ? nil : $0 } }

    static func christmasPickable(_ d: Date = Date()) -> Bool {
        let c = Calendar.current.dateComponents([.month, .day], from: d)
        return (c.month == 11 && (c.day ?? 0) >= 15) || c.month == 12 || (c.month == 1 && (c.day ?? 0) <= 6)
    }
    static func christmasSeason(_ d: Date = Date()) -> Bool {
        let c = Calendar.current.dateComponents([.month, .day], from: d)
        return c.month == 12 || (c.month == 1 && c.day == 1)
    }

    func usable(_ id: String) -> Bool {
        switch id { case "": true; case "christmas": ThemeChoice.christmasPickable(); default: owned.contains(id) }
    }

    private func apply() {
        let dark = picked ?? (holiday && ThemeChoice.christmasSeason() ? Palettes.christmas : Palettes.dark)
        if ThemeState.dark.id != dark.id || version == 0 { ThemeState.dark = dark; version += 1 }
    }

    /// Reads which themes the account owns (users/{uid}/unlocks). Signed out means none.
    func loadOwned() async {
        guard let uid = Account.shared.session?.uid else { owned = []; apply(); return }
        guard let u = (try? await Rtdb.get("users/\(uid)/unlocks")) as? JSON else { return }
        func has(_ t: String) -> Bool {
            let k = "owned_" + t.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
            let legacy = "owned." + t.replacingOccurrences(of: "[^a-zA-Z0-9.]", with: "_", options: .regularExpression)
            return u.b(k) || u.b(legacy)
        }
        let vault = has("Theme Vault")
        owned = Set(ThemeChoice.shopTitles.filter { vault || has($0.value) }.keys)
        apply()
    }
}

/// More > Appearance.
struct AppearanceSection: View {
    @ObservedObject var theme = ThemeChoice.shared
    var openShop: () -> Void = {}
    var body: some View {
        Section {
            Picker("Appearance", selection: $theme.mode) {
                Text("Phone setting").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
            }.pickerStyle(.segmented)
            .onChange(of: theme.mode) { AccountSync.changed() }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(items, id: \.id) { it in
                        Button { if it.mine { theme.color = it.id } else { openShop() } } label: {
                            VStack(spacing: 6) {
                                HStack(spacing: 0) { ForEach(Array(it.swatch.enumerated()), id: \.offset) { _, c in Rectangle().fill(Color(hex: c)) } }
                                    .frame(width: 44, height: 44).clipShape(Circle())
                                    .overlay(Circle().strokeBorder(theme.color == it.id ? Wp.accent : Wp.line, lineWidth: theme.color == it.id ? 3 : 1).padding(-4))
                                    .padding(4)
                                Text(it.name).font(.caption).foregroundStyle(theme.color == it.id ? Wp.text : Wp.text2).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
                                if !it.mine { Text("In Shop").font(.caption2).foregroundStyle(Wp.accentText) }
                            }.frame(width: 92)
                        }.buttonStyle(.plain)
                    }
                }.padding(.vertical, 4)
            }
            Toggle(isOn: $theme.holiday) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Christmas theme in December")
                    Text("Switches on Dec 1 and off after New Year's Day, with snow in the Today sky.").font(.caption).foregroundStyle(Wp.text2)
                }
            }.onChange(of: theme.holiday) { AccountSync.changed() }
        } header: { Text("Appearance") } footer: {
            Text(Palettes.byId(theme.color)?.light == false ? "Themes are dark, so they're used instead of Light." : "Pick a look. Shop themes need the unlock on your account.")
        }
        .task { await theme.loadOwned() }
    }

    private struct Item { let id, name: String; let mine: Bool; let swatch: [UInt32] }
    private var items: [Item] {
        var out = [Item(id: "", name: "Standard", mine: true, swatch: [Palettes.dark.ground, Palettes.light.ground, Palettes.dark.accent])]
        if ThemeChoice.christmasPickable() { out.append(Item(id: "christmas", name: "Christmas", mine: true, swatch: Palettes.christmas.swatch)) }
        for id in ["storm", "sunset", "ice"] { if let p = Palettes.byId(id) { out.append(Item(id: id, name: p.name, mine: theme.owned.contains(id), swatch: p.swatch)) } }
        return out
    }
}

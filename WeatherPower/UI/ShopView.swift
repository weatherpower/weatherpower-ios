import SwiftUI

/// The native Shop: same items, prices and points balance as weatherpower.app, bought with a Firebase transaction.
private struct ShopItem: Identifiable {
    var id: String { title }
    let title, detail: String; let cost: Int; let cat, kind: String
    var strip: [UInt32] = []; var theme = false; var consumable = false
    var pref: String? = nil; var type = "item"; var options: [Opt] = []; var place = "WeatherPower apps"
}
private struct Opt: Identifiable { var id: String { label }; let title, label, value: String; let color: UInt32?; var needsExact = false }

private let items: [ShopItem] = [
    ShopItem(title: "Homepage accents", detail: "Recolors the homepage buttons, links and highlights.", cost: 40, cat: "homepage", kind: "Accent color", pref: "accent", type: "choice",
             options: [Opt(title: "", label: "Default blue", value: "", color: 0x3B82F6), Opt(title: "Sunset Accent", label: "Sunset", value: "sunset", color: 0xFF8A3D), Opt(title: "Aurora Accent", label: "Aurora", value: "aurora", color: 0x34D399),
                       Opt(title: "Storm Red Accent", label: "Storm red", value: "storm", color: 0xEF4444), Opt(title: "Violet Accent", label: "Violet", value: "violet", color: 0x8B5CF6)], place: "Homepage"),
    ShopItem(title: "Temperature Colors", detail: "The big temperature turns blue when it's cold and orange to red when it's hot.", cost: 35, cat: "homepage", kind: "Look",
             strip: [0x93C5FD, 0x7DD3FC, 0xA7F3D0, 0xFDE68A, 0xFDBA74, 0xF87171], pref: "tempColors", type: "toggle", place: "Homepage"),
    ShopItem(title: "Sky Effects", detail: "Falling snow, drifting fog, wind streaks and heat shimmer when it's really happening.", cost: 90, cat: "homepage", kind: "Live effect", pref: "sky", type: "toggle", place: "Homepage"),
    ShopItem(title: "Forecaster Stats", detail: "A card with your challenge history: how far off each guess was, exact hits and best streak.", cost: 75, cat: "homepage", kind: "Card", pref: "stats", type: "toggle", place: "Homepage"),
    ShopItem(title: "Name badges", detail: "A badge next to your name.", cost: 50, cat: "homepage", kind: "Badge", pref: "badge", type: "choice",
             options: [Opt(title: "", label: "No badge", value: "", color: nil), Opt(title: "Storm Chaser Badge", label: "Storm Chaser", value: "storm", color: 0xF59E0B),
                       Opt(title: "Sharpshooter Badge", label: "Sharpshooter", value: "sharp", color: 0x34D399, needsExact: true)], place: "Homepage and apps"),
    ShopItem(title: "Theme Vault", detail: "Every premium theme in one unlock.", cost: 220, cat: "themes", kind: "Theme bundle", strip: [0xE5281E, 0xFF8A3D, 0xFF4F8B, 0x4FB8FF]),
    ShopItem(title: "Storm Mode", detail: "High-contrast theme for warning days.", cost: 80, cat: "themes", kind: "Theme", strip: [0x1A0508, 0x7A0710, 0xE5281E], theme: true),
    ShopItem(title: "Sunset Drive Theme", detail: "Warm orange, pink and purple.", cost: 95, cat: "themes", kind: "Theme", strip: [0xFF8A3D, 0xFF4F8B, 0x6B3FD1], theme: true),
    ShopItem(title: "Ice Blue Theme", detail: "Cold blue with crisp cyan highlights.", cost: 95, cat: "themes", kind: "Theme", strip: [0x0B2A4A, 0x4FB8FF, 0xDFF6FF], theme: true),
    ShopItem(title: "Radar Plus", detail: "Brighter warning outlines and a light radar glow.", cost: 150, cat: "radar", kind: "Radar", strip: [0x3AD04A, 0xE8E000, 0xFF8A00, 0xE5281E, 0xC43CFF]),
    ShopItem(title: "Glass Boost", detail: "Stronger glass blur and depth on cards.", cost: 60, cat: "extras", kind: "Look"),
    ShopItem(title: "Compact Mode", detail: "Tighter cards so more weather fits on screen.", cost: 45, cat: "extras", kind: "Layout"),
    ShopItem(title: "Header Glow", detail: "A soft glow on the app header.", cost: 55, cat: "extras", kind: "Look"),
    ShopItem(title: "Streak Freeze", detail: "Keeps your forecast challenge streak alive if you miss a day. You can hold two.", cost: 40, cat: "challenge", kind: "Forecast challenge", consumable: true),
]
private let cats = [("all", "All"), ("homepage", "Homepage"), ("themes", "Themes"), ("radar", "Radar"), ("extras", "Extras"), ("challenge", "Challenge")]

private func key(_ t: String) -> String { ("owned_" + t).replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression) }
private func legacy(_ t: String) -> String { ("owned." + t).replacingOccurrences(of: "[^a-zA-Z0-9.]", with: "_", options: .regularExpression) }
private func has(_ u: JSON?, _ t: String) -> Bool { u.map { $0.b(key(t)) || $0.b(legacy(t)) } ?? false }
private func exactCount(_ d: JSON?) -> Int { (d?.o("forecastGame")?.o("guesses") ?? [:]).values.filter { ($0 as? JSON)?.i("off", -1) == 0 }.count }

struct ShopView: View {
    @EnvironmentObject var account: Account
    @State private var data: JSON?
    @State private var cat = "all"
    @State private var busy = false
    @State private var toast: String?
    @State private var reload = 0

    var body: some View {
        let pts = data?.i("points") ?? 0, unlocks = data?.o("unlocks"), prefs = data?.o("webPrefs")
        let freezes = data?.o("forecastGame")?.i("freezes") ?? 0
        ScrollView {
            VStack(spacing: 12) {
                GlassCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.session == nil ? "–" : data == nil ? "…" : pts.formatted()).font(.system(size: 36, weight: .light)).foregroundStyle(Wp.text)
                            Text(account.session == nil ? "Sign in to see your points" : "points · same balance as weatherpower.app").font(.footnote).foregroundStyle(Wp.text2)
                        }
                        Spacer()
                        if account.session == nil { NavigationLink("Sign in") { AccountView() }.foregroundStyle(Wp.accentText) }
                    }
                }
                VStack(spacing: 0) {
                    SectionLabel(text: "Earn points")
                    ForEach([("Daily forecast challenge", "up to 18 a day"), ("7 days in a row", "+20"), ("Storm report", "+25"), ("Storm Passport warning", "+1 each")], id: \.0) { r in
                        HStack { Text(r.0).foregroundStyle(Wp.text); Spacer(); Text(r.1).foregroundStyle(Wp.accentText) }.padding(.horizontal, 20).padding(.vertical, 8)
                    }
                }
                ChipRow(items: cats, selected: cat) { cat = $0 }.padding(.top, 8)
                ForEach(items.filter { cat == "all" || $0.cat == cat }) { it in
                    GlassCard {
                        Text(it.kind.uppercased()).font(.caption2.weight(.medium)).kerning(1).foregroundStyle(Wp.accentText)
                        Text(it.title).font(.title3).foregroundStyle(Wp.text)
                        if !it.strip.isEmpty { HStack(spacing: 0) { ForEach(Array(it.strip.enumerated()), id: \.offset) { Rectangle().fill(Color(hex: $0.1)) } }.frame(height: 8).clipShape(Capsule()) }
                        Text(it.detail).font(.subheadline).foregroundStyle(Wp.text2)
                        if it.type == "choice" {
                            let cur = prefs?.s(it.pref ?? "") ?? ""
                            ForEach(it.options) { o in
                                let mine = o.title.isEmpty || has(unlocks, o.title)
                                HStack {
                                    Circle().fill(o.color.map { Color(hex: $0) } ?? Wp.surface2).frame(width: 16, height: 16)
                                    Text(o.label).foregroundStyle(Wp.text)
                                    Spacer()
                                    if mine && cur == o.value { Pill(text: "In use", color: Wp.accentText) }
                                    else if mine { if account.session != nil { small("Use") { setPref(it.pref!, o.value) } } }
                                    else { buyAction(pts, it.cost, o.needsExact && account.session != nil && exactCount(data) < 1 ? "Needs an exact guess" : nil) { buy(it, o) } }
                                }
                            }
                            Text("\(it.cost) pts each · \(it.place)").font(.caption).foregroundStyle(Wp.text3)
                        } else {
                            let own = !it.consumable && (has(unlocks, it.title) || (it.theme && has(unlocks, "Theme Vault")))
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("\(it.cost) pts").font(.body.weight(.medium)).foregroundStyle(Wp.text)
                                    Text(it.consumable ? (account.session != nil ? "You have \(freezes) of 2" : "Forecast challenge") : it.place).font(.caption).foregroundStyle(Wp.text3)
                                }
                                Spacer()
                                if own && it.type == "toggle" { Toggle("", isOn: Binding(get: { prefs?.b(it.pref!) == true }, set: { setPref(it.pref!, $0) })).labelsHidden() }
                                else if own { Pill(text: "Owned", color: Wp.accentText) }
                                else if it.consumable && freezes >= 2 { Pill(text: "Holding 2", color: Wp.text2) }
                                else { buyAction(pts, it.cost, nil) { buy(it, nil) } }
                            }
                        }
                    }
                }
                Text("Unlocks are shared with weatherpower.app. Homepage items show on the website wherever you're signed in.")
                    .font(.footnote).foregroundStyle(Wp.text3).padding(20)
            }
        }
        .background(Wp.ground)
        .navigationTitle("Shop").navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let t = toast { Text(t).font(.subheadline).padding(.horizontal, 16).padding(.vertical, 12).glass(12).padding(.bottom, 24)
                .task { try? await Task.sleep(nanoseconds: 3_200_000_000); toast = nil } }
        }
        .task(id: "\(account.session?.uid ?? "")\(reload)") {
            guard let uid = account.session?.uid else { data = nil; return }
            do { data = (try await Rtdb.get("users/\(uid)") as? JSON) ?? [:] } catch { toast = error.localizedDescription }
        }
    }

    private func small(_ l: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Text(l).font(.subheadline).foregroundStyle(Wp.text).padding(.horizontal, 14).padding(.vertical, 7).background(Wp.surface2, in: Capsule()) }.buttonStyle(.plain)
    }
    @ViewBuilder private func buyAction(_ pts: Int, _ cost: Int, _ blocked: String?, _ buy: @escaping () -> Void) -> some View {
        if account.session == nil { NavigationLink { AccountView() } label: { Text("Sign in").font(.subheadline).foregroundStyle(Wp.text).padding(.horizontal, 14).padding(.vertical, 7).background(Wp.surface2, in: Capsule()) } }
        else if let b = blocked { Text(b).font(.footnote).foregroundStyle(Wp.text3) }
        else if pts < cost { Text("Need \(cost - pts) more").font(.footnote).foregroundStyle(Wp.text3) }
        else { Button(action: buy) { Text("Unlock").font(.subheadline.weight(.medium)).foregroundStyle(Wp.onAccent).padding(.horizontal, 16).padding(.vertical, 8).background(busy ? Wp.surface2 : Wp.accent, in: Capsule()) }.buttonStyle(.plain).disabled(busy) }
    }

    private func buy(_ it: ShopItem, _ opt: Opt?) {
        guard let uid = account.session?.uid else { return }
        busy = true
        let title = opt?.title ?? it.title
        Task {
            let why: String?
            do {
                why = try await Rtdb.transaction("users/\(uid)") { d in
                    let have = d.i("points")
                    if have < it.cost { return "Not enough points yet." }
                    if opt?.needsExact == true && exactCount(d) < 1 { return "Get one exact guess in the forecast challenge first." }
                    if it.consumable {
                        var g = d.o("forecastGame") ?? [:]
                        if g.i("freezes") >= 2 { return "You already hold two Streak Freezes." }
                        g["freezes"] = g.i("freezes") + 1; d["forecastGame"] = g
                    } else {
                        var u = d.o("unlocks") ?? [:]
                        if has(u, title) { return "You already own this." }
                        u[key(title)] = true; d["unlocks"] = u
                        if let p = it.pref { var w = d.o("webPrefs") ?? [:]; w[p] = opt.map { $0.value as Any } ?? true; d["webPrefs"] = w }
                    }
                    d["points"] = have - it.cost
                    return nil
                }
            } catch { why = error.localizedDescription }
            toast = why ?? (it.consumable ? "Streak Freeze added." : "\(title) unlocked.")
            busy = false; reload += 1
        }
    }

    private func setPref(_ pref: String, _ value: Any) {
        guard let uid = account.session?.uid else { return }
        Task {
            let off = (value as? String) == "" || (value as? Bool) == false
            do { try await Rtdb.put("users/\(uid)/webPrefs/\(pref)", off ? (NSNull() as Any) : value) } catch { toast = error.localizedDescription }
            reload += 1
        }
    }
}

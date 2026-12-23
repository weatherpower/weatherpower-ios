import SwiftUI
import MapLibre

// Radar 4.0 map popups: the rn-wpop warning card, the MD card, and the rn-modal details.

private let popBg = Color(hex: 0x181B21)
private let mdBg = Color(hex: 0x232427)
private let label = Color(hex: 0x9CA3AF)
private let pink = Color(hex: 0xFF4FD8)
private let lvlColor: [String: Color] = ["VERY LOW": Color(hex: 0x94A3B8), "LOW": Color(hex: 0xFACC15), "MODERATE": Color(hex: 0xF87171), "HIGH": Color(hex: 0xE879F9)]
private let short: [(String, String)] = [("2+ tornadoes", "Tornado"), ("1+ strong tornado (EF2+)", "EF2+ Tornado"), ("10+ severe wind events", "60+ mph Wind"),
                                         ("1+ wind event ≥ 65 kt", "75+ mph Wind"), ("10+ severe hail events", "1\"+ Hail"), ("1+ hail event ≥ 2\"", "2\"+ Hail")]

private struct PopRow: Hashable { let label: String; let value: String; var color: Color? = nil }

private func shortTime(_ d: Date) -> String { Fmt.time(d, "MMM d, h:mm a") }
private func left(_ d: Date) -> String { let m = max(0, Int((d.timeIntervalSinceNow / 60).rounded())); return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m" }
private func level(_ v: String) -> String { let n = Int(v.filter(\.isNumber)) ?? 0; return n >= 70 ? "HIGH" : n >= 30 ? "MODERATE" : n > 0 ? "LOW" : "VERY LOW" }
private func titleCase(_ s: String) -> String { s.lowercased().capitalized }
private func firstMatch(_ p: String, _ t: String) -> String? {
    guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), m.numberOfRanges > 1, let g = Range(m.range(at: 1), in: t) else { return nil }
    return String(t[g])
}

private func warningHail(_ a: MapAlert) -> String {
    var v = a.param("maxHailSize").ifEmpty(a.param("hailTag"))
    if v.isEmpty { v = firstMatch(#"HAIL(?:\s+SIZE)?\s*(?:\.\.\.|[:=])\s*([\d.]+)\s*(?:IN|INCH|")"#, a.description) ?? firstMatch(#"hail\s+(?:up to\s+)?([\d.]+)\s*inch"#, a.description) ?? "" }
    if v.isEmpty { return "Not specified" }
    guard let n = Double(v) else { return v }
    return n > 0 ? "\(n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(n)) : String(n)) in" : "No hail indicated"
}

/// The popup rows, ported from Radar 4.0 alerts.js rows().
private func rows(_ a: MapAlert) -> [PopRow] {
    var out: [PopRow] = []
    if a.ends < .distantFuture.addingTimeInterval(-86400) { out.append(PopRow(label: "Expires", value: "\(shortTime(a.ends)) (\(left(a.ends)))")) }
    let probs = Dictionary(a.watch?.probs ?? [], uniquingKeysWith: { x, _ in x })
    if !probs.isEmpty {
        for (k, l) in short { if let v = probs[k] { let lv = level(v); out.append(PopRow(label: l, value: "\(lv == "VERY LOW" ? "Very low" : titleCase(lv)) (\(v))", color: lvlColor[lv])) } }
        return out
    }
    let f = a.flags
    if f.emergency { out.append(PopRow(label: "Threat", value: "TORNADO EMERGENCY", color: pink)) } else if f.pds { out.append(PopRow(label: "Threat", value: "Particularly dangerous", color: pink)) }
    let tag = a.param("tornadoDetection")
    if !tag.isEmpty { out.append(PopRow(label: "Tornado", value: titleCase(tag))) } else if f.tornadoPossible { out.append(PopRow(label: "Tornado", value: "Possible")) }
    let dmg = a.param("tornadoDamageThreat").ifEmpty(a.param("thunderstormDamageThreat")).ifEmpty(a.param("damageThreat"))
    if !dmg.isEmpty { out.append(PopRow(label: "Damage", value: titleCase(dmg))) }
    let hail = a.param("maxHailSize"), wind = a.param("maxWindGust")
    if f.severe || !hail.isEmpty { out.append(PopRow(label: "Hail", value: warningHail(a))) }
    if (Double(firstMatch(#"([\d.]+)"#, wind) ?? "") ?? 0) > 0 { out.append(PopRow(label: "Wind", value: wind.replacingOccurrences(of: "MPH", with: "mph"))) }
    if tag.isEmpty && hail.isEmpty && wind.isEmpty && !a.area.isEmpty { out.append(PopRow(label: "Area", value: a.area.split(separator: ";").prefix(3).joined(separator: ";").trimmingCharacters(in: .whitespaces))) }
    return out
}

/// The popup, pinned to the tapped point: above it with a tip pointing down, or below when there's no room.
struct MapPopup: View {
    let map: MLNMapView
    let pick: MapPick
    let tick: Int
    @Binding var index: Int
    let open: (MapItem) -> Void
    @State private var height: CGFloat = 140
    @State private var now = Date()

    var body: some View {
        GeometryReader { g in
            let pt = map.convert(pick.at, toPointTo: map)
            let w = min(320, g.size.width - 24)
            let above = pt.y - height - 14 > 72
            let x = min(max(pt.x, 12 + w / 2), g.size.width - 12 - w / 2)
            let item = pick.items[min(index, pick.items.count - 1)]
            VStack(spacing: 0) {
                if !above { Tip(up: true).fill(tipColor(item)).frame(width: 16, height: 8).offset(x: pt.x - x) }
                card(item).frame(width: w)
                if above { Tip(up: false).fill(tipColor(item)).frame(width: 16, height: 8).offset(x: pt.x - x) }
            }
            .background(GeometryReader { c in Color.clear.onAppear { height = c.size.height - 8 }.onChange(of: c.size.height) { _, h in height = h - 8 } })
            .position(x: x, y: above ? pt.y - (height + 8) / 2 - 4 : pt.y + (height + 8) / 2 + 4)
            .id(tick)
        }
        .ignoresSafeArea(edges: .top)
        .task { while !Task.isCancelled { try? await Task.sleep(nanoseconds: 30_000_000_000); now = Date() } }
    }

    private func tipColor(_ i: MapItem) -> Color { if case .md = i { return mdBg }; return popBg }

    @ViewBuilder private func card(_ item: MapItem) -> some View {
        switch item {
        case .warn(let a): warnCard(a)
        case .md(let m): mdCard(m)
        }
    }

    private func warnCard(_ a: MapAlert) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(a.event).font(.system(size: 15, weight: .bold)).foregroundStyle(Color(css: a.color) ?? .white).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button { open(.warn(a)) } label: {
                    Text("i").font(.system(size: 15, weight: .bold, design: .serif)).italic().foregroundStyle(Color(hex: 0x60A5FA))
                        .frame(width: 26, height: 26).overlay(Circle().strokeBorder(Color(hex: 0x60A5FA), lineWidth: 1.6))
                }
            }
            ForEach(rows(a), id: \.self) { r in
                (Text("\(r.label): ").foregroundColor(label) + Text(r.value).bold().foregroundColor(r.color ?? Wp.text)).font(.system(size: 13))
            }
            pager
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(popBg, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.1), lineWidth: 1))
        .contentShape(Rectangle()).onTapGesture {}
    }

    private func mdCard(_ m: Mcd) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mesoscale Discussion \(m.number)").font(.system(size: 16, weight: .bold)).foregroundStyle(Color(hex: 0xFF3946))
            if let e = m.expires { (Text("Expires: ").foregroundColor(label) + Text("\(shortTime(e)) (\(left(e)))").bold().foregroundColor(Wp.text)).font(.system(size: 13)) }
            pager
        }
        .padding(EdgeInsets(top: 14, leading: 12, bottom: 12, trailing: 42)).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            Button { open(.md(m)) } label: { Image(systemName: "info.circle").font(.system(size: 22)).foregroundStyle(Color(hex: 0x59CAFF)) }.padding(10)
        }
        .background(mdBg, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(hex: 0x6B6C70), lineWidth: 1))
        .contentShape(Rectangle()).onTapGesture {}
    }

    @ViewBuilder private var pager: some View {
        if pick.items.count > 1 {
            HStack(spacing: 8) {
                pagerButton("chevron.left") { index = (index - 1 + pick.items.count) % pick.items.count }
                Spacer()
                ForEach(0..<pick.items.count, id: \.self) { i in Circle().fill(i == index ? Color.white : Color.white.opacity(0.3)).frame(width: 6, height: 6) }
                Spacer()
                pagerButton("chevron.right") { index = (index + 1) % pick.items.count }
            }.padding(.top, 4)
        }
    }
    private func pagerButton(_ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(.white).frame(width: 26, height: 26).background(Color(hex: 0x2D333D), in: Circle()) }
    }
}

private struct Tip: Shape {
    let up: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if up { p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)) }
        else { p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)) }
        p.closeSubpath(); return p
    }
}

// MARK: - details (rn-modal)

private struct RnModal<Content: View>: View {
    let title: String
    var color: Color = Wp.text
    let close: () -> Void
    @ViewBuilder var content: Content
    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Text(title).font(.system(size: 18, weight: .bold)).foregroundStyle(color)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Wp.text2).frame(width: 30, height: 30) }
                }
                ScrollView { VStack(alignment: .leading, spacing: 12) { content }.frame(maxWidth: .infinity, alignment: .leading) }
            }
            .padding(18)
            .background(Color(hex: 0x0F1620), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(red: 148 / 255, green: 197 / 255, blue: 1, opacity: 0.17), lineWidth: 1))
            .padding(.horizontal, 16).padding(.vertical, 60)
        }
    }
}

/// NWS text reflowed: wrapped lines joined, "- " bullets and blank-line paragraphs kept.
func reflowNws(_ t: String) -> String {
    t.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: #"\n\s*\n"#, with: "\u{1}", options: .regularExpression)
        .components(separatedBy: "\u{1}")
        .map { p in
            p.replacingOccurrences(of: #"\s*\n\s*(?=- |\* )"#, with: "\u{0}", options: .regularExpression)
                .replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: "... - ", with: "...\u{0}- ")
                .replacingOccurrences(of: "\u{0}", with: "\n")
                .trimmingCharacters(in: .whitespaces)
        }
        .filter { !$0.isEmpty }.joined(separator: "\n\n")
}

private struct TextSection: View {
    let title: String; let text: String
    var body: some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(label)
                Text(reflowNws(text)).font(.system(size: 14)).foregroundStyle(Wp.text).textSelection(.enabled)
            }
        }
    }
}

struct AlertDetails: View {
    let a: MapAlert
    let zoom: () -> Void
    let focus: () -> Void
    let close: () -> Void
    var body: some View {
        RnModal(title: a.event, color: Color(css: a.color) ?? Wp.text, close: close) {
            Text("\(a.sender) · Issued \(shortTime(a.onset))" + (a.ends < .distantFuture.addingTimeInterval(-86400) ? " · Until \(shortTime(a.ends))" : ""))
                .font(.system(size: 13)).foregroundStyle(Wp.text2)
            let tags = MapAlerts.tags(a)
            if !tags.isEmpty { HStack { ForEach(tags, id: \.self) { Text($0).font(.caption.weight(.bold)).foregroundStyle(pink).padding(.horizontal, 8).padding(.vertical, 3).background(pink.opacity(0.14), in: Capsule()) } } }
            if let w = a.watch {
                Text("Watch \(w.number)" + (w.pds ? " · PDS" : "")).font(.system(size: 14, weight: .semibold)).foregroundStyle(Wp.text)
                ForEach(w.probs, id: \.0) { k, v in
                    HStack { Text(k).foregroundStyle(Wp.text2); Spacer(); Text("\(v) · \(level(v) == "VERY LOW" ? "Very low" : titleCase(level(v)))").bold().foregroundStyle(lvlColor[level(v)] ?? Wp.text) }.font(.system(size: 13))
                }
            }
            TextSection(title: "Areas", text: a.area)
            TextSection(title: "Details", text: a.description)
            TextSection(title: "What to do", text: a.instruction)
            HStack(spacing: 10) {
                Button("Zoom to alert", action: zoom).buttonStyle(SecondaryButtonStyle())
                Button("Highlight (focus mode)", action: focus).buttonStyle(PrimaryButtonStyle())
            }.font(.system(size: 14))
        }
    }
}

struct McdDetails: View {
    let m: Mcd
    let close: () -> Void
    @State private var t: McdText?
    @State private var failed = false
    @State private var full = false
    var body: some View {
        RnModal(title: "Mesoscale Discussion \(m.number)", color: Color(hex: 0xFF3946), close: close) {
            if let t {
                if !t.concerning.isEmpty { Text(t.concerning).font(.system(size: 15, weight: .semibold)).foregroundStyle(Wp.text) }
                VStack(alignment: .leading, spacing: 4) {
                    if !t.prob.isEmpty { row("Watch probability", t.prob) }
                    if let e = t.expires ?? m.expires { row("Expires", "\(shortTime(e)) (\(left(e)))") }
                    if !t.wind.isEmpty { row("Wind", t.wind) }
                    if !t.hail.isEmpty { row("Hail", "\(t.hail) in") }
                }
                TextSection(title: "Areas affected", text: t.areas)
                TextSection(title: "Summary", text: t.summary)
                TextSection(title: "Discussion", text: t.discussion)
                Button(full ? "Hide full text" : "Full text") { full.toggle() }.font(.system(size: 14, weight: .medium)).foregroundStyle(Wp.accentText)
                if full { Text(reflowNws(t.raw)).font(.system(size: 13)).foregroundStyle(Wp.text2).textSelection(.enabled) }
            } else if failed {
                Text("The SPC text isn't available right now.").foregroundStyle(Wp.text2)
            } else { ProgressView().frame(maxWidth: .infinity) }
        }
        .task { t = await Mcds.shared.text(m.num); failed = t == nil }
    }
    private func row(_ k: String, _ v: String) -> some View { (Text("\(k): ").foregroundColor(label) + Text(v).bold().foregroundColor(Wp.text)).font(.system(size: 13)) }
}

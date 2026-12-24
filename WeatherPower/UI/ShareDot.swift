import SwiftUI
import MapLibre

/// "Share location with Josh" (Radar → tools): viewers who turn this on show up as a dot on the WeatherPower Live map in
/// WeBot Studio and on the stream, in the dot style they picked. Same data as Android data/Viewers.kt.
///
/// Only the town of the place shown on Today is shared, rounded to about 6 miles, plus the first name on the account.
/// Never the exact spot. It's off until the viewer turns it on, and turning it off deletes the entry.
/// Stored at `viewers/{uid}`: only that viewer can write it and only admins can read it.
enum Viewers {
    struct Dot: Identifiable { let key, label: String; let color: UInt32; var id: String { key } }
    static let dots = [Dot(key: "dot", label: "Classic", color: 0x33D4FF), Dot(key: "ring", label: "Ring", color: 0x4ADE80), Dot(key: "star", label: "Star", color: 0xFFC83D),
                       Dot(key: "heart", label: "Heart", color: 0xFF5FA2), Dot(key: "bolt", label: "Bolt", color: 0xFFE066), Dot(key: "diamond", label: "Diamond", color: 0xB48CFF)]
    static func dot(_ key: String?) -> Dot { dots.first { $0.key == key } ?? dots[0] }

    private static var d: UserDefaults { Prefs.shared.d }
    static var shareTown: Bool { get { d.bool(forKey: "shareTown") } set { d.set(newValue, forKey: "shareTown") } }
    static var dotStyle: String { get { d.string(forKey: "dotStyle") ?? "dot" } set { d.set(newValue, forKey: "dotStyle") } }

    struct Town { let name, region: String; let lat, lon: Double }
    /// The place Today is showing (your location's town when Today follows you), rounded to 0.1°.
    static func town() -> Town? {
        let pr = Prefs.shared
        guard let p = (pr.selected == Place.gpsID ? pr.lastGps : pr.places.first { $0.id == pr.selected }) ?? pr.lastGps ?? pr.places.first else { return nil }
        func r(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        return Town(name: String(p.name.prefix(40)), region: String(p.region.prefix(30)), lat: r(p.lat), lon: r(p.lon))
    }

    /// Sends the town and dot when they changed (or once a day so the map knows who's still around); removes it when sharing is off.
    static func sync() async throws {
        guard let s = await Account.shared.session else { return }
        if !shareTown {
            if d.string(forKey: "sharedTown") != nil { try await Rtdb.delete("viewers/\(s.uid)"); d.removeObject(forKey: "sharedTown") }
            return
        }
        guard let t = town() else { return }
        let key = "\(t.name)|\(t.region)|\(t.lat)|\(t.lon)|\(dot(dotStyle).key)"
        if key == d.string(forKey: "sharedTown") && Date().timeIntervalSince1970 - d.double(forKey: "sharedAt") < 86400 { return }
        let first = s.name.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map { String($0.prefix(20)) } ?? ""
        try await Rtdb.put("viewers/\(s.uid)", ["name": first.isEmpty ? "Viewer" : first,
                                                "town": ["name": t.name, "region": t.region, "lat": t.lat, "lon": t.lon] as JSON,
                                                "dot": dot(dotStyle).key, "at": Int(Date().timeIntervalSince1970 * 1000)] as JSON)
        d.set(key, forKey: "sharedTown"); d.set(Date().timeIntervalSince1970, forKey: "sharedAt")
    }
}

/// The same dot shapes Studio and the stream draw.
struct ViewerDot: View {
    let key: String
    var size: CGFloat = 34
    var body: some View {
        let d = Viewers.dot(key), c = Color(hex: d.color)
        ZStack {
            Circle().fill(c.opacity(0.25)).frame(width: size * 0.96, height: size * 0.96)
            switch d.key {
            case "ring":
                Circle().strokeBorder(c, lineWidth: size * 0.13).frame(width: size * 0.67, height: size * 0.67)
                Circle().fill(.white).frame(width: size * 0.16, height: size * 0.16)
            case "star": DotShape(kind: "star").fill(c).overlay(DotShape(kind: "star").stroke(.white, lineWidth: size * 0.06))
            case "heart": DotShape(kind: "heart").fill(c).overlay(DotShape(kind: "heart").stroke(.white, lineWidth: size * 0.06))
            case "bolt": DotShape(kind: "bolt").fill(c).overlay(DotShape(kind: "bolt").stroke(.white, lineWidth: size * 0.06))
            case "diamond": DotShape(kind: "diamond").fill(c).overlay(DotShape(kind: "diamond").stroke(.white, lineWidth: size * 0.06))
            default: Circle().fill(c).overlay(Circle().stroke(.white, lineWidth: size * 0.06)).frame(width: size * 0.52, height: size * 0.52)
            }
        }.frame(width: size, height: size)
    }
}

private struct DotShape: Shape {
    let kind: String
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
        var p = Path()
        switch kind {
        case "star":
            for i in 0..<10 {
                let rad = (i % 2 == 0 ? 0.40 : 0.17) * s, a = (-90 + Double(i) * 36) * .pi / 180
                let q = CGPoint(x: r.midX + rad * cos(a), y: r.midY + rad * sin(a))
                if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
            }
        case "heart":
            p.move(to: pt(0.5, 0.80))
            p.addCurve(to: pt(0.5, 0.33), control1: pt(0.10, 0.52), control2: pt(0.14, 0.16))
            p.addCurve(to: pt(0.5, 0.80), control1: pt(0.86, 0.16), control2: pt(0.90, 0.52))
        case "bolt": p.addLines([pt(0.56, 0.10), pt(0.24, 0.54), pt(0.46, 0.54), pt(0.40, 0.90), pt(0.76, 0.42), pt(0.53, 0.42)])
        default: p.addLines([pt(0.50, 0.10), pt(0.86, 0.50), pt(0.50, 0.90), pt(0.14, 0.50)])
        }
        p.closeSubpath()
        return p
    }
}

/// Radar → tools → Share location with Josh.
struct ShareDotTool: View {
    let map: MLNMapView?
    @Binding var pins: [MapPin]
    let redraw: () -> Void
    @ObservedObject private var account = Account.shared
    @State private var on = Viewers.shareTown
    @State private var pick = Viewers.dot(Viewers.dotStyle).key
    @State private var note: String?
    private var town: Viewers.Town? { Viewers.town() }

    var body: some View {
        List {
            if account.session == nil {
                Text("Sign in to share your location. Open More and tap your account at the top.").foregroundStyle(Wp.text2)
            } else {
                Section {
                    Toggle(isOn: $on) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Share my location")
                            Text("Josh sees your first name and \(town?.name ?? "your town") on his map. The stream shows towns only.").font(.caption).foregroundStyle(Wp.text2)
                        }
                    }
                    .onChange(of: on) { Viewers.shareTown = on; save() }
                }
                Section("Your dot") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Viewers.dots) { d in
                                Button { pick = d.key; Viewers.dotStyle = d.key; if on { save() } } label: {
                                    VStack(spacing: 4) {
                                        ViewerDot(key: d.key)
                                        Text(d.label).font(.caption).foregroundStyle(d.key == pick ? Wp.text : Wp.text2)
                                    }
                                    .frame(width: 72).padding(.vertical, 10)
                                    .background(d.key == pick ? Wp.accentContainer.opacity(0.45) : Wp.surface2, in: RoundedRectangle(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(d.key == pick ? Wp.accent : .clear, lineWidth: 2))
                                }.buttonStyle(.plain)
                            }
                        }.padding(.vertical, 4)
                    }
                    Text(town == nil ? "Add a place on Today first. Your dot goes on that town."
                         : on ? "Showing at \(town!.name)\(town!.region.isEmpty ? "" : ", \(town!.region)"), never your exact spot. Turn it off anytime and your dot is removed."
                         : "Preview: this is where your dot would go (\(town!.name)). Only your town, never your exact spot.")
                        .font(.caption).foregroundStyle(Wp.text2)
                    if let n = note { Text(n).font(.caption).foregroundStyle(Wp.caution) }
                }
            }
        }
        .onAppear {
            guard let t = town else { return }
            pins.append(MapPin(coord: CLLocationCoordinate2D(latitude: t.lat, longitude: t.lon), title: "Your dot", subtitle: t.name)); redraw()
            map?.setCenter(CLLocationCoordinate2D(latitude: t.lat - 1.1, longitude: t.lon), zoomLevel: 6.5, animated: true)
        }
        .onDisappear { pins.removeAll { $0.title == "Your dot" }; redraw() }
    }

    private func save() {
        Task {
            do { try await Viewers.sync(); note = nil } catch { note = "Couldn't save right now. It'll try again when you open the app." }
        }
    }
}

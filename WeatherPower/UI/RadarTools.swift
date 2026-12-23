import SwiftUI
import MapLibre
import AVFoundation
import CoreLocation

enum RadarTool: String, CaseIterable, Identifiable {
    case route, models, outlook, reports, wewatch, community, sharedot
    var id: String { rawValue }
    var title: String { switch self { case .route: "Route & Navigate"; case .models: "Model Studio"; case .outlook: "Severe Outlook"; case .reports: "Storm Reports"; case .wewatch: "WeWatches"; case .community: "Community"; case .sharedot: "Share location with Josh" } }
    var detail: String {
        switch self {
        case .route: "Driving directions with the weather along the way, spoken turns"
        case .models: "HRRR, NAM, GFS and more, frame by frame"
        case .outlook: "SPC day 1–3 categorical and probability areas"
        case .reports: "Tornado, wind and hail reports from SPC"
        case .wewatch: "WeatherPower watches and live chasers"
        case .community: "Posts from people watching the weather"
        case .sharedot: "Put your dot on the WeatherPower Live map"
        }
    }
    var icon: String { switch self { case .route: "car"; case .models: "square.stack.3d.up"; case .outlook: "exclamationmark.shield"; case .reports: "mappin.and.ellipse"; case .wewatch: "eye"; case .community: "bubble.left.and.bubble.right"; case .sharedot: "mappin.circle" } }
}

/// A picture laid over the map between its corners (model frames). The radar map draws it as a MapLibre image source.
final class PictureOverlay {
    let image: UIImage
    let west, east, south, north: Double
    init(_ image: UIImage, west: Double, east: Double, south: Double, north: Double) {
        self.image = image; self.west = west; self.east = east; self.south = south; self.north = north
    }
}

/// Shared tool layer for the model picture (it lives on the map while the sheet is down).
@MainActor final class ModelLayer: ObservableObject {
    static let shared = ModelLayer()
    @Published var picture: PictureOverlay?
}

struct RadarToolView: View {
    let tool: RadarTool
    let map: MLNMapView?
    @Binding var polys: [ToolPolygon]
    @Binding var lines: [ToolLine]
    @Binding var pins: [MapPin]
    let redraw: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                switch tool {
                case .route: RouteTool(map: map, lines: $lines, pins: $pins, redraw: redraw)
                case .models: ModelTool()
                case .outlook: OutlookTool(polys: $polys, redraw: redraw)
                case .reports: ReportsTool(map: map, pins: $pins, redraw: redraw)
                case .wewatch: WeWatchTool(polys: $polys, pins: $pins, redraw: redraw)
                case .community: CommunityTool(map: map)
                case .sharedot: ShareDotTool(map: map, pins: $pins, redraw: redraw)
                }
            }
            .navigationTitle(tool.title).navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
        }
        .presentationBackground(Color(hex: 0x12161C))
    }
}

// MARK: - Severe Outlook

private struct OutlookTool: View {
    @Binding var polys: [ToolPolygon]
    let redraw: () -> Void
    @State private var day = 1
    @State private var kind = "cat"
    @State private var areas: [ToolsService.Area] = []
    @State private var error: String?
    var body: some View {
        List {
            Picker("Day", selection: $day) { ForEach(1...3, id: \.self) { Text("Day \($0)").tag($0) } }.pickerStyle(.segmented)
            Picker("Kind", selection: $kind) { Text("Categorical").tag("cat"); Text("Tornado").tag("torn"); Text("Wind").tag("wind"); Text("Hail").tag("hail") }.pickerStyle(.segmented)
            if let e = error { Text(e).foregroundStyle(Wp.text2) }
            ForEach(Array(Set(areas.map(\.label))).sorted(), id: \.self) { l in
                let c = areas.first { $0.label == l }?.color ?? "#888888"
                HStack { RoundedRectangle(cornerRadius: 3).fill(Color(css: c) ?? .gray).frame(width: 18, height: 12); Text(l) }
            }
            Button("Clear from map") { polys = []; redraw() }
        }
        .task(id: "\(day)\(kind)") {
            do {
                areas = try await ToolsService.outlook(day: day, kind: kind); error = areas.isEmpty ? "No areas in this outlook." : nil
                polys = areas.flatMap { a in a.rings.filter { !$0.isEmpty }.map { r in ToolPolygon(ring: r, color: UIColor(css: a.color)) } }
                redraw()
            } catch { self.error = "The SPC outlook isn't available right now." }
        }
    }
}

// MARK: - Storm Reports

private struct ReportsTool: View {
    let map: MLNMapView?
    @Binding var pins: [MapPin]
    let redraw: () -> Void
    @State private var yesterday = false
    @State private var list: [ToolsService.Report] = []
    @State private var error: String?
    var body: some View {
        List {
            Picker("", selection: $yesterday) { Text("Today").tag(false); Text("Yesterday").tag(true) }.pickerStyle(.segmented)
            if let e = error { Text(e).foregroundStyle(Wp.text2) }
            let counts = Dictionary(grouping: list, by: \.type).mapValues(\.count)
            if !list.isEmpty { Text(counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key.lowercased())" }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Wp.text2) }
            ForEach(list) { r in
                Button { map?.setCenter(CLLocationCoordinate2D(latitude: r.lat, longitude: r.lon), zoomLevel: zoomFor(meters: 60_000, lat: r.lat), animated: true) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(r.type)\(r.mag.isEmpty || r.mag == "UNK" ? "" : " · \(r.mag)") · \(r.time)Z").font(.body.weight(.medium)).foregroundStyle(color(r.type))
                        Text("\(r.place), \(r.state)").font(.subheadline).foregroundStyle(Wp.text)
                        if !r.comments.isEmpty { Text(r.comments).font(.caption).foregroundStyle(Wp.text2).lineLimit(3) }
                    }
                }
            }
        }
        .task(id: yesterday) {
            do {
                list = try await ToolsService.reports(yesterday: yesterday); error = list.isEmpty ? "No storm reports yet." : nil
                pins = list.map { r in MapPin(coord: CLLocationCoordinate2D(latitude: r.lat, longitude: r.lon), title: r.type, subtitle: "\(r.place), \(r.state)") }
                redraw()
            } catch { self.error = "SPC storm reports aren't available right now." }
        }
    }
    private func color(_ t: String) -> Color { t.lowercased().contains("torn") ? Color(hex: 0xFF4D4D) : t.lowercased().contains("hail") ? Color(hex: 0x4FB8FF) : Color(hex: 0xF5A524) }
}

// MARK: - WeWatches

private struct WeWatchTool: View {
    @Binding var polys: [ToolPolygon]
    @Binding var pins: [MapPin]
    let redraw: () -> Void
    @State private var watches: [ToolsService.WeWatch] = []
    @State private var chasers: [ToolsService.Chaser] = []
    @State private var notice = ""
    @State private var error: String?
    var body: some View {
        List {
            if !notice.isEmpty { Text(notice).font(.subheadline).foregroundStyle(Wp.text2) }
            if let e = error { Text(e).foregroundStyle(Wp.text2) }
            Section("Watches") {
                if watches.isEmpty && error == nil { Text("No WeWatches are active.").foregroundStyle(Wp.text2) }
                ForEach(watches) { w in
                    let t = ToolsService.weWatchTypes[w.kind] ?? (w.kind.capitalized, "#7cc4f5")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(w.title.isEmpty ? "\(t.0) WeWatch" : w.title).font(.body.weight(.semibold)).foregroundStyle(Color(css: t.1) ?? Wp.text)
                        Text("Until \(Fmt.time(w.expires, "EEE h:mm a"))").font(.caption).foregroundStyle(Wp.text2)
                        if !w.summary.isEmpty { Text(w.summary).font(.subheadline).foregroundStyle(Wp.text) }
                        Text([w.wind.isEmpty ? nil : "Wind \(w.wind) mph", w.hail.isEmpty ? nil : "Hail \(w.hail) in", w.tornado.isEmpty ? nil : "Tornado \(w.tornado)"].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Wp.text2)
                    }
                }
            }
            Section("Chasers") {
                ForEach(chasers) { c in HStack { Circle().fill(c.active ? Color.green : Wp.text3).frame(width: 8, height: 8); Text(c.name); Spacer(); Text(c.bio).font(.caption).foregroundStyle(Wp.text2).lineLimit(1) } }
            }
        }
        .task {
            do {
                (watches, chasers, notice) = try await ToolsService.weWatch()
                watches = watches.filter { $0.expires > Date() }
                polys = watches.flatMap { w in w.rings.filter { !$0.isEmpty }.map { r in ToolPolygon(ring: r, color: UIColor(css: (ToolsService.weWatchTypes[w.kind] ?? ("", "#7cc4f5")).1)) } }
                pins = chasers.compactMap { c in c.coord.map { MapPin(coord: $0, title: c.name, subtitle: c.active ? "Chasing now" : "Chaser") } }
                redraw()
            } catch { self.error = "WeWatches aren't available right now." }
        }
    }
}

// MARK: - Community

private struct CommunityTool: View {
    let map: MLNMapView?
    @EnvironmentObject var account: Account
    @State private var posts: [ToolsService.Post] = []
    @State private var text = ""
    @State private var busy = false
    @State private var note: String?
    var body: some View {
        List {
            if account.session != nil {
                Section {
                    TextField("What are you seeing?", text: $text, axis: .vertical).lineLimit(2...5)
                    Button(busy ? "Posting…" : "Post with map location") {
                        busy = true
                        Task {
                            do { try await ToolsService.post(text, at: map?.centerCoordinate); text = ""; posts = (try? await ToolsService.posts()) ?? posts } catch { note = error.localizedDescription }
                            busy = false
                        }
                    }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            } else { Text("Sign in from More to post.").foregroundStyle(Wp.text2) }
            if let n = note { Text(n).foregroundStyle(Wp.danger) }
            ForEach(posts) { p in
                HStack(alignment: .top, spacing: 10) {
                    AvatarView(value: p.avatar, name: p.user, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(p.user).font(.subheadline.weight(.semibold))
                            if p.verified { Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(Wp.accent) }
                            if p.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Wp.text3) }
                            Spacer(); Text(Fmt.ago(p.created)).font(.caption).foregroundStyle(Wp.text3)
                        }
                        Text(p.text).font(.body)
                        HStack {
                            if let c = p.coord { Button { map?.setCenter(c, zoomLevel: zoomFor(meters: 80_000, lat: c.latitude), animated: true) } label: { Label(p.place.ifEmpty("On map"), systemImage: "mappin").font(.caption) }.buttonStyle(.borderless) }
                            Spacer()
                            let mine = account.session.map { p.likes.contains($0.uid) } ?? false
                            Button { Task { try? await ToolsService.like(p.id, !mine); posts = (try? await ToolsService.posts()) ?? posts } } label: {
                                Label("\(p.likes.count)", systemImage: mine ? "heart.fill" : "heart").font(.caption).foregroundStyle(mine ? Color.pink : Wp.text2)
                            }.buttonStyle(.borderless).disabled(account.session == nil)
                        }
                    }
                }.padding(.vertical, 4)
            }
        }
        .task { do { posts = try await ToolsService.posts() } catch { note = "Community posts aren't available right now." } }
        .refreshable { posts = (try? await ToolsService.posts()) ?? posts }
    }
}

// MARK: - Model Studio

private struct ModelTool: View {
    @ObservedObject private var layer = ModelLayer.shared
    @State private var models: [ToolsService.Model] = []
    @State private var fields: [ToolsService.Field] = []
    @State private var model = ""
    @State private var field = ""
    @State private var runs: [ToolsService.Run] = []
    @State private var run = ""
    @State private var hours: [Int] = []
    @State private var hour = 0
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        List {
            if let e = error { Text(e).foregroundStyle(Wp.text2) }
            Picker("Model", selection: $model) { ForEach(models) { Text($0.name).tag($0.id) } }
            Picker("Field", selection: $field) { ForEach(fields.filter { $0.models.isEmpty || $0.models.contains(model) }) { Text($0.name).tag($0.id) } }
            Picker("Run", selection: $run) { ForEach(runs) { Text($0.label).tag($0.id) } }
            if !hours.isEmpty {
                VStack(alignment: .leading) {
                    HStack { Text("Hour +\(hours[min(hour, hours.count - 1)])"); Spacer(); if loading { ProgressView() } }
                    Slider(value: Binding(get: { Double(hour) }, set: { hour = Int($0.rounded()) }), in: 0...Double(max(hours.count - 1, 1)), step: 1)
                }
                if let f = fields.first(where: { $0.id == field }), !f.legend.isEmpty {
                    HStack(spacing: 0) { ForEach(Array(f.legend.enumerated()), id: \.offset) { _, l in Rectangle().fill(Color(css: l.1) ?? .gray).frame(height: 8) } }
                    Text("\(f.name) (\(f.units))").font(.caption).foregroundStyle(Wp.text2)
                }
            }
            Button("Remove from map") { layer.picture = nil }
        }
        .task {
            do { (models, fields) = try await ToolsService.catalog(); model = models.first?.id ?? "" } catch { self.error = "Model Studio isn't available right now." }
        }
        .task(id: model) {
            guard !model.isEmpty else { return }
            if !fields.contains(where: { $0.id == field && ($0.models.isEmpty || $0.models.contains(model)) }) { field = fields.first { $0.models.isEmpty || $0.models.contains(model) }?.id ?? "" }
            runs = (try? await ToolsService.runs(model)) ?? []; run = runs.first?.id ?? ""
        }
        .task(id: "\(model)/\(run)") { guard !run.isEmpty else { return }; hours = (try? await ToolsService.hours(model, run)) ?? []; hour = 0 }
        .task(id: "\(model)/\(run)/\(field)/\(hour)") { await show() }
    }

    private func show() async {
        guard let m = models.first(where: { $0.id == model }), m.extent.count == 4, !run.isEmpty, !field.isEmpty, hours.indices.contains(hour) else { return }
        loading = true; defer { loading = false }
        guard let d = try? await Net.data(ToolsService.frame(model, run, field, hours[hour]), accept: "image/webp,image/*"), let img = UIImage(data: d) else { error = "That frame isn't ready yet."; return }
        error = nil
        layer.picture = PictureOverlay(img, west: m.extent[0], east: m.extent[1], south: m.extent[2], north: m.extent[3])
    }
}

// MARK: - Route & Navigate

private struct RouteTool: View {
    let map: MLNMapView?
    @Binding var lines: [ToolLine]
    @Binding var pins: [MapPin]
    let redraw: () -> Void
    @EnvironmentObject var model: AppModel
    @StateObject private var nav = Navigator()
    @State private var q = ""
    @State private var found: [Place] = []
    @State private var dest: Place?
    @State private var route: ToolsService.Route?
    @State private var stops: [ToolsService.Stop] = []
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        List {
            if nav.active {
                Section("Navigating") {
                    Text(nav.instruction).font(.title3.weight(.semibold))
                    Text(nav.status).font(.subheadline).foregroundStyle(Wp.text2)
                    Toggle("Voice", isOn: Binding(get: { !nav.muted }, set: { nav.muted = !$0 }))
                    Button("End navigation", role: .destructive) { nav.stop() }
                }
            }
            Section {
                TextField("Where to?", text: $q).textInputAutocapitalization(.words)
                ForEach(found) { p in Button(p.label) { dest = p; found = []; q = p.name; Task { await plan() } } }
            }
            if let e = error { Text(e).foregroundStyle(Wp.danger) }
            if busy { ProgressView() }
            if let r = route {
                Section {
                    Text("\(String(format: "%.0f", r.distance / 1609.34)) mi · \(Int(r.duration / 3600))h \(Int(r.duration / 60) % 60)m").font(.headline)
                    if !nav.active { Button("Start navigation") { nav.start(r, stops: stops, reroute: { c in Task { await plan(from: c) } }) }.buttonStyle(PrimaryButtonStyle()) }
                }
                Section("Weather along the way") {
                    ForEach(stops) { s in
                        HStack {
                            Circle().fill([Color.green, Color.yellow, Color.orange, Color.red][min(s.risk, 3)]).frame(width: 8, height: 8)
                            Text("\(Int(s.along / 1609.34)) mi").frame(width: 56, alignment: .leading).foregroundStyle(Wp.text2)
                            Text(Fmt.time(s.eta)).frame(width: 70, alignment: .leading)
                            Image(systemName: WxCode.symbol(s.code, day: true)).symbolRenderingMode(.multicolor)
                            Text(WxCode.label(s.code)).lineLimit(1)
                            Spacer()
                            Text(Fmt.deg(s.temp))
                        }.font(.subheadline)
                    }
                }
            }
        }
        .task(id: q) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if q.count >= 3 && q != dest?.name { found = await ToolsService.geocode(q) } else { found = [] }
        }
    }

    private func plan(from c: CLLocationCoordinate2D? = nil) async {
        guard let d = dest else { return }
        let start = c ?? map?.userLocation?.location?.coordinate ?? model.gps.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        guard let start else { error = "Turn on location to plan a route."; return }
        busy = true; defer { busy = false }
        do {
            let r = try await ToolsService.directions(from: start, to: CLLocationCoordinate2D(latitude: d.lat, longitude: d.lon))
            route = r; error = nil
            stops = (try? await ToolsService.routeWeather(r, depart: Date(), units: model.units)) ?? []
            lines = [ToolLine(coords: r.coords, color: UIColor(Wp.accent))]
            pins = stops.filter { $0.risk >= 2 }.map { s in MapPin(coord: s.coord, title: WxCode.label(s.code), subtitle: "Around \(Fmt.time(s.eta))") }
            redraw()
            if c == nil, let b = Bounds(r.coords) { map?.setVisibleCoordinateBounds(b.mln, edgePadding: UIEdgeInsets(top: 80, left: 40, bottom: 400, right: 40), animated: true, completionHandler: nil) }
            if nav.active { nav.update(r, stops: stops) }
        } catch { self.error = error.localizedDescription }
    }
}

/// Turn-by-turn: follows GPS, speaks each turn, warns about storms ahead, and re-routes after leaving the route.
@MainActor final class Navigator: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var active = false
    @Published var instruction = ""
    @Published var status = ""
    @Published var muted = false
    private let loc = CLLocationManager()
    private let voice = AVSpeechSynthesizer()
    private var route: ToolsService.Route?
    private var stops: [ToolsService.Stop] = []
    private var spoken = Set<String>()
    private var off = 0
    private var reroute: ((CLLocationCoordinate2D) -> Void)?

    func start(_ r: ToolsService.Route, stops: [ToolsService.Stop], reroute: @escaping (CLLocationCoordinate2D) -> Void) {
        route = r; self.stops = stops; self.reroute = reroute; spoken = []; off = 0; active = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        loc.delegate = self; loc.desiredAccuracy = kCLLocationAccuracyBestForNavigation; loc.activityType = .automotiveNavigation
        loc.requestWhenInUseAuthorization(); loc.startUpdatingLocation()
        UIApplication.shared.isIdleTimerDisabled = true
        instruction = r.steps.first?.instruction ?? "Head out"; say("start", instruction)
    }
    func update(_ r: ToolsService.Route, stops: [ToolsService.Stop]) { route = r; self.stops = stops; off = 0 }
    func stop() { active = false; loc.stopUpdatingLocation(); voice.stopSpeaking(at: .immediate); UIApplication.shared.isIdleTimerDisabled = false }

    private func say(_ key: String, _ text: String) {
        guard !spoken.contains(key) else { return }
        spoken.insert(key)
        if !muted { let u = AVSpeechUtterance(string: text); u.voice = AVSpeechSynthesisVoice(language: "en-US"); voice.speak(u) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let c = l.last?.coordinate else { return }
        Task { @MainActor in self.follow(c) }
    }

    private func follow(_ c: CLLocationCoordinate2D) {
        guard active, let r = route, !r.coords.isEmpty else { return }
        // nearest point on the route
        var best = 0, bestD = Double.greatestFiniteMagnitude
        for i in stride(from: 0, to: r.coords.count, by: max(1, r.coords.count / 600)) { let d = ToolsService.meters(c, r.coords[i]); if d < bestD { bestD = d; best = i } }
        if bestD > 120 { off += 1 } else { off = 0 }
        if off >= 4 { off = 0; spoken.removeAll(); say("reroute\(Int(Date().timeIntervalSince1970 / 60))", "Rerouting."); reroute?(c); return }
        let along = r.cum[best]
        if ToolsService.meters(c, r.coords.last!) < 60 { instruction = "You have arrived"; say("arrive", "You have arrived."); stop(); return }
        if let next = r.steps.first(where: { s in (r.coords.firstIndex { ToolsService.meters($0, s.coord) < 15 }.map { r.cum[$0] } ?? 0) > along + 10 }) {
            let i = r.coords.firstIndex { ToolsService.meters($0, next.coord) < 15 } ?? best
            let dist = max(0, r.cum[i] - along)
            instruction = next.instruction
            status = dist > 1609 ? String(format: "In %.1f mi", dist / 1609.34) : "In \(Int(dist * 3.28 / 50) * 50) ft"
            if dist < 1000 && dist > 250 { say("soon:\(i)", "In \(dist > 800 ? "half a mile" : "a quarter mile"), \(next.instruction)") }
            if dist < 120 { say("now:\(i)", next.instruction) }
        }
        if let storm = stops.first(where: { $0.risk >= 2 && $0.along > along && $0.along - along < 40_000 }) {
            say("storm:\(Int(storm.along))", "Heads up. \(WxCode.label(storm.code)) about \(Int((storm.along - along) / 1609.34)) miles ahead.")
        }
    }
}

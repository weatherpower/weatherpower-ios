import SwiftUI
import MapLibre

/// The Tropical Center, ported from Android ui/TropicalScreen.kt: live storms with NHC's forecast cone, track and coastal
/// warnings, the 7-day outlook areas, the outlook text, and when it's quiet, the whole season so far with a timeline,
/// a storm table and a replay of every track. MapLibre on the WeatherPower basemap.
struct TropicalView: View {
    @EnvironmentObject var model: AppModel
    @State private var basin: Tropical.Basin = .atlantic
    @State private var storms: [Tropical.Storm]?
    @State private var outlooks: [Tropical.Outlook] = []
    @State private var season: [Tropical.SeasonStorm]?
    @State private var nhc: Data?
    @State private var error: String?
    @State private var reload = 0
    @State private var picked: String?
    @State private var replayT: Date?
    @State private var playing = false
    @State private var openOutlook = false

    private var basinSeason: [Tropical.SeasonStorm] { (season ?? []).filter { $0.basin == basin } }

    var body: some View {
        let all = storms ?? []
        let here = all.filter { $0.basin == basin || $0.basin == nil }
        ScrollView {
            VStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    TropicalMap(basin: basin, nhc: nhc, season: basinSeason, active: all, picked: picked, replayT: replayT, me: model.place)
                        .frame(height: 340)
                    statusPlate(here)
                    VStack(alignment: .trailing, spacing: 6) {
                        if !basinSeason.isEmpty { mapButton(playing ? "Pause" : "Replay season", playing) { playing.toggle() } }
                        if replayT != nil && !playing { mapButton("Show all", false) { replayT = nil } }
                    }.frame(maxWidth: .infinity, alignment: .topTrailing).padding(10)
                    if let t = replayT {
                        Text(Fmt.time(t, "MMM d, yyyy")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5).background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(10)
                    }
                    legend.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
                }
                .frame(height: 340)

                Picker("Basin", selection: $basin) { ForEach(Tropical.Basin.allCases) { b in Text(b.label + (all.contains { $0.basin == b } ? " •" : "")).tag(b) } }
                    .pickerStyle(.segmented).padding(.horizontal, 16)
                if let e = error { Text(e).font(.subheadline).foregroundStyle(Wp.caution).padding(.horizontal, 20) }

                if storms == nil {
                    Text("Checking the tropics…").foregroundStyle(Wp.text2).padding(20)
                } else if !here.isEmpty {
                    CardTitle(text: "Active now", trailing: "\(here.count) \(here.count == 1 ? "system" : "systems")").padding(.horizontal, 20)
                    ForEach(here) { stormPanel($0) }
                } else {
                    quietPanel(elsewhere: all.count - here.count)
                }

                if let o = outlooks.first(where: { $0.basin == basin }) { outlookPanel(o) }
                seasonSection
                Text("From NOAA's National Hurricane Center. Season tracks are the official best tracks and can change after review.")
                    .font(.caption).foregroundStyle(Wp.text3).padding(20)
            }
        }
        .background(Wp.ground)
        .navigationTitle("Tropical Center").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { reload += 1 } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh") } }
        .task(id: reload) { await load() }
        .task { while !Task.isCancelled { try? await Task.sleep(nanoseconds: 600_000_000_000); reload += 1 } }
        .task(id: "\(playing)-\(basin.rawValue)") { await replay() }
        .onChange(of: basin) { picked = nil; replayT = nil; playing = false }
    }

    private func load() async {
        error = nil
        async let a = try? Tropical.active()
        async let o = Tropical.outlooks()
        async let m = Tropical.map()
        async let s = try? Tropical.season()
        let act = await a
        if let act { storms = act } else { storms = storms ?? []; error = "Couldn't reach the Hurricane Center. Tap refresh to try again." }
        outlooks = await o
        nhc = await m
        season = await s ?? season ?? []
        // start on the basin that has something going on
        if reload == 0, let b = act?.first?.basin { basin = b }
    }

    /// Walks a clock from the first storm to the last; the map only changes a filter each step, so it's light.
    private func replay() async {
        let list = basinSeason
        guard playing, let start = list.map(\.start).min(), let end = list.map(\.end).max() else { return }
        picked = nil
        var t = (replayT.flatMap { $0 < end ? $0 : nil }) ?? start
        while t <= end && !Task.isCancelled {
            replayT = t
            try? await Task.sleep(nanoseconds: 80_000_000)
            t = t.addingTimeInterval(12 * 3600)
        }
        if !Task.isCancelled { replayT = end; playing = false }
    }

    // MARK: pieces

    private func statusPlate(_ here: [Tropical.Storm]) -> some View {
        let text = storms == nil ? "Loading…" : here.isEmpty ? "No active storms" : "\(here.count) active"
        return HStack(spacing: 6) {
            Circle().fill(here.isEmpty ? Wp.good : Color(hex: Tropical.ssColorMph(here.map(\.windMph).max() ?? 0))).frame(width: 8, height: 8)
            Text("\(basin.label.uppercased()) · \(text)").font(.caption.weight(.semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 10).padding(.vertical, 6).background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8)).padding(10)
    }

    private func mapButton(_ label: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(on ? .black : .white)
                .padding(.horizontal, 12).padding(.vertical, 7).background(on ? Color.white : Color.black.opacity(0.6), in: Capsule())
        }.buttonStyle(.plain)
    }

    private var legend: some View {
        HStack(spacing: 4) {
            ForEach(Array(["TD", "TS", "1", "2", "3", "4", "5"].enumerated()), id: \.offset) { i, l in
                Text(l).font(.system(size: 10, weight: .bold)).foregroundStyle(Color(hex: 0x0B1220))
                    .frame(width: 22, height: 16).background(Color(hex: Tropical.ssColors[i + 1]), in: RoundedRectangle(cornerRadius: 3))
            }
        }.padding(5).background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private func stormTag(_ s: Tropical.Storm) -> String { s.category > 0 ? "CAT \(s.category)" : s.windMph >= 39 ? "TS" : "TD" }

    private func stormPanel(_ s: Tropical.Storm) -> some View {
        let color = Color(hex: Tropical.ssColorMph(s.windMph))
        return GlassCard {
            HStack(spacing: 12) {
                Text(stormTag(s)).font(.footnote.weight(.bold)).foregroundStyle(Color(hex: 0x0B1220))
                    .padding(.horizontal, 8).padding(.vertical, 4).background(color, in: RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 0) {
                    Text(s.kind.uppercased()).font(.caption2.weight(.semibold)).kerning(0.6).foregroundStyle(Wp.text3)
                    Text(s.name).font(.title2.weight(.semibold)).foregroundStyle(Wp.text).lineLimit(1)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                fact("Winds", "\(s.windMph) mph"); fact("Pressure", s.pressure.map { "\($0) mb" } ?? "–"); fact("Moving", s.moving.isEmpty ? "–" : s.moving)
            }
            if let p = model.place {
                let (mi, br) = Geo.distanceBearing(p.lat, p.lon, s.lat, s.lon)
                Text("\(Int(mi)) mi \(Geo.compass(br)) of \(p.name)").font(.subheadline).foregroundStyle(Wp.text2)
            }
            HStack {
                if let u = s.updated { Text("Updated \(Fmt.ago(u))").font(.caption).foregroundStyle(Wp.text3) }
                Spacer()
                if let u = s.advisoryUrl, let url = URL(string: u) { Link("NHC advisory", destination: url).font(.footnote.weight(.medium)).foregroundStyle(Wp.accentText) }
            }
        }
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 6).padding(.vertical, 1).padding(.leading, 16).clipShape(RoundedRectangle(cornerRadius: 3)) }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(Wp.text2)
            Text(value).font(.body.weight(.medium)).foregroundStyle(Wp.text).lineLimit(2).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quietPanel(elsewhere: Int) -> some View {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let today = cal.startOfDay(for: Date()), year = cal.component(.year, from: today)
        let (sm, sd) = basin == .eastPacific ? (5, 15) : (6, 1)
        let seasonStart = cal.date(from: DateComponents(year: year, month: sm, day: sd))!
        let end = cal.date(from: DateComponents(year: year, month: 11, day: 30))!
        let start = today > end ? cal.date(byAdding: .year, value: 1, to: seasonStart)! : seasonStart
        let days = cal.dateComponents([.day], from: today, to: start).day ?? 0
        let inSeason = today >= seasonStart && today <= end
        let lastEnd = today > end ? end : cal.date(byAdding: .year, value: -1, to: end)!
        let off = max(1, cal.dateComponents([.day], from: lastEnd, to: start).day ?? 1)
        let p = min(max(1 - Double(days) / Double(off), 0), 1)
        let recapYear = basinSeason.first.map { Calendar(identifier: .gregorian).component(.year, from: $0.start) } ?? year
        return GlassCard {
            Text("NO ACTIVE STORMS").font(.caption2.weight(.bold)).kerning(0.8).foregroundStyle(Wp.good)
            Text("All quiet in the \(basin.label)").font(.title3.weight(.medium)).foregroundStyle(Wp.text)
            Text(inSeason ? "The season runs through November 30." : "The \(String(recapYear)) season is over. The recap is below.").font(.subheadline).foregroundStyle(Wp.text2)
            if elsewhere > 0 { Text("\(elsewhere) active \(elsewhere == 1 ? "system" : "systems") in another basin").font(.subheadline).foregroundStyle(Wp.accentText) }
            if !inSeason {
                Divider().overlay(Wp.line)
                Text("\(days)").font(.system(size: 40, weight: .light)).foregroundStyle(Wp.text)
                Text("days until the \(String(cal.component(.year, from: start))) season starts \(Fmt.time(start, "MMM d"))").font(.subheadline).foregroundStyle(Wp.text2)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Wp.line)
                        Capsule().fill(Wp.accent).frame(width: g.size.width * p)
                    }
                }.frame(height: 4)
            }
        }
    }

    private func outlookPanel(_ o: Tropical.Outlook) -> some View {
        GlassCard {
            CardTitle(text: "Tropical Weather Outlook")
            HStack(spacing: 8) {
                Text("NHC").font(.caption2.weight(.bold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2).background(Color(hex: 0x1D4E89), in: RoundedRectangle(cornerRadius: 3))
                Text(o.issued.isEmpty ? "Latest outlook" : o.issued).font(.caption).foregroundStyle(Wp.text3).lineLimit(1)
            }
            Text(o.text).font(.body).foregroundStyle(Wp.text).lineLimit(openOutlook ? nil : 5)
            Button(openOutlook ? "Show less" : "Read the whole outlook") { openOutlook.toggle() }.font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
        }
    }

    @ViewBuilder private var seasonSection: some View {
        let list = basinSeason
        let year = list.first.map { Calendar(identifier: .gregorian).component(.year, from: $0.start) } ?? Calendar.current.component(.year, from: Date())
        CardTitle(text: "\(String(year)) \(basin.label) season").padding(.horizontal, 20).padding(.top, 8)
        if season == nil {
            Text("Loading this year's storms…").font(.subheadline).foregroundStyle(Wp.text2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
        } else if list.isEmpty {
            Text("No storms tracked in this basin yet this year.").font(.subheadline).foregroundStyle(Wp.text2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
        } else {
            let strongest = list.max { $0.peakKt < $1.peakKt }
            GlassCard {
                HStack {
                    score("\(list.filter(\.named).count)", "Named"); Divider().overlay(Wp.line)
                    score("\(list.filter { $0.peakKt >= 64 }.count)", "Hurricanes"); Divider().overlay(Wp.line)
                    score("\(list.filter { $0.peakKt >= 96 }.count)", "Major")
                }.fixedSize(horizontal: false, vertical: true)
                if let s = strongest, s.peakKt >= 34 {
                    HStack(spacing: 10) {
                        Circle().fill(Color(hex: Tropical.ssColor(s.peakStrength))).frame(width: 10, height: 10)
                        Text("Strongest: \(s.name) · \(s.peakMph) mph · \(s.peakLabel)").font(.subheadline).foregroundStyle(Wp.text2)
                    }
                }
            }
            GlassCard {
                Text("SEASON TIMELINE").font(.caption2.weight(.semibold)).kerning(0.6).foregroundStyle(Wp.text3)
                SeasonTimeline(basin: basin, year: year, list: list, picked: picked) { pick($0) }
                Text("Each bar is a storm, colored by its peak. Tap one to see its track.").font(.caption).foregroundStyle(Wp.text3)
            }
            GlassCard {
                HStack {
                    Text("STORM").frame(maxWidth: .infinity, alignment: .leading); Text("DATES").frame(width: 108, alignment: .leading); Text("PEAK").frame(width: 64, alignment: .trailing)
                }.font(.caption2.weight(.semibold)).foregroundStyle(Wp.text3).padding(.leading, 14)
                ForEach(list) { s in
                    Button { pick(s) } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(hex: Tropical.ssColor(s.peakStrength))).frame(width: 4)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.name).font(s.id == picked ? .body.weight(.semibold) : .body).foregroundStyle(Wp.text).lineLimit(1)
                                Text(s.peakLabel).font(.caption).foregroundStyle(Wp.text2).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text("\(utc(s.start)) – \(utc(s.end))").font(.caption).foregroundStyle(Wp.text2).lineLimit(1).frame(width: 108, alignment: .leading)
                            Text("\(s.peakMph) mph").font(.subheadline).foregroundStyle(Wp.text).lineLimit(1).frame(width: 64, alignment: .trailing)
                        }
                        .padding(.vertical, 4).contentShape(Rectangle())
                        .background(s.id == picked ? Wp.accentContainer.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private func utc(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "MMM d"; f.timeZone = TimeZone(identifier: "UTC"); return f.string(from: d) }

    private func score(_ v: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(v).font(.system(size: 28, weight: .light)).foregroundStyle(Wp.text)
            Text(label).font(.caption).foregroundStyle(Wp.text2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pick(_ s: Tropical.SeasonStorm) {
        playing = false; replayT = nil
        picked = picked == s.id ? nil : s.id
    }
}

/// The season at a glance: a strip from the start of the season to Nov 30 with each storm as a bar from its first to
/// its last advisory, stacked so none overlap, colored by peak strength. Tap a bar to show its track.
private struct SeasonTimeline: View {
    let basin: Tropical.Basin; let year: Int; let list: [Tropical.SeasonStorm]; let picked: String?; let pick: (Tropical.SeasonStorm) -> Void
    var body: some View {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let s0 = cal.date(from: DateComponents(year: year, month: basin == .eastPacific ? 5 : 6, day: basin == .eastPacific ? 15 : 1))!
        let e0 = cal.date(from: DateComponents(year: year, month: 12, day: 1))!
        let a = min(s0, list.map(\.start).min() ?? s0), b = max(e0, list.map(\.end).max() ?? e0)
        let span = max(b.timeIntervalSince(a), 1)
        // stack bars into rows so none overlap
        var rows: [Date] = []
        let placed: [(Tropical.SeasonStorm, Int)] = list.map { s in
            if let i = rows.firstIndex(where: { $0.addingTimeInterval(86400) < s.start }) { rows[i] = s.end; return (s, i) }
            rows.append(s.end); return (s, rows.count - 1)
        }
        let rowH: CGFloat = 12, gap: CGFloat = 4
        let months = (0..<12).compactMap { m -> (String, Double)? in
            guard let d = cal.date(from: DateComponents(year: year, month: m + 1, day: 1)), d >= a, d <= b else { return nil }
            return (Fmt.time(d, "MMM"), d.timeIntervalSince(a) / span)
        }
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    ForEach(Array(months.enumerated()), id: \.offset) { _, m in
                        Rectangle().fill(Wp.line).frame(width: 1, height: CGFloat(max(rows.count, 1)) * (rowH + gap)).offset(x: g.size.width * m.1)
                    }
                    ForEach(Array(placed.enumerated()), id: \.offset) { _, item in
                        let s = item.0, r = item.1
                        let x = g.size.width * s.start.timeIntervalSince(a) / span
                        let w = max(6, g.size.width * s.end.timeIntervalSince(s.start) / span)
                        RoundedRectangle(cornerRadius: 3).fill(Color(hex: Tropical.ssColor(s.peakStrength)))
                            .opacity(picked == nil || picked == s.id ? 1 : 0.35)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(picked == s.id ? Color.white : .clear, lineWidth: 1.5))
                            .frame(width: w, height: rowH).offset(x: x, y: CGFloat(r) * (rowH + gap))
                            .onTapGesture { pick(s) }
                    }
                }
            }.frame(height: CGFloat(max(rows.count, 1)) * (rowH + gap))
            GeometryReader { g in
                ForEach(Array(months.enumerated()), id: \.offset) { _, m in
                    Text(m.0).font(.caption2).foregroundStyle(Wp.text3).offset(x: g.size.width * m.1 + 2)
                }
            }.frame(height: 14)
        }
    }
}

/// The map: NHC layers, season tracks (filtered for the replay and the picked storm), active storm dots and your place.
private struct TropicalMap: UIViewRepresentable {
    let basin: Tropical.Basin
    let nhc: Data?
    let season: [Tropical.SeasonStorm]
    let active: [Tropical.Storm]
    let picked: String?
    let replayT: Date?
    let me: Place?

    func makeCoordinator() -> Coord { Coord() }
    func makeUIView(context: Context) -> MLNMapView {
        let m = MLNMapView(frame: .zero)
        m.attributionButton.isHidden = true; m.logoView.isHidden = true
        m.compassView.isHidden = true; m.isRotateEnabled = false; m.isPitchEnabled = false
        m.delegate = context.coordinator
        let c = basin.camera
        m.setCenter(CLLocationCoordinate2D(latitude: c.0, longitude: c.1), zoomLevel: c.2, animated: false)
        context.coordinator.basin = basin
        Task { m.styleURL = await WPMapStyle.phone() }
        return m
    }
    func updateUIView(_ m: MLNMapView, context: Context) {
        let k = context.coordinator
        k.want = self
        if k.basin != basin {
            k.basin = basin
            let c = basin.camera
            m.setCenter(CLLocationCoordinate2D(latitude: c.0, longitude: c.1), zoomLevel: c.2, animated: true)
        }
        if picked != k.lastPicked {
            k.lastPicked = picked
            if let s = season.first(where: { $0.id == picked }) {
                let lats = s.fixes.map(\.lat), lons = s.fixes.map(\.lon)
                let b = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: lats.min()!, longitude: lons.min()!), ne: CLLocationCoordinate2D(latitude: lats.max()!, longitude: lons.max()!))
                m.setVisibleCoordinateBounds(b, edgePadding: UIEdgeInsets(top: 50, left: 50, bottom: 50, right: 50), animated: true, completionHandler: nil)
            }
        }
        k.apply(m)
    }

    final class Coord: NSObject, MLNMapViewDelegate {
        var want: TropicalMap?
        var basin: Tropical.Basin?
        var lastPicked: String?
        private var ready = false
        private var nhcSig: Int?, seasonSig = "", activeSig = "", meSig = "", filterSig = ""

        func mapView(_ m: MLNMapView, didFinishLoading style: MLNStyle) {
            ready = true; nhcSig = nil; seasonSig = ""; activeSig = ""; meSig = ""; filterSig = ""
            setup(style); apply(m)
        }

        private func color(_ v: UInt32) -> UIColor { UIColor(hex: v) }
        private func ex(_ j: Any) -> NSExpression { NSExpression(mlnJSONObject: j) }
        private func pred(_ j: Any) -> NSPredicate { NSPredicate(mlnJSONObject: j) }
        private var ssStep: [Any] {
            var a: [Any] = ["step", ["to-number", ["get", "c"]], color(Tropical.ssColors[0]).hex]
            for i in 0...6 { a += [i, color(Tropical.ssColors[i + 1]).hex] }
            return a
        }

        private func setup(_ s: MLNStyle) {
            let empty = MLNShapeCollectionFeature(shapes: [])
            let nhc = MLNShapeSource(identifier: "wp-nhc", shape: empty, options: nil)
            let season = MLNShapeSource(identifier: "wp-season", shape: empty, options: nil)
            let active = MLNShapeSource(identifier: "wp-active", shape: empty, options: nil)
            let me = MLNShapeSource(identifier: "wp-me", shape: empty, options: nil)
            [nhc, season, active, me].forEach { s.addSource($0) }

            let kind: (String) -> NSPredicate = { k in self.pred(["==", ["get", "wp"], k]) }
            let risk: [Any] = ["match", ["downcase", ["to-string", ["coalesce", ["get", "risk7day"], ""]]], "high", "#FF4D4D", "medium", "#FFA040", "#FFE066"]

            let seasonLine = MLNLineStyleLayer(identifier: "wp-season-line", source: season)
            seasonLine.predicate = pred(["==", ["get", "k"], "seg"])
            seasonLine.lineColor = ex(["to-color", ssStep]); seasonLine.lineWidth = NSExpression(forConstantValue: 2.5); seasonLine.lineOpacity = NSExpression(forConstantValue: 0.85)
            seasonLine.lineCap = NSExpression(forConstantValue: NSValue(mlnLineCap: .round))
            WPMapStyle.addBelowLabels(seasonLine, s)

            let area = MLNFillStyleLayer(identifier: "wp-nhc-area", source: nhc)
            area.predicate = kind("area"); area.fillColor = ex(["to-color", risk]); area.fillOpacity = NSExpression(forConstantValue: 0.25)
            WPMapStyle.addBelowLabels(area, s)
            let areaLine = MLNLineStyleLayer(identifier: "wp-nhc-area-line", source: nhc)
            areaLine.predicate = kind("area"); areaLine.lineColor = ex(["to-color", risk]); areaLine.lineWidth = NSExpression(forConstantValue: 2)
            WPMapStyle.addBelowLabels(areaLine, s)
            let cone = MLNFillStyleLayer(identifier: "wp-nhc-cone", source: nhc)
            cone.predicate = kind("cone"); cone.fillColor = NSExpression(forConstantValue: UIColor.white); cone.fillOpacity = NSExpression(forConstantValue: 0.18)
            WPMapStyle.addBelowLabels(cone, s)
            let coneLine = MLNLineStyleLayer(identifier: "wp-nhc-cone-line", source: nhc)
            coneLine.predicate = kind("cone"); coneLine.lineColor = NSExpression(forConstantValue: UIColor.white); coneLine.lineWidth = NSExpression(forConstantValue: 1.5)
            WPMapStyle.addBelowLabels(coneLine, s)
            let ww = MLNLineStyleLayer(identifier: "wp-nhc-ww", source: nhc)
            ww.predicate = kind("watchwarn")
            ww.lineColor = ex(["to-color", ["match", ["to-string", ["coalesce", ["get", "tcww"], ""]], "HWR", "#FF2020", "HWA", "#FF9EC8", "TWR", "#2050FF", "TWA", "#FFE066", "#FFE066"]])
            ww.lineWidth = NSExpression(forConstantValue: 5)
            s.addLayer(ww)
            let past = MLNLineStyleLayer(identifier: "wp-nhc-past", source: nhc)
            past.predicate = kind("past"); past.lineColor = NSExpression(forConstantValue: UIColor(hex: 0xB8C2CC)); past.lineWidth = NSExpression(forConstantValue: 2)
            past.lineDashPattern = NSExpression(forConstantValue: [1.5, 1.5])
            s.addLayer(past)
            let track = MLNLineStyleLayer(identifier: "wp-nhc-track", source: nhc)
            track.predicate = kind("track"); track.lineColor = NSExpression(forConstantValue: UIColor.white); track.lineWidth = NSExpression(forConstantValue: 2)
            s.addLayer(track)
            var wind: [Any] = ["step", ["to-number", ["coalesce", ["get", "maxwind"], 0]], color(Tropical.ssColors[1]).hex]
            for (kt, i) in [(34, 2), (64, 3), (83, 4), (96, 5), (113, 6), (137, 7)] { wind += [kt, color(Tropical.ssColors[i]).hex] }
            let point = MLNCircleStyleLayer(identifier: "wp-nhc-point", source: nhc)
            point.predicate = kind("point"); point.circleRadius = NSExpression(forConstantValue: 6); point.circleColor = ex(["to-color", wind])
            point.circleStrokeColor = NSExpression(forConstantValue: UIColor(hex: 0x0B1220)); point.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
            s.addLayer(point)
            let pointLabel = MLNSymbolStyleLayer(identifier: "wp-nhc-point-label", source: nhc)
            pointLabel.predicate = kind("point"); pointLabel.text = ex(["to-string", ["coalesce", ["get", "datelbl"], ""]])
            label(pointLabel, size: 11, offset: 1.3, bold: false)
            s.addLayer(pointLabel)
            let x = MLNSymbolStyleLayer(identifier: "wp-nhc-x", source: nhc)
            x.predicate = kind("outlook"); x.text = NSExpression(forConstantValue: "×"); x.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
            x.textFontSize = NSExpression(forConstantValue: 26); x.textColor = ex(["to-color", risk]); x.textHaloColor = NSExpression(forConstantValue: UIColor(hex: 0x0B1220))
            x.textHaloWidth = NSExpression(forConstantValue: 2); x.textAllowsOverlap = NSExpression(forConstantValue: true)
            s.addLayer(x)
            let xl = MLNSymbolStyleLayer(identifier: "wp-nhc-x-label", source: nhc)
            xl.predicate = kind("outlook"); xl.text = ex(["concat", ["to-string", ["coalesce", ["get", "prob7day"], ""]], " in 7 days"])
            label(xl, size: 12, offset: 1.6, bold: true)
            s.addLayer(xl)

            let head = MLNCircleStyleLayer(identifier: "wp-season-head", source: season)
            head.predicate = NSPredicate(value: false); head.circleRadius = NSExpression(forConstantValue: 7); head.circleColor = ex(["to-color", ssStep])
            head.circleStrokeColor = NSExpression(forConstantValue: UIColor.white); head.circleStrokeWidth = NSExpression(forConstantValue: 2)
            s.addLayer(head)
            let name = MLNSymbolStyleLayer(identifier: "wp-season-name", source: season)
            name.predicate = NSPredicate(value: false); name.text = ex(["get", "name"]); label(name, size: 12, offset: -1.4, bold: true)
            name.textAllowsOverlap = NSExpression(forConstantValue: true)
            s.addLayer(name)

            let ring = MLNCircleStyleLayer(identifier: "wp-active-ring", source: active)
            ring.circleRadius = NSExpression(forConstantValue: 14); ring.circleColor = ex(["to-color", ssStep]); ring.circleOpacity = NSExpression(forConstantValue: 0.35)
            s.addLayer(ring)
            let dot = MLNCircleStyleLayer(identifier: "wp-active", source: active)
            dot.circleRadius = NSExpression(forConstantValue: 8); dot.circleColor = ex(["to-color", ssStep])
            dot.circleStrokeColor = NSExpression(forConstantValue: UIColor.white); dot.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
            s.addLayer(dot)
            let an = MLNSymbolStyleLayer(identifier: "wp-active-name", source: active)
            an.text = ex(["get", "name"]); label(an, size: 14, offset: -1.6, bold: true); an.textAllowsOverlap = NSExpression(forConstantValue: true)
            s.addLayer(an)

            let meDot = MLNCircleStyleLayer(identifier: "wp-me-dot", source: me)
            meDot.circleRadius = NSExpression(forConstantValue: 6); meDot.circleColor = NSExpression(forConstantValue: UIColor(Wp.accent))
            meDot.circleStrokeColor = NSExpression(forConstantValue: UIColor.white); meDot.circleStrokeWidth = NSExpression(forConstantValue: 2)
            s.addLayer(meDot)
        }

        private func label(_ l: MLNSymbolStyleLayer, size: Double, offset: Double, bold: Bool) {
            l.textFontNames = NSExpression(forConstantValue: [bold ? "Noto Sans Bold" : "Noto Sans Regular"])
            l.textFontSize = NSExpression(forConstantValue: size)
            l.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: offset)))
            l.textColor = NSExpression(forConstantValue: UIColor.white)
            l.textHaloColor = NSExpression(forConstantValue: UIColor(hex: 0x0B1220))
            l.textHaloWidth = NSExpression(forConstantValue: 2)
        }

        private func shape(_ d: Data) -> MLNShape? { try? MLNShape(data: d, encoding: String.Encoding.utf8.rawValue) }

        /// Sources change only when their data does; the replay and selection only change filters.
        func apply(_ m: MLNMapView) {
            guard ready, let s = m.style, let w = want else { return }
            if let d = w.nhc, d.hashValue != nhcSig, let src = s.source(withIdentifier: "wp-nhc") as? MLNShapeSource {
                nhcSig = d.hashValue; src.shape = shape(d)
            }
            let ss = w.season.map(\.id).joined(separator: ",") + "|\(w.season.map(\.fixes.count).reduce(0, +))"
            if ss != seasonSig, let src = s.source(withIdentifier: "wp-season") as? MLNShapeSource {
                seasonSig = ss; src.shape = shape(Tropical.seasonGeo(w.season))
            }
            let asig = w.active.map { "\($0.id)\($0.lat)\($0.lon)\($0.windMph)" }.joined()
            if asig != activeSig, let src = s.source(withIdentifier: "wp-active") as? MLNShapeSource {
                activeSig = asig; src.shape = shape(Tropical.activeGeo(w.active))
            }
            let msig = w.me.map { "\($0.lat),\($0.lon)" } ?? ""
            if msig != meSig, let src = s.source(withIdentifier: "wp-me") as? MLNShapeSource {
                meSig = msig
                if let p = w.me { let f = MLNPointFeature(); f.coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon); src.shape = f }
                else { src.shape = MLNShapeCollectionFeature(shapes: []) }
            }
            let t = w.replayT?.timeIntervalSince1970
            let fsig = "\(w.picked ?? "")|\(t ?? -1)"
            guard fsig != filterSig else { return }
            filterSig = fsig
            let seg: [Any] = ["==", ["get", "k"], "seg"], fix: [Any] = ["==", ["get", "k"], "fix"]
            if let l = s.layer(withIdentifier: "wp-season-line") as? MLNLineStyleLayer {
                l.predicate = pred(t != nil ? ["all", seg, ["<=", ["get", "t"], t!]] : seg)
                if let p = w.picked {
                    l.lineOpacity = ex(["case", ["==", ["get", "id"], p], 1, 0.18])
                    l.lineWidth = ex(["case", ["==", ["get", "id"], p], 4, 2])
                } else {
                    l.lineOpacity = NSExpression(forConstantValue: 0.85); l.lineWidth = NSExpression(forConstantValue: 2.5)
                }
            }
            // storm "heads": the fix from the last 6 hours during a replay
            let heads: NSPredicate = t.map { pred(["all", fix, [">", ["get", "t"], $0 - 6 * 3600], ["<=", ["get", "t"], $0]]) } ?? NSPredicate(value: false)
            (s.layer(withIdentifier: "wp-season-head") as? MLNCircleStyleLayer)?.predicate = heads
            (s.layer(withIdentifier: "wp-season-name") as? MLNSymbolStyleLayer)?.predicate = heads
        }
    }
}

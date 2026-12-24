import SwiftUI

// MARK: - Warnings

/// Warnings, watches and advisories for the selected place.
struct WarningsView: View {
    @EnvironmentObject var model: AppModel
    @State private var open: WxAlert?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if model.alerts.isEmpty {
                        GlassCard {
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.shield.fill").font(.title2).foregroundStyle(Wp.good)
                                    .frame(width: 44, height: 44).background(Wp.good.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("No warnings or watches").font(.headline).foregroundStyle(Wp.text)
                                    Text("Nothing active for \(model.place?.name ?? "your place") right now. You'll get a notification when that changes.").font(.subheadline).foregroundStyle(Wp.text2)
                                }
                            }
                        }.padding(.top, 8)
                    }
                    ForEach(model.alerts) { a in
                        Button { open = a } label: {
                            HStack(spacing: 12) {
                                RoundedRectangle(cornerRadius: 2).fill(Wp.alertColor(a.event)).frame(width: 4).frame(maxHeight: .infinity)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(a.event).font(.headline).foregroundStyle(Wp.text)
                                    if let t = a.threat { Text(t).font(.subheadline.weight(.medium)).foregroundStyle(Wp.warnSub) }
                                    Text("Until \(Fmt.time(a.ends, "EEE h:mm a", zone: model.zone)) · \(a.sender)").font(.caption).foregroundStyle(Wp.text2)
                                    Text(areaShort(a.area).ifEmpty(a.headline)).font(.subheadline).foregroundStyle(Wp.text2).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Wp.text3)
                            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).glass().padding(.horizontal, 16)
                        }.buttonStyle(.plain)
                    }
                    Text("Alerts: National Weather Service").font(.caption).foregroundStyle(Wp.text3).padding(20)
                }
            }
            .background(Wp.ground)
            .contentMargins(.bottom, 56, for: .scrollContent)
            .refreshable { await model.load() }
            .navigationTitle(model.place.map { "Warnings · \($0.name)" } ?? "Warnings")
            .sheet(item: $open) { a in WxAlertDetail(a: a).presentationDetents([.large]).presentationBackground(Wp.ground) }
        }
    }
}

struct WxAlertDetail: View {
    let a: WxAlert
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(a.event).font(.title2.weight(.bold)).foregroundStyle(Wp.alertColor(a.event))
                    Text("\(a.sender) · Issued \(Fmt.time(a.onset, "MMM d, h:mm a", zone: AppModel.shared.zone)) · Until \(Fmt.time(a.ends, "MMM d, h:mm a", zone: AppModel.shared.zone))").font(.footnote).foregroundStyle(Wp.text2)
                    if let t = a.threat { Pill(text: t, color: Wp.warnSub) }
                    block("Areas", a.area); block("Details", a.description); block("What to do", a.instruction)
                }.padding(18)
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
    @ViewBuilder private func block(_ t: String, _ v: String) -> some View {
        if !v.isEmpty { VStack(alignment: .leading, spacing: 4) { Text(t).font(.footnote.weight(.semibold)).foregroundStyle(Wp.text2); Text(reflowNws(v)).foregroundStyle(Wp.text).textSelection(.enabled) } }
    }
}

// MARK: - Details

/// Everything about right now, plus the local NWS forecast discussion.
struct DetailsView: View {
    @EnvironmentObject var model: AppModel
    @State private var fullAfd = false
    var body: some View {
        NavigationStack {
            ScrollView {
                if let f = model.forecast {
                    let c = f.current, d = f.days.first, u = f.units
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        tile("thermometer.medium", "Feels like", Fmt.deg(c.feels), c.feels < c.temp - 2 ? "Wind makes it feel colder" : c.feels > c.temp + 2 ? "Humidity makes it feel warmer" : "Close to the actual temperature")
                        tile("humidity", "Humidity", "\(Int(c.humidity))%", "Dew point \(Fmt.deg(c.dew))")
                        tile("wind", "Wind", "\(Int(c.wind.rounded())) \(u.speed)", "From the \(Weather.word(c.windDir)) · gusts \(Int(c.gust.rounded()))")
                        tile("gauge.with.dots.needle.33percent", "Pressure", u == .us ? String(format: "%.2f inHg", c.pressure * 0.02953) : "\(Int(c.pressure)) hPa", "Sea level")
                        tile("eye", "Visibility", u == .us ? String(format: "%.0f mi", c.visibility / 1609.34) : String(format: "%.0f km", c.visibility / 1000), c.visibility < 3000 ? "Reduced" : "Clear view")
                        tile("sun.max", "UV index", "\(Int(c.uv.rounded()))", c.uv >= 8 ? "Very high" : c.uv >= 6 ? "High" : c.uv >= 3 ? "Moderate" : "Low")
                        tile("cloud", "Cloud cover", "\(Int(c.cloud))%", WxCode.label(c.code))
                        tile("drop", "Rain today", u == .us ? String(format: "%.2f in", d?.precip ?? 0) : String(format: "%.1f mm", d?.precip ?? 0), "\(d?.pop ?? 0)% chance")
                        if let d { tile("sunrise", "Sunrise", Fmt.time(d.sunrise, zone: f.zone), "Sunset \(Fmt.time(d.sunset, zone: f.zone))") }
                        tile("moon.stars", "Moon", moonName(SkyMath.moonPhase(Date())), "\(Int((1 - abs(SkyMath.moonPhase(Date()) - 0.5) * 2) * 100))% lit")
                    }.padding(16)
                    if let a = model.discussion {
                        GlassCard {
                            Text("Forecast discussion · \(a.office)").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
                            Text("Issued \(Fmt.time(a.issued, "EEE h:mm a", zone: f.zone))").font(.caption).foregroundStyle(Wp.text3)
                            Text(reflowNws(a.text)).font(.subheadline).foregroundStyle(Wp.text).lineLimit(fullAfd ? nil : 12).textSelection(.enabled)
                            Button(fullAfd ? "Show less" : "Read it all") { fullAfd.toggle() }.font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
                        }.padding(.bottom, 72)
                    }
                } else { ProgressView().padding(60) }
            }
            .background(Wp.ground)
            .contentMargins(.bottom, 56, for: .scrollContent)
            .refreshable { await model.load() }
            .navigationTitle("Details")
        }
    }
    private func tile(_ icon: String, _ t: String, _ v: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(Wp.accentText)
                    .frame(width: 26, height: 26).background(Wp.accentContainer, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(t).font(.caption.weight(.medium)).foregroundStyle(Wp.text2)
            }
            Text(v).font(.title2.weight(.semibold)).foregroundStyle(Wp.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(sub).font(.caption).foregroundStyle(Wp.text3).lineLimit(2)
        }.padding(14).frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading).glass(18)
    }
    private func moonName(_ p: Double) -> String {
        switch p { case ..<0.03, 0.97...: "New moon"; case ..<0.22: "Waxing crescent"; case ..<0.28: "First quarter"; case ..<0.47: "Waxing gibbous"; case ..<0.53: "Full moon"; case ..<0.72: "Waning gibbous"; case ..<0.78: "Last quarter"; default: "Waning crescent" }
    }
}

// MARK: - More

struct MoreView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var account: Account
    @State private var live = Prefs.shared.liveAlerts
    @State private var storms = Prefs.shared.stormNotices
    @State private var family = false
    @State private var shop = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { AccountView() } label: {
                        HStack(spacing: 12) {
                            AvatarView(value: account.avatar, name: account.session?.name ?? "", size: 44)
                            VStack(alignment: .leading) {
                                Text(account.session?.name ?? "Sign in").font(.headline)
                                Text(account.session?.email ?? "Points, Shop unlocks and your profile").font(.caption).foregroundStyle(Wp.text2)
                            }
                        }
                    }
                    NavigationLink { ShopView() } label: { Label("Shop", systemImage: "bag") }
                }
                Section("Weather") {
                    NavigationLink { PlacesView() } label: { Label("Places", systemImage: "mappin.and.ellipse") }
                    Button { family = true } label: { Label("Family", systemImage: "person.2") }.foregroundStyle(Wp.text)
                    NavigationLink { TropicalView() } label: { Label("Tropical Center", systemImage: "hurricane") }
                    Picker(selection: Binding(get: { model.units }, set: { model.setUnits($0) })) { Text("°F, mph").tag(Units.us); Text("°C, km/h").tag(Units.metric) } label: { Label("Units", systemImage: "ruler") }
                }
                AppearanceSection(openShop: { shop = true })
                Section {
                    Toggle(isOn: $live) { Label("Warning and watch alerts", systemImage: "bell.badge") }
                    Toggle(isOn: $storms) { Label("Storms heading your way", systemImage: "cloud.bolt") }
                } header: { Text("Notifications") } footer: { Text("Alerts are checked in the background. WeatherPower never posts \"checking\" notices.") }
                Section {
                    NavigationLink { StatusView() } label: { Label("Service status", systemImage: "waveform.path.ecg") }
                    if account.isDev { NavigationLink { SkyLabView() } label: { Label("Sky lab", systemImage: "sparkles") } }
                    Link(destination: URL(string: "https://weatherpower.app")!) { Label("weatherpower.app", systemImage: "safari") }
                }
                Section {
                    Text("Forecast: Open-Meteo, with OpenWeather as a backup · Alerts and discussions: National Weather Service · Outlooks, MDs and reports: Storm Prediction Center · Radar: Iowa Environmental Mesonet · Lightning: NOAA nowCOAST · Map: WeatherPower").font(.caption).foregroundStyle(Wp.text3)
                    Text("WeatherPower \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))").font(.caption).foregroundStyle(Wp.text3)
                }
            }
            .scrollContentBackground(.hidden).background(Wp.ground)
            .contentMargins(.bottom, 56, for: .scrollContent)
            .navigationTitle("More")
            .navigationDestination(isPresented: $shop) { ShopView() }
            .sheet(isPresented: $family) { FamilyView() }
            .onChange(of: live) { _, v in Prefs.shared.liveAlerts = v }
            .onChange(of: storms) { _, v in Prefs.shared.stormNotices = v }
        }
    }
}

struct StatusView: View {
    @State private var list: [ToolsService.Service] = []
    @State private var note = ""
    @State private var updated: Date?
    @State private var error: String?
    var body: some View {
        List {
            if let e = error { Text(e).foregroundStyle(Wp.text2) }
            if !note.isEmpty { Text(note).foregroundStyle(Wp.text) }
            ForEach(list) { s in
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Circle().fill(color(s.status)).frame(width: 9, height: 9); Text(s.name).font(.body.weight(.medium)); Spacer(); Text(s.status.capitalized).font(.caption).foregroundStyle(color(s.status)) }
                    if !s.reason.isEmpty { Text(s.reason).font(.caption).foregroundStyle(Wp.text2) }
                    HStack(spacing: 2) { ForEach(Array(s.days.suffix(30).enumerated()), id: \.offset) { _, u in RoundedRectangle(cornerRadius: 1).fill(u >= 0.99 ? Color.green : u >= 0.9 ? Color.yellow : u < 0 ? Wp.surface2 : Color.red).frame(height: 16) } }
                }.padding(.vertical, 4)
            }
            if let u = updated { Text("Checked \(Fmt.ago(u))").font(.caption).foregroundStyle(Wp.text3) }
        }
        .scrollContentBackground(.hidden).background(Wp.ground)
        .navigationTitle("Service status").navigationBarTitleDisplayMode(.inline)
        .task { do { let r = try await ToolsService.status(); list = r.0; note = r.1; updated = r.2 } catch { self.error = "Status isn't available right now." } }
        .refreshable { if let r = try? await ToolsService.status() { list = r.0; note = r.1; updated = r.2 } }
    }
    private func color(_ s: String) -> Color { let x = s.lowercased(); return x.contains("up") || x.contains("operational") || x == "ok" ? .green : x.contains("degraded") || x.contains("partial") ? .yellow : .red }
}

/// The developer Sky lab (josh@weatherpower.app only): force any sky across the whole app.
struct SkyLabView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var lab = SkyLab.shared
    @State private var d = SkyLab.shared.override ?? SkyDev()
    var body: some View {
        List {
            Section { LiveSky(forecast: model.forecast, ground: false).frame(height: 220).listRowInsets(EdgeInsets()).clipShape(RoundedRectangle(cornerRadius: 12)) }
            Section {
                Toggle("Override the live sky", isOn: Binding(get: { lab.override != nil }, set: { lab.override = $0 ? d : nil }))
                Button("Lightning strike") { lab.strike += 1 }
            }
            Section("Presets") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(SkyLab.presets, id: \.0) { p in Button(p.0) { d = p.1; lab.override = d }.buttonStyle(.bordered) } }
                }
            }
            Section("Sky") {
                slider("Hour", $d.hour, 0...24, "%.1f")
                slider("Clouds", $d.cloud, 0...1)
                slider("Rain", $d.rain, 0...1)
                slider("Snow", $d.snow, 0...1)
                slider("Wind", $d.wind, -1...1)
                slider("Moon phase", $d.moonPhase, 0...1)
                slider("Speed", $d.speed, 0.1...5, "%.1fx")
                Toggle("Thunderstorm", isOn: $d.storm)
                Toggle("Fog", isOn: $d.fog)
            }
        }
        .scrollContentBackground(.hidden).background(Wp.ground)
        .navigationTitle("Sky lab").navigationBarTitleDisplayMode(.inline)
        .onChange(of: d) { _, v in if lab.override != nil { lab.override = v } }
    }
    private func slider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ f: String = "%.2f") -> some View {
        VStack(alignment: .leading) { HStack { Text(t); Spacer(); Text(String(format: f, v.wrappedValue)).foregroundStyle(Wp.text2) }; Slider(value: v, in: r) }
    }
}

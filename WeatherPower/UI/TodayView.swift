import SwiftUI

/// Today: the live sky behind the current conditions, alerts (with shelter mode), the nearest storm over a MapLibre
/// map, next-hour rain, hourly, the commute, the SPC storm countdown, outdoor checks and the 7-day.
struct TodayView: View {
    @EnvironmentObject var model: AppModel
    var openRadar: () -> Void
    var openWarnings: () -> Void
    @State private var places = false
    @State private var shelter: WxAlert?
    @State private var practice = false
    @State private var familyOpen = false
    @ObservedObject private var circle = FamilyCircle.shared
    @ObservedObject private var theme = ThemeChoice.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    hero
                    if let e = model.error, model.forecast == nil { GlassCard { Text(e).foregroundStyle(Wp.text2) } }
                    if !model.alerts.isEmpty { alertsCard }
                    if circle.hasAny { FamilyCard(underWarning: model.alerts.contains { $0.kind == .warning && $0.ends > Date() }, open: { familyOpen = true }) }
                    if model.place != nil { radarCard }
                    if let f = model.forecast {
                        nextHour(f)
                        hourly(f)
                        MorningCard(f: f)
                        CommuteCard(f: f)
                        if let r = model.risk, !r.isEmpty { RiskCard(days: r, zone: f.zone) } else if let o = model.outlook { outlookCard(o) }
                        if let d = model.discussion { WhyCard(d: d) }
                        RainTotalsCard(place: f.place, units: f.units)
                        outdoor(f)
                        PollsSection()
                        ClimateCards(place: f.place, units: f.units, zone: f.zone)
                        days(f)
                        Text("Forecast: \(f.source) · Alerts: National Weather Service").font(.caption).foregroundStyle(Wp.text3).padding(.bottom, 72)
                    } else if model.loading { ProgressView().padding(40) }
                }
            }
            .background(alignment: .top) {
                LiveSky(forecast: model.forecast, holidaySnow: theme.christmas && scheme == .dark).frame(height: 460).ignoresSafeArea(edges: .top)
            }
            .background(Wp.ground)
            .contentMargins(.bottom, 72, for: .scrollContent)
            .refreshable { await model.load() }
            .sheet(isPresented: $places) { PlacesView().presentationDetents([.medium, .large]) }
            .fullScreenCover(item: $shelter) { a in ShelterView(alert: a, place: model.place?.name ?? "", close: { Shelter.dismiss(a.id); shelter = nil }) }
            .sheet(isPresented: $familyOpen) { FamilyView() }
            .task { await circle.sync(); await circle.refreshWarnings(); await SafeCheckIn.flush() }
            .fullScreenCover(isPresented: $practice) { ShelterView(alert: nil, place: "Practice", close: { practice = false }) }
            // a tornado warning for the place on screen opens shelter mode by itself, once per warning
            .onChange(of: model.alerts.map(\.id)) { _, _ in openShelterIfNeeded() }
            .onAppear { openShelterIfNeeded() }
        }
    }

    private func openShelterIfNeeded() {
        guard shelter == nil, let a = model.alerts.first(where: { Shelter.triggers($0) && $0.ends > Date() }), !Shelter.dismissed(a.id) else { return }
        shelter = a
    }

    // White text with a soft shadow: grey text disappears on a bright day sky.
    private var hero: some View {
        let f = model.forecast
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { places = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: model.place?.isGPS == true ? "location.fill" : "mappin").foregroundStyle(Wp.accentText)
                        Text(model.place?.name ?? "Add a place").font(.title2.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    }.foregroundStyle(.white)
                }
                Spacer()
                Button { places = true } label: { Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.white.opacity(0.9)) }
            }.padding(.horizontal, 20).frame(height: 56)
            HStack(alignment: .bottom) {
                Text(f.map { Fmt.deg($0.current.temp) } ?? "--").font(.system(size: 92, weight: .light)).kerning(-3).foregroundStyle(.white)
                Spacer()
                if let f {
                    VStack(alignment: .trailing, spacing: 4) {
                        Image(systemName: WxCode.symbol(f.current.code, day: f.current.isDay)).font(.system(size: 28)).foregroundStyle(.white)
                        Text(WxCode.label(f.current.code)).font(.title3.weight(.medium)).foregroundStyle(.white)
                        Text("H \(Fmt.deg(f.days.first?.hi ?? .nan))  L \(Fmt.deg(f.days.first?.lo ?? .nan))").font(.subheadline).foregroundStyle(.white.opacity(0.9))
                    }.padding(.bottom, 10)
                }
            }.padding(.horizontal, 20).padding(.top, 18)
            if let f {
                HStack(spacing: 8) {
                    heroChip("Feels", Fmt.deg(f.current.feels))
                    heroChip("Wind", "\(Int(f.current.wind.rounded())) \(f.units.speed)")
                    heroChip("Humidity", "\(Int(f.current.humidity))%")
                    heroChip("UV", "\(Int(f.current.uv.rounded()))")
                }.padding(.horizontal, 20).padding(.top, 14)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text((-f.fetched.timeIntervalSinceNow < 60 ? "Updated just now" : "Updated \(Fmt.ago(f.fetched))") + (f.source == "Open-Meteo" ? "" : " · from \(f.source)"))
                        .font(.caption).foregroundStyle(.white.opacity(0.78))
                }.padding(.horizontal, 20).padding(.top, 10)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        .padding(.bottom, 10)
    }

    private func heroChip(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.72))
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var alertsCard: some View {
        GlassCard {
            Button(action: openWarnings) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.alerts.prefix(3)) { a in
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(Wp.alertColor(a.event)).frame(width: 4, height: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.event).font(.body.weight(.semibold)).foregroundStyle(Wp.text)
                                Text("Until \(Fmt.time(a.ends, "EEE h:mm a", zone: model.zone))").font(.caption).foregroundStyle(Wp.text2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Wp.text3)
                        }
                    }
                    if model.alerts.count > 3 { Text("+\(model.alerts.count - 3) more").font(.caption).foregroundStyle(Wp.accentText) }
                }
            }.buttonStyle(.plain)
            if let a = model.alerts.first(where: Shelter.triggers) {
                Button { shelter = a } label: {
                    Label("Shelter mode", systemImage: "house.fill").font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                        .foregroundStyle(.white).background(Wp.danger, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
            }
        }
    }

    /// The nearest storm, checked against every NEXRAD radar, over a small MapLibre map that follows the selected place.
    private var radarCard: some View {
        let s = model.storm
        let title = s.map { "\($0.label) \(Int($0.miles.rounded())) mi \($0.from)" } ?? "No rain or storms within 120 mi"
        let sub = s.map { s in s.mph < 5 ? "Barely moving" : s.eta.map { "Moving \(s.moving) at \(Int(s.mph.rounded())) mph · here around \(Fmt.time($0, zone: model.zone))" } ?? "Moving \(s.moving) at \(Int(s.mph.rounded())) mph · not headed your way" } ?? "Checked against every NEXRAD radar"
        return Button(action: openRadar) {
            VStack(spacing: 0) {
                if let p = model.place {
                    MiniMap(lat: p.lat, lon: p.lon).frame(height: 168).allowsHitTesting(false)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.body.weight(.semibold)).foregroundStyle(Wp.text)
                        Text(sub).font(.footnote).foregroundStyle(Wp.text2)
                        if let b = model.bolt, let n = b.nearest {
                            Text("Lightning \(Lightning.milesText(n.miles)) \(n.from)").font(.footnote.weight(.medium)).foregroundStyle(b.near ? Wp.danger : Color(hex: 0xF5A524))
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Wp.text3)
                }.padding(.horizontal, 16).padding(.vertical, 14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)).glass().padding(.horizontal, 16)
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func nextHour(_ f: Forecast) -> some View {
        if let r = model.nowcast {
            let cold = f.current.temp <= (f.units == .us ? 33 : 0.5)
            let w = Nowcast.words(r, snow: cold, zone: f.zone)
            GlassCard {
                Text("Next hour").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
                Text(w.headline).font(.body.weight(.semibold)).foregroundStyle(Wp.text)
                Text(w.detail).font(.subheadline).foregroundStyle(Wp.text2)
                if w.wet {
                    let peak = max(r.minutes.map(\.rate).max() ?? 1, 4)
                    HStack(alignment: .bottom, spacing: 1) {
                        ForEach(Array(r.minutes.enumerated()), id: \.offset) { _, m in
                            Capsule().fill(m.rate >= 0.1 ? Wp.rain : Wp.surface2).frame(height: max(2, CGFloat(min(m.rate / peak, 1)) * 36))
                        }
                    }.frame(height: 36)
                    HStack { Text("Now"); Spacer(); Text("30 min"); Spacer(); Text("60 min") }.font(.caption2).foregroundStyle(Wp.text3)
                }
                if let tip = Nowcast.tip(r) { Text(tip).font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText) }
                Text("From radar" + (r.towards.map { ", rain moving \($0)" } ?? "") + ". Good for about an hour.").font(.caption).foregroundStyle(Wp.text3)
            }
        }
    }

    private func hourly(_ f: Forecast) -> some View {
        let now = Date()
        return GlassCard(padding: 12) {
            Text("Next 24 hours").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText).padding(.leading, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(f.hours.filter { $0.time > now.addingTimeInterval(-3600) }.prefix(24).enumerated()), id: \.offset) { i, h in
                        VStack(spacing: 6) {
                            Text(i == 0 ? "Now" : Fmt.time(h.time, "h a", zone: f.zone).lowercased().replacingOccurrences(of: " ", with: "")).font(.caption.weight(i == 0 ? .semibold : .regular)).foregroundStyle(i == 0 ? Wp.text : Wp.text2)
                            Image(systemName: i == 0 ? WxCode.symbol(f.current.code, day: f.current.isDay) : WxCode.symbol(h.code, day: h.isDay)).symbolRenderingMode(.multicolor).frame(height: 22)
                            Text(Fmt.deg(h.temp)).font(.body.weight(.medium)).foregroundStyle(Wp.text)
                            Capsule().fill(h.pop >= 10 ? Wp.rain.opacity(0.85) : Wp.surface2).frame(width: 4, height: max(4, CGFloat(h.pop) / 100 * 22))
                            Text(h.pop >= 10 ? "\(h.pop)%" : " ").font(.caption2).foregroundStyle(Wp.rain)
                        }.frame(minWidth: 40)
                    }
                }.padding(.horizontal, 4)
            }
        }
    }

    private static let spcNames = ["No severe risk", "Thunderstorms", "Marginal risk", "Slight risk", "Enhanced risk", "Moderate risk", "High risk"]
    private func outlookCard(_ o: Outlook) -> some View {
        GlassCard {
            Text("SPC severe outlook").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
            HStack(spacing: 10) {
                ForEach(Array([("Today", o.day1), ("Tomorrow", o.day2), ("Day 3", o.day3)].enumerated()), id: \.offset) { _, d in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(d.0).font(.caption).foregroundStyle(Wp.text2)
                        RoundedRectangle(cornerRadius: 3).fill(Wp.spc[min(max(d.1, 0), 6)]).frame(height: 6)
                        Text(Self.spcNames[min(max(d.1, 0), 6)]).font(.caption.weight(.medium)).foregroundStyle(Wp.text).lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func outdoor(_ f: Forecast) -> some View {
        let list = Outdoor.checks(f, model.alerts, bolt: model.bolt, lightningChecked: model.lightningChecked)
        return GlassCard {
            HStack {
                Text("Outside today").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
                Spacer()
                Button("Shelter practice") { practice = true }.font(.caption).foregroundStyle(Wp.text2)
            }
            ForEach(list) { c in
                HStack(alignment: .top, spacing: 10) {
                    Circle().fill(c.tone > 0 ? Color(hex: 0x3FB950) : c.tone < 0 ? Wp.danger : Color(hex: 0xF5A524)).frame(width: 8, height: 8).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(c.title).foregroundStyle(Wp.text2); Spacer(); Text(c.verdict).font(.body.weight(.semibold)).foregroundStyle(Wp.text).multilineTextAlignment(.trailing) }
                        Text(c.detail).font(.caption).foregroundStyle(Wp.text2)
                    }
                }
            }
        }
    }

    private func days(_ f: Forecast) -> some View {
        let lo = f.days.map(\.lo).min() ?? 0, hi = f.days.map(\.hi).max() ?? 1
        return GlassCard {
            Text("7-day").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
            ForEach(Array(f.days.prefix(7).enumerated()), id: \.offset) { i, d in
                HStack(spacing: 10) {
                    Text(i == 0 ? "Today" : Fmt.time(d.time, "EEE", zone: f.zone)).frame(width: 52, alignment: .leading).foregroundStyle(Wp.text)
                    Image(systemName: WxCode.symbol(d.code, day: true)).symbolRenderingMode(.multicolor).frame(width: 26)
                    Text(d.pop >= 10 ? "\(d.pop)%" : "").font(.caption).foregroundStyle(Wp.rain).frame(width: 34, alignment: .leading)
                    Text(Fmt.deg(d.lo)).foregroundStyle(Wp.text2).frame(width: 36, alignment: .trailing)
                    GeometryReader { g in
                        let w = g.size.width, span = max(hi - lo, 1)
                        Capsule().fill(Wp.surface2).frame(height: 5).overlay(alignment: .leading) {
                            Capsule().fill(LinearGradient(colors: [Wp.rain, Color(hex: 0xF5A524)], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(8, w * (d.hi - d.lo) / span), height: 5).offset(x: w * (d.lo - lo) / span)
                        }.frame(maxHeight: .infinity)
                    }.frame(height: 20)
                    Text(Fmt.deg(d.hi)).foregroundStyle(Wp.text).frame(width: 36, alignment: .trailing)
                }.font(.body)
            }
        }
    }
}

/// Commute: the next morning (7-9 AM) and afternoon (3-6 PM) windows.
struct CommuteCard: View {
    let f: Forecast
    var body: some View {
        GlassCard {
            Text("Commute").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
            ForEach(windows(), id: \.title) { w in
                VStack(alignment: .leading, spacing: 3) {
                    Text(w.title).font(.body.weight(.medium)).foregroundStyle(Wp.text)
                    if w.hours.isEmpty {
                        Text("Forecast unavailable for this window.").font(.subheadline).foregroundStyle(Wp.text2)
                    } else {
                        let lo = Fmt.deg(w.hours.map(\.temp).min() ?? .nan), hi = Fmt.deg(w.hours.map(\.temp).max() ?? .nan)
                        let rain = w.hours.map(\.pop).max() ?? 0
                        Text((lo == hi ? lo : "\(lo)–\(hi)") + " · " + (rain < 10 ? "no rain expected" : "up to \(rain)% chance of rain")).font(.subheadline).foregroundStyle(Wp.text2)
                        let hz = hazards(w.hours)
                        if !hz.isEmpty { Text(hz.joined(separator: " · ")).font(.subheadline).foregroundStyle(Color(hex: 0xF5A524)) }
                    }
                }
            }
        }
    }

    private struct Window { let title: String; let hours: [Hour] }

    private func windows() -> [Window] {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = f.zone
        let now = Date(), today = cal.startOfDay(for: now)
        var out: [Window] = []
        for dayOffset in 0...1 {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: today) else { continue }
            for (morning, from, to) in [(true, 7, 9), (false, 15, 18)] {
                guard let start = cal.date(byAdding: .hour, value: from, to: day), let end = cal.date(byAdding: .hour, value: to, to: day), end > now else { continue }
                let hours = f.hours.filter { $0.time >= start && $0.time < end }
                out.append(Window(title: "\(dayOffset == 0 ? "Today" : "Tomorrow") · \(morning ? "7–9 AM" : "3–6 PM")", hours: hours))
                if out.count == 2 { return out }
            }
        }
        return out
    }

    private func hazards(_ hs: [Hour]) -> [String] {
        let freezeAt = f.units == .us ? 32.0 : 0.0, windy = f.units == .us ? 40.0 : 64.0
        var out: [String] = []
        if hs.contains(where: { $0.code >= 95 }) { out.append("Thunderstorms") }
        if hs.contains(where: { [45, 48].contains($0.code) }) { out.append("Fog") }
        if hs.contains(where: { $0.temp <= freezeAt && ($0.pop >= 30 || $0.precip > 0) }) { out.append("Icy roads possible") }
        if hs.contains(where: { $0.gust >= windy }) { out.append("Strong gusts") }
        return out
    }
}

/// The SPC's day 1-8 outlooks for the place: the next severe day and how far off it is.
struct RiskCard: View {
    let days: [RiskDay]
    var zone: TimeZone = .current
    private func dow(_ d: Date) -> String { Fmt.time(d, "EEEE", zone: zone) }
    var body: some View {
        let next = days.first(where: \.severe)
        GlassCard {
            HStack { Text("Severe weather outlook").font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText); Spacer(); Text("next 8 days").font(.caption).foregroundStyle(Wp.text3) }
            if let n = next {
                let whenText = n.day == 1 ? "today" : n.day == 2 ? "tomorrow" : dow(n.date)
                Text("\(n.name) \(whenText)").font(.title3.weight(.semibold)).foregroundStyle(Wp.text)
                if n.day > 2 { Text("in \(n.day - 1) days").font(.subheadline).foregroundStyle(Wp.text2) }
                if let w = n.was, w != n.level {
                    Text((w < n.level ? "Up from " : "Down from ") + RiskDay.nameOf(n.day, w).lowercased() + " since the last outlook").font(.caption).foregroundStyle(Wp.text2)
                }
                if n.day > 3 { Text("The SPC sees at least a \(n.short) chance of severe storms within 25 miles. It's early, so this can change.").font(.caption).foregroundStyle(Wp.text2) }
            } else {
                Text("No severe storms expected").font(.title3.weight(.semibold)).foregroundStyle(Wp.text)
                Text("Nothing severe in the Storm Prediction Center's outlooks for the next 8 days.").font(.caption).foregroundStyle(Wp.text2)
            }
            HStack(spacing: 4) {
                ForEach(days) { d in
                    VStack(spacing: 4) {
                        Text(d.day == 1 ? "Today" : Fmt.time(d.date, "EEE", zone: zone)).font(.caption2).foregroundStyle(Wp.text2).lineLimit(1).minimumScaleFactor(0.7)
                        RoundedRectangle(cornerRadius: 3).fill(d.day <= 3 ? Wp.spc[min(max(d.level, 0), 6)] : d.level >= 4 ? Wp.spc[4] : d.level >= 3 ? Wp.spc[3] : Wp.spc[0]).frame(height: 6)
                        Text(d.short.isEmpty ? " " : d.short).font(.caption2.weight(.semibold)).foregroundStyle(Wp.text).lineLimit(1).minimumScaleFactor(0.7)
                    }.frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// Shelter mode: what to do when a tornado warning covers you. Everything here is on the phone, so it works offline.
struct ShelterView: View {
    let alert: WxAlert?
    let place: String
    let close: () -> Void
    @State private var spot = Shelter.spot
    @State private var editing = false
    @State private var beeping = false
    @State private var torch = false
    @State private var sent: SafeCheckIn.Sent? = UserDefaults(suiteName: Prefs.group)?.double(forKey: "safePending") ?? 0 > 0 ? .queued : nil
    @State private var sending = false
    var body: some View {
        ZStack {
            Color(hex: alert == nil ? 0x1B1F26 : 0x5A0B0F).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(alert == nil ? "PRACTICE" : "SHELTER MODE").font(.caption.weight(.bold)).kerning(1.5).foregroundStyle(.white.opacity(0.8))
                        Spacer()
                        Button(action: close) { Image(systemName: "xmark").font(.title3.weight(.semibold)).foregroundStyle(.white) }.accessibilityLabel("Close shelter mode")
                    }
                    if let a = alert {
                        if a.ends < Date() {
                            Text("WARNING ENDED").font(.title.weight(.heavy)).foregroundStyle(.white)
                            Text("The \(a.event.lowercased()) for \(place) ended at \(Fmt.time(a.ends, zone: AppModel.shared.zone)). More storms can follow. Check the radar before you head out.").foregroundStyle(.white.opacity(0.9))
                        } else {
                            Text("Take shelter now").font(.largeTitle.weight(.heavy)).foregroundStyle(.white)
                            Text("\(a.event) for \(place)").font(.title3.weight(.semibold)).foregroundStyle(.white)
                            Text("Until \(Fmt.time(a.ends, zone: AppModel.shared.zone))" + (a.threat.map { " · \($0)" } ?? "")).foregroundStyle(.white.opacity(0.85))
                        }
                    } else {
                        Text("No warning right now").font(.title.weight(.heavy)).foregroundStyle(.white)
                        Text("This is what opens when a tornado warning covers you. Set your safe spot and try the flashlight and alarm.").foregroundStyle(.white.opacity(0.85))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Your safe spot").font(.headline).foregroundStyle(.white)
                        if editing || spot.isEmpty {
                            HStack {
                                TextField("Like: hall closet downstairs", text: $spot).textFieldStyle(.roundedBorder)
                                Button("Save") { Shelter.spot = spot; spot = Shelter.spot; editing = false }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                            }
                        } else {
                            Button { editing = true } label: { Text(spot).font(.title2.weight(.bold)).foregroundStyle(.white).multilineTextAlignment(.leading) }
                        }
                        Text("Lowest floor, in a small room in the middle of the house").font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    }.padding(16).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 10) {
                        step("Stay away from windows. Get under something sturdy.")
                        step("Cover your head and neck. Put on shoes. A helmet helps.")
                        step("In a mobile home or a car? Get to a sturdy building now if you can.")
                    }
                    safeButton
                    HStack(spacing: 12) {
                        big(torch ? "Light off" : "Flashlight", "flashlight.on.fill") { torch.toggle(); Torch.set(torch) }
                        big(beeping ? "Stop alarm" : "Alarm", "speaker.wave.3.fill") { beeping.toggle(); Beeper.shared.set(beeping) }
                    }
                    Text(alert == nil ? "Shelter mode works without internet. It opens by itself when a tornado warning covers the place on your screen."
                                      : "Works without internet. Warning from the National Weather Service.").font(.caption).foregroundStyle(.white.opacity(0.7))
                }.padding(20)
            }
        }
        .onDisappear { Torch.set(false); Beeper.shared.set(false) }
    }
    /// Tells everyone in the family circle you're OK. Offline, it waits and goes out when the app is back online.
    private var safeButton: some View {
        let label = sent == .sent ? "Sent to your family" : sent == .queued ? "Saved, sends when you have signal" : "I'm safe"
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                sending = true
                Task { sent = await SafeCheckIn.imSafe(); sending = false }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark").font(.title2.weight(.bold))
                    Text(sending ? "Sending…" : label).font(sent == nil ? .title2.weight(.bold) : .headline.weight(.bold))
                }
                .frame(maxWidth: .infinity).frame(height: 76).foregroundStyle(.white)
                .background(Color(hex: 0x1E8A4C).opacity(sent == .sent ? 0.35 : 1), in: RoundedRectangle(cornerRadius: 20))
            }.buttonStyle(.plain).disabled(sending || sent == .sent)
            switch sent {
            case nil: Text("Tells everyone in your family circle you're OK.").font(.caption).foregroundStyle(.white.opacity(0.7))
            case .sent?: Text("Your circle sees it now in the app, or on their next check.").font(.caption).foregroundStyle(Color(hex: 0x9EF0B8))
            case .queued?: Text("No connection right now. It goes out as soon as your phone is back online.").font(.caption).foregroundStyle(Color(hex: 0xFFB547))
            case .signIn?: Text("Sign in from More to tell your family circle.").font(.caption).foregroundStyle(.white.opacity(0.85))
            case .noCircle?: Text("Join or start a family circle (Today > Family) to send check-ins.").font(.caption).foregroundStyle(.white.opacity(0.85))
            }
        }
    }
    private func step(_ s: String) -> some View {
        HStack(alignment: .top, spacing: 10) { Circle().fill(.white).frame(width: 6, height: 6).padding(.top, 8); Text(s).font(.body).foregroundStyle(.white) }
    }
    private func big(_ title: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 6) { Image(systemName: icon).font(.title2); Text(title).font(.subheadline.weight(.semibold)) }
                .frame(maxWidth: .infinity).padding(.vertical, 16).foregroundStyle(.white).background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain)
    }
}

/// Saved places, plus search to add more. Places with the same name show their coordinates so they can be told apart.
struct PlacesView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var q = ""
    @State private var found: [Place] = []

    var body: some View {
        NavigationStack {
            List {
                if !found.isEmpty {
                    Section("Results") { ForEach(found) { p in Button(p.label) { model.add(p); dismiss() } } }
                }
                Section("Places") {
                    Button { model.select(Place.gpsID); dismiss() } label: {
                        Label(model.gps?.label ?? "My location", systemImage: "location.fill")
                    }
                    ForEach(model.places) { p in
                        let twin = model.places.filter { $0.label == p.label }.count > 1
                        Button { model.select(p.id); dismiss() } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(twin ? p.name : p.label)
                                    if twin { Text("\(p.region.isEmpty ? "" : p.region + " · ")\(String(format: "%.2f, %.2f", p.lat, p.lon))").font(.caption).foregroundStyle(Wp.text2) }
                                }
                                Spacer(); if model.selected == p.id { Image(systemName: "checkmark") }
                            }
                        }
                    }.onDelete { i in i.map { model.places[$0] }.forEach(model.remove) }
                }
            }
            .searchable(text: $q, prompt: "Search a city or ZIP")
            .task(id: q) { try? await Task.sleep(nanoseconds: 350_000_000); if q.count >= 2 { found = await Weather.search(q) } else { found = [] } }
            .navigationTitle("Places").navigationBarTitleDisplayMode(.inline)
        }
    }
}

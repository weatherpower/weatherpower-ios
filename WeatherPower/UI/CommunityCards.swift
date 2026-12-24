import SwiftUI

// Today cards ported from Android: Community poll, White Christmas, On this day, Rain Totals, the morning check and Why.
// Same wording as ui/TodayCards.kt, ui/TodayWeatherCards.kt and ui/HomeCards.kt.

/// Title row above a card, with an optional note on the right.
struct CardTitle: View {
    let text: String; var trailing: String? = nil
    var body: some View {
        HStack {
            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Wp.accentText)
            Spacer()
            if let t = trailing { Text(t).font(.caption).foregroundStyle(Wp.text3).lineLimit(1) }
        }
    }
}

/// Simple wrapping row for small tags.
struct TagFlow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > 0 && x + z.width > w { x = 0; y += row + spacing; row = 0 }
            x += z.width + spacing; row = max(row, z.height)
        }
        return CGSize(width: w, height: y + row)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, row: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > b.minX && x + z.width > b.maxX { x = b.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(z))
            x += z.width + spacing; row = max(row, z.height)
        }
    }
}

// MARK: - Morning

/// 7 AM tomorrow (or this morning) for school or work: temperature, rain, wind, and what to grab on the way out.
struct MorningCard: View {
    let f: Forecast
    var body: some View {
        if let m = pick() {
            let h = m.0, tomorrow = m.1
            let us = f.units == .us
            let t = us ? h.temp : h.temp * 9 / 5 + 32
            let gust = max(h.gust, h.wind) * (us ? 1 : 0.621)
            let snow = [71, 73, 75, 77, 85, 86].contains(h.code)
            let tags: [String] = {
                var out = [t < 25 ? "Heavy coat, hat, gloves" : t < 40 ? "Heavy coat" : t < 55 ? "Jacket" : t < 65 ? "Light layer" : "T-shirt weather"]
                if h.pop >= 40 { out.append(snow ? "Snow boots" : "Umbrella") }
                if t <= 32 && (h.pop >= 30 || f.pastRain12 > 0) { out.append("Watch for ice") }
                else if t <= 35 && h.pop < 30 { out.append("Scrape the windshield") }
                if gust >= 25 { out.append("Windy") }
                return out
            }()
            GlassCard {
                CardTitle(text: tomorrow ? "Tomorrow morning" : "This morning", trailing: "7 AM")
                HStack(spacing: 12) {
                    Image(systemName: WxCode.symbol(h.code, day: h.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 30))
                    Text(Fmt.deg(h.temp)).font(.system(size: 38, weight: .light)).foregroundStyle(Wp.text)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(WxCode.label(h.code)).font(.subheadline).foregroundStyle(Wp.text)
                        Text("\(h.pop)% rain · wind \(Int(max(h.wind, 0).rounded())) \(us ? "mph" : "km/h")" + (h.gust - h.wind >= 8 ? ", gusts \(Int(h.gust.rounded()))" : ""))
                            .font(.caption).foregroundStyle(Wp.text2)
                    }
                }
                TagFlow {
                    ForEach(tags, id: \.self) { Pill(text: $0, color: $0 == "Watch for ice" ? Wp.caution : Wp.accentText) }
                }
            }
        }
    }

    private func pick() -> (Hour, Bool)? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = f.zone
        let now = Date(), tomorrow = cal.component(.hour, from: now) >= 7
        guard let day = cal.date(byAdding: .day, value: tomorrow ? 1 : 0, to: cal.startOfDay(for: now)),
              let target = cal.date(byAdding: .hour, value: 7, to: day),
              let h = f.hours.min(by: { abs($0.time.timeIntervalSince(target)) < abs($1.time.timeIntervalSince(target)) }),
              abs(h.time.timeIntervalSince(target)) <= 3600 else { return nil }
        return (h, tomorrow)
    }
}

// MARK: - Why

/// Two sentences from the NWS forecast discussion.
struct WhyCard: View {
    let d: Discussion
    var body: some View {
        if let t = whyText(d.text) {
            GlassCard {
                CardTitle(text: "Why", trailing: d.office)
                Text(t).font(.body).foregroundStyle(Wp.text).fixedSize(horizontal: false, vertical: true)
                Text("From the forecasters' discussion. More on the Details tab.").font(.caption).foregroundStyle(Wp.text3)
            }
        }
    }
}

// MARK: - Rain totals

struct RainTotalsCard: View {
    let place: Place; let units: Units
    @State private var totals: RainTotals?
    @State private var failed = false
    @State private var expanded = false
    var body: some View {
        GlassCard {
            CardTitle(text: "Rain Totals")
            if let t = totals {
                if let last = t.periods.last { row(last) }
                if expanded { ForEach(t.periods.dropLast(), id: \.hours) { row($0) } }
                Text("Open-Meteo · includes melted snow · as of \(Fmt.time(t.anchor, zone: AppModel.shared.zone))").font(.caption).foregroundStyle(Wp.text2)
                Button(expanded ? "Show less" : "See 24-hour and 3-day totals") { expanded.toggle() }.font(.subheadline).foregroundStyle(Wp.accentText)
            } else {
                Text(failed ? "Rain totals are unavailable." : "Loading rain totals…").font(.caption).foregroundStyle(Wp.text2)
            }
        }
        .task(id: place.id) {
            totals = nil; failed = false
            do { totals = try await RainTotals.load(place) } catch { failed = true }
        }
    }

    private func row(_ p: RainTotals.Period) -> some View {
        let span = p.hours == 24 ? "24 hours" : p.hours == 72 ? "3 days" : "7 days"
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Past \(span)").font(.caption).foregroundStyle(Wp.text2)
                Text(RainTotals.amount(p.pastMm, units)).font(.headline).foregroundStyle(Wp.text)
                Text("Estimated").font(.caption).foregroundStyle(Wp.text2)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text("Next \(span)").font(.caption).foregroundStyle(Wp.text2)
                Text(RainTotals.amount(p.forecastMm, units)).font(.headline).foregroundStyle(Wp.text)
                Text("Forecast").font(.caption).foregroundStyle(Wp.text2)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Community poll

struct PollsSection: View {
    @ObservedObject var account = Account.shared
    @State private var results: [Polls.Result] = []
    @State private var busy = false
    @State private var message: [String: String] = [:]
    var body: some View {
        VStack(spacing: 12) {
            ForEach(results) { r in card(r) }
        }
        .task(id: account.session?.uid ?? "-") { await reload() }
    }

    private func reload() async { results = await Polls.load(uid: account.session?.uid) }

    @ViewBuilder private func card(_ r: Polls.Result) -> some View {
        let p = r.poll, signedIn = account.session != nil
        let showResults = r.mine != nil || p.closed
        GlassCard {
            CardTitle(text: "Community poll", trailing: p.closed ? "closed" : r.total == 1 ? "1 vote" : "\(r.total) votes")
            Text(p.q).font(.headline).foregroundStyle(Wp.text).fixedSize(horizontal: false, vertical: true)
            if !p.note.isEmpty { Text(p.note).font(.caption).foregroundStyle(Wp.text2) }
            VStack(spacing: 8) {
                ForEach(Array(p.options.enumerated()), id: \.offset) { i, o in
                    if !showResults {
                        Button { if signedIn { vote(r, i) } } label: {
                            Text(o).font(.body).foregroundStyle(Wp.text).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14).padding(.vertical, 12)
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Wp.line))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(busy || !signedIn)
                    } else {
                        let pct = r.total == 0 ? 0 : Int((Double(r.counts[i]) * 100 / Double(r.total)).rounded())
                        let mine = r.mine == i, right = p.answer == i
                        ZStack(alignment: .leading) {
                            GeometryReader { g in
                                RoundedRectangle(cornerRadius: 10).fill(Wp.surface2)
                                Rectangle().fill(mine ? Wp.accentContainer : Wp.line).frame(width: g.size.width * CGFloat(pct) / 100)
                            }.clipShape(RoundedRectangle(cornerRadius: 10))
                            HStack(spacing: 6) {
                                if right { Image(systemName: "checkmark").foregroundStyle(Wp.good).font(.subheadline.weight(.bold)) }
                                Text(o).font(mine || right ? .body.weight(.medium) : .body).foregroundStyle(mine ? Wp.onAccentContainer : Wp.text).lineLimit(1)
                                Spacer()
                                Text("\(pct)%").font(.subheadline).foregroundStyle(mine ? Wp.onAccentContainer : Wp.text2)
                            }.padding(.horizontal, 12)
                        }.frame(height: 42)
                    }
                }
            }
            let a = p.answer
            if message[p.id] == nil, let a, r.mine == a, !r.claimed, p.points > 0, signedIn {
                Button("Claim \(p.points) points") { claim(r) }.buttonStyle(PrimaryButtonStyle()).disabled(busy)
            } else if let foot = footer(r, signedIn) {
                Text(foot).font(.caption).foregroundStyle(signedIn ? Wp.text2 : Wp.accentText)
            }
        }
    }

    private func footer(_ r: Polls.Result, _ signedIn: Bool) -> String? {
        let p = r.poll
        if let m = message[p.id] { return m }
        if !signedIn { return "Sign in to vote" + (p.points > 0 ? " and earn \(p.points) points for the right answer." : ".") + " Sign in from More." }
        if let a = p.answer {
            if r.mine == a { return "You got it right." }
            if r.mine != nil { return "Not this time. The answer was \(p.options[a])." }
            return "The answer was \(p.options[a])."
        }
        if r.mine != nil && p.points > 0 { return "Right answers earn \(p.points) points once the answer is posted." }
        if r.mine == nil && p.points > 0 { return "Pick right and earn \(p.points) points." }
        if let c = p.closes, !p.closed { return "Voting closes \(Fmt.time(c, "MMM d"))." }
        return nil
    }

    private func vote(_ r: Polls.Result, _ i: Int) {
        guard let uid = account.session?.uid else { return }
        busy = true
        Task {
            do { try await Polls.vote(uid: uid, r.poll, i); message[r.poll.id] = nil }
            catch { message[r.poll.id] = "Couldn't save your vote. Try again." }
            await reload(); busy = false
        }
    }

    private func claim(_ r: Polls.Result) {
        guard let uid = account.session?.uid else { return }
        busy = true
        Task {
            message[r.poll.id] = await Polls.claim(uid: uid, r)
            await reload(); busy = false
        }
    }
}

// MARK: - White Christmas / On this day

struct ClimateCards: View {
    let place: Place; let units: Units
    var zone: TimeZone = .current
    @State private var xmas: History.WhiteXmas?
    @State private var day: History.OnThisDay?
    var body: some View {
        VStack(spacing: 12) {
            if let x = xmas { whiteXmas(x) }
            if let d = day { onThisDay(d) }
        }
        .task(id: "\(place.id)-\(units.rawValue)-\(zone.identifier)") {
            xmas = nil; day = nil
            if History.whiteXmasSeason() { xmas = await History.whiteXmas(place, units: units) }
            day = await History.onThisDay(place, zone: zone)
        }
    }

    private func source(_ s: History.Station, _ lead: String) -> some View {
        Text(lead + (s.miles >= 5 ? ", \(s.miles) mi away" : "") + " · NOAA").font(.caption).foregroundStyle(Wp.text3)
    }

    private func whiteXmas(_ x: History.WhiteXmas) -> some View {
        let us = units == .us
        return GlassCard {
            CardTitle(text: "White Christmas", trailing: x.station.name)
            HStack(spacing: 14) {
                Text("\(x.percent)%").font(.system(size: 42, weight: .light)).foregroundStyle(Wp.text).frame(width: 104, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text("of Christmas mornings since \(String(x.station.since)) had \(us ? "an inch" : "2.5 cm") or more of snow on the ground.")
                        .font(.subheadline).foregroundStyle(Wp.text).fixedSize(horizontal: false, vertical: true)
                    Text(x.lastWhite.map { "Last white Christmas: \(String($0))" } ?? "No white Christmas on record here.").font(.caption).foregroundStyle(Wp.text2)
                }
            }
            if let snow = x.forecastSnow {
                let depth = x.forecastDepth ?? 0, unit = us ? "in" : "cm"
                let wet = snow >= (us ? 0.1 : 0.25) || depth >= (us ? 1 : 2.5)
                Divider().overlay(Wp.line)
                HStack(spacing: 12) {
                    Image(systemName: "snowflake").foregroundStyle(wet ? Wp.accentText : Wp.text2)
                    Text(wet ? String(format: "The Christmas Day forecast has snow: %.1f \(unit) falling, %.1f \(unit) on the ground.", snow, depth) : "No snow in the Christmas Day forecast yet.")
                        .font(.subheadline).foregroundStyle(Wp.text).fixedSize(horizontal: false, vertical: true)
                }
            }
            source(x.station, "\(x.years) years of records at \(x.station.name)")
        }
    }

    private func onThisDay(_ d: History.OnThisDay) -> some View {
        let us = units == .us
        func temp(_ v: Double) -> String { us ? "\(Int(v.rounded()))°" : "\(Int(((v - 32) * 5 / 9).rounded()))°" }
        func amount(_ v: Double) -> String { us ? String(format: "%.2f in", v) : "\(Int((v * 25.4).rounded())) mm" }
        func snowAmt(_ v: Double) -> String { us ? String(format: "%.1f in", v) : "\(Int((v * 2.54).rounded())) cm" }
        var items: [(String, String, Int)] = []
        if let r = d.high { items.append(("Record high", temp(r.value), r.year)) }
        if let r = d.low { items.append(("Record low", temp(r.value), r.year)) }
        if let r = d.rain { items.append(("Most rain", amount(r.value), r.year)) }
        if let r = d.snow { items.append(("Most snow", snowAmt(r.value), r.year)) }
        return GlassCard {
            CardTitle(text: "On this day", trailing: Fmt.time(Date(), "MMMM d", zone: zone))
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 10) {
                ForEach(items, id: \.0) { label, v, y in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(label).font(.caption).foregroundStyle(Wp.text2)
                        HStack(alignment: .lastTextBaseline, spacing: 6) {
                            Text(v).font(.title3).foregroundStyle(Wp.text)
                            Text("in \(String(y))").font(.caption).foregroundStyle(Wp.text2)
                        }
                    }
                }
            }
            source(d.station, "\(d.station.name) records since \(String(d.station.since))")
        }
    }
}

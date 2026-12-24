import Foundation

// Community polls, climate history (On this day, White Christmas), rain totals and the "why" text.
// Same rules as Android: data/Polls.kt, data/History.kt, data/TodayWeather.kt, ui/HomeCards.kt whyText.

// MARK: - Polls

/// Community polls Josh posts from the command center (database `polls`). One vote per account (`pollVotes/{poll}/{uid}`).
/// When a poll has an answer, everyone who picked it can claim its points once (`users/{uid}/pollClaims/{poll}`).
enum Polls {
    struct Poll: Identifiable {
        let id, q: String; let options: [String]; let open: Bool; let answer: Int?; let closes: Date?; let points: Int; let created: Date; let note: String
        var closed: Bool { !open || (closes.map { Date() > $0 } ?? false) }
    }
    struct Result: Identifiable {
        let poll: Poll; var counts: [Int]; var mine: Int?; var claimed: Bool
        var id: String { poll.id }
        var total: Int { counts.reduce(0, +) }
    }

    private static func parse(_ id: String, _ j: JSON) -> Poll? {
        let q = j.s("q"); guard !q.isEmpty else { return nil }
        let opts = j.a("options").compactMap { $0 as? String }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard opts.count >= 2 else { return nil }
        let ans = Int(j.s("answer")).flatMap { opts.indices.contains($0) ? $0 : nil }
        let closes = j.d("closes", 0)
        return Poll(id: id, q: q, options: opts, open: (j["open"] as? Bool) ?? true, answer: ans, closes: closes > 0 ? Date(timeIntervalSince1970: closes / 1000) : nil,
                    points: j.i("points"), created: Date(timeIntervalSince1970: j.d("created", 0) / 1000), note: j.s("note"))
    }

    /// Open polls, and closed ones for a week after they close. Newest first, at most [max].
    static func load(uid: String?, max: Int = 2) async -> [Result] {
        guard let all = (try? await Rtdb.get("polls")) as? JSON else { return [] }
        let week: TimeInterval = 7 * 86400, now = Date()
        let polls = all.compactMap { k, v in (v as? JSON).flatMap { parse(k, $0) } }
            .filter { !$0.closed || now.timeIntervalSince($0.closes ?? $0.created) < week }
            .sorted { $0.created > $1.created }.prefix(max)
        let claims = uid == nil ? nil : (try? await Rtdb.get("users/\(uid!)/pollClaims")) as? JSON
        var out: [Result] = []
        for p in polls {
            let votes = (try? await Rtdb.get("pollVotes/\(p.id)")) as? JSON
            var counts = [Int](repeating: 0, count: p.options.count), mine: Int?
            for (k, v) in votes ?? [:] {
                guard let n = (v as? NSNumber)?.intValue ?? Int("\(v)"), counts.indices.contains(n) else { continue }
                counts[n] += 1
                if k == uid { mine = n }
            }
            out.append(Result(poll: p, counts: counts, mine: mine, claimed: (claims?[p.id] as? Bool) == true))
        }
        return out
    }

    static func vote(uid: String, _ poll: Poll, _ option: Int) async throws {
        guard !poll.closed else { throw Net.HTTPError(code: 403, url: "") }
        try await Rtdb.put("pollVotes/\(poll.id)/\(uid)", option)
    }

    /// Adds the poll's points once. Returns a message for the user.
    static func claim(uid: String, _ r: Result) async -> String {
        guard let a = r.poll.answer else { return "No answer yet." }
        guard r.mine == a else { return "Not this time." }
        do {
            let why = try await Rtdb.transaction("users/\(uid)") { d in
                var c = (d["pollClaims"] as? JSON) ?? [:]
                if (c[r.poll.id] as? Bool) == true { return "Already claimed." }
                c[r.poll.id] = true
                d["pollClaims"] = c
                d["points"] = d.i("points") + r.poll.points
                return nil
            }
            return why ?? "+\(r.poll.points) points"
        } catch { return "Couldn't claim right now. Try again." }
    }
}

// MARK: - Climate history

/// Climate records from NOAA's Applied Climate Information System (data.rcc-acis.org). The app finds the station near the
/// place with the longest record that is still reporting, then asks only for one calendar date in every year.
enum History {
    struct Station: Codable { let sid, name: String; let miles: Int; var since: Int }
    struct Record: Codable { let value: Double; let year: Int }
    struct OnThisDay: Codable { let station: Station; let years: Int; let high, low, rain, snow: Record? }
    struct WhiteXmas: Codable {
        let station: Station; let years, white: Int; let lastWhite: Int?
        var forecastSnow: Double? = nil, forecastDepth: Double? = nil
        var percent: Int { years == 0 ? 0 : Int((Double(white) * 100 / Double(years)).rounded()) }
    }

    private static let acis = "https://data.rcc-acis.org"
    private static var d: UserDefaults { Prefs.shared.d }
    private static func q(_ j: JSON) -> String {
        let s = (try? JSONSerialization.data(withJSONObject: j)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }
    private static func key(_ lat: Double, _ lon: Double) -> String { String(format: "%.2f,%.2f", lat, lon) }

    private static func title(_ s: String) -> String {
        let t = s.lowercased().split(separator: " ").map { w -> String in
            guard let f = w.first else { return String(w) }
            return f.isNumber ? w.uppercased() : f.uppercased() + w.dropFirst()
        }.joined(separator: " ")
        let up = Set(["Ap", "Afb", "Wfo", "Nws", "N", "S", "E", "W", "Ne", "Nw", "Se", "Sw", "Nne", "Ene", "Ese", "Sse", "Ssw", "Wsw", "Wnw", "Nnw"])
        return t.split(separator: " ").map { up.contains(String($0)) ? $0.uppercased() : String($0) }.joined(separator: " ")
    }

    /// Stations still reporting [elem], best first: the longest record, a little less for every few miles away.
    private static func ranked(_ p: Place, _ elem: String) async -> [Station] {
        let box = String(format: "%.2f,%.2f,%.2f,%.2f", p.lon - 0.8, p.lat - 0.6, p.lon + 0.8, p.lat + 0.6)
        guard let j = try? await Net.obj("\(acis)/StnMeta?params=" + q(["bbox": box, "elems": elem, "meta": "name,ll,sids,valid_daterange"])) else { return [] }
        let recent = Fmt.time(Date().addingTimeInterval(-45 * 86400), "yyyy-MM-dd")
        let year = Calendar.current.component(.year, from: Date())
        return j.objs("meta").compactMap { m -> (Station, Double)? in
            guard let range = (m.a("valid_daterange").first as? [Any])?.compactMap({ $0 as? String }), range.count >= 2, range[1] >= recent,
                  let since = Int(range[0].prefix(4)), let ll = m["ll"] as? [Double], ll.count == 2 else { return nil }
            let mi = Geo.distanceBearing(p.lat, p.lon, ll[1], ll[0]).0
            let sids = m.a("sids").compactMap { $0 as? String }
            guard let sid = (sids.first { $0.hasSuffix(" 6") } ?? sids.first)?.components(separatedBy: " ").first else { return nil }
            let years = year - since
            guard years >= 15 else { return nil }
            return (Station(sid: sid, name: title(m.s("name")), miles: Int(mi.rounded()), since: since), Double(years) - mi / 3)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private static func station(_ p: Place, _ elem: String) async -> Station? {
        let k = "stn2-\(elem)-\(key(p.lat, p.lon))"
        if let data = d.data(forKey: k), let s = try? JSONDecoder().decode(Station.self, from: data),
           Date().timeIntervalSince1970 - d.double(forKey: k + "-at") < 30 * 86400 { return s }
        guard let best = await ranked(p, elem).first else { return nil }
        d.set(try? JSONEncoder().encode(best), forKey: k); d.set(Date().timeIntervalSince1970, forKey: k + "-at")
        return best
    }

    /// "M" is missing, "T" a trace; flags like "A" can trail the number.
    private static func num(_ s: String) -> Double? {
        if s == "M" || s.isEmpty { return nil }
        if s.hasPrefix("T") { return 0.001 }
        return s.range(of: "^-?[0-9.]+", options: .regularExpression).flatMap { Double(s[$0]) }
    }

    private static func yearly(_ sid: String, month: Int, day: Int, lastYear: Int, _ elems: [String]) async -> [(Int, [Double?])] {
        let date = String(format: "%02d-%02d", month, day)
        let p: JSON = ["sid": sid, "sdate": "1850-\(date)", "edate": "\(lastYear)-\(date)",
                       "elems": elems.map { ["name": $0, "interval": [1, 0, 0], "duration": 1] as JSON }]
        guard let rows = (try? await Net.obj("\(acis)/StnData?params=" + q(p)))?.a("data") else { return [] }
        return rows.compactMap { r in
            guard let r = r as? [Any], let y = Int(String(describing: r.first ?? "").prefix(4)) else { return nil }
            return (y, (1...elems.count).map { i in i < r.count ? num("\(r[i])") : nil })
        }
    }

    /// Records for today's date at the place. Cached for the day.
    static func onThisDay(_ p: Place, today: Date = Date(), zone: TimeZone = .current) async -> OnThisDay? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let month = cal.component(.month, from: today)
        var day = cal.component(.day, from: today)
        if month == 2 && day == 29 { day = 28 }
        let k = "otd2-\(key(p.lat, p.lon))-\(Fmt.time(today, "yyyy-MM-dd", zone: zone))"
        if let data = d.data(forKey: k), let r = try? JSONDecoder().decode(OnThisDay.self, from: data) { return r }
        guard var st = await station(p, "maxt") else { return nil }
        let rows = await yearly(st.sid, month: month, day: day, lastYear: cal.component(.year, from: today) - 1, ["maxt", "mint", "pcpn", "snow"])
        // ties go to the most recent year
        func best(_ i: Int, max: Bool, min0: Double? = nil) -> Record? {
            let l = rows.compactMap { y, v in v[i].flatMap { min0 == nil || $0 >= min0! ? Record(value: $0, year: y) : nil } }
            return max ? l.max { ($0.value, $0.year) < ($1.value, $1.year) } : l.min { ($0.value, -$0.year) < ($1.value, -$1.year) }
        }
        let years = rows.filter { $0.1[0] != nil }.count
        guard years >= 15 else { return nil }
        st.since = rows.first { $0.1[0] != nil }?.0 ?? st.since
        let r = OnThisDay(station: st, years: years, high: best(0, max: true), low: best(1, max: false), rain: best(2, max: true, min0: 0.01), snow: best(3, max: true, min0: 0.1))
        d.set(try? JSONEncoder().encode(r), forKey: k)
        return r
    }

    /// The card shows from Nov 15 through Christmas Day.
    static func whiteXmasSeason(_ dd: Date = Date()) -> Bool {
        let c = Calendar.current.dateComponents([.month, .day], from: dd)
        return (c.month == 11 && (c.day ?? 0) >= 15) || (c.month == 12 && (c.day ?? 0) <= 25)
    }

    /// How often Christmas Day had at least an inch of snow on the ground at the nearest long-record station.
    /// From Dec 10 the Open-Meteo forecast for Dec 25 is added.
    static func whiteXmas(_ p: Place, units: Units, today: Date = Date()) async -> WhiteXmas? {
        let cal = Calendar.current
        let year = cal.component(.year, from: today), month = cal.component(.month, from: today), day = cal.component(.day, from: today)
        let k = "wx2-\(key(p.lat, p.lon))-\(year)"
        var base: WhiteXmas
        if let data = d.data(forKey: k), let w = try? JSONDecoder().decode(WhiteXmas.self, from: data) { base = w } else {
            // snow depth records are often much shorter than the station itself, so try the three best and keep the longest
            let lastYear = month == 12 && day > 25 ? year : year - 1
            var bestPick: (Station, [(Int, [Double?])])?
            for c in await ranked(p, "snwd").prefix(3) {
                let rows = await yearly(c.sid, month: 12, day: 25, lastYear: lastYear, ["snwd"]).filter { $0.1[0] != nil }
                if bestPick == nil || rows.count - c.miles / 3 > bestPick!.1.count - bestPick!.0.miles / 3 { bestPick = (c, rows) }
            }
            guard let pick = bestPick, pick.1.count >= 15 else { return nil }
            var st = pick.0; let rows = pick.1; st.since = rows[0].0
            let white = rows.filter { ($0.1[0] ?? 0) >= 1 }
            base = WhiteXmas(station: st, years: rows.count, white: white.count, lastWhite: white.map(\.0).max())
            d.set(try? JSONEncoder().encode(base), forKey: k)
        }
        guard month == 12 && (10...25).contains(day) else { return base }
        let us = units == .us, date = "\(year)-12-25"
        if let j = try? await Net.obj("https://api.open-meteo.com/v1/forecast?latitude=\(p.lat)&longitude=\(p.lon)&daily=snowfall_sum&hourly=snow_depth&start_date=\(date)&end_date=\(date)&timezone=auto" + (us ? "&precipitation_unit=inch" : "")) {
            base.forecastSnow = j.o("daily")?.nums("snowfall_sum").first ?? 0
            let depthM = j.o("hourly")?.nums("snow_depth").filter { !$0.isNaN }.max() ?? 0
            base.forecastDepth = us ? depthM * 39.37 : depthM * 100
        }
        return base
    }
}

// MARK: - Rain totals

/// Past and next 24 hours, 3 days and 7 days of rain (melted snow included) from Open-Meteo.
struct RainTotals {
    struct Period { let hours: Int; let pastMm, forecastMm: Double? }
    let anchor: Date
    let periods: [Period]

    static func load(_ p: Place) async throws -> RainTotals {
        let j = try await Net.obj("https://api.open-meteo.com/v1/forecast?latitude=\(p.lat)&longitude=\(p.lon)&hourly=precipitation&past_hours=169&forecast_hours=170&timeformat=unixtime")
        let h = j.o("hourly") ?? [:]
        let times = h.nums("time"), mm = h.nums("precipitation")
        var samples: [Int: Double] = [:]
        for i in times.indices where i < mm.count && !mm[i].isNaN && mm[i] >= 0 { samples[Int(times[i])] = mm[i] }
        guard !samples.isEmpty else { throw URLError(.cannotParseResponse) }
        let anchor = Int(Date().timeIntervalSince1970) / 3600 * 3600
        // the value at each timestamp covers the hour ending there
        func total(_ start: Int, _ hours: Int) -> Double? {
            var t = 0.0
            for i in 1...hours { guard let v = samples[start + i * 3600] else { return nil }; t += v }
            return t
        }
        return RainTotals(anchor: Date(timeIntervalSince1970: Double(anchor)),
                          periods: [24, 72, 168].map { Period(hours: $0, pastMm: total(anchor - $0 * 3600, $0), forecastMm: total(anchor, $0)) })
    }

    static func amount(_ mm: Double?, _ units: Units) -> String {
        guard let mm else { return "Unavailable" }
        let us = units == .us, v = us ? mm / 25.4 : mm
        if v > 0 && v < (us ? 0.005 : 0.05) { return "Trace" }
        return String(format: us ? "%.2f in" : "%.1f mm", v)
    }
}

// MARK: - Why

/// The first part of the NWS forecast discussion (synopsis or key messages), cleaned into two plain sentences.
func whyText(_ raw: String) -> String? {
    for name in ["SYNOPSIS", "KEY MESSAGES", "DISCUSSION", "SHORT TERM"] {
        guard let re = try? NSRegularExpression(pattern: "\\.\(name)[^\\n]*?\\.\\.\\.\\s*([\\s\\S]*?)(?:\\n\\s*&&|\\n\\.[A-Z])"),
              let m = re.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)), let g = Range(m.range(at: 1), in: raw) else { continue }
        var t = String(raw[g]).replacingOccurrences(of: "\\n\\s*-\\s*", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        // "Issued at 1037 AM CST Thu Dec 3 2026 ...": strip through the year
        t = t.replacingOccurrences(of: "^(?i)Issued at .{0,60}?\\b(?:19|20)\\d{2}\\b\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if t.count < 40 { continue }
        if t.filter(\.isLowercase).count < t.count / 10 {
            // all caps: sentence case it
            var out = "", start = true
            for ch in t.lowercased() { out.append(start && ch.isLetter ? Character(ch.uppercased()) : ch); if ch.isLetter { start = false }; if ".!?".contains(ch) { start = true } }
            t = out
        }
        var sentences: [String] = []
        if let sr = try? NSRegularExpression(pattern: "[^.!?]+[.!?]") {
            for mm in sr.matches(in: t, range: NSRange(t.startIndex..., in: t)).prefix(2) { if let r = Range(mm.range, in: t) { sentences.append(t[r].trimmingCharacters(in: .whitespaces)) } }
        }
        let s = sentences.joined(separator: " ")
        return s.isEmpty ? String(t.prefix(240)) : s
    }
    return nil
}

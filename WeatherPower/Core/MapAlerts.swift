import Foundation
import CoreLocation

typealias Ring = [CLLocationCoordinate2D]
typealias Poly = [Ring]

/// One alert on the radar map, from the NWS (US) or Environment Canada.
final class MapAlert: Identifiable {
    let id, event, headline, area, description, instruction, sender, country: String
    let onset, ends: Date
    let params: JSON
    let zones: [String]
    var shape: [Poly]?
    var watch: WatchInfo?

    init(id: String, event: String, headline: String, area: String, description: String, instruction: String, sender: String, country: String,
         onset: Date, ends: Date, params: JSON, zones: [String], shape: [Poly]?, watch: WatchInfo? = nil) {
        self.id = id; self.event = event; self.headline = headline; self.area = area; self.description = description; self.instruction = instruction
        self.sender = sender; self.country = country; self.onset = onset; self.ends = ends; self.params = params; self.zones = zones; self.shape = shape; self.watch = watch
    }

    var isWatch: Bool { event.range(of: #"\bWATCH\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
    var isAdvisory: Bool { !isWatch && event.range(of: "Warning|Emergency|Special Weather Statement", options: [.regularExpression, .caseInsensitive]) == nil }
    lazy var flags: MapAlerts.Flags = MapAlerts.flags(self)
    var color: String { MapAlerts.color(self) }
    var rank: Int { MapAlerts.rank(self) }
    func param(_ k: String) -> String {
        if let a = params[k] as? [Any] { return a.map { "\($0)" }.joined(separator: " ") }
        return params[k].map { "\($0)" } ?? ""
    }
}

struct WatchInfo { let number: Int; let probs: [(String, String)]; let hail, wind, tops, motion: String; let pds: Bool }

/// Warnings, watches and advisories for the radar map, ported from Radar 4.0: the same feed, the same 15 colors,
/// tornado emergency / PDS / destructive highlighting, watches drawn from their zones, and SPC watch numbers.
actor MapAlerts {
    static let shared = MapAlerts()

    struct Flags { let tornado, severe, emergency, pds, destructive, considerable, tornadoPossible: Bool }

    private(set) var us: [MapAlert] = []
    private(set) var canada: [MapAlert] = []
    private(set) var error: String?
    private var updated = ""
    private var fails = 0
    private var zoneCache: [String: [Poly]] = [:]
    private var spcCache: [String: WatchInfo] = [:]

    // MARK: rules

    static func has(_ s: String, _ p: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }

    static func flags(_ a: MapAlert) -> Flags {
        let ev = a.event
        let n = [a.event, a.headline, a.description, a.instruction, a.params.description].joined(separator: " ").uppercased()
        let dmg = (a.param("damageThreat") + a.param("tornadoDamageThreat") + a.param("thunderstormDamageThreat")).uppercased()
        let tor = (a.param("tornadoDetection") + a.param("tornadoTag")).uppercased()
        let wind = (a.param("windThreat") + a.param("maxWindGust")).uppercased(), hail = (a.param("hailThreat") + a.param("maxHailSize")).uppercased()
        let isTor = has(ev, "Tornado Warning"), isSev = has(ev, "Severe Thunderstorm Warning")
        let te = isTor && (n.contains("TORNADO EMERGENCY") || dmg.contains("CATASTROPHIC") || n.contains("CATASTROPHIC"))
        let pds = isTor && (te || has(n, #"PARTICULARLY DANGEROUS SITUATION|\bPDS\b"#) || has(dmg, "CONSIDERABLE|DESTRUCTIVE|CATASTROPHIC"))
        let destr = isSev && (wind.contains("DESTRUCTIVE") || hail.contains("DESTRUCTIVE") || dmg.contains("DESTRUCTIVE") || n.contains("DESTRUCTIVE"))
        return Flags(tornado: isTor, severe: isSev, emergency: te, pds: pds, destructive: destr,
                     considerable: isSev && !destr && (wind + hail + dmg + n).contains("CONSIDERABLE"), tornadoPossible: isSev && (tor.contains("POSSIBLE") || has(n, #"TORNADO\s+POSSIBLE"#)))
    }

    static let colors: [(key: String, label: String, color: String)] = [
        ("tornado", "Tornado Warning", "#ff3b3b"), ("severe", "Severe Thunderstorm Warning", "#f5a623"), ("flood", "Flood / Flash Flood", "#43d17c"),
        ("special", "Special Weather Statement", "#58ccff"), ("hurricane", "Hurricane / Tropical", "#ff0099"), ("winter", "Winter", "#9ae9ff"),
        ("fire", "Fire / Red Flag", "#ff6b35"), ("default", "Other alerts / advisories", "#58ccff"), ("tornadoWatch", "Tornado Watch", "#c83d30"),
        ("severeWatch", "Severe Thunderstorm Watch", "#ffd166"), ("floodWatch", "Flood Watch", "#22c55e"), ("fireWatch", "Fire Weather Watch", "#ff7a18"),
        ("hurricaneWatch", "Hurricane / Tropical Watch", "#ff66cc"), ("winterWatch", "Winter Watch", "#7dd3fc"), ("defaultWatch", "Other watches", "#7ee7ff"),
    ]

    static func typeKey(_ ev: String) -> String {
        if has(ev, "Tornado Watch") { return "tornadoWatch" }
        if has(ev, "Severe Thunderstorm Watch") { return "severeWatch" }
        if has(ev, "Flash Flood Watch|Flood Watch") { return "floodWatch" }
        if has(ev, "Fire Weather Watch") { return "fireWatch" }
        if has(ev, "Hurricane Watch|Tropical Storm Watch|Storm Surge Watch") { return "hurricaneWatch" }
        if has(ev, "Winter Storm Watch|Blizzard Watch|Ice Storm Watch|Freeze Watch|Hard Freeze Watch|Winter Weather Watch") { return "winterWatch" }
        if has(ev, #"\bWatch\b"#) { return "defaultWatch" }
        if has(ev, "Tornado Warning") { return "tornado" }
        if has(ev, "Severe Thunderstorm Warning") { return "severe" }
        if has(ev, "Flash Flood Warning|Flood Warning|Flood Advisory") { return "flood" }
        if has(ev, "Special Weather Statement") { return "special" }
        if has(ev, "Hurricane Warning|Tropical Storm Warning|Storm Surge Warning|Extreme Wind Warning") { return "hurricane" }
        if has(ev, "Winter Storm|Blizzard|Ice Storm|Snow Squall|Winter Weather|Freezing|Sleet") { return "winter" }
        if has(ev, "Red Flag Warning|Wildfire") { return "fire" }
        return "default"
    }

    static func color(_ a: MapAlert) -> String {
        let f = a.flags
        if f.emergency { return "#ff00aa" }
        if f.pds { return "#ff3bf0" }
        if f.destructive { return "#ff5b21" }
        let k = typeKey(a.event)
        return colors.first { $0.key == k }?.color ?? "#58ccff"
    }

    static func rank(_ a: MapAlert) -> Int {
        let f = a.flags, ev = a.event
        if f.emergency { return 0 }; if f.pds { return 1 }; if f.tornado { return 2 }; if f.destructive { return 3 }
        if has(ev, "Extreme Wind|Hurricane Warning") { return 4 }
        if f.severe || has(ev, "Flash Flood Emergency") { return 5 }
        if has(ev, "Flash Flood Warning") { return 6 }
        if has(ev, "Tornado Watch") { return 7 }
        if has(ev, "Severe Thunderstorm Watch") { return 8 }
        if has(ev, "Warning") { return 9 }
        if has(ev, "Special Weather") { return 10 }
        return 11
    }

    static func tags(_ a: MapAlert) -> [String] {
        let f = a.flags; var out: [String] = []
        if f.emergency { out.append("TORNADO EMERGENCY") } else if f.pds { out.append("PDS") }
        if f.destructive { out.append("DESTRUCTIVE") } else if f.considerable { out.append("CONSIDERABLE") }
        if !a.param("tornadoDetection").isEmpty { out.append("Tornado " + a.param("tornadoDetection").lowercased()) }
        if f.tornadoPossible && !out.contains(where: { $0.hasPrefix("Tornado") }) { out.append("Tornado possible") }
        if !a.param("maxWindGust").isEmpty { out.append("Wind " + a.param("maxWindGust")) }
        if let h = Double(a.param("maxHailSize")), h > 0 { out.append("Hail \(String(format: "%g", h)) in") }
        if !a.param("flashFloodDetection").isEmpty { out.append("Flooding " + a.param("flashFloodDetection").lowercased()) }
        if a.watch?.pds == true { out.insert("PDS WATCH", at: 0) }
        return out
    }

    // MARK: US feed

    static func shape(_ g: JSON?) -> [Poly]? {
        guard let g else { return nil }
        switch g.s("type") {
        case "Polygon": return [Weather.rings(g.a("coordinates"))]
        case "MultiPolygon": return g.a("coordinates").compactMap { ($0 as? [Any]).map(Weather.rings) }
        default: return nil
        }
    }

    /// Refresh the nationwide list. The feed is about 2 MB, so nothing is redone if the NWS hasn't published anything new.
    func refresh() async {
        guard let j = try? await Net.geo("https://api.weather.gov/alerts/active?status=actual") else {
            fails += 1
            if fails >= 2 || us.isEmpty { error = "Can't reach the National Weather Service right now. Alerts may be out of date." }
            return
        }
        fails = 0; error = nil
        let up = j.s("updated")
        if !up.isEmpty, up == updated, !us.isEmpty { return }
        updated = up
        let old = Dictionary(us.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        let now = Date().addingTimeInterval(-60)
        us = j.objs("features").compactMap { f in
            guard let p = f.o("properties") else { return nil }
            let id = p.s("id").isEmpty ? f.s("id") : p.s("id")
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            let ends = parseISO(p.s("ends")) ?? parseISO(p.s("expires")) ?? .distantFuture
            guard ends > now else { return nil }
            let prev = old[id]
            return MapAlert(id: id, event: p.s("event"), headline: p.s("headline"), area: p.s("areaDesc"), description: p.s("description"), instruction: p.s("instruction"),
                            sender: p.s("senderName").isEmpty ? "National Weather Service" : p.s("senderName"), country: "US",
                            onset: parseISO(p.s("onset")) ?? parseISO(p.s("effective")) ?? .distantPast, ends: ends, params: p.o("parameters") ?? [:],
                            zones: p.a("affectedZones").compactMap { $0 as? String }, shape: MapAlerts.shape(f.o("geometry")) ?? prev?.shape, watch: prev?.watch)
        }
    }

    // MARK: zones

    static func simplify(_ r: Ring, _ tol: Double = 0.01) -> Ring {
        guard r.count >= 8 else { return r }
        var keep = [Bool](repeating: false, count: r.count); keep[0] = true; keep[r.count - 1] = true
        var stack = [(0, r.count - 1)]; let t2 = tol * tol
        while let (a, b) = stack.popLast() {
            let ax = r[a].longitude, ay = r[a].latitude, dx = r[b].longitude - ax, dy = r[b].latitude - ay, l = dx * dx + dy * dy
            var md = 0.0, mi = -1
            for i in (a + 1)..<max(a + 1, b) {
                var px = r[i].longitude - ax, py = r[i].latitude - ay
                if l > 0 { let u = min(1, max(0, (px * dx + py * dy) / l)); px -= u * dx; py -= u * dy }
                let d = px * px + py * py
                if d > md { md = d; mi = i }
            }
            if md > t2, mi >= 0 { keep[mi] = true; stack.append((a, mi)); stack.append((mi, b)) }
        }
        let out = r.enumerated().filter { keep[$0.offset] }.map(\.element)
        return out.count >= 4 ? out : r
    }

    private func zone(_ url: String) async -> [Poly]? {
        let u = url.replacingOccurrences(of: "http:", with: "https:")
        if let c = zoneCache[u] { return c }
        guard let j = try? await Net.geo(u), let s = MapAlerts.shape(j.o("geometry")) else { return nil }
        let simple = s.map { $0.map { MapAlerts.simplify($0) } }
        zoneCache[u] = simple
        return simple
    }

    /// Outlines for shown alerts that have none, from their zones or counties (95 at most each, 4 at a time).
    func fillZones(_ shown: [MapAlert]) async -> Bool {
        var filled = false
        for a in shown where a.shape == nil && !a.zones.isEmpty {
            var polys: [Poly] = []
            let urls = Array(Set(a.zones)).prefix(95)
            var i = urls.startIndex
            while i < urls.endIndex {
                let batch = urls[i..<min(i + 4, urls.endIndex)]
                await withTaskGroup(of: [Poly]?.self) { g in
                    for u in batch { g.addTask { await self.zone(u) } }
                    for await r in g { if let r { polys += r } }
                }
                i = min(i + 4, urls.endIndex)
            }
            if !polys.isEmpty { a.shape = polys; filled = true }
        }
        return filled
    }

    // MARK: Canada

    func refreshCanada() async {
        var url: String? = "https://api.weather.gc.ca/collections/weather-alerts/items?f=json&limit=1000"
        var out: [MapAlert] = [], seen = Set<String>(), n = 0
        while let u = url, n < 12 {
            n += 1
            guard let j = try? await Net.geo(u) else { break }
            for f in j.objs("features") {
                guard let o = f.o("properties") else { continue }
                func pick(_ ks: String...) -> String { ks.map { o.s($0) }.first { !$0.isEmpty && $0 != "null" } ?? "" }
                let name = pick("alert_name_en", "title", "headline")
                var type = pick("alert_type").lowercased()
                if type.isEmpty { type = name.lowercased().contains("watch") ? "watch" : name.lowercased().contains("warning") ? "warning" : "" }
                guard type == "warning" || type == "watch", !MapAlerts.has(pick("status_en", "status"), "cancel|ended|expired|test") else { continue }
                let ends = parseISO(pick("event_end_datetime", "expiration_datetime")) ?? .distantFuture
                guard ends > Date().addingTimeInterval(-60), let shape = MapAlerts.shape(f.o("geometry")) else { continue }
                let id = pick("id").isEmpty ? f.s("id") : pick("id")
                guard seen.insert(id).inserted else { continue }
                var ev = name.capitalized.isEmpty ? "ECCC Alert" : name.capitalized
                if !MapAlerts.has(ev, type) { ev += " " + type.capitalized }
                out.append(MapAlert(id: id, event: ev, headline: name, area: pick("feature_name_en", "region"), description: pick("alert_text_en", "description"), instruction: "",
                                    sender: "Environment and Climate Change Canada", country: "CA", onset: parseISO(pick("validity_datetime", "publication_datetime")) ?? .distantPast,
                                    ends: ends, params: [:], zones: [], shape: shape))
            }
            url = j.objs("links").first { $0.s("rel").lowercased() == "next" }?.s("href")
        }
        canada = out
    }

    // MARK: SPC watch details

    private static func number(_ a: MapAlert) -> String {
        let t = [a.param("VTEC"), a.id, a.headline, a.description].joined(separator: "\n")
        func m(_ p: String) -> String? {
            guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let x = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
                  let g = Range(x.range(at: 1), in: t) else { return nil }
            return String(t[g])
        }
        if let v = m(#"\.(?:TO|SV)\.A\.(\d{4})\."#) { return v }
        if let v = m(#"\bWWP?\s*#?\s*0*(\d{1,4})\b"#) { return String(repeating: "0", count: max(0, 4 - v.count)) + v }
        if let v = m(#"\b(?:TORNADO|SEVERE\s+THUNDERSTORM)\s+WATCH(?:\s+NUMBER)?\s*#?\s*0*(\d{1,4})\b"#) { return String(repeating: "0", count: max(0, 4 - v.count)) + v }
        return ""
    }

    func watchInfo(_ a: MapAlert) async -> WatchInfo? {
        if let w = a.watch { return w }
        guard MapAlerts.has(a.event, "(?:Tornado|Severe Thunderstorm) Watch") else { return nil }
        let n = MapAlerts.number(a)
        guard !n.isEmpty else { return nil }
        if let c = spcCache[n] { a.watch = c; return c }
        guard let raw = try? await Net.text("https://www.spc.noaa.gov/products/watch/wwp\(n).txt", accept: "text/plain") else { return nil }
        let t = raw.replacingOccurrences(of: "\r", with: "")
        guard MapAlerts.has(t, "WATCH PROBABILITIES|PROBABILITY TABLE") else { return nil }
        func g(_ p: String) -> [String]? {
            guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let x = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (0..<x.numberOfRanges).map { Range(x.range(at: $0), in: t).map { String(t[$0]) } ?? "" }
        }
        func pr(_ l: String, _ p: String) -> (String, String)? { g(p).map { m in let s = m[1].replacingOccurrences(of: " ", with: ""); let n = Int(s.filter(\.isNumber)) ?? 0; return (l, String(s.prefix { $0 == "<" || $0 == ">" }) + "\(n)%") } }
        let probs = [
            pr("2+ tornadoes", #"PROB OF 2 OR MORE TORNADOES\s*:\s*([<>]?\s*\d+)\s*%"#),
            pr("1+ strong tornado (EF2+)", #"PROB OF 1 OR MORE STRONG[\s\S]{0,40}?TORNADOES\s*:\s*([<>]?\s*\d+)\s*%"#),
            pr("10+ severe wind events", #"PROB OF 10 OR MORE SEVERE WIND EVENTS\s*:\s*([<>]?\s*\d+)\s*%"#),
            pr("1+ wind event ≥ 65 kt", #"PROB OF 1 OR MORE WIND EVENTS\s*(?:>=|>|GREATER THAN OR EQUAL TO)\s*65 KNOTS\s*:\s*([<>]?\s*\d+)\s*%"#),
            pr("10+ severe hail events", #"PROB OF 10 OR MORE SEVERE HAIL EVENTS\s*:\s*([<>]?\s*\d+)\s*%"#),
            pr("1+ hail event ≥ 2\"", #"PROB OF 1 OR MORE HAIL EVENTS\s*(?:>=|>|GREATER THAN OR EQUAL TO)\s*2 INCHES\s*:\s*([<>]?\s*\d+)\s*%"#),
            pr("6+ combined hail/wind", #"PROB OF 6 OR MORE COMBINED SEVERE HAIL/WIND EVENTS\s*:\s*([<>]?\s*\d+)\s*%"#),
        ].compactMap { $0 }
        let hail = g(#"MAX HAIL\s*/INCHES/\s*:\s*((?:\d+(?:\.\d+)?|\.\d+))"#).flatMap { Double($0[1]) }.map { String(format: "%.1f in", $0) } ?? ""
        let wind = g(#"MAX WIND GUSTS? SURFACE\s*/KNOTS/\s*:\s*(\d{2,3})"#).flatMap { Int($0[1]) }.map { "\($0) kt (\(Int(Double($0) * 1.150779)) mph)" } ?? ""
        let tops = g(#"MAX TOPS\s*/X 100 FEET/\s*:\s*(\d{2,3})"#).flatMap { Int($0[1]) }.map { "\($0 * 100) ft" } ?? ""
        let mot = g(#"MEAN STORM MOTION VECTOR\s*/DEGREES AND KNOTS/\s*:\s*(\d{3})(\d{2,3})"#).map { "\($0[1])° at \(Int($0[2]) ?? 0) kt" } ?? ""
        let w = WatchInfo(number: Int(n) ?? 0, probs: probs, hail: hail, wind: wind, tops: tops, motion: mot,
                          pds: g(#"PARTICULARLY DANGEROUS SITUATION\s*:\s*(YES|NO)"#)?[1].uppercased() == "YES")
        spcCache[n] = w; a.watch = w
        return w
    }
}

import Foundation
import CoreLocation
import UIKit

// The 2.1 / 2.1.1 features from the Android app: lightning nearby with the all-clear, the SPC day 1-8 storm countdown,
// outdoor checks, next-hour rain from radar, the OpenWeather backup forecast, shelter mode and account sync.
// Android (android/app/src/main/java/app/weatherpower/data) is the reference for every rule here.

// MARK: - small helpers

enum Geo {
    static let words8 = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    /// Miles and compass bearing from one point to another.
    static func distanceBearing(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> (Double, Double) {
        let r = 3958.8, p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dLat = p2 - p1, dLon = (lon2 - lon1) * .pi / 180
        let a = pow(sin(dLat / 2), 2) + cos(p1) * cos(p2) * pow(sin(dLon / 2), 2)
        let miles = 2 * r * asin(min(1, sqrt(a)))
        let y = sin(dLon) * cos(p2), x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dLon)
        return (miles, (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360))
    }
    static func compass(_ bearing: Double) -> String { words8[Int((bearing / 45).rounded()) % 8] }

    /// Point in a GeoJSON Polygon / MultiPolygon geometry (lon, lat order).
    static func contains(_ g: JSON?, lon: Double, lat: Double) -> Bool {
        guard let g else { return false }
        let polys: [[Any]]
        switch g.s("type") {
        case "Polygon": polys = [g.a("coordinates")]
        case "MultiPolygon": polys = g.a("coordinates").compactMap { $0 as? [Any] }
        default: return false
        }
        return polys.contains { poly in
            let rings = poly.compactMap { $0 as? [[Double]] }
            guard let outer = rings.first, inRing(outer, lon, lat) else { return false }
            return !rings.dropFirst().contains { inRing($0, lon, lat) }
        }
    }
    static func inRing(_ r: [[Double]], _ x: Double, _ y: Double) -> Bool {
        var inside = false
        var j = r.count - 1
        for i in r.indices {
            guard r[i].count > 1, r[j].count > 1 else { j = i; continue }
            let xi = r[i][0], yi = r[i][1], xj = r[j][0], yj = r[j][1]
            if (yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi { inside.toggle() }
            j = i
        }
        return inside
    }
}

/// A PNG decoded to RGBA bytes (alpha last), for reading radar and lightning tiles.
struct Pixels {
    let width, height: Int
    let bytes: [UInt8]
    init?(_ data: Data) {
        guard let img = UIImage(data: data)?.cgImage else { return nil }
        width = img.width; height = img.height
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        bytes = buf
    }
    func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }
    func rgb(_ x: Int, _ y: Int) -> Int { let i = (y * width + x) * 4; return Int(bytes[i]) << 16 | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) }
}

private func wpClock(_ d: Date, _ zone: TimeZone = .current, _ f: String = "h:mm a") -> String {
    let df = DateFormatter(); df.dateFormat = f; df.timeZone = zone; df.amSymbol = "AM"; df.pmSymbol = "PM"; return df.string(from: d)
}

// MARK: - Lightning

/// Lightning from NOAA nowCOAST: strike density from the U.S. National Lightning Detection Network and GLD360, in
/// 15-minute windows on a 5-mile grid. "Nearby" is a strike within 10 miles; the all-clear comes 30 minutes after the
/// last check that still showed one.
enum Lightning {
    static let wms = "https://nowcoast.noaa.gov/geoserver/lightning_detection/wms"
    static let layer = "ldn_lightning_strike_density"
    static let nearMi = 10.0, lookMi = 30.0
    static let clearAfter: TimeInterval = 30 * 60

    /// Tiles for the radar's Lightning layer. [slot] changes every 5 minutes so the map picks up new data.
    static func tiles(slot: Int) -> String {
        "\(wms)?service=WMS&version=1.3.0&request=GetMap&layers=\(layer)&styles=&crs=EPSG:3857&bbox={bbox-epsg-3857}&width=256&height=256&format=image/png&transparent=true&t=\(slot)"
    }

    struct Strike: Codable { let miles: Double; let from: String }
    struct Status: Codable {
        let nearest: Strike?
        let checked: Date
        let lastNear: Date?
        var near: Bool { (nearest?.miles ?? .infinity) <= Lightning.nearMi }
        var clearAt: Date? { lastNear?.addingTimeInterval(Lightning.clearAfter) }
        func waiting(_ now: Date = Date()) -> Bool { !near && (clearAt.map { now < $0 } ?? false) }
    }

    static func milesText(_ m: Double) -> String { m < 1.5 ? "under 2 mi" : "\(Int(m.rounded())) mi" }

    /// The closest strike within [radius] miles in the newest 15-minute window, or nil.
    static func nearest(_ lat: Double, _ lon: Double, radius: Double = lookMi) async throws -> Strike? {
        let dLat = radius / 69.0, dLon = radius / (69.0 * max(cos(lat * .pi / 180), 0.2))
        let w = lon - dLon, e = lon + dLon, s = lat - dLat, n = lat + dLat
        let f = { (v: Double) in String(format: "%.4f", v) }
        let url = "\(wms)?service=WMS&version=1.3.0&request=GetMap&layers=\(layer)&styles=&crs=CRS:84&bbox=\(f(w)),\(f(s)),\(f(e)),\(f(n))&width=120&height=120&format=image/png&transparent=true&t=\(Int(Date().timeIntervalSince1970 / 300))"
        guard let px = Pixels(try await Net.data(url, accept: "image/png")) else { throw URLError(.cannotDecodeContentData) }
        var best: (Double, Double)?
        for y in 0..<px.height { for x in 0..<px.width where px.alpha(x, y) >= 40 {
            let plon = w + (Double(x) + 0.5) / Double(px.width) * (e - w)
            let plat = n - (Double(y) + 0.5) / Double(px.height) * (n - s)
            let db = Geo.distanceBearing(lat, lon, plat, plon)
            if db.0 <= radius && (best == nil || db.0 < best!.0) { best = db }
        } }
        return best.map { Strike(miles: $0.0, from: Geo.compass($0.1)) }
    }

    private static func key(_ lat: Double, _ lon: Double) -> String { String(format: "ltg-%.2f,%.2f", lat, lon) }

    static func saved(_ lat: Double, _ lon: Double) -> Status? {
        Prefs.shared.d.data(forKey: key(lat, lon)).flatMap { try? JSONDecoder().decode(Status.self, from: $0) }
    }

    /// Uses the saved result when it's under 4 minutes old; otherwise checks again and remembers the answer,
    /// so the all-clear survives the app closing.
    static func status(_ lat: Double, _ lon: Double, maxAge: TimeInterval = 240) async throws -> Status {
        let before = saved(lat, lon)
        if let b = before, Date().timeIntervalSince(b.checked) < maxAge { return b }
        let strike = try await nearest(lat, lon)
        let now = Date()
        let st = Status(nearest: strike, checked: now, lastNear: (strike?.miles ?? .infinity) <= nearMi ? now : before?.lastNear)
        if let d = try? JSONEncoder().encode(st) { Prefs.shared.d.set(d, forKey: key(lat, lon)) }
        return st
    }
}

// MARK: - SPC day 1-8 storm countdown

/// One day of the SPC outlook for a place. Days 1-3 use the categorical risk (0 none ... 6 high). Days 4-8 only have a
/// severe probability, so 15% counts as 3 and 30% as 4. [was] is the level before it last changed (within 36 hours).
struct RiskDay: Identifiable {
    let day: Int
    let date: Date
    let level: Int
    var was: Int? = nil
    var id: Int { day }
    static let names = ["No severe storms", "Thunderstorms", "Marginal risk", "Slight risk", "Enhanced risk", "Moderate risk", "High risk"]
    static func nameOf(_ day: Int, _ level: Int) -> String {
        if day <= 3 { return names[min(max(level, 0), 6)] }
        return level >= 4 ? "30% severe area" : level >= 3 ? "15% severe area" : "No severe area"
    }
    var name: String { RiskDay.nameOf(day, level) }
    var short: String { day <= 3 ? ["", "TSTM", "MRGL", "SLGT", "ENH", "MDT", "HIGH"][min(max(level, 0), 6)] : level >= 4 ? "30%" : level >= 3 ? "15%" : "" }
    /// Worth a heads-up: marginal or worse on days 1-3, any severe area on days 4-8.
    var severe: Bool { day <= 3 ? level >= 2 : level >= 3 }
}

enum SevereCountdown {
    private static let levels = ["NONE", "TSTM", "MRGL", "SLGT", "ENH", "MDT", "HIGH"]
    static func inUS(_ lat: Double, _ lon: Double) -> Bool { (24.0...50.0).contains(lat) && (-125.5...(-66.0)).contains(lon) }

    /// All eight days, or nil outside the lower 48 or when the SPC can't be reached.
    static func fetch(_ lat: Double, _ lon: Double) async -> [RiskDay]? {
        guard inUS(lat, lon) else { return nil }
        let days: [RiskDay?] = await withTaskGroup(of: (Int, RiskDay?).self) { g in
            for n in 1...8 { g.addTask { (n, try? await one(n, lat, lon)) } }
            var out = [RiskDay?](repeating: nil, count: 8)
            for await (n, d) in g { out[n - 1] = d }
            return out
        }
        guard !days.prefix(3).contains(where: { $0 == nil }) else { return nil }
        // Overnight the SPC issues the new day 1-2 before the new day 3, so for a few hours yesterday's day 3 covers the
        // same date as today's day 2. Keep the newest outlook for each date.
        var seen = Set<String>(), out: [RiskDay] = []
        for d in days.compactMap({ $0 }) { let k = dayKey(d.date); if seen.insert(k).inserted { out.append(d) } }
        return remember(String(format: "%.2f,%.2f", lat, lon), out)
    }

    private static let central = TimeZone(identifier: "America/Chicago") ?? .current
    private static func dayKey(_ d: Date) -> String { wpClock(d, central, "yyyy-MM-dd") }

    private static func one(_ n: Int, _ lat: Double, _ lon: Double) async throws -> RiskDay {
        let url = n <= 3 ? "https://www.spc.noaa.gov/products/outlook/day\(n)otlk_cat.nolyr.geojson"
                         : "https://www.spc.noaa.gov/products/exper/day4-8/day\(n)prob.nolyr.geojson"
        let feats = try await Net.geo(url).objs("features")
        // each outlook runs 12Z to 12Z, so the day it covers is the day before it expires
        var cal = Calendar(identifier: .gregorian); cal.timeZone = central
        let date = feats.lazy.compactMap { $0.o("properties").flatMap { parseISO($0.s("EXPIRE_ISO")) } }.first.flatMap { cal.date(byAdding: .day, value: -1, to: $0) }
            ?? cal.date(byAdding: .day, value: n - 1, to: Date()) ?? Date()
        var level = 0
        for f in feats {
            let label = (f.o("properties")?.s("LABEL") ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            let lvl = n <= 3 ? (levels.firstIndex(of: label) ?? 0) : (Double(label).map { $0 >= 0.29 ? 4 : $0 >= 0.14 ? 3 : 0 } ?? 0)
            if lvl > level && Geo.contains(f.o("geometry"), lon: lon, lat: lat) { level = lvl }
        }
        return RiskDay(day: n, date: date, level: level)
    }

    /// Saves today's levels for the place and fills in [RiskDay.was] where a day's risk changed.
    private static func remember(_ key: String, _ days: [RiskDay]) -> [RiskDay] {
        let d = Prefs.shared.d
        var all = (d.dictionary(forKey: "riskMemory") as? [String: [String: [String: Double]]]) ?? [:]
        var mem = all[key] ?? [:]
        let today = dayKey(Date())
        mem = mem.filter { $0.key >= today }
        let now = Date().timeIntervalSince1970
        let out = days.map { day -> RiskDay in
            let k = dayKey(day.date)
            guard var e = mem[k] else { mem[k] = ["l": Double(day.level), "at": now]; return day }
            if Int(e["l"] ?? -1) != day.level { e["p"] = e["l"]; e["l"] = Double(day.level); e["at"] = now }
            mem[k] = e
            if let p = e["p"], now - (e["at"] ?? 0) < 36 * 3600 { var x = day; x.was = Int(p); return x }
            return day
        }
        all[key] = mem
        if all.count > 12 { for k in all.keys.filter({ $0 != key }).prefix(all.count - 12) { all[k] = nil } }
        d.set(all, forKey: "riskMemory")
        return out
    }
}

// MARK: - Outdoor checks

/// A plain yes / maybe / no for something outside. tone: 1 good, 0 so-so, -1 not today.
struct OutdoorCheck: Identifiable { let kind, title, verdict, detail: String; let tone: Int; var id: String { kind } }

/// Mowing, burning, plants and pets, lightning and the sunset, from the forecast already on the phone.
enum Outdoor {
    static func checks(_ f: Forecast, _ alerts: [WxAlert], bolt: Lightning.Status?, lightningChecked: Bool) -> [OutdoorCheck] {
        var out: [OutdoorCheck] = []
        if let b = bolt, Date().timeIntervalSince(b.checked) <= 600 { out.append(lightning(f, b)) }
        else if lightningChecked { out.append(OutdoorCheck(kind: "lightning", title: "Lightning", verdict: "Data unavailable", detail: "Couldn't verify nearby lightning.", tone: 0)) }
        out.append(mow(f))
        out.append(fire(f, alerts))
        if let g = garden(f) { out.append(g) }
        if let s = sunset(f) { out.append(s) }
        return out
    }

    private static func fahrenheit(_ f: Forecast, _ v: Double) -> Double { f.units == .us ? v : v * 9 / 5 + 32 }
    private static func inches(_ f: Forecast, _ v: Double) -> Double { f.units == .us ? v : v / 25.4 }
    private static func mph(_ f: Forecast, _ v: Double) -> Double { f.units == .us ? v : v / 1.609 }
    private static func rain(_ f: Forecast, _ inch: Double) -> String { f.units == .us ? String(format: "%.2f in", inch) : "\(Int((inch * 25.4).rounded())) mm" }

    private static func lightning(_ f: Forecast, _ st: Lightning.Status) -> OutdoorCheck {
        if st.near, let s = st.nearest {
            return OutdoorCheck(kind: "lightning", title: "Lightning", verdict: "\(Lightning.milesText(s.miles)) \(s.from), go inside",
                                detail: "Lightning struck nearby in the last 15 minutes. It's all clear 30 minutes after the last strike within 10 miles.", tone: -1)
        }
        if st.waiting(), let at = st.clearAt {
            let left = Int(at.timeIntervalSinceNow / 60) + 1
            return OutdoorCheck(kind: "lightning", title: "Lightning", verdict: "Wait \(left) more min",
                                detail: "Lightning was within 10 miles. All clear at \(wpClock(at, f.zone)) if there are no more strikes.", tone: 0)
        }
        if let s = st.nearest {
            return OutdoorCheck(kind: "lightning", title: "Lightning", verdict: "\(Int(s.miles.rounded())) mi \(s.from)", detail: "Not close yet. If you can hear thunder, head inside.", tone: 0)
        }
        return OutdoorCheck(kind: "lightning", title: "Lightning", verdict: "None nearby", detail: "No strikes within 30 miles in the last 15 minutes.", tone: 1)
    }

    private static func mow(_ f: Forecast) -> OutdoorCheck {
        let c = f.current
        var cal = Calendar(identifier: .gregorian); cal.timeZone = f.zone
        let month = cal.component(.month, from: c.time)
        let wet = inches(f, f.pastRain12)
        let rainAt = f.hours.prefix(4).first { $0.pop >= 50 || inches(f, $0.precip) >= 0.02 }
        let t = fahrenheit(f, c.temp)
        let r: (String, String, Int)
        if [12, 1, 2].contains(month) { r = ("Off season", "Most lawns are dormant now. A dry afternoon is still good for leaves and cleanup.", 0) }
        else if wet >= 0.10 { r = ("Grass is wet", "\(rain(f, wet)) of rain in the last 12 hours. Give it some sun first.", -1) }
        else if let ra = rainAt { r = ("Rain on the way", "Rain is likely by \(wpClock(ra.time, f.zone, "h a")). Mow now or wait it out.", -1) }
        else if !c.isDay { r = ("After sunrise", "It's dark out. Tomorrow's forecast has the details.", 0) }
        else if t >= 95 { r = ("Too hot right now", "It's \(Int(t.rounded()))°F. Mow early in the morning or after 6 PM.", 0) }
        else if t < 40 { r = ("Too cold to bother", "Grass barely grows below 40°F.", 0) }
        else { r = ("Good to mow", "Dry ground and no rain in the next few hours.", 1) }
        return OutdoorCheck(kind: "mow", title: "Mowing", verdict: r.0, detail: r.1, tone: r.2)
    }

    private static func fire(_ f: Forecast, _ alerts: [WxAlert]) -> OutdoorCheck {
        if alerts.contains(where: { $0.event == "Red Flag Warning" }) {
            return OutdoorCheck(kind: "fire", title: "Burning", verdict: "Red Flag Warning", detail: "Don't burn today. Fire can spread fast. From the National Weather Service.", tone: -1)
        }
        if alerts.contains(where: { $0.event == "Fire Weather Watch" }) {
            return OutdoorCheck(kind: "fire", title: "Burning", verdict: "Fire Weather Watch", detail: "Dangerous fire weather is possible. Hold off on burning.", tone: -1)
        }
        let next = Array(f.hours.prefix(12))
        let day = next.filter(\.isDay).isEmpty ? next : next.filter(\.isDay)
        let rh = day.map(\.humidity).filter { !$0.isNaN }.min() ?? f.current.humidity
        let gust = mph(f, day.map { max($0.gust, $0.wind) }.max() ?? f.current.gust)
        let wet = inches(f, f.pastRain12) >= 0.25
        let numbers = "Humidity down to \(Int(rh.rounded()))%, gusts to \(Int(gust.rounded())) mph."
        if rh < 20 && gust >= 25 { return OutdoorCheck(kind: "fire", title: "Burning", verdict: "Very high fire danger", detail: "\(numbers) Don't burn.", tone: -1) }
        if rh < 25 && gust >= 18 { return OutdoorCheck(kind: "fire", title: "Burning", verdict: "High fire danger", detail: "\(numbers) Fires can get away from you.", tone: -1) }
        if rh < 35 && gust >= 12 { return OutdoorCheck(kind: "fire", title: "Burning", verdict: "Elevated", detail: "\(numbers) Be careful, and check for burn bans.", tone: 0) }
        return OutdoorCheck(kind: "fire", title: "Burning", verdict: "Low fire danger", detail: (wet ? "Recent rain. " : "") + "\(numbers) Check for burn bans first.", tone: 1)
    }

    private static func garden(_ f: Forecast) -> OutdoorCheck? {
        let next = f.hours.prefix(18).filter { !$0.temp.isNaN }
        guard let lo = next.min(by: { $0.temp < $1.temp }), let hi = next.max(by: { $0.temp < $1.temp }) else { return nil }
        let at = wpClock(lo.time, f.zone, "h a"), t = "Plants and pets", l = Int(lo.temp.rounded())
        if fahrenheit(f, lo.temp) <= 28 { return OutdoorCheck(kind: "garden", title: t, verdict: "Hard freeze", detail: "Down to \(l)° around \(at). Cover plants, bring pets in, drip faucets.", tone: -1) }
        if fahrenheit(f, lo.temp) <= 33 { return OutdoorCheck(kind: "garden", title: t, verdict: "Freeze", detail: "Down to \(l)° around \(at). Cover plants and bring pets in.", tone: -1) }
        if fahrenheit(f, lo.temp) <= 37 { return OutdoorCheck(kind: "garden", title: t, verdict: "Frost possible", detail: "Down to \(l)° around \(at). Cover tender plants.", tone: 0) }
        if fahrenheit(f, hi.temp) >= 90 { return OutdoorCheck(kind: "garden", title: t, verdict: "Hot pavement", detail: "Up to \(Int(hi.temp.rounded()))°. Walk pets early or late and leave out water.", tone: 0) }
        return OutdoorCheck(kind: "garden", title: t, verdict: "No frost or heat worries", detail: "Low \(l)°, high \(Int(hi.temp.rounded()))° over the next 18 hours.", tone: 1)
    }

    private static func sunset(_ f: Forecast) -> OutdoorCheck? {
        let now = Date()
        guard let d = f.days.first(where: { $0.sunset > now.addingTimeInterval(-1200) }) else { return nil }
        let tomorrow = f.days.first?.time != d.time
        let title = (tomorrow ? "Sunset tomorrow " : "Sunset ") + wpClock(d.sunset, f.zone)
        guard let h = f.hours.min(by: { abs($0.time.timeIntervalSince(d.sunset)) < abs($1.time.timeIntervalSince(d.sunset)) }),
              abs(h.time.timeIntervalSince(d.sunset)) < 7200, !h.cloudLow.isNaN else {
            return OutdoorCheck(kind: "sunset", title: title, verdict: "Sunset", detail: "Cloud forecast isn't available.", tone: 0)
        }
        let low = h.cloudLow, upper = max(h.cloudMid.isNaN ? 0 : h.cloudMid, h.cloudHigh.isNaN ? 0 : h.cloudHigh)
        let r: (String, String, Int)
        if h.pop >= 50 || low >= 70 { r = ("Probably blocked", "Low clouds or rain will likely hide it.", -1) }
        else if (25...85).contains(upper) && low < 40 { r = ("Could be colorful", "High clouds to catch the light and a clear horizon.", 1) }
        else if upper > 85 { r = ("Dull", "A thick cloud deck overhead.", 0) }
        else if upper < 15 && low < 20 { r = ("Clear", "Clear sky, a clean glow without much color.", 0) }
        else { r = ("Fair", "Some clouds around. Worth a look.", 0) }
        return OutdoorCheck(kind: "sunset", title: title, verdict: r.0, detail: r.1, tone: r.2)
    }
}

// MARK: - Next-hour rain (nowcast)

/// Minute-by-minute rain for the next hour, from radar. Reads the Iowa State NEXRAD composite around the place, works
/// out how the rain moved over the last 15 minutes, and slides the newest scan forward along that path.
enum Nowcast {
    struct Minute { let at: Date; let rate: Double }
    struct Result { let validAt: Date; let minutes: [Minute]; let kmh: Double; let towards: String?; let made: Date; let echoesNear: Bool }
    struct Words { let headline, detail: String; let wet: Bool }
    struct NowcastError: LocalizedError { let message: String; var errorDescription: String? { message } }

    private static let z = 7, span = 3, g = 3 * 128
    private static let none: Float = -99
    private static let wetRate = 0.1   // mm/h
    private static let iem = "https://mesonet.agron.iastate.edu"
    private static var cache: [String: Result] = [:]

    static func supports(_ lat: Double, _ lon: Double) -> Bool { (20.0...52.0).contains(lat) && (-128.0...(-64.0)).contains(lon) }
    private static func scanIsCurrent(_ t: Date, _ now: Date = Date()) -> Bool { (-120.0...1200.0).contains(now.timeIntervalSince(t)) }

    // The n0q palette: index i is i * 0.5 - 32.5 dBZ. Radar tiles use these exact colors.
    private static let dbzOf: [Int: Float] = {
        var m: [Int: Float] = [:]
        let hex = Array(palette.utf8)
        func v(_ i: Int) -> Int { let c = hex[i]; return Int(c >= 65 ? c - 55 : c - 48) }
        let n = hex.count / 6
        for i in 0..<n {
            let b = i * 6
            let rgb = (v(b) * 16 + v(b + 1)) << 16 | (v(b + 2) * 16 + v(b + 3)) << 8 | (v(b + 4) * 16 + v(b + 5))
            if m[rgb] == nil { m[rgb] = Float(i) * 0.5 - 32.5 }
        }
        return m
    }()

    /// dBZ on a G x G grid of ~2 km cells (the stronger of each 2 x 2 block of tile pixels).
    private static func grid(_ layer: String, _ tx0: Int, _ ty0: Int, _ slot: Int) async throws -> [Float] {
        let tiles: [(Int, Data?)] = try await withThrowingTaskGroup(of: (Int, Data?).self) { grp in
            for k in 0..<(span * span) {
                grp.addTask {
                    let url = "\(iem)/cache/tile.py/1.0.0/\(layer)/\(z)/\(tx0 + k % span)/\(ty0 + k / span).png?t=\(slot)"
                    do { return (k, try await Net.data(url, accept: "image/png")) }
                    catch let e as Net.HTTPError where e.code == 404 { return (k, nil) }
                }
            }
            var out: [(Int, Data?)] = []
            for try await t in grp { out.append(t) }
            return out
        }
        var out = [Float](repeating: none, count: g * g)
        for (k, data) in tiles {
            guard let data, let px = Pixels(data), px.width == 256, px.height == 256 else { throw NowcastError(message: "Some radar tiles did not load") }
            let ox = (k % span) * 128, oy = (k / span) * 128
            for y in 0..<256 { for x in 0..<256 where px.alpha(x, y) >= 128 {
                guard let d = dbzOf[px.rgb(x, y)] else { continue }
                let i = (oy + y / 2) * g + ox + x / 2
                if d > out[i] { out[i] = d }
            } }
        }
        return out
    }

    private static func rate(_ dbz: Float) -> Double { dbz < 18 ? 0 : pow(pow(10, Double(dbz) / 10) / 200, 1 / 1.6) }
    private static let dirs = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]

    static func get(_ lat: Double, _ lon: Double, maxAge: TimeInterval = 240) async throws -> Result {
        guard supports(lat, lon) else { throw NowcastError(message: "No composite radar coverage") }
        let key = String(format: "%.2f,%.2f", lat, lon)
        if let c = cache[key], Date().timeIntervalSince(c.made) < maxAge, scanIsCurrent(c.validAt) { return c }
        let meta = try await Net.obj("\(iem)/data/gis/images/4326/USCOMP/n0q_0.json").o("meta")
        guard let valid = parseISO(meta?.s("valid") ?? "") else { throw NowcastError(message: "Radar scan time unavailable") }
        guard scanIsCurrent(valid) else { throw NowcastError(message: "Latest radar scan is too old") }
        let slot = Int(valid.timeIntervalSince1970 / 60)

        let world = 256.0 * Double(1 << z)
        let px = (lon + 180) / 360 * world
        let latR = lat * .pi / 180
        let py = (1 - log(tan(latR) + 1 / cos(latR)) / .pi) / 2 * world
        let tx0 = Int(floor(px / 256)) - span / 2, ty0 = Int(floor(py / 256)) - span / 2
        let cx = (px - Double(tx0) * 256) / 2, cy = (py - Double(ty0) * 256) / 2
        let cellKm = 2 * 156.543034 * cos(latR) / Double(1 << z)

        async let a = grid("nexrad-n0q", tx0, ty0, slot)
        async let b = grid("nexrad-n0q-m15m", tx0, ty0, slot)
        let (now0, old) = try await (a, b)

        // How far the rain moved in 15 minutes: the shift that best lines the older scan up with the newer one.
        let reach = Int(200 / cellKm), icx = Int(cx), icy = Int(cy)
        var idx: [Int] = []
        for y in max(0, icy - reach)..<min(g, icy + reach) { for x in max(0, icx - reach)..<min(g, icx + reach) where now0[y * g + x] >= 20 { idx.append(y * g + x) } }
        var bestDx = 0, bestDy = 0
        if idx.count >= 25 {
            let step = max(1, idx.count / 6000), lim = 14
            var best = Double.greatestFiniteMagnitude
            for dy in -lim...lim { for dx in -lim...lim {
                var sum = 0.0, n = 0, k = 0
                while k < idx.count {
                    let i = idx[k], x = i % g - dx, y = i / g - dy
                    let bv = (0..<g).contains(x) && (0..<g).contains(y) ? old[y * g + x] : none
                    sum += Double(abs(now0[i] - max(bv, 5))); n += 1; k += step
                }
                let cost = sum / Double(n) + 0.02 * sqrt(Double(dx * dx + dy * dy))
                if cost < best { best = cost; bestDx = dx; bestDy = dy }
            } }
        }
        let vx = Double(bestDx) / 15, vy = Double(bestDy) / 15
        let kmh = sqrt(vx * vx + vy * vy) * cellKm * 60
        let towards = kmh < 5 ? nil : dirs[Int(((atan2(vx, -vy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) / 45).rounded()) % 8]

        let now = Date()
        guard scanIsCurrent(valid, now) else { throw NowcastError(message: "Latest radar scan is too old") }
        let lag = max(0, now.timeIntervalSince(valid)) / 60
        var minutes: [Minute] = []
        for m in 0...60 {
            let e = lag + Double(m), sx = cx - vx * e, sy = cy - vy * e
            var sum = 0.0, n = 0
            for oy in -1...1 { for ox in -1...1 {
                let x = Int((sx + Double(ox)).rounded()), y = Int((sy + Double(oy)).rounded())
                if (0..<g).contains(x) && (0..<g).contains(y) { sum += rate(now0[y * g + x]); n += 1 }
            } }
            guard n == 9 else { throw NowcastError(message: "Radar coverage does not reach the forecast area") }
            minutes.append(Minute(at: now.addingTimeInterval(Double(m) * 60), rate: sum / 9))
        }
        let near = Int(60 / cellKm)
        var echoes = false
        outer: for y in max(0, icy - near)..<min(g, icy + near) { for x in max(0, icx - near)..<min(g, icx + near) where now0[y * g + x] >= 20 { echoes = true; break outer } }
        let r = Result(validAt: valid, minutes: minutes, kmh: kmh, towards: towards, made: now, echoesNear: echoes)
        cache[key] = r
        if cache.count > 12, let k = cache.keys.first(where: { $0 != key }) { cache[k] = nil }
        return r
    }

    static func intensity(_ rate: Double) -> String { rate < 2.5 ? "light" : rate < 7.6 ? "moderate" : "heavy" }

    /// "Rain starts around 3:12" and "Light, about 20 min." Snow when it's cold enough.
    static func words(_ r: Result, snow: Bool, zone: TimeZone = .current) -> Words {
        let hm = { (d: Date) in wpClock(d, zone, "h:mm") }
        let what = snow ? "Snow" : "Rain"
        let m = r.minutes, wet = m.map { $0.rate >= wetRate }
        func stopAfter(_ from: Int) -> Int? { (from..<m.count).first { i in i + 4 < m.count && (i..<min(m.count, i + 5)).allSatisfy { !wet[$0] } } }
        func peak(_ a: Int, _ b: Int) -> String { intensity(m[a..<b].map(\.rate).max() ?? 0) }
        if wet[0] {
            if let stop = stopAfter(0) { return Words(headline: "\(what) ending around \(hm(m[stop].at))", detail: "\(peak(0, stop).capitalized) \(what.lowercased()) now.", wet: true) }
            return Words(headline: "\(what) for the next hour", detail: "\(peak(0, m.count).capitalized) at times, past \(hm(m[m.count - 1].at)).", wet: true)
        }
        if let s = wet.firstIndex(of: true) {
            let stop = stopAfter(s)
            let how = peak(s, stop ?? m.count).capitalized
            let len = stop.map { "about \(max(5, Int((Double($0 - s) / 5).rounded()) * 5)) min." } ?? "lasting past \(hm(m[m.count - 1].at))."
            return Words(headline: "\(what) starts around \(hm(m[s].at))", detail: "\(how), \(len)", wet: true)
        }
        return Words(headline: "No \(what.lowercased()) expected in the next hour",
                     detail: r.echoesNear ? "Nearby echoes are projected to stay away." : "Radar shows no nearby precipitation.", wet: false)
    }

    /// "Leave in the next 15 min to stay dry" or "Wait about 20 min" when the timing really matters.
    static func tip(_ r: Result) -> String? {
        let m = r.minutes; guard m.count >= 15 else { return nil }
        let wet = m.map { $0.rate >= wetRate }
        func mins(_ i: Int) -> Int { max(0, Int(m[i].at.timeIntervalSinceNow / 60)) }
        if wet[0] {
            guard let dry = m.indices.first(where: { i in i + 9 < m.count && (i..<(i + 10)).allSatisfy { !wet[$0] } }) else { return nil }
            let n = mins(dry); return (5...45).contains(n) ? "Heading out? Wait about \(n) min and miss most of it." : nil
        }
        guard let s = wet.firstIndex(of: true) else { return nil }
        let n = mins(s); return (10...60).contains(n) ? "Heading out? Leave in the next \(n - 5) min to stay dry." : nil
    }

    private static let palette =
        "00000085718F85728F86738D87758B87768B887789897987897A878A7B858B7D848B7E848C7F828D81808D82808E837E8F847C8F857C90877B918879" +
        "918979928B77938D759691539894579B975B9D9A60A09D64A3A068A5A36DA8A671AAA976ADAC7AB0AF7EB2B283B7B88CBABB90BDBE94BFC199C2C49D" +
        "C4C7A2C7CAA6CACDAACCD0AFD2D4B4CFD2B4C9CCB4C6C9B4C3C7B4C0C4B4BDC1B4B9BEB4B6BBB4B3B9B4B0B6B4ADB3B4AAB0B4A4ABB4A0A8B49DA5B4" +
        "9AA2B497A0B4949DB4919AB4949BB59098B48C95B38892B2808CB07C89AF7886AE7483AC7080AB6C7DAA6779A96376A85F73A75B70A6576DA44F67A2" +
        "4B64A14761A0435E9F415B9E4361A24568A6486FAA4A76AE4D7DB24F84B6518BBB5699C3599FC75BA6CB5EADCF60B4D462BBD865C2DC67C9E06AD0E4" +
        "6FD6E868D6D759D6B352D6A24BD69043D67E3CD66D35D65B11D51811D11710CD1710C81610C4160FBC150FB7140EB3140EAF130EAB130DA6120DA212" +
        "0D9E110C99110C95100C91100B880F0B840E0A800E0A7C0D0A770D09730C096F0C096B0B08660B08620A095E09327308467D085B88076F9207849D06" +
        "98A806ADB205C1BD05D6C704EAD204FFE200FFD800FFD300FFCE00FFC900FFC400FFC000FFBB00FFB600FFB100FFAC00FFA700FFA200FF9900FF9400" +
        "FF8F00FF8A00FF8500FF8000FF0000F80000F10000EA0000E30000D50000CD0000C60000BF0000B80000B10000AA0000A300009B00009400008D0000" +
        "7F0000780000710000FFFFFFFFF5FFFFEAFFFFDFFFFFD4FFFFC9FFFFBEFFFFB3FFFF9DFFFF92FFFF75FFFC6BFDF960FAF656F7F34BF4F040F1ED36EF" +
        "EA2BECE720E9E10BE3B200FFAC00FCA400F79B00F49300EF8800EA8300E87900E27200DD6900DB05ECF005EBF005EAF005DDE005DCE005DBE005CDD0" +
        "05CCD004BDC004BCC004BBC004AEB004ADB0049EA0049DA0049CA0038E90038D90038C90037E80037D80036F70036E70036D70025F60025E60024F50" +
        "024E50024D50023F40023E40023D40013030012F30012020011F20011E203A67B53A66B53A65B53A64B53A63B53A62B5"
}

// MARK: - Shelter mode

/// What to do when a tornado (or extreme wind) warning covers you. Kept on the phone so it works with no signal.
enum Shelter {
    static func triggers(_ a: WxAlert) -> Bool {
        a.kind == .warning && (a.event.hasPrefix("Tornado Warning") || a.event.hasPrefix("Tornado Emergency") || a.event.hasPrefix("Extreme Wind Warning"))
    }
    /// Where this household goes, in its own words ("Hall closet downstairs").
    static var spot: String {
        get { Prefs.shared.d.string(forKey: "shelterSpot") ?? "" }
        set { Prefs.shared.d.set(String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)), forKey: "shelterSpot") }
    }
    /// A warning the user already closed shelter mode for doesn't open it again by itself.
    static func dismissed(_ id: String) -> Bool { (Prefs.shared.d.stringArray(forKey: "shelterClosed") ?? []).contains(id) }
    static func dismiss(_ id: String) {
        let list = (Prefs.shared.d.stringArray(forKey: "shelterClosed") ?? []).suffix(30) + [id]
        Prefs.shared.d.set(Array(list), forKey: "shelterClosed")
    }
}

// MARK: - Account sync

/// Settings and saved places shared with weatherpower.app/account, the same keys the web page and Android write.
/// Settings: userProfiles/{uid}; the newest change wins, and if both changed since the last sync the phone wins.
/// Places: users/{uid}/savedLocations/{id}, ids from the spot rounded to 0.01°, so the same town is the same entry everywhere.
@MainActor enum AccountSync {
    private static let maxPlaces = 20
    private static var running = false
    private static var again = false
    private static var d: UserDefaults { Prefs.shared.d }

    /// Call after any shared setting changes on the phone.
    static func changed() { Task { await sync() } }

    private static func local() -> JSON {
        let p = Prefs.shared
        return ["tempUnit": p.units == .metric ? "C" : "F",
                "radarWarnings": p.flag("radarWarnings"),
                "radarLightning": p.flag("radarLightning", false),
                "radarOpacity": (p.radarOpacity * 100).rounded() / 100,
                "lightDark": ThemeChoice.shared.mode,
                "holidayTheme": ThemeChoice.shared.holiday]
    }
    private static func fingerprint(_ j: JSON) -> String {
        (try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static func apply(_ r: JSON) {
        let p = Prefs.shared
        if let u = r["tempUnit"] as? String, u == "C" || u == "F" {
            let units: Units = u == "C" ? .metric : .us
            if units != p.units { AppModel.shared.setUnits(units) }
        }
        if let v = r["radarWarnings"] as? Bool { p.setFlag("radarWarnings", v) }
        if let v = r["radarLightning"] as? Bool { p.setFlag("radarLightning", v) }
        if let v = (r["radarOpacity"] as? NSNumber)?.doubleValue, (0.2...1).contains(v) { p.radarOpacity = v }
        if let m = r["lightDark"] as? String, ["system", "light", "dark"].contains(m), m != ThemeChoice.shared.mode { ThemeChoice.shared.mode = m }
        if let h = r["holidayTheme"] as? Bool, h != ThemeChoice.shared.holiday { ThemeChoice.shared.holiday = h }
    }

    static func sync() async {
        guard let s = Account.shared.session else { return }
        if running { again = true; return }
        running = true
        defer { running = false; if again { again = false; Task { await sync() } } }
        if d.string(forKey: "syncedUid") != s.uid {
            for k in ["prefsSyncedPrint", "prefsSyncedAt", "placesSyncedIds", "placesEverSynced"] { d.removeObject(forKey: k) }
            d.set(s.uid, forKey: "syncedUid")
        }
        try? await syncSettings(s.uid)
        try? await syncPlaces(s.uid)
    }

    private static func syncSettings(_ uid: String) async throws {
        let remote = (try await Rtdb.get("userProfiles/\(uid)") as? JSON) ?? [:]
        let remoteAt = (remote["prefsUpdatedAt"] as? NSNumber)?.doubleValue ?? 0
        let syncedAt = d.double(forKey: "prefsSyncedAt")
        let syncedPrint = d.string(forKey: "prefsSyncedPrint")
        let mine = fingerprint(local())
        if let sp = syncedPrint, mine != sp { try await push(uid) }                       // changed here: send it up
        else if remoteAt > syncedAt { apply(remote); remember(remoteAt) }               // changed on the web: take it
        else if syncedPrint == nil && remoteAt == 0 { try await push(uid) }             // first sync, nothing online yet
        else if syncedPrint == nil { apply(remote); remember(remoteAt) }
    }
    private static func remember(_ at: Double) { d.set(at, forKey: "prefsSyncedAt"); d.set(fingerprint(local()), forKey: "prefsSyncedPrint") }

    private static func push(_ uid: String) async throws {
        var body = local()
        body["prefsUpdatedAt"] = [".sv": "timestamp"]
        body["prefsUpdatedBy"] = "ios"
        try await Rtdb.patch("userProfiles/\(uid)", body)
        // remember the server's time for this write, not the phone's clock
        let at = (try? await Rtdb.get("userProfiles/\(uid)/prefsUpdatedAt") as? NSNumber)?.doubleValue
        remember(at ?? Date().timeIntervalSince1970 * 1000)
    }

    static func idFor(_ lat: Double, _ lon: Double) -> String {
        "p" + String(Int((lat * 100).rounded())).replacingOccurrences(of: "-", with: "n") + "_" + String(Int((lon * 100).rounded())).replacingOccurrences(of: "-", with: "n")
    }

    private static func syncPlaces(_ uid: String) async throws {
        let path = "users/\(uid)/savedLocations"
        let remote = (try await Rtdb.get(path) as? JSON) ?? [:]
        let remoteIds = Set(remote.keys)
        let synced = Set(d.stringArray(forKey: "placesSyncedIds") ?? [])
        let model = AppModel.shared
        let localPlaces = model.places.filter { !$0.isGPS }
        let localById = Dictionary(localPlaces.map { (idFor($0.lat, $0.lon), $0) }, uniquingKeysWith: { a, _ in a })
        let first = synced.isEmpty && !d.bool(forKey: "placesEverSynced")
        let now = Date().timeIntervalSince1970 * 1000

        // removed on the phone since the last sync -> remove online
        for id in synced.subtracting(localById.keys) where remoteIds.contains(id) { try? await Rtdb.put("\(path)/\(id)", NSNull()) }
        // new on the phone -> add online
        var order = remoteIds.count
        for (id, pl) in localById where !remoteIds.contains(id) && (first || !synced.contains(id)) && order < maxPlaces {
            try? await Rtdb.put("\(path)/\(id)", ["name": String(pl.name.prefix(80)), "country": String(pl.region.prefix(60)), "lat": pl.lat, "lon": pl.lon,
                                                  "order": order, "createdAt": now, "updatedAt": now] as JSON)
            order += 1
        }
        // new online -> add on the phone; removed online -> remove from the phone
        let addHere: [Place] = remoteIds.filter { localById[$0] == nil && (first || !synced.contains($0)) }.sorted().compactMap { id in
            guard let o = remote[id] as? JSON else { return nil }
            let lat = o.d("lat"), lon = o.d("lon")
            guard !lat.isNaN, !lon.isNaN else { return nil }
            return Place(id: "ac-\(id)", name: o.s("name").isEmpty ? "Saved place" : o.s("name"), region: o.s("country"), lat: lat, lon: lon)
        }
        let dropHere = Set(localById.filter { synced.contains($0.key) && !remoteIds.contains($0.key) }.map(\.value.id))
        if !addHere.isEmpty || !dropHere.isEmpty { model.setPlacesFromSync(localPlaces.filter { !dropHere.contains($0.id) } + addHere) }
        d.set(Array(Set(model.places.filter { !$0.isGPS }.map { idFor($0.lat, $0.lon) })), forKey: "placesSyncedIds")
        d.set(true, forKey: "placesEverSynced")
    }
}

/// "A, B, C, D and 12 more" for a warning's county list, so a long list doesn't fill the screen or notification.
func areaShort(_ area: String, show: Int = 4) -> String {
    let parts = area.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if parts.count <= show { return parts.joined(separator: ", ") }
    return parts.prefix(show).joined(separator: ", ") + " and \(parts.count - show) more"
}

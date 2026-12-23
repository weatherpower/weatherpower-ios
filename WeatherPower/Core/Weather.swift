import Foundation
import CoreLocation

typealias JSON = [String: Any]

/// Small HTTP helper. The NWS requires a User-Agent.
enum Net {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "WeatherPower iOS (weatherpower.app)"]
        return URLSession(configuration: c)
    }()

    struct HTTPError: LocalizedError { let code: Int; let url: String; var errorDescription: String? { "HTTP \(code)" } }

    static func data(_ url: String, accept: String = "application/json") async throws -> Data {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var r = URLRequest(url: u); r.setValue(accept, forHTTPHeaderField: "Accept")
        let (d, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw HTTPError(code: code, url: url) }
        return d
    }
    static func text(_ url: String, accept: String = "application/json") async throws -> String { String(decoding: try await data(url, accept: accept), as: UTF8.self) }
    static func any(_ url: String, accept: String = "application/json") async throws -> Any { try JSONSerialization.jsonObject(with: try await data(url, accept: accept)) }
    static func obj(_ url: String, accept: String = "application/json") async throws -> JSON { (try await any(url, accept: accept) as? JSON) ?? [:] }
    static func geo(_ url: String) async throws -> JSON { try await obj(url, accept: "application/geo+json") }
}

extension Dictionary where Key == String, Value == Any {
    func s(_ k: String) -> String { (self[k] as? String) ?? (self[k].map { "\($0)" }.flatMap { $0 == "<null>" ? nil : $0 } ?? "") }
    func d(_ k: String, _ fb: Double = .nan) -> Double { (self[k] as? NSNumber)?.doubleValue ?? Double(s(k)) ?? fb }
    func i(_ k: String, _ fb: Int = 0) -> Int { (self[k] as? NSNumber)?.intValue ?? Int(s(k)) ?? fb }
    func b(_ k: String) -> Bool { (self[k] as? Bool) ?? ((self[k] as? NSNumber)?.boolValue ?? false) }
    func o(_ k: String) -> JSON? { self[k] as? JSON }
    func a(_ k: String) -> [Any] { (self[k] as? [Any]) ?? [] }
    func objs(_ k: String) -> [JSON] { a(k).compactMap { $0 as? JSON } }
    func nums(_ k: String) -> [Double] { a(k).map { ($0 as? NSNumber)?.doubleValue ?? .nan } }
}

func parseISO(_ s: String) -> Date? {
    var t = s
    if t.range(of: #"T\d\d:\d\dZ$"#, options: .regularExpression) != nil { t = String(t.dropLast()) + ":00Z" }
    let f = ISO8601DateFormatter()
    if let d = f.date(from: t) { return d }
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: t)
}

// MARK: - models

struct Place: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var region: String = ""
    var lat: Double
    var lon: Double
    var isGPS: Bool { id == Place.gpsID }
    var label: String { region.isEmpty ? name : "\(name), \(region)" }
    static let gpsID = "gps"
}

enum Units: String, Codable { case us, metric }

struct Current { let time: Date; let temp, feels, humidity, dew: Double; let isDay: Bool; let code: Int; let cloud, pressure, wind, windDir, gust, visibility, precip, uv: Double }
struct Hour: Identifiable {
    var id: Date { time }; let time: Date; let temp: Double; let pop: Int; let code: Int; let isDay: Bool; let wind, gust, precip: Double
    var humidity: Double = .nan, cloudLow: Double = .nan, cloudMid: Double = .nan, cloudHigh: Double = .nan
}
struct Day: Identifiable { var id: Date { time }; let time: Date; let code: Int; let hi, lo: Double; let pop: Int; let precip: Double; let sunrise, sunset: Date; let uv, gust: Double }
struct Forecast {
    let place: Place; let units: Units; let zone: TimeZone; let fetched: Date; let current: Current; let hours: [Hour]; let days: [Day]
    /// Rain in the last 12 hours (for "grass is wet"), and which service the forecast came from.
    var pastRain12: Double = 0
    var source: String = "Open-Meteo"
}

enum AlertKind { case warning, watch, advisory }

struct WxAlert: Identifiable, Hashable {
    let id: String; let event: String; let headline: String; let area: String; let severity: String
    let onset: Date; let ends: Date; let description: String; let instruction: String; let sender: String
    let kind: AlertKind; let threat: String?
    let polygon: [[CLLocationCoordinate2D]]?
    static func == (a: WxAlert, b: WxAlert) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct Outlook { let day1, day2, day3: Int }
struct Storm { let miles: Double; let from: String; let label: String; let moving: String; let mph: Double; let eta: Date?; let rotation: Bool; let hail: Bool }
struct Discussion { let office: String; let issued: Date; let text: String }

// MARK: - weather service

enum Weather {
    static let current = "temperature_2m,apparent_temperature,relative_humidity_2m,dew_point_2m,is_day,weather_code,cloud_cover,pressure_msl,wind_speed_10m,wind_direction_10m,wind_gusts_10m,visibility,precipitation,uv_index"
    static let hourly = "temperature_2m,precipitation_probability,precipitation,weather_code,is_day,wind_speed_10m,wind_gusts_10m,relative_humidity_2m,cloud_cover_low,cloud_cover_mid,cloud_cover_high"

    /// Open-Meteo first. If it fails or takes more than 12 seconds, OpenWeather fills in (same as Android 2.1.1).
    static func forecast(_ place: Place, units: Units) async throws -> Forecast {
        let om = Task { try await openMeteo(place, units: units) }
        let quick: Result<Forecast, Error>? = await withTaskGroup(of: Result<Forecast, Error>?.self) { g in
            g.addTask { await om.result }
            g.addTask { try? await Task.sleep(nanoseconds: 12_000_000_000); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
        if case .success(let f)? = quick { return f }
        if let backup = try? await OpenWeather.forecast(place, units: units) { om.cancel(); return backup }
        return try await om.value
    }
    static let daily = "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum,sunrise,sunset,uv_index_max,wind_gusts_10m_max"

    static func openMeteo(_ place: Place, units: Units) async throws -> Forecast {
        let u = units == .us ? "&temperature_unit=fahrenheit&wind_speed_unit=mph&precipitation_unit=inch" : "&wind_speed_unit=kmh"
        let j = try await Net.obj("https://api.open-meteo.com/v1/forecast?latitude=\(place.lat)&longitude=\(place.lon)&current=\(current)&hourly=\(hourly)&daily=\(daily)\(u)&timezone=auto&timeformat=unixtime&forecast_days=8&past_days=1")
        let zone = TimeZone(identifier: j.s("timezone")) ?? .current
        func t(_ v: Any?) -> Date { Date(timeIntervalSince1970: (v as? NSNumber)?.doubleValue ?? 0) }
        let c = j.o("current") ?? [:], h = j.o("hourly") ?? [:], d = j.o("daily") ?? [:]
        let now = Date()
        let ht = h.a("time")
        let temp = h.nums("temperature_2m"), pop = h.nums("precipitation_probability"), code = h.nums("weather_code"), isDay = h.nums("is_day"),
            wind = h.nums("wind_speed_10m"), gust = h.nums("wind_gusts_10m"), pr = h.nums("precipitation"),
            rh = h.nums("relative_humidity_2m"), cl = h.nums("cloud_cover_low"), cm = h.nums("cloud_cover_mid"), ch = h.nums("cloud_cover_high")
        func at(_ a: [Double], _ i: Int, _ fb: Double = .nan) -> Double { i < a.count && !a[i].isNaN ? a[i] : fb }
        let allHours = ht.indices.map { i in
            Hour(time: t(ht[i]), temp: at(temp, i), pop: Int(at(pop, i, 0)), code: Int(at(code, i, 0)), isDay: at(isDay, i, 1) > 0.5, wind: at(wind, i, 0), gust: at(gust, i, 0), precip: at(pr, i, 0),
                 humidity: at(rh, i), cloudLow: at(cl, i), cloudMid: at(cm, i), cloudHigh: at(ch, i))
        }
        // past_days=1 gives yesterday too: the last 12 hours feed "grass is wet", then only the forecast is kept
        let pastRain12 = allHours.filter { $0.time > now.addingTimeInterval(-12 * 3600) && $0.time <= now }.map(\.precip).reduce(0, +)
        let hours = allHours.filter { $0.time > now.addingTimeInterval(-3600) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: j.s("timezone")) ?? .current
        let today = cal.startOfDay(for: now)
        let dt = d.a("time"), rise = d.a("sunrise"), set = d.a("sunset")
        let dc = d.nums("weather_code"), hi = d.nums("temperature_2m_max"), lo = d.nums("temperature_2m_min"), dp = d.nums("precipitation_probability_max"),
            ds = d.nums("precipitation_sum"), uv = d.nums("uv_index_max"), dg = d.nums("wind_gusts_10m_max")
        let days = dt.indices.map { i in
            Day(time: t(dt[i]), code: Int(at(dc, i, 0)), hi: at(hi, i), lo: at(lo, i), pop: Int(at(dp, i, 0)), precip: at(ds, i, 0),
                sunrise: t(i < rise.count ? rise[i] : nil), sunset: t(i < set.count ? set[i] : nil), uv: at(uv, i, 0), gust: at(dg, i, 0))
        }.filter { $0.time >= today }
        let cur = Current(time: t(c["time"]), temp: c.d("temperature_2m"), feels: c.d("apparent_temperature"), humidity: c.d("relative_humidity_2m"), dew: c.d("dew_point_2m"),
                          isDay: c.i("is_day", 1) == 1, code: c.i("weather_code"), cloud: c.d("cloud_cover"), pressure: c.d("pressure_msl"), wind: c.d("wind_speed_10m"),
                          windDir: c.d("wind_direction_10m"), gust: c.d("wind_gusts_10m"), visibility: c.d("visibility"), precip: c.d("precipitation", 0), uv: c.d("uv_index", 0))
        var f = Forecast(place: place, units: units, zone: zone, fetched: now, current: cur, hours: hours, days: days)
        f.pastRain12 = pastRain12
        return f
    }

    static func search(_ query: String) async -> [Place] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        if q.range(of: #"^\d{5}$"#, options: .regularExpression) != nil {
            guard let z = try? await Net.obj("https://api.zippopotam.us/us/\(q)"), let p = z.objs("places").first else { return [] }
            return [Place(id: "zip-\(q)", name: p.s("place name"), region: p.s("state abbreviation"), lat: Double(p.s("latitude")) ?? 0, lon: Double(p.s("longitude")) ?? 0)]
        }
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        guard let j = try? await Net.obj("https://geocoding-api.open-meteo.com/v1/search?name=\(enc)&count=8&language=en") else { return [] }
        return j.objs("results").map { r in
            let region = [r.s("admin1"), r.s("country_code") == "US" ? "" : r.s("country")].filter { !$0.isEmpty }.joined(separator: ", ")
            return Place(id: "om-\(r.i("id"))", name: r.s("name"), region: region, lat: r.d("latitude"), lon: r.d("longitude"))
        }
    }

    static func placeName(_ lat: Double, _ lon: Double) async -> (String, String)? {
        guard let j = try? await Net.geo(String(format: "https://api.weather.gov/points/%.4f,%.4f", lat, lon)),
              let rel = j.o("properties")?.o("relativeLocation")?.o("properties") else { return nil }
        return (rel.s("city"), rel.s("state"))
    }

    // MARK: alerts
    static func kind(_ e: String) -> AlertKind {
        if e.range(of: #"\bwatch\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return .watch }
        if e.range(of: "warning|emergency|special weather statement", options: [.regularExpression, .caseInsensitive]) != nil { return .warning }
        return .advisory
    }

    static func threat(_ event: String, _ p: JSON?) -> String? {
        guard let p else { return nil }
        func first(_ k: String) -> String? { (p[k] as? [Any])?.first.map { "\($0)" }.flatMap { $0.isEmpty ? nil : $0 } }
        var parts: [String] = []
        switch first("tornadoDetection")?.uppercased() { case "RADAR INDICATED": parts.append("Radar-indicated rotation"); case "OBSERVED": parts.append("Tornado observed"); case "POSSIBLE": parts.append("Tornado possible"); default: break }
        if let g = first("maxWindGust"), let r = g.range(of: #"\d+"#, options: .regularExpression) { parts.append("\(g[r]) mph gusts") }
        if let h = first("maxHailSize").flatMap(Double.init), h > 0 { parts.append("\(String(format: "%g", h)) in. hail") }
        switch first("flashFloodDetection")?.uppercased() { case "RADAR INDICATED": parts.append("Radar-indicated flooding"); case "OBSERVED": parts.append("Flooding observed"); default: break }
        if let d = first("tornadoDamageThreat"), d.uppercased() != "NONE" { parts.insert(d.capitalized + " tornado threat", at: 0) }
        if parts.isEmpty { return nil }
        return parts.joined(separator: ", ")
    }

    static func rings(_ a: [Any]) -> [[CLLocationCoordinate2D]] {
        a.compactMap { ring in (ring as? [Any])?.compactMap { pt -> CLLocationCoordinate2D? in
            guard let c = pt as? [Any], c.count >= 2, let x = (c[0] as? NSNumber)?.doubleValue, let y = (c[1] as? NSNumber)?.doubleValue else { return nil }
            return CLLocationCoordinate2D(latitude: y, longitude: x)
        } }
    }

    static func parseAlert(_ f: JSON) -> WxAlert? {
        guard let p = f.o("properties") else { return nil }
        let event = p.s("event")
        var poly: [[CLLocationCoordinate2D]]? = nil
        if let g = f.o("geometry") {
            if g.s("type") == "Polygon" { poly = rings(g.a("coordinates")) }
            if g.s("type") == "MultiPolygon", let first = g.a("coordinates").first as? [Any] { poly = rings(first) }
        }
        let ends = parseISO(p.s("ends")) ?? parseISO(p.s("expires")) ?? .distantFuture
        return WxAlert(id: p.s("id"), event: event, headline: p.s("headline").isEmpty ? event : p.s("headline"), area: p.s("areaDesc"), severity: p.s("severity"),
                       onset: parseISO(p.s("onset")) ?? parseISO(p.s("effective")) ?? .distantPast, ends: ends, description: p.s("description"), instruction: p.s("instruction"),
                       sender: p.s("senderName").isEmpty ? "National Weather Service" : p.s("senderName"), kind: kind(event), threat: threat(event, p.o("parameters")), polygon: poly)
    }

    static func order(_ e: String) -> Int {
        for (i, p) in ["Tornado Emergency", "Tornado Warning", "Extreme Wind", "Severe Thunderstorm Warning", "Flash Flood Emergency", "Flash Flood Warning", "Tornado Watch", "Severe Thunderstorm Watch"].enumerated() where e.hasPrefix(p) { return i }
        return 10
    }

    static func alerts(_ lat: Double, _ lon: Double) async throws -> [WxAlert] {
        let j = try await Net.geo(String(format: "https://api.weather.gov/alerts/active?point=%.4f,%.4f", lat, lon))
        let now = Date()
        func rank(_ a: WxAlert) -> Int { a.kind == .warning ? 0 : a.kind == .watch ? 1 : 2 }
        return j.objs("features").compactMap(parseAlert).filter { $0.ends > now }.sorted { (rank($0), order($0.event)) < (rank($1), order($1.event)) }
    }

    static func mapWarnings() async throws -> [WxAlert] {
        let ev = ["Tornado Warning", "Severe Thunderstorm Warning", "Flash Flood Warning", "Special Marine Warning", "Snow Squall Warning", "Extreme Wind Warning"]
            .map { $0.replacingOccurrences(of: " ", with: "%20") }.joined(separator: ",")
        return try await Net.geo("https://api.weather.gov/alerts/active?status=actual&event=\(ev)").objs("features").compactMap(parseAlert).filter { $0.polygon != nil }
    }

    // MARK: SPC
    static let levels = ["NONE", "TSTM", "MRGL", "SLGT", "ENH", "MDT", "HIGH"]

    static func outlook(_ lat: Double, _ lon: Double) async -> Outlook? {
        guard lat > 24, lat < 50, lon > -125.5, lon < -66 else { return nil }
        async let a = spcDay(1, lat, lon); async let b = spcDay(2, lat, lon); async let c = spcDay(3, lat, lon)
        return Outlook(day1: await a, day2: await b, day3: await c)
    }

    static func spcDay(_ n: Int, _ lat: Double, _ lon: Double) async -> Int {
        guard let j = try? await Net.geo("https://www.spc.noaa.gov/products/outlook/day\(n)otlk_cat.nolyr.geojson") else { return 0 }
        var rank = 0
        for f in j.objs("features") {
            let lvl = levels.firstIndex(of: f.o("properties")?.s("LABEL").uppercased() ?? "") ?? 0
            guard lvl > rank, let g = f.o("geometry") else { continue }
            let polys: [[Any]] = g.s("type") == "Polygon" ? [g.a("coordinates")] : g.a("coordinates").compactMap { $0 as? [Any] }
            if polys.contains(where: { insidePolygon(lon, lat, rings($0)) }) { rank = lvl }
        }
        return rank
    }

    static func inside(_ x: Double, _ y: Double, _ ring: [CLLocationCoordinate2D]) -> Bool {
        var c = false; var j = ring.count - 1
        for i in ring.indices {
            let xi = ring[i].longitude, yi = ring[i].latitude, xj = ring[j].longitude, yj = ring[j].latitude
            if (yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi { c.toggle() }
            j = i
        }
        return c
    }
    static func insidePolygon(_ x: Double, _ y: Double, _ r: [[CLLocationCoordinate2D]]) -> Bool {
        guard let outer = r.first, inside(x, y, outer) else { return false }
        return !r.dropFirst().contains { inside(x, y, $0) }
    }

    // MARK: nearest storm
    static let words = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
    static func word(_ d: Double) -> String { words[Int((((d.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)) / 45).rounded()) % 8] }

    static func distanceBearing(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> (Double, Double) {
        let r = 3958.8, rad = Double.pi / 180
        let dLat = (lat2 - lat1) * rad, dLon = (lon2 - lon1) * rad
        let a = pow(sin(dLat / 2), 2) + cos(lat1 * rad) * cos(lat2 * rad) * pow(sin(dLon / 2), 2)
        let miles = 2 * r * asin(sqrt(a))
        let y = sin(dLon) * cos(lat2 * rad), x = cos(lat1 * rad) * sin(lat2 * rad) - sin(lat1 * rad) * cos(lat2 * rad) * cos(dLon)
        return (miles, (atan2(y, x) / rad + 360).truncatingRemainder(dividingBy: 360))
    }

    static func nearestStorm(_ lat: Double, _ lon: Double, maxMiles: Double = 120) async -> Storm? {
        guard lat > 24, lat < 50, lon > -125.5, lon < -66, let j = try? await Net.geo("https://mesonet.agron.iastate.edu/geojson/nexrad_attr.geojson") else { return nil }
        var best: Storm?
        for f in j.objs("features") {
            guard let p = f.o("properties"), let c = f.o("geometry")?.a("coordinates") as? [NSNumber], c.count >= 2 else { continue }
            let dbz = p.d("max_dbz", 0)
            if dbz < 40 { continue }
            let (miles, bearing) = distanceBearing(lat, lon, c[1].doubleValue, c[0].doubleValue)
            if miles > maxMiles || (best.map { miles >= $0.miles } ?? false) { continue }
            let mph = p.d("sknt", 0) * 1.15078
            let heading = (p.d("drct", 0) + 180).truncatingRemainder(dividingBy: 360)
            let back = (bearing + 180).truncatingRemainder(dividingBy: 360)
            let off = abs(((heading - back + 540).truncatingRemainder(dividingBy: 360)) - 180)
            var eta: Date?
            if mph >= 5 && off <= 40 {
                let along = miles * cos(off * .pi / 180), miss = miles * sin(off * .pi / 180)
                if miss < 12 { eta = Date().addingTimeInterval(along / mph * 3600) }
            }
            let hail = p.d("poh", 0) >= 50 || p.d("max_size", 0) >= 0.75
            let rot = !["", "NONE", "null"].contains(p.s("meso")) || !["", "NONE", "null"].contains(p.s("tvs"))
            let base = dbz >= 55 ? "Strong storm" : dbz >= 50 ? "Storm" : "Heavy rain"
            best = Storm(miles: miles, from: word(bearing), label: base + (rot ? " with rotation" : hail ? " with hail" : ""), moving: word(heading), mph: mph, eta: eta, rotation: rot, hail: hail)
        }
        return best
    }

    static func discussion(_ lat: Double, _ lon: Double) async -> Discussion? {
        guard let p = try? await Net.geo(String(format: "https://api.weather.gov/points/%.4f,%.4f", lat, lon)).o("properties") else { return nil }
        let cwa = p.s("cwa")
        guard let list = try? await Net.obj("https://api.weather.gov/products/types/AFD/locations/\(cwa)"), let first = list.objs("@graph").first,
              let prod = try? await Net.obj(first.s("@id")) else { return nil }
        var text = prod.s("productText")
        if let r = text.range(of: "Area Forecast Discussion") { text = String(text[r.lowerBound...]) }
        return Discussion(office: "NWS \(p.o("relativeLocation")?.o("properties")?.s("city") ?? cwa)", issued: parseISO(prod.s("issuanceTime")) ?? Date(), text: text)
    }
}

// MARK: - weather codes

enum WxCode {
    static func label(_ c: Int) -> String {
        switch c {
        case 0: return "Clear"; case 1: return "Mostly clear"; case 2: return "Partly cloudy"; case 3: return "Cloudy"
        case 45, 48: return "Fog"; case 51, 53, 55: return "Drizzle"; case 56, 57: return "Freezing drizzle"
        case 61: return "Light rain"; case 63: return "Rain"; case 65: return "Heavy rain"; case 66, 67: return "Freezing rain"
        case 71: return "Light snow"; case 73: return "Snow"; case 75: return "Heavy snow"; case 77: return "Snow grains"
        case 80, 81: return "Showers"; case 82: return "Heavy showers"; case 85, 86: return "Snow showers"
        case 95: return "Thunderstorms"; case 96, 99: return "Storms with hail"; default: return "—"
        }
    }
    static func symbol(_ c: Int, day: Bool) -> String {
        switch c {
        case 0: return day ? "sun.max" : "moon.stars"
        case 1, 2: return day ? "cloud.sun" : "cloud.moon"
        case 3: return "cloud"
        case 45, 48: return "cloud.fog"
        case 51...57: return "cloud.drizzle"
        case 61, 63, 80, 81: return "cloud.rain"
        case 65, 82: return "cloud.heavyrain"
        case 66, 67: return "cloud.sleet"
        case 71...77, 85, 86: return "cloud.snow"
        case 95...99: return "cloud.bolt.rain"
        default: return "cloud"
        }
    }
}

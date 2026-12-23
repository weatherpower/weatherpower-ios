import Foundation
import CoreLocation

// MARK: - Radar

enum RadarProduct: String, CaseIterable, Identifiable { case reflectivity, velocity, cc
    var id: String { rawValue }
    var short: String { self == .reflectivity ? "Reflectivity" : self == .velocity ? "Velocity" : "CC" }
}
enum RadarSource: String { case site, composite }

struct Tower: Identifiable, Hashable { let id: String; let name: String; let lat: Double; let lon: Double }
struct Frame: Hashable { let key: String; let template: String; let time: Date?; let maxZoom: Int }
struct Loop { let frames: [Frame]; var note: String? = nil; var angle: Double? = nil }

enum RadarService {
    static let iem = "https://mesonet.agron.iastate.edu"
    static let l3 = "https://weatherpower.app/wpcc-render/api/radar"
    static func tile(_ layer: String) -> String { "\(iem)/cache/tile.py/1.0.0/\(layer)/{z}/{x}/{y}.png" }

    static let dbz: [(Double, UInt32)] = [(5, 0x04E9E7), (10, 0x019FF4), (15, 0x0300F4), (20, 0x02FD02), (25, 0x01C501), (30, 0x008E00), (35, 0xFDF802), (40, 0xE5BC00),
                                         (45, 0xFD9500), (50, 0xFD0000), (55, 0xD40000), (60, 0xBC0000), (65, 0xF800FD), (70, 0x9854C6), (75, 0xFDFDFD)]
    static let vel: [(Double, UInt32)] = [(-64, 0x00FF9F), (-50, 0x00E030), (-36, 0x00B000), (-26, 0x008000), (-10, 0x4D6A4D), (-1, 0x787878), (1, 0x6A4D4D), (10, 0x800000),
                                         (26, 0xB00000), (36, 0xFF0000), (50, 0xFF7050), (64, 0xFFD0B0)]
    static let cc: [(Double, UInt32)] = [(0.2, 0x140A3C), (0.45, 0x2A2A9E), (0.6, 0x3C78D8), (0.7, 0x3CC8C8), (0.8, 0x5AD25A), (0.85, 0xE6E632), (0.9, 0xF0A028), (0.95, 0xE63C28),
                                        (0.97, 0xB41E50), (1.0, 0xDCB4DC), (1.05, 0xF0F0F0)]

    private static var towerCache: [Tower]?
    static func towers() async -> [Tower] {
        if let t = towerCache { return t }
        guard let j = try? await Net.geo("https://api.weather.gov/radar/stations?stationType=WSR-88D") else { return [] }
        let list = j.objs("features").compactMap { f -> Tower? in
            guard let p = f.o("properties"), let c = f.o("geometry")?.a("coordinates") as? [NSNumber], c.count >= 2 else { return nil }
            return Tower(id: p.s("id"), name: p.s("name").capitalized, lat: c[1].doubleValue, lon: c[0].doubleValue)
        }.filter { ["K", "P", "T"].contains($0.id.prefix(1)) }.sorted { $0.id < $1.id }
        towerCache = list
        return list
    }

    static func nearest(_ t: [Tower], _ lat: Double, _ lon: Double) -> Tower? {
        let k = cos(lat * .pi / 180)
        return t.min { pow(($0.lon - lon) * k, 2) + pow($0.lat - lat, 2) < pow(($1.lon - lon) * k, 2) + pow($1.lat - lat, 2) }
    }

    static let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmm"; f.timeZone = TimeZone(identifier: "UTC"); return f }()
    static let iso: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"; f.timeZone = TimeZone(identifier: "UTC"); return f }()

    /// The real elevation of each Level III tilt (0.5 deg, then whatever this radar's scan uses), cached per radar.
    private static var angles: [String: [Double]] = [:]
    static func tiltAngles(_ site: String) async -> [Double] {
        let sid = site.count == 4 && site.hasPrefix("K") ? String(site.dropFirst()) : site
        if let a = angles[sid] { return a }
        var list = [0.5]
        for n in 1...3 { list.append((try? await Net.obj("\(l3)/latest?site=\(sid)&product=N\(n)B"))?.d("elevation") ?? .nan) }
        if !list.dropFirst().contains(where: \.isNaN) { angles[sid] = list }
        return list
    }

    /// Iowa State loops only the lowest reflectivity and velocity; higher tilts and CC are the newest scan from the render service.
    static func site(_ site: String, _ product: RadarProduct, tilt: Int = 0) async throws -> Loop {
        let sid = site.count == 4 && site.hasPrefix("K") ? String(site.dropFirst()) : site
        if product == .cc || tilt > 0 {
            let letter = product == .cc ? "C" : product == .velocity ? "S" : "B"
            let info = try await Net.obj("\(l3)/latest?site=\(sid)&product=N\(min(max(tilt, 0), 3))\(letter)")
            let age = info.d("age_min", 0), el = info.d("elevation")
            return Loop(frames: [Frame(key: info.s("key"), template: "\(l3)/tile/\(info.s("key"))/{z}/{x}/{y}.png", time: parseISO(info.s("valid")), maxZoom: 16)],
                        note: age > 20 ? "Newest scan is \(Int(age)) min old; the radar may be down." : nil, angle: el.isNaN ? nil : el)
        }
        let code = product == .velocity ? "N0S" : "N0B"
        let end = Date()
        let j = try? await Net.obj("\(iem)/json/radar.py?operation=list&radar=\(sid)&product=\(code)&start=\(iso.string(from: end.addingTimeInterval(-4500)))&end=\(iso.string(from: end))")
        let scans = (j?.objs("scans") ?? []).compactMap { parseISO($0.s("ts")) }.suffix(12)
        if scans.isEmpty {
            let t = Int(end.timeIntervalSince1970 / 120)
            return Loop(frames: [Frame(key: "\(sid)-\(code)-\(t)", template: tile("ridge::\(sid)-\(code)-0") + "?t=\(t)", time: nil, maxZoom: 16)], note: "Showing the latest image.")
        }
        return Loop(frames: scans.map { Frame(key: "\(sid)-\(code)-\($0.timeIntervalSince1970)", template: tile("ridge::\(sid)-\(code)-\(stamp.string(from: $0))"), time: $0, maxZoom: 16) })
    }

    static func composite() async -> Loop {
        var valid = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 300) * 300)
        if let j = try? await Net.obj("\(iem)/data/gis/images/4326/USCOMP/n0q_0.json"), let v = parseISO(j.o("meta")?.s("valid") ?? "") { valid = v }
        let slot = Int(valid.timeIntervalSince1970 / 60)
        return Loop(frames: [55, 50, 45, 40, 35, 30, 25, 20, 15, 10, 5, 0].map { m in
            let layer = m == 0 ? "nexrad-n0q" : String(format: "nexrad-n0q-m%02dm", m)
            return Frame(key: "n0q-\(slot)-\(m)", template: tile(layer) + "?t=\(slot)", time: valid.addingTimeInterval(Double(-m * 60)), maxZoom: 10)
        })
    }
}

// MARK: - Radar tools data (same sources as Radar 4.0)

enum ToolsService {
    static let models = "https://weatherpower.app/wpcc-render/api/models"
    static let mapbox = "" // left out of the public copy

    struct Model: Identifiable { let id: String; let name: String; let long: String; let source: String; let extent: [Double] }
    struct Field: Identifiable { let id: String; let name: String; let units: String; let kind: String; let models: [String]; let legend: [(Double, String)] }
    struct Run: Identifiable { let id: String; let label: String; let time: Date }

    static func catalog() async throws -> ([Model], [Field]) {
        let j = try await Net.obj("\(models)/catalog?v=20261101-rrfs-refs2")
        return (j.objs("models").map { Model(id: $0.s("key"), name: $0.s("name"), long: $0.s("long"), source: $0.s("source"), extent: $0.nums("extent")) },
                j.objs("fields").map { f in Field(id: f.s("key"), name: f.s("name"), units: f.s("units"), kind: f.s("kind"), models: f.a("models").compactMap { $0 as? String },
                                                  legend: f.objs("legend").map { ($0.d("v"), $0.s("c")) }) })
    }
    static let runFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyyMMddHH"; f.timeZone = TimeZone(identifier: "UTC"); return f }()
    static func runs(_ m: String) async throws -> [Run] {
        ((try await Net.any("\(models)/runs/\(m)")) as? [JSON] ?? []).compactMap { r in parseISO(r.s("run")).map { Run(id: runFmt.string(from: $0), label: r.s("label"), time: $0) } }
    }
    static func hours(_ m: String, _ run: String) async throws -> [Int] { ((try await Net.any("\(models)/hours/\(m)/\(run)")) as? [NSNumber] ?? []).map(\.intValue) }
    static func frame(_ m: String, _ run: String, _ field: String, _ h: Int) -> String { "\(models)/frame/\(m)/\(run)/\(field)/\(h).webp" }

    struct Area { let label: String; let color: String; let rings: [[CLLocationCoordinate2D]] }
    static func outlook(day: Int, kind: String) async throws -> [Area] {
        let k = (kind == "cat" || day <= 2) ? kind : "prob"
        let j = try await Net.geo("https://www.spc.noaa.gov/products/outlook/day\(day)otlk_\(k).nolyr.geojson")
        return j.objs("features").flatMap { f -> [Area] in
            guard let p = f.o("properties"), let g = f.o("geometry") else { return [] }
            let polys: [[Any]] = g.s("type") == "Polygon" ? [g.a("coordinates")] : g.a("coordinates").compactMap { $0 as? [Any] }
            let label = p.s("LABEL2").isEmpty ? p.s("LABEL") : p.s("LABEL2")
            return polys.map { Area(label: label, color: p.s("fill").isEmpty ? p.s("stroke") : p.s("fill"), rings: Weather.rings($0)) }
        }
    }

    struct Report: Identifiable { let id = UUID(); let type, time, mag, place, state: String; let lat, lon: Double; let comments: String }
    static func reports(yesterday: Bool) async throws -> [Report] {
        let csv = try await Net.text("https://www.spc.noaa.gov/climo/reports/\(yesterday ? "yesterday" : "today").csv", accept: "text/csv")
        var type = ""
        return csv.split(separator: "\n").compactMap { raw in
            let line = String(raw)
            if line.hasPrefix("Time,") { type = line.contains("F_Scale") ? "Tornado" : line.contains("Speed") ? "Wind" : "Hail"; return nil }
            var cols: [String] = [], cur = "", q = false
            for ch in line { if ch == "\"" { q.toggle() } else if ch == "," && !q { cols.append(cur); cur = "" } else { cur.append(ch) } }
            cols.append(cur)
            guard cols.count >= 7, let lat = Double(cols[5]), let lon = Double(cols[6]) else { return nil }
            return Report(type: type, time: cols[0], mag: cols[1], place: cols[2], state: cols[4], lat: lat, lon: lon, comments: cols.count > 7 ? cols[7] : "")
        }
    }

    struct WeWatch: Identifiable { let id, kind, title, summary: String; let rings: [[CLLocationCoordinate2D]]; let starts, expires: Date; let wind, hail, tornado: String }
    struct Chaser: Identifiable { let id, name, bio: String; let active: Bool; let coord: CLLocationCoordinate2D? }
    static let weWatchTypes = ["tornado": ("Tornado", "#ff5775"), "severe": ("Severe Thunderstorm", "#f2bd4b"), "flood": ("Flood", "#56c9a7"), "winter": ("Winter Weather", "#b2a0ef")]
    static func weWatch() async throws -> ([WeWatch], [Chaser], String) {
        let j = try await Net.obj("https://weatherpower.app/api/radar4.php?action=feed")
        let w = j.objs("watches").map { x in
            WeWatch(id: x.s("id"), kind: x.s("kind"), title: x.s("title"), summary: x.s("summary"), rings: Weather.rings(x.o("geometry")?.a("coordinates") ?? []),
                    starts: parseISO(x.s("startsAt")) ?? .distantPast, expires: parseISO(x.s("expiresAt")) ?? .distantPast, wind: x.s("windMph"), hail: x.s("hailIn"), tornado: x.s("tornado"))
        }
        let c = j.objs("chasers").map { x -> Chaser in
            let p = x.o("position")
            return Chaser(id: x.s("id"), name: x.s("name"), bio: x.s("bio"), active: x.b("active"), coord: p.map { CLLocationCoordinate2D(latitude: $0.d("lat"), longitude: $0.d("lng")) })
        }
        return (w, c, j.s("notice"))
    }

    struct Post: Identifiable { let id, uid, user: String; let verified: Bool; let role, text: String; let created: Date; let coord: CLLocationCoordinate2D?; let place: String; let likes: Set<String>; let pinned: Bool; let avatar: String }
    static func posts() async throws -> [Post] {
        guard let j = try await Rtdb.get("communityPosts", query: "orderBy=%22createdAt%22&limitToLast=60") as? JSON else { return [] }
        return j.compactMap { id, v -> Post? in
            guard let p = v as? JSON, !p.s("text").isEmpty, !p.b("hidden") else { return nil }
            let lat = p.d("lat"), lng = p.d("lng")
            return Post(id: id, uid: p.s("uid"), user: p.s("username").isEmpty ? "WeatherPower user" : p.s("username"), verified: p.b("verified"), role: p.s("role"), text: p.s("text"),
                        created: Date(timeIntervalSince1970: p.d("createdAt", 0) / 1000), coord: lat.isNaN ? nil : CLLocationCoordinate2D(latitude: lat, longitude: lng),
                        place: p.s("locationLabel"), likes: Set((p.o("likes") ?? [:]).keys), pinned: p.b("pinned"), avatar: Avatar.clean(p.s("avatar")))
        }.sorted { ($0.pinned ? 1 : 0, $0.created) > ($1.pinned ? 1 : 0, $1.created) }
    }
    static func post(_ text: String, at c: CLLocationCoordinate2D?) async throws {
        guard let s = await Account.shared.session else { throw Account.AuthError("Sign in to post.") }
        let profile = try? await Rtdb.get("communityProfiles/\(s.uid)") as? JSON
        var p: JSON = ["uid": s.uid, "username": String(((profile?.s("username")).flatMap { $0.isEmpty ? nil : $0 } ?? s.name).prefix(24)), "avatar": Avatar.clean(profile?.s("avatar")),
                       "text": String(text.prefix(500)), "createdAt": [".sv": "timestamp"], "admin": false, "owner": false, "verified": false, "role": ""]
        if let c { p["lat"] = (c.latitude * 1e5).rounded() / 1e5; p["lng"] = (c.longitude * 1e5).rounded() / 1e5; p["locationLabel"] = String(format: "Near %.2f, %.2f", c.latitude, c.longitude) }
        _ = try await Rtdb.push("communityPosts", p)
    }
    static func like(_ id: String, _ on: Bool) async throws {
        guard let s = await Account.shared.session else { return }
        try await Rtdb.put("communityPosts/\(id)/likes/\(s.uid)", on ? true : NSNull())
    }

    // Route weather and directions
    struct Step { let instruction: String; let coord: CLLocationCoordinate2D }
    struct Route { let coords: [CLLocationCoordinate2D]; let cum: [Double]; let distance: Double; let duration: Double; let steps: [Step] }
    struct Stop: Identifiable { var id: Double { along }; let coord: CLLocationCoordinate2D; let eta: Date; let along: Double; let temp: Double; let pop: Int; let code: Int; let gust: Double
        var risk: Int { code >= 95 ? 3 : ([65, 67, 75, 82, 86].contains(code) || gust >= 45) ? 2 : (pop >= 50 || (51...86).contains(code)) ? 1 : 0 }
    }

    static func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    static func directions(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async throws -> Route {
        let j = try await Net.obj("https://api.mapbox.com/directions/v5/mapbox/driving/\(from.longitude),\(from.latitude);\(to.longitude),\(to.latitude)?alternatives=false&geometries=geojson&overview=full&steps=true&language=en&access_token=\(mapbox)")
        guard let r = j.objs("routes").first else { throw Account.AuthError(j.s("message").isEmpty ? "No driving route found." : j.s("message")) }
        let coords = (r.o("geometry")?.a("coordinates") ?? []).compactMap { ($0 as? [NSNumber]).map { CLLocationCoordinate2D(latitude: $0[1].doubleValue, longitude: $0[0].doubleValue) } }
        var cum: [Double] = [], d = 0.0
        for (i, c) in coords.enumerated() { if i > 0 { d += meters(coords[i - 1], c) }; cum.append(d) }
        let steps = r.objs("legs").flatMap { $0.objs("steps") }.compactMap { s -> Step? in
            guard let m = s.o("maneuver"), let l = m.a("location") as? [NSNumber], l.count >= 2 else { return nil }
            return Step(instruction: m.s("instruction"), coord: CLLocationCoordinate2D(latitude: l[1].doubleValue, longitude: l[0].doubleValue))
        }
        return Route(coords: coords, cum: cum, distance: r.d("distance"), duration: r.d("duration"), steps: steps)
    }

    static func routeWeather(_ r: Route, depart: Date, units: Units) async throws -> [Stop] {
        let every = min(max(r.distance / 14, 16_000), 60_000)
        var picks = [0], next = every
        for (i, m) in r.cum.enumerated() where m >= next { picks.append(i); next += every }
        if picks.last != r.coords.count - 1 { picks.append(r.coords.count - 1) }
        let lat = picks.map { String(format: "%.4f", r.coords[$0].latitude) }.joined(separator: ","), lon = picks.map { String(format: "%.4f", r.coords[$0].longitude) }.joined(separator: ",")
        let u = units == .us ? "&temperature_unit=fahrenheit&wind_speed_unit=mph&precipitation_unit=inch" : ""
        let any = try await Net.any("https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&hourly=temperature_2m,precipitation_probability,weather_code,wind_gusts_10m&timeformat=unixtime&forecast_days=3\(u)")
        let arr = (any as? [JSON]) ?? [(any as? JSON) ?? [:]]
        return picks.enumerated().map { k, idx in
            let along = r.cum[idx]
            let eta = depart.addingTimeInterval(r.duration * along / max(r.distance, 1))
            let h = arr.indices.contains(k) ? (arr[k].o("hourly") ?? [:]) : [:]
            let times = h.nums("time")
            let best = times.indices.min { abs($0 - eta.timeIntervalSince1970) < abs($1 - eta.timeIntervalSince1970) ? true : false } ?? 0
            let bi = times.indices.min(by: { abs(times[$0] - eta.timeIntervalSince1970) < abs(times[$1] - eta.timeIntervalSince1970) }) ?? best
            func v(_ n: String) -> Double { let a = h.nums(n); return bi < a.count ? a[bi] : .nan }
            return Stop(coord: r.coords[idx], eta: eta, along: along, temp: v("temperature_2m"), pop: Int(v("precipitation_probability").isNaN ? 0 : v("precipitation_probability")),
                        code: Int(v("weather_code").isNaN ? 0 : v("weather_code")), gust: v("wind_gusts_10m"))
        }
    }

    static func geocode(_ q: String) async -> [Place] {
        guard q.count >= 3, let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let j = try? await Net.obj("https://api.mapbox.com/search/geocode/v6/forward?q=\(enc)&country=us&limit=6&access_token=\(mapbox)") else { return [] }
        return j.objs("features").compactMap { f in
            guard let p = f.o("properties"), let c = f.o("geometry")?.a("coordinates") as? [NSNumber], c.count >= 2 else { return nil }
            return Place(id: "dest", name: p.s("name"), region: p.s("place_formatted"), lat: c[1].doubleValue, lon: c[0].doubleValue)
        }
    }

    // Status
    struct Service: Identifiable { let id, name, status, reason: String; let days: [Double] }
    static func status() async throws -> ([Service], String, Date) {
        let s = try await Net.obj("https://weatherpower.app/status/status.json")
        let m = (try? await Net.obj("https://weatherpower.app/status/manual.json")) ?? [:]
        let ov = m.o("overrides") ?? [:]
        let list = s.objs("services").map { o -> Service in
            let id = o.s("id"); let over = ov.s(id)
            let days = o.a("days").compactMap { $0 as? [Any] }.map { d -> Double in
                let up = (d[1] as? NSNumber)?.doubleValue ?? 0, t = up + ((d[2] as? NSNumber)?.doubleValue ?? 0) + ((d[3] as? NSNumber)?.doubleValue ?? 0)
                return t == 0 ? 1 : up / t
            }
            return Service(id: id, name: o.s("name"), status: over.isEmpty || over == "auto" ? o.s("status") : over, reason: o.s("reason"), days: days)
        }
        return (list, m.s("notice"), Date(timeIntervalSince1970: s.d("generatedAt", 0)))
    }
}

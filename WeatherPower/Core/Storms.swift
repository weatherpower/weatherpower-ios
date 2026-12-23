import Foundation
import CoreLocation
import UserNotifications

/// Storm cells from the NWS radars' own storm tracking (NEXRAD storm attributes, via Iowa State): where each storm is,
/// where it's going, and whether it has rotation, a tornado signature or hail. Same rules as Android data/Storms.kt.
enum Storms {
    struct Cell: Identifiable, Equatable {
        let id, radar: String; let lat, lon: Double
        let tvs: Bool; let meso: Int; let hail: Double; let posh: Int; let topKft: Double; let dbz: Int
        let toward: Double?; let mph: Double; let valid: Date?
        var kind: String { tvs ? "tvs" : meso >= 1 ? "meso" : hail >= 0.75 ? "hail" : "cell" }
        var title: String {
            if tvs { return "Tornado signature" }
            if meso >= 8 { return "Strong rotation" }
            if meso >= 5 { return "Rotation" }
            if meso >= 1 { return "Weak rotation" }
            return hail >= 0.75 ? "Hail" : "Storm"
        }
        /// Where the storm will be in [min] minutes if it keeps going.
        func ahead(_ min: Int) -> CLLocationCoordinate2D? {
            guard let dir = toward, mph >= 3 else { return nil }
            return Geo.move(lat, lon, dir, mph * Double(min) / 60)
        }
    }

    /// How a storm relates to a point: distance and direction from it, and when it gets there if it's headed that way.
    struct Approach { let miles: Double; let from: String; let etaMin: Int? }

    private static var cache: (Date, [Cell])?

    /// Cells worth showing: rotation, a tornado signature, hail, or a strong core (50 dBZ+). Cached for a minute.
    static func cells() async throws -> [Cell] {
        if let c = cache, Date().timeIntervalSince(c.0) < 60 { return c.1 }
        let j = try await Net.geo("\(RadarService.iem)/geojson/nexrad_attr.geojson")
        let list = j.objs("features").compactMap { f -> Cell? in
            guard let p = f.o("properties"), let c = f.o("geometry")?.a("coordinates") as? [NSNumber], c.count >= 2 else { return nil }
            let drct = p.d("drct"), sknt = p.d("sknt", 0)
            let tvs = p.s("tvs").isEmpty ? "NONE" : p.s("tvs")
            return Cell(id: p.s("nexrad") + "-" + p.s("storm_id"), radar: p.s("nexrad"), lat: c[1].doubleValue, lon: c[0].doubleValue,
                        tvs: tvs != "NONE", meso: Int(p.s("meso")) ?? 0, hail: p.d("max_size", 0), posh: p.i("posh"),
                        topKft: p.d("top", 0), dbz: p.i("max_dbz"),
                        // the radar reports the direction a storm is moving FROM; flip it to the way it's heading
                        toward: drct.isNaN || sknt <= 0 ? nil : (drct + 180).truncatingRemainder(dividingBy: 360),
                        mph: sknt * 1.15078, valid: parseISO(p.s("valid")))
        }.filter { $0.kind != "cell" || $0.dbz >= 50 }
        cache = (Date(), list)
        return list
    }

    /// Distance and direction of [c] from a point, and minutes until it arrives if it's heading within ~6 miles of it.
    static func approach(_ c: Cell, _ lat: Double, _ lon: Double) -> Approach {
        let (miles, brg) = Geo.distanceBearing(lat, lon, c.lat, c.lon)
        let from = Geo.compass16(brg)
        guard let dir = c.toward, c.mph >= 5 else { return Approach(miles: miles, from: from, etaMin: nil) }
        // the point's position relative to the storm, split into along-track and cross-track parts
        let b = (Geo.distanceBearing(c.lat, c.lon, lat, lon).1 - dir) * .pi / 180
        let along = miles * cos(b), cross = abs(miles * sin(b))
        let eta = along > 0 && cross < 6 ? Int((along / c.mph * 60).rounded()) : nil
        return Approach(miles: miles, from: from, etaMin: eta.flatMap { $0 <= 180 ? $0 : nil })
    }

    static func miles(_ m: Double) -> String { m < 10 ? String(format: "%.1f mi", m) : "\(Int(m.rounded())) mi" }

    /// "Reaches you about 4:20 PM" or "Not heading toward you".
    static func approachLine(_ a: Approach) -> String {
        a.etaMin.map { "Reaches you about \(Fmt.time(Date().addingTimeInterval(Double($0) * 60)))" } ?? "Not heading toward you"
    }
}

extension Geo {
    private static let words16 = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
    static func compass16(_ deg: Double) -> String {
        let d = (deg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return words16[Int((d / 22.5).rounded()) % 16]
    }
    /// The point [miles] away from (lat, lon) along [bearing].
    static func move(_ lat: Double, _ lon: Double, _ bearing: Double, _ miles: Double) -> CLLocationCoordinate2D {
        let d = miles / 3958.8, b = bearing * .pi / 180, p1 = lat * .pi / 180, l1 = lon * .pi / 180
        let p2 = asin(sin(p1) * cos(d) + cos(p1) * sin(d) * cos(b))
        let l2 = l1 + atan2(sin(b) * sin(d) * cos(p1), cos(d) - sin(p1) * sin(p2))
        return CLLocationCoordinate2D(latitude: p2 * 180 / .pi, longitude: l2 * 180 / .pi)
    }
    /// Ray casting on one ring.
    static func inside(_ lat: Double, _ lon: Double, _ ring: [CLLocationCoordinate2D]) -> Bool {
        var hit = false, j = ring.count - 1
        for i in ring.indices {
            let xi = ring[i].longitude, yi = ring[i].latitude, xj = ring[j].longitude, yj = ring[j].latitude
            if (yi > lat) != (yj > lat) && lon < (xj - xi) * (lat - yi) / (yj - yi) + xi { hit.toggle() }
            j = i
        }
        return hit
    }
}

/// MRMS layers from the WeatherPower render service: hail size swaths and rotation tracks.
enum Mrms {
    private static let api = "https://weatherpower.app/wpcc-render/api/mrms"
    /// Tile URL for the newest [product] ("hail", "rotation") over the last [window] minutes.
    static func tiles(_ product: String, window: Int = 240) async throws -> String {
        let j = try await Net.obj("\(api)/latest?product=\(product)&window=\(window)")
        let key = j.s("key"); guard !key.isEmpty else { throw URLError(.badServerResponse) }
        return "\(api)/tile/\(key)/{z}/{x}/{y}.png"
    }
}

/// GOES-East GeoColor from NASA GIBS: visible by day, infrared with city lights at night. Same source as Radar 4.0.
enum Satellite {
    static func tiles() -> String {
        let slot = Int(Date().timeIntervalSince1970 / 600)
        return "https://gibs.earthdata.nasa.gov/wms/epsg3857/best/wms.cgi?SERVICE=WMS&REQUEST=GetMap&VERSION=1.1.1&LAYERS=GOES-East_ABI_GeoColor" +
            "&STYLES=&FORMAT=image/png&TRANSPARENT=true&SRS=EPSG:3857&WIDTH=256&HEIGHT=256&BBOX={bbox-epsg-3857}&t=\(slot)"
    }
}

/// Nearest warning to you while chasing: which one, how far, and whether you're inside it.
struct NearWarning { let a: MapAlert; let miles: Double; let dir: String; let inside: Bool }

func nearestWarning(_ alerts: [MapAlert], _ lat: Double, _ lon: Double) -> NearWarning? {
    alerts.filter { !$0.isWatch && !$0.isAdvisory && $0.shape != nil }.compactMap { a -> NearWarning? in
        let rings = (a.shape ?? []).compactMap(\.first)
        let inside = rings.contains { Geo.inside(lat, lon, $0) }
        guard let near = rings.flatMap({ $0 }).min(by: { Geo.distanceBearing(lat, lon, $0.latitude, $0.longitude).0 < Geo.distanceBearing(lat, lon, $1.latitude, $1.longitude).0 }) else { return nil }
        let (mi, brg) = Geo.distanceBearing(lat, lon, near.latitude, near.longitude)
        return NearWarning(a: a, miles: inside ? 0 : mi, dir: Geo.compass16(brg), inside: inside)
    }.sorted { ($0.miles, $0.a.rank) < ($1.miles, $1.a.rank) }.first.flatMap { $0.miles < 60 ? $0 : nil }
}

/// "Heading your way": one notification per dangerous storm that will reach you within 30 minutes.
@MainActor enum StormNotifier {
    private static var sent: [String: Date] = [:]
    static func check(_ cells: [Storms.Cell], _ lat: Double, _ lon: Double) {
        let now = Date()
        sent = sent.filter { now.timeIntervalSince($0.value) < 3600 }
        for c in cells where c.tvs || c.meso >= 5 || c.hail >= 1 {
            let a = Storms.approach(c, lat, lon)
            guard let eta = a.etaMin, eta <= 30, sent[c.id] == nil else { continue }
            sent[c.id] = now
            let what = c.tvs ? "A storm with a tornado signature" : c.meso >= 5 ? "A rotating storm" : "A storm with \(String(format: "%.2f", c.hail).replacingOccurrences(of: ".00", with: ""))\" hail"
            let n = UNMutableNotificationContent()
            n.title = "Heading your way · about \(eta) min"
            n.body = "\(what) is \(Storms.miles(a.miles)) \(a.from) of you, moving \(c.toward.map { Geo.compass16($0) } ?? "") at \(Int(c.mph.rounded())) mph."
            n.sound = .default
            n.interruptionLevel = .timeSensitive
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "storm-\(c.id)", content: n, trigger: nil))
        }
    }
}

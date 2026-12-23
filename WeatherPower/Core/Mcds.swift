import Foundation
import CoreLocation

/// One SPC Mesoscale Discussion on the map.
struct Mcd: Identifiable, Hashable {
    let num: String
    let shape: [Poly]
    let center: CLLocationCoordinate2D
    let expires: Date?
    var id: String { num }
    var number: Int { Int(num) ?? 0 }
    static func == (a: Mcd, b: Mcd) -> Bool { a.num == b.num }
    func hash(into h: inout Hasher) { h.combine(num) }
}

/// The parsed SPC text of a discussion.
struct McdText {
    let raw, areas, concerning, summary, discussion, prob, valid: String
    let expires: Date?
    let wind, hail: String
}

/// SPC Mesoscale Discussions: the same source and parsing as Radar 4.0 (outlooks.js).
actor Mcds {
    static let shared = Mcds()
    static let url = "https://mapservices.weather.noaa.gov/vector/rest/services/outlooks/spc_mesoscale_discussion/MapServer/0/query?where=1%3D1&outFields=*&outSR=4326&f=geojson"

    private(set) var list: [Mcd] = []
    private(set) var error: String?
    private var ts = Date.distantPast
    private var texts: [String: McdText] = [:]

    private static func num(_ p: JSON) -> String {
        let s = p.s("name").isEmpty ? p.s("popupinfo") : p.s("name")
        guard let r = s.range(of: #"\d{1,4}"#, options: .regularExpression) else { return "" }
        let n = String(s[r]); return String(repeating: "0", count: max(0, 4 - n.count)) + n
    }

    private static func time(_ v: Any?) -> Date? {
        if let n = v as? NSNumber { let x = n.doubleValue; return Date(timeIntervalSince1970: x > 100_000_000_000 ? x / 1000 : x) }
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty, s != "null" else { return nil }
        if s.range(of: #"^\d{12}$"#, options: .regularExpression) != nil { let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmm"; f.timeZone = TimeZone(identifier: "UTC"); return f.date(from: s) }
        if let n = Double(s) { return time(NSNumber(value: n)) }
        return parseISO(s)
    }

    /// Refresh the list; skipped if it was loaded in the last 4 minutes, like Radar 4.0.
    func refresh(force: Bool = false) async {
        if !force && Date().timeIntervalSince(ts) < 240 { return }
        guard let j = try? await Net.obj("\(Mcds.url)&_=\(Int(Date().timeIntervalSince1970))") else { error = "SPC Mesoscale Discussions are unavailable right now."; return }
        error = nil; ts = Date()
        list = j.objs("features").compactMap { f in
            guard let shape = MapAlerts.shape(f.o("geometry")), !shape.isEmpty else { return nil }
            let p = f.o("properties") ?? [:]
            let n = Mcds.num(p)
            guard !n.isEmpty else { return nil }
            let ring = shape[0].first ?? []
            let c = ring.isEmpty ? CLLocationCoordinate2D() : CLLocationCoordinate2D(latitude: ring.map(\.latitude).reduce(0, +) / Double(ring.count), longitude: ring.map(\.longitude).reduce(0, +) / Double(ring.count))
            let exp = ["expire", "expiration", "end_time", "expiretime"].lazy.compactMap { Mcds.time(p[$0]) }.first
            return Mcd(num: n, shape: shape, center: c, expires: exp)
        }
    }

    private static func match(_ p: String, _ t: String) -> [String]? {
        guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let x = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        return (0..<x.numberOfRanges).map { Range(x.range(at: $0), in: t).map { String(t[$0]) } ?? "" }
    }

    static func parse(_ text: String) -> McdText {
        let a = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        func sec(_ name: String) -> String {
            let p = name + #"\s*\.\.\.\s*([\s\S]*?)(?=\n\s*(?:(?:Areas affected|Concerning|Probability of Watch Issuance|Summary|Discussion)\s*\.\.\.|Valid\b|\.\.[A-Z])|$)"#
            return (match(p, a)?[1] ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        }
        let prob = match(#"Probability of Watch Issuance\s*\.\.\.\s*(\d{1,3})\s*(?:percent|%)"#, a)?[1]
        let v = match(#"VALID\s+(\d{2})(\d{2})(\d{2})Z\s*[-–]\s*(\d{2})(\d{2})(\d{2})Z"#, a)
        var exp: Date?
        if let v {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
            var c = cal.dateComponents([.year, .month], from: Date()); c.day = Int(v[4]); c.hour = Int(v[5]); c.minute = Int(v[6])
            if var d = cal.date(from: c) {
                if d < Date().addingTimeInterval(-15 * 86400) { d = cal.date(byAdding: .month, value: 1, to: d) ?? d }
                if d > Date().addingTimeInterval(15 * 86400) { d = cal.date(byAdding: .month, value: -1, to: d) ?? d }
                exp = d
            }
        }
        let wind = match(#"(?:wind(?: gusts?)?|gusts?)[^\n.]{0,40}?(\d{2,3}(?:\s*[-–]\s*\d{2,3})?)\s*(mph|kt|knots)"#, a).map { "\($0[1]) \($0[2])" } ?? ""
        let hail = match(#"(?:hail)[^\n.]{0,40}?(\d(?:\.\d+)?)\s*(?:inch|in\b)"#, a)?[1] ?? ""
        return McdText(raw: a, areas: sec("Areas affected"), concerning: sec("Concerning"), summary: sec("Summary"), discussion: sec("Discussion"),
                       prob: prob.map { "\($0)%" } ?? "", valid: v.map { "\($0[2])\($0[3])Z day \($0[1]) – \($0[5])\($0[6])Z day \($0[4])" } ?? "", expires: exp, wind: wind, hail: hail)
    }

    /// The discussion text: spc.noaa.gov .txt, then .html, then the same product from api.weather.gov.
    func text(_ n: String) async -> McdText? {
        if let t = texts[n] { return t }
        for url in ["https://www.spc.noaa.gov/products/md/md\(n).txt", "https://www.spc.noaa.gov/products/md/md\(n).html"] {
            guard var t = try? await Net.text(url, accept: "text/plain, text/html") else { continue }
            if url.hasSuffix(".html") {
                t = (Mcds.match(#"<pre[^>]*>([\s\S]*?)</pre>"#, t)?[1] ?? "")
                    .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            }
            if t.range(of: "Mesoscale Discussion", options: .caseInsensitive) != nil { let p = Mcds.parse(t); texts[n] = p; return p }
        }
        if let g = try? await Net.obj("https://api.weather.gov/products/types/SWOMCD/locations/KWNS", accept: "application/ld+json") {
            for it in g.objs("@graph").prefix(12) {
                let id = it.s("@id").isEmpty ? it.s("id") : it.s("@id")
                guard let p = try? await Net.obj(id.hasPrefix("http") ? id : "https://api.weather.gov/products/\(id)", accept: "application/ld+json") else { continue }
                let t = p.s("productText")
                if t.range(of: #"Mesoscale Discussion\s+0*\#(Int(n) ?? 0)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { let x = Mcds.parse(t); texts[n] = x; return x }
            }
        }
        return nil
    }
}

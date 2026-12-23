import Foundation

/// The Tropical Center's data, all from NOAA's National Hurricane Center. Same sources and rules as Android data/Tropical.kt:
///  - active storms (CurrentStorms.json)
///  - the official map layers: forecast cones, tracks and points, coastal watches/warnings, outlook areas
///  - the Tropical Weather Outlook text for each basin (NHC RSS)
///  - this year's storms from the best-track files, for the season recap when it's quiet
enum Tropical {
    enum Basin: String, CaseIterable, Identifiable {
        case atlantic = "al", eastPacific = "ep", centralPacific = "cp"
        var id: String { rawValue }
        var label: String { switch self { case .atlantic: "Atlantic"; case .eastPacific: "East Pacific"; case .centralPacific: "Central Pacific" } }
        var rss: String { switch self { case .atlantic: "https://www.nhc.noaa.gov/index-at.xml"; case .eastPacific: "https://www.nhc.noaa.gov/index-ep.xml"; case .centralPacific: "https://www.nhc.noaa.gov/index-cp.xml" } }
        /// Map center and zoom for the basin.
        var camera: (Double, Double, Double) { switch self { case .atlantic: (24, -66, 2.5); case .eastPacific: (16, -114, 2.6); case .centralPacific: (17, -156, 3.0) } }
    }

    struct Storm: Identifiable {
        let id, name, kind: String; let basin: Basin?; let windMph: Int; let pressure: Int?
        let lat, lon: Double; let moving: String; let updated: Date?; let advisoryUrl: String?
        var category: Int { categoryOf(windMph) }
    }
    struct Outlook { let basin: Basin; let text, issued: String; let quiet: Bool }
    struct Fix { let time: Date; let lat, lon: Double; let kt: Int; let type: String }
    struct SeasonStorm: Identifiable {
        let id: String; let basin: Basin; let name: String; let fixes: [Fix]
        var peakKt: Int { fixes.map(\.kt).max() ?? 0 }
        var peakMph: Int { Int(Double(peakKt) * 1.15078) }
        var start: Date { fixes.first!.time }
        var end: Date { fixes.last!.time }
        var named: Bool { fixes.contains { Tropical.named.contains($0.type) } }
        var peakStrength: Int { fixes.map(Tropical.strength).max() ?? -1 }
        /// "Hurricane (Cat 3)", "Tropical Storm", "Tropical Depression" by peak strength.
        var peakLabel: String {
            if !fixes.contains(where: { Tropical.tropical.contains($0.type) }) { return "Disturbance" }
            if peakKt >= 64 { return "Hurricane (Cat \(categoryOf(peakMph)))" }
            if peakKt >= 34 { return fixes.contains { $0.type == "SS" } && !fixes.contains { $0.type == "TS" || $0.type == "HU" } ? "Subtropical Storm" : "Tropical Storm" }
            return "Tropical Depression"
        }
    }

    static let tropical: Set<String> = ["TD", "TS", "HU", "SD", "SS", "TY", "ST"]
    static let named: Set<String> = ["TS", "HU", "SS", "TY", "ST"]
    /// Saffir-Simpson colors used by NHC and most hurricane maps. Index = strength + 1.
    static let ssColors: [UInt32] = [0x9AA4AF, 0x5EBAFF, 0x00D7D0, 0xFFF3B0, 0xFFE066, 0xFFB347, 0xFF8040, 0xFF4D4D]
    static func ssColor(_ strength: Int) -> UInt32 { ssColors[min(max(strength + 1, 0), ssColors.count - 1)] }
    static func ssColorMph(_ mph: Int) -> UInt32 { ssColor(mph >= 74 ? 1 + categoryOf(mph) : mph >= 39 ? 1 : 0) }

    /// Saffir-Simpson category from sustained wind in mph: 0 below hurricane strength.
    static func categoryOf(_ mph: Int) -> Int { mph >= 157 ? 5 : mph >= 130 ? 4 : mph >= 111 ? 3 : mph >= 96 ? 2 : mph >= 74 ? 1 : 0 }

    static func kindLabel(_ code: String, _ mph: Int) -> String {
        switch code.uppercased() {
        case "HU": categoryOf(mph) >= 3 ? "Major Hurricane" : "Hurricane"
        case "TS": "Tropical Storm"; case "TD": "Tropical Depression"; case "STS", "SS": "Subtropical Storm"; case "STD", "SD": "Subtropical Depression"
        case "PTC": "Potential Tropical Cyclone"; case "PTC-": "Post-Tropical Cyclone"; case "TY": "Typhoon"
        default: "Tropical system"
        }
    }

    /// -1 not tropical, 0 depression, 1 storm, 2..6 hurricane category 1..5
    static func strength(_ f: Fix) -> Int {
        if !tropical.contains(f.type) { return -1 }
        if f.kt >= 64 { return 1 + categoryOf(Int(Double(f.kt) * 1.15078)) }
        return f.kt >= 34 ? 1 : 0
    }

    private static var activeCache: (Date, [Storm])?
    static func active() async throws -> [Storm] {
        if let c = activeCache, Date().timeIntervalSince(c.0) < 300 { return c.1 }
        let j = try await Net.obj("https://www.nhc.noaa.gov/CurrentStorms.json")
        let iso = ISO8601DateFormatter()
        let list = j.objs("activeStorms").compactMap { s -> Storm? in
            let mph = Int((Double(s.s("intensity")) ?? 0) * 1.15078)
            let dir = Int(s.s("movementDir")), spd = Int(s.s("movementSpeed"))
            let id = s.s("id"), lat = s.d("latitudeNumeric"), lon = s.d("longitudeNumeric")
            guard !lat.isNaN, !lon.isNaN else { return nil }
            let url = s.o("publicAdvisory")?.s("url") ?? ""
            return Storm(id: id, name: s.s("name").isEmpty ? "Unnamed" : s.s("name"), kind: kindLabel(s.s("classification"), mph),
                         basin: Basin.allCases.first { id.lowercased().hasPrefix($0.rawValue) }, windMph: mph, pressure: Int(s.s("pressure")),
                         lat: lat, lon: lon,
                         moving: dir != nil && spd != nil ? "\(Geo.compass(Double(dir!))) at \(spd!) mph" : spd == 0 ? "Stationary" : "",
                         updated: iso.date(from: s.s("lastUpdate")), advisoryUrl: url.hasPrefix("http") ? url : nil)
        }
        activeCache = (Date(), list)
        return list
    }

    /// The Tropical Weather Outlook for each basin, cleaned to plain paragraphs.
    static func outlooks() async -> [Outlook] {
        await withTaskGroup(of: Outlook?.self) { g in
            for b in Basin.allCases { g.addTask { await outlook(b) } }
            var out: [Outlook] = []
            for await o in g { if let o { out.append(o) } }
            return out
        }
    }

    private static func outlook(_ b: Basin) async -> Outlook? {
        guard let xml = try? await Net.text(b.rss, accept: "application/rss+xml") else { return nil }
        func matches(_ p: String, _ s: String) -> [String] {
            guard let re = try? NSRegularExpression(pattern: p, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
            return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: 1), in: s).map { String(s[$0]) } }
        }
        guard let item = matches("<item>(.*?)</item>", xml).first(where: { $0.range(of: "<title>[^<]*Tropical Weather Outlook", options: [.regularExpression, .caseInsensitive]) != nil }),
              let raw = matches("<description>\\s*<!\\[CDATA\\[(.*?)]]>", item).first else { return nil }
        let lines = raw.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&nbsp;", with: " ")
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        // drop the WMO header lines and the forecaster sign-off; keep the issue time
        let issued = lines.first { $0.range(of: "^\\d{3,4} (AM|PM) [A-Z]{3}", options: .regularExpression) != nil } ?? ""
        let start = lines.firstIndex { $0.hasPrefix("For the ") } ?? 0
        let end = lines[start...].firstIndex { $0 == "$$" } ?? lines.count
        let text = lines[start..<end].joined(separator: "\n").replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        return Outlook(basin: b, text: text, issued: issued, quiet: lower.contains("not expected") && !lower.contains("percent"))
    }

    private static let summary = "https://mapservices.weather.noaa.gov/tropical/rest/services/tropical/NHC_tropical_weather_summary/MapServer"
    /// layer id → what it is, drawn bottom to top
    private static let mapLayers: [(Int, String)] = [(3, "area"), (7, "cone"), (8, "watchwarn"), (11, "past"), (6, "track"), (5, "point"), (2, "outlook"), (1, "outlook")]

    /// Official NHC map features as one GeoJSON FeatureCollection, each tagged with "wp" = area/cone/watchwarn/past/track/point/outlook.
    static func map() async -> Data {
        let parts = await withTaskGroup(of: (Int, [JSON]).self) { g in
            for (i, (id, kind)) in mapLayers.enumerated() {
                g.addTask {
                    guard let j = try? await Net.obj("\(summary)/\(id)/query?where=1%3D1&outFields=*&returnGeometry=true&outSR=4326&geometryPrecision=3&f=geojson") else { return (i, []) }
                    return (i, j.objs("features").map { f in var f = f; var p = f.o("properties") ?? [:]; p["wp"] = kind; f["properties"] = p; return f })
                }
            }
            var out: [(Int, [JSON])] = []
            for await r in g { out.append(r) }
            return out
        }
        let feats = parts.sorted { $0.0 < $1.0 }.flatMap(\.1)
        return (try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": feats])) ?? Data()
    }

    private static var seasonCache: (Date, [SeasonStorm])?

    /// Every storm NHC tracked this year, from the best-track files (refreshed every 6 hours).
    static func season(year: Int = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: Date()).year!) async throws -> [SeasonStorm] {
        if let c = seasonCache, Date().timeIntervalSince(c.0) < 6 * 3600 { return c.1 }
        let index = try await Net.text("https://ftp.nhc.noaa.gov/atcf/btk/", accept: "text/html")
        var files: [String] = []
        if let re = try? NSRegularExpression(pattern: "b(al|ep|cp)(\\d\\d)\(year)\\.dat") {
            for m in re.matches(in: index, range: NSRange(index.startIndex..., in: index)) {
                guard let r = Range(m.range, in: index), let n = Range(m.range(at: 2), in: index), (Int(index[n]) ?? 99) < 70 else { continue }   // 70+ are invests
                let f = String(index[r]); if !files.contains(f) { files.append(f) }
            }
        }
        var list: [SeasonStorm] = []
        // six at a time
        for chunk in stride(from: 0, to: files.count, by: 6).map({ Array(files[$0..<min($0 + 6, files.count)]) }) {
            let got = await withTaskGroup(of: SeasonStorm?.self) { g in
                for f in chunk { g.addTask { (try? await Net.text("https://ftp.nhc.noaa.gov/atcf/btk/\(f)", accept: "text/plain")).flatMap { parse(f, $0) } } }
                var out: [SeasonStorm] = []
                for await s in g { if let s { out.append(s) } }
                return out
            }
            list += got
        }
        list = list.filter { $0.fixes.count >= 2 && $0.fixes.contains { tropical.contains($0.type) } }.sorted { $0.start < $1.start }
        seasonCache = (Date(), list)
        return list
    }

    private static func parse(_ file: String, _ text: String) -> SeasonStorm? {
        let chars = Array(file)
        guard chars.count >= 9, let basin = Basin(rawValue: String(chars[1...2])) else { return nil }
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMddHH"; fmt.timeZone = TimeZone(identifier: "UTC"); fmt.locale = Locale(identifier: "en_US_POSIX")
        var name = "", seen = Set<Date>(), fixes: [Fix] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let c = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard c.count >= 11, let t = fmt.date(from: c[2]) else { continue }
            func coord(_ s: String) -> Double? {
                guard let v = Double(s.dropLast()) else { return nil }
                return v / 10 * (s.hasSuffix("S") || s.hasSuffix("W") ? -1 : 1)
            }
            guard let lat = coord(c[6]), let lon = coord(c[7]) else { continue }
            if c.count > 27, !c[27].isEmpty, !c[27].hasPrefix("GENESIS"), c[27] != "INVEST" { name = c[27] }
            if seen.insert(t).inserted { fixes.append(Fix(time: t, lat: lat, lon: lon, kt: Int(c[8]) ?? 0, type: c[10])) }
        }
        guard !fixes.isEmpty else { return nil }
        let num = Int(String(chars[3...4])) ?? 0
        let nice = name.isEmpty ? "Depression \(num)" : name.prefix(1).uppercased() + name.dropFirst().lowercased()
        return SeasonStorm(id: String(chars[1...8]).uppercased(), basin: basin, name: nice, fixes: fixes)
    }

    /// Season tracks: one short line per 6-hour step (colored by strength) plus a point per fix for the replay's storm heads.
    static func seasonGeo(_ list: [SeasonStorm]) -> Data {
        var feats: [JSON] = []
        for s in list {
            for (a, b) in zip(s.fixes, s.fixes.dropFirst()) {
                feats.append(["type": "Feature", "properties": ["id": s.id, "t": b.time.timeIntervalSince1970, "c": strength(a), "k": "seg"] as JSON,
                              "geometry": ["type": "LineString", "coordinates": [[a.lon, a.lat], [b.lon, b.lat]]] as JSON])
            }
            for f in s.fixes {
                feats.append(["type": "Feature", "properties": ["id": s.id, "t": f.time.timeIntervalSince1970, "c": strength(f), "k": "fix", "name": s.name] as JSON,
                              "geometry": ["type": "Point", "coordinates": [f.lon, f.lat]] as JSON])
            }
        }
        return (try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": feats])) ?? Data()
    }

    static func activeGeo(_ list: [Storm]) -> Data {
        let feats: [JSON] = list.map { s in
            ["type": "Feature", "properties": ["name": s.name, "c": s.windMph >= 74 ? 1 + s.category : s.windMph >= 39 ? 1 : 0] as JSON,
             "geometry": ["type": "Point", "coordinates": [s.lon, s.lat]] as JSON]
        }
        return (try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": feats])) ?? Data()
    }
}

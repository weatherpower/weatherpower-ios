import Foundation

// MARK: - OpenWeather backup forecast

/// Backup forecast from OpenWeather, used only when Open-Meteo fails or is too slow (see Weather.forecast).
/// Free current-weather and 5-day / 3-hour endpoints only, never One Call (it bills past 1,000 calls a day).
enum OpenWeather {
    private static let key = "" // left out of the public copy
    static let source = "OpenWeather"

    static func forecast(_ place: Place, units: Units) async throws -> Forecast {
        let base = "https://api.openweathermap.org/data/2.5"
        let q = "lat=\(place.lat)&lon=\(place.lon)&units=\(units == .us ? "imperial" : "metric")&appid=\(key)"
        async let cur = Net.obj("\(base)/weather?\(q)")
        async let fc = Net.obj("\(base)/forecast?\(q)")
        return try read(try await cur, try await fc, place, units, Date())
    }

    /// OpenWeather condition id to the WMO code the rest of the app uses.
    static func wmo(_ id: Int) -> Int {
        switch id {
        case 200...299: 95
        case 300, 310: 51
        case 302, 312, 314: 55
        case 300...399: 53
        case 500: 61
        case 501: 63
        case 502, 503, 504: 65
        case 511: 66
        case 520: 80
        case 521: 81
        case 522, 531: 82
        case 600: 71
        case 601: 73
        case 602: 75
        case 611, 612, 613: 67
        case 615, 616: 71
        case 620, 621: 85
        case 622: 86
        case 701, 741: 45
        case 771: 81
        case 781: 95
        case 700...799: 3
        case 800: 0
        case 801: 1
        case 802: 2
        default: 3
        }
    }

    static func read(_ cur: JSON, _ fc: JSON, _ place: Place, _ units: Units, _ now: Date) throws -> Forecast {
        let us = units == .us
        func spd(_ v: Double) -> Double { us ? v : v * 3.6 }       // metric comes in m/s; the app shows km/h
        func amt(_ mm: Double) -> Double { us ? mm / 25.4 : mm }    // rain and snow always come in mm
        let list = fc.objs("list")
        guard !list.isEmpty, cur.o("main") != nil else { throw URLError(.cannotParseResponse) }
        let city = fc.o("city")
        let zone = TimeZone(secondsFromGMT: city?.i("timezone") ?? cur.i("timezone")) ?? .current
        func idOf(_ o: JSON) -> Int { o.objs("weather").first?.i("id", 800) ?? 800 }
        func dayOf(_ o: JSON) -> Bool { o.objs("weather").first?.s("icon").hasSuffix("d") ?? true }
        func wet(_ o: JSON) -> Double { (o.o("rain")?.d("3h", 0) ?? 0) + (o.o("snow")?.d("3h", 0) ?? 0) }
        struct Block { let t: Date; let temp, hum, wind, gust: Double; let pop, code: Int; let day: Bool; let wet, cloud: Double }
        let blocks = list.map { o -> Block in
            let m = o.o("main") ?? [:], w = o.o("wind") ?? [:]
            return Block(t: Date(timeIntervalSince1970: o.d("dt", 0)), temp: m.d("temp"), hum: m.d("humidity"), wind: spd(w.d("speed", 0)),
                         gust: spd(w.d("gust", w.d("speed", 0))), pop: min(100, max(0, Int(o.d("pop", 0) * 100))), code: wmo(idOf(o)),
                         day: dayOf(o), wet: amt(wet(o)), cloud: o.o("clouds")?.d("all") ?? .nan)
        }
        func lerp(_ a: Double, _ b: Double, _ f: Double) -> Double { a.isNaN || b.isNaN ? a : a + (b - a) * f }
        var hours: [Hour] = []
        for (i, b) in blocks.enumerated() {
            let next = i + 1 < blocks.count ? blocks[i + 1] : nil
            for k in 0..<3 {
                if k > 0 && next == nil { break }
                let f = Double(k) / 3, n = next ?? b
                hours.append(Hour(time: b.t.addingTimeInterval(Double(k) * 3600), temp: lerp(b.temp, n.temp, f), pop: b.pop, code: b.code, isDay: b.day,
                                  wind: lerp(b.wind, n.wind, f), gust: lerp(b.gust, n.gust, f), precip: b.wet / 3,
                                  humidity: lerp(b.hum, n.hum, f), cloudLow: b.cloud))
            }
        }
        hours = hours.filter { $0.time > now.addingTimeInterval(-3600) }
        let m = cur.o("main") ?? [:], w = cur.o("wind") ?? [:], sys = cur.o("sys")
        let rise = sys?.d("sunrise", 0) ?? 0, set = sys?.d("sunset", 0) ?? 0
        let temp = m.d("temp"), hum = m.d("humidity")
        // dew point from temperature and humidity (Magnus), since the current endpoint doesn't send it
        let dew: Double = {
            let c = us ? (temp - 32) / 1.8 : temp
            let gg = log(hum / 100) + 17.62 * c / (243.12 + c)
            let d = 243.12 * gg / (17.62 - gg)
            return us ? d * 1.8 + 32 : d
        }()
        let current = Current(time: Date(timeIntervalSince1970: cur.d("dt", now.timeIntervalSince1970)), temp: temp, feels: m.d("feels_like"), humidity: hum, dew: dew,
                              isDay: dayOf(cur), code: wmo(idOf(cur)), cloud: cur.o("clouds")?.d("all") ?? .nan, pressure: m.d("sea_level", m.d("pressure")),
                              wind: spd(w.d("speed", 0)), windDir: w.d("deg"), gust: spd(w.d("gust", w.d("speed", 0))), visibility: cur.d("visibility"),
                              precip: amt((cur.o("rain")?.d("1h", 0) ?? 0) + (cur.o("snow")?.d("1h", 0) ?? 0)), uv: .nan)
        // days from the 3-hour blocks in the place's local time; today also counts the current temperature
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let today = cal.startOfDay(for: now)
        let grouped = Dictionary(grouping: blocks) { cal.startOfDay(for: $0.t) }.filter { $0.key >= today }
        let days = grouped.keys.sorted().enumerated().map { (i, d) -> Day in
            let bs = grouped[d] ?? []
            let temps = (bs.map(\.temp) + (d == today ? [temp] : [])).filter { !$0.isNaN }
            let daytime = bs.filter(\.day).isEmpty ? bs : bs.filter(\.day)
            let worst = daytime.filter { $0.code >= 45 }.max { $0.code < $1.code }
            let shift = Double(i) * 86400
            return Day(time: cal.date(byAdding: .hour, value: 12, to: d) ?? d, code: worst?.code ?? daytime[daytime.count / 2].code,
                       hi: temps.max() ?? .nan, lo: temps.min() ?? .nan, pop: bs.map(\.pop).max() ?? 0, precip: bs.map(\.wet).reduce(0, +),
                       sunrise: Date(timeIntervalSince1970: rise > 0 ? rise + shift : 0), sunset: Date(timeIntervalSince1970: set > 0 ? set + shift : 0),
                       uv: .nan, gust: bs.map(\.gust).max() ?? .nan)
        }
        var f = Forecast(place: place, units: units, zone: zone, fetched: now, current: current, hours: hours, days: days)
        f.source = source
        return f
    }
}

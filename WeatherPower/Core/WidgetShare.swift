import Foundation
import WidgetKit

// MARK: - widgets

/// What the widgets show, saved to the App Group so they draw without the network.
struct WidgetSnap: Codable {
    struct H: Codable { let t: Date; let temp: Double; let pop: Int }
    struct D: Codable { let t: Date; let code: Int; let hi, lo: Double; let pop: Int }
    struct A: Codable { let event: String; let ends: Date; let warning: Bool }
    let place: String, temp: Double, code: Int, isDay: Bool, hi: Double, lo: Double
    let hours: [H], days: [D], alerts: [A], outlook: Int, saved: Date
    let sky: SkyCodable
}

/// SkyState in a form the widget can decode.
struct SkyCodable: Codable {
    var sun, sunX, moonX, moonPhase, cloud, rain, snow, windX: Double
    var night, storm, fog: Bool
    init(_ s: SkyState) { sun = s.sun; sunX = s.sunX; moonX = s.moonX; moonPhase = s.moonPhase; cloud = s.cloud; rain = s.rain; snow = s.snow; windX = s.windX; night = s.night; storm = s.storm; fog = s.fog }
    var state: SkyState { SkyState(sun: sun, sunX: sunX, moonX: moonX, moonPhase: moonPhase, night: night, cloud: cloud, rain: rain, snow: snow, storm: storm, fog: fog, windX: windX) }
}

enum WidgetShare {
    static let defaults = UserDefaults(suiteName: "group.app.weatherpower.radar") ?? .standard
    static func save(_ f: Forecast, _ alerts: [WxAlert], _ outlook: Int) {
        let c = f.current, now = Date()
        let s = WidgetSnap(place: f.place.name, temp: c.temp, code: c.code, isDay: c.isDay, hi: f.days.first?.hi ?? .nan, lo: f.days.first?.lo ?? .nan,
                           hours: f.hours.filter { $0.time > now }.prefix(12).map { .init(t: $0.time, temp: $0.temp, pop: $0.pop) },
                           days: f.days.prefix(8).map { .init(t: $0.time, code: $0.code, hi: $0.hi, lo: $0.lo, pop: $0.pop) },
                           alerts: alerts.filter { $0.kind != .advisory }.prefix(4).map { .init(event: $0.event, ends: $0.ends, warning: $0.kind == .warning) },
                           outlook: outlook, saved: now, sky: SkyCodable(SkyMath.state(f)))
        defaults.set(try? JSONEncoder().encode(s), forKey: "widgetSnap")
        WidgetCenter.shared.reloadAllTimelines()
    }
    static func load() -> WidgetSnap? { defaults.data(forKey: "widgetSnap").flatMap { try? JSONDecoder().decode(WidgetSnap.self, from: $0) } }
}

import Foundation
import CoreLocation
import SwiftUI
import UserNotifications
import BackgroundTasks

/// Saved settings. Same names and defaults as the Android app.
final class Prefs {
    static let shared = Prefs()
    static let group = "group.app.weatherpower.radar"
    let d = UserDefaults(suiteName: Prefs.group) ?? .standard

    private func get<T: Codable>(_ k: String, _ fb: T) -> T { d.data(forKey: k).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fb }
    private func set<T: Codable>(_ k: String, _ v: T) { d.set(try? JSONEncoder().encode(v), forKey: k) }

    var places: [Place] { get { get("places", []) } set { set("places", newValue) } }
    var selected: String { get { d.string(forKey: "selected") ?? Place.gpsID } set { d.set(newValue, forKey: "selected") } }
    var lastGps: Place? { get { get("lastGps", Place?.none) } set { set("lastGps", newValue) } }
    var units: Units { get { Units(rawValue: d.string(forKey: "units") ?? "us") ?? .us } set { d.set(newValue.rawValue, forKey: "units") } }
    var alertPlaces: Set<String> { get { get("alertPlaces", [Place.gpsID]) } set { set("alertPlaces", newValue) } }
    var liveAlerts: Bool { get { d.object(forKey: "liveAlerts") as? Bool ?? true } set { d.set(newValue, forKey: "liveAlerts") } }
    var stormNotices: Bool { get { d.object(forKey: "stormNotices") as? Bool ?? true } set { d.set(newValue, forKey: "stormNotices") } }
    var seenAlerts: [String] { get { get("seenAlerts", []) } set { set("seenAlerts", Array(newValue.suffix(300))) } }
    var radarOpacity: Double { get { d.object(forKey: "radarOpacity") as? Double ?? 0.75 } set { d.set(newValue, forKey: "radarOpacity") } }
    var radarProduct: String { get { d.string(forKey: "radarProduct") ?? "reflectivity" } set { d.set(newValue, forKey: "radarProduct") } }
    var radarSource: String { get { d.string(forKey: "radarSource") ?? "composite" } set { d.set(newValue, forKey: "radarSource") } }
    var radarSite: String? { get { d.string(forKey: "radarSite") } set { d.set(newValue, forKey: "radarSite") } }
    func flag(_ k: String, _ fb: Bool = true) -> Bool { d.object(forKey: k) as? Bool ?? fb }
    func setFlag(_ k: String, _ v: Bool) { d.set(v, forKey: k) }
}

/// The app's live state: places, GPS, the forecast and alerts for the selected place, refreshed every minute while open.
@MainActor final class AppModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = AppModel()
    let prefs = Prefs.shared
    @Published var places: [Place] = Prefs.shared.places
    @Published var selected: String = Prefs.shared.selected
    @Published var units: Units = Prefs.shared.units
    @Published var gps: Place? = Prefs.shared.lastGps
    @Published var forecast: Forecast?
    @Published var alerts: [WxAlert] = []
    @Published var outlook: Outlook?
    @Published var storm: Storm?
    @Published var discussion: Discussion?
    // 2.1 Today cards
    @Published var risk: [RiskDay]?
    @Published var bolt: Lightning.Status?
    @Published var lightningChecked = false
    @Published var nowcast: Nowcast.Result?
    @Published var nowcastError = false
    @Published var loading = false
    @Published var error: String?
    @Published var deepLink: String?

    private let loc = CLLocationManager()
    private var loop: Task<Void, Never>?

    var place: Place? { selected == Place.gpsID ? gps : places.first { $0.id == selected } ?? gps ?? places.first }
    var zone: TimeZone { forecast?.zone ?? .current }

    override init() {
        super.init()
        loc.delegate = self
        loc.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func start() {
        if loc.authorizationStatus == .notDetermined { loc.requestWhenInUseAuthorization() } else { loc.requestLocation() }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.load(quiet: self?.forecast != nil)
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }
    func stop() { loop?.cancel(); loop = nil }

    func select(_ id: String) { selected = id; prefs.selected = id; forecast = nil; risk = nil; bolt = nil; nowcast = nil; Task { await load() } }
    func add(_ p: Place) { if !places.contains(where: { $0.id == p.id }) { places.append(p); prefs.places = places; AccountSync.changed() }; select(p.id) }
    func remove(_ p: Place) { places.removeAll { $0.id == p.id }; prefs.places = places; AccountSync.changed(); if selected == p.id { select(Place.gpsID) } }
    func setUnits(_ u: Units) { let changed = u != units; units = u; prefs.units = u; if changed { AccountSync.changed() }; Task { await load() } }
    /// Places that came from weatherpower.app/account. Keeps the selection if the selected place is still there.
    func setPlacesFromSync(_ list: [Place]) {
        places = list; prefs.places = list
        if selected != Place.gpsID && !list.contains(where: { $0.id == selected }) { select(Place.gpsID) }
    }

    func load(quiet: Bool = false) async {
        guard let p = place else { error = gps == nil && selected == Place.gpsID ? "Turn on location or add a place." : nil; return }
        if !quiet { loading = true }
        defer { loading = false }
        do {
            let f = try await Weather.forecast(p, units: units)
            forecast = f; error = nil
            async let a = try? Weather.alerts(p.lat, p.lon)
            async let o = Weather.outlook(p.lat, p.lon)
            async let s = Weather.nearestStorm(p.lat, p.lon)
            async let d = Weather.discussion(p.lat, p.lon)
            alerts = await a ?? alerts; outlook = await o; storm = await s; discussion = await d
            await loadExtras(p)
            WidgetShare.save(f, alerts, outlook?.day1 ?? 0)
            await Notify.check(alerts, place: p, quiet: true)
        } catch { if forecast == nil { self.error = "Couldn't load the forecast. Pull to try again." } }
    }

    /// The 2.1 cards: SPC day 1-8 countdown, lightning nearby and next-hour rain. Each one fails quietly on its own.
    private func loadExtras(_ p: Place) async {
        async let r = SevereCountdown.fetch(p.lat, p.lon)
        async let l = try? Lightning.status(p.lat, p.lon)
        async let n = Nowcast.supports(p.lat, p.lon) ? (try? await Nowcast.get(p.lat, p.lon)) : nil
        let (risk, bolt, cast) = await (r, l, n)
        self.risk = risk ?? self.risk
        self.bolt = bolt; lightningChecked = true
        nowcast = cast; nowcastError = cast == nil && Nowcast.supports(p.lat, p.lon)
        if Account.shared.session != nil { await AccountSync.sync() }
    }

    // MARK: location
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if m.authorizationStatus == .authorizedWhenInUse || m.authorizationStatus == .authorizedAlways { m.requestLocation() }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let c = l.last?.coordinate else { return }
        Task { @MainActor in
            let name = await Weather.placeName(c.latitude, c.longitude)
            let p = Place(id: Place.gpsID, name: name?.0 ?? "My location", region: name?.1 ?? "", lat: c.latitude, lon: c.longitude)
            let moved = gps.map { abs($0.lat - p.lat) + abs($0.lon - p.lon) > 0.02 } ?? true
            gps = p; prefs.lastGps = p
            if moved && selected == Place.gpsID { await load(quiet: forecast != nil) }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
}

// MARK: - notifications

/// Local alert notifications. A background refresh checks every place you follow; nothing posts "checking…".
enum Notify {
    static let task = "app.weatherpower.radar.alerts"

    static func ask() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in } }

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: task, using: nil) { t in
            schedule()
            let work = Task {
                let prefs = Prefs.shared
                let all = prefs.places + [prefs.lastGps].compactMap { $0 }
                for p in all where prefs.alertPlaces.contains(p.id) {
                    if let a = try? await Weather.alerts(p.lat, p.lon) { await check(a, place: p, quiet: false) }
                }
                if let p = all.first(where: { $0.id == prefs.selected }) ?? prefs.lastGps, let f = try? await Weather.forecast(p, units: prefs.units) {
                    let a = (try? await Weather.alerts(p.lat, p.lon)) ?? []
                    let o = await Weather.outlook(p.lat, p.lon)?.day1 ?? 0; WidgetShare.save(f, a, o)
                }
                t.setTaskCompleted(success: true)
            }
            t.expirationHandler = { work.cancel() }
        }
    }

    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: task)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// Posts each new warning or watch once.
    static func check(_ alerts: [WxAlert], place: Place, quiet: Bool) async {
        let prefs = Prefs.shared
        guard prefs.liveAlerts, prefs.alertPlaces.contains(place.id) else { return }
        var seen = prefs.seenAlerts
        for a in alerts where a.kind != .advisory && !seen.contains(a.id) {
            seen.append(a.id)
            let c = UNMutableNotificationContent()
            c.title = a.event
            c.subtitle = place.label
            c.body = [a.threat, a.area.isEmpty ? nil : areaShort(a.area)].compactMap { $0 }.joined(separator: " · ").ifEmpty(a.headline)
            c.sound = a.kind == .warning ? .defaultCritical : .default
            c.interruptionLevel = a.kind == .warning ? .timeSensitive : .active
            c.threadIdentifier = "alerts"
            c.userInfo = ["link": "warnings"]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: a.id, content: c, trigger: nil))
        }
        prefs.seenAlerts = seen
    }
}


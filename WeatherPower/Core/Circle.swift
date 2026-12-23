import Foundation

/// Family and friends. Same data and rules as Android data/Circle.kt.
///
/// Family places live only on this phone: a name ("Mom") and a town. The app checks them for warnings like your own places.
/// A family circle is shared through the database at `circles/{code}`. Everyone who joins with the code sees the others'
/// town (rounded, never the exact spot), whether a warning is out there, and the "I'm safe" check-ins.
@MainActor final class FamilyCircle: ObservableObject {
    static let shared = FamilyCircle()

    struct Member: Identifiable {
        let uid, name: String; let place: Place?; let safeAt: Double; let safeNote: String
        var warnings: [WxAlert] = []; var warningsUnavailable = true
        var id: String { uid }
    }
    struct Info { let code, name, owner: String; var members: [Member] }
    struct FamilyPlace: Identifiable, Codable {
        let id, who: String; let place: Place
        var warnings: [WxAlert] { _warnings ?? [] }
        var warningsUnavailable = true
        private var _warnings: [WxAlert]? = nil
        enum CodingKeys: String, CodingKey { case id, who, place }
        init(id: String, who: String, place: Place) { self.id = id; self.who = who; self.place = place }
        mutating func set(_ w: [WxAlert], ok: Bool) { _warnings = w; warningsUnavailable = !ok }
    }
    struct Failure: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

    @Published private(set) var info: Info?
    @Published private(set) var family: [FamilyPlace] = []

    static let codeChars = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    static func cleanCode(_ s: String) -> String { String(s.uppercased().filter { codeChars.contains($0) }) }

    private var d: UserDefaults { Prefs.shared.d }
    var code: String? {
        get { d.string(forKey: "circle") }
        set { if let newValue { d.set(newValue, forKey: "circle") } else { d.removeObject(forKey: "circle") } }
    }

    private init() { family = loadFamily() }

    // MARK: family places (this phone only)

    private func loadFamily() -> [FamilyPlace] {
        (d.data(forKey: "family")).flatMap { try? JSONDecoder().decode([FamilyPlace].self, from: $0) } ?? []
    }
    private func saveFamily(_ list: [FamilyPlace]) {
        d.set(try? JSONEncoder().encode(list), forKey: "family")
        let old = Dictionary(family.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        family = list.map { f in var x = f; if let o = old[f.id] { x.set(o.warnings, ok: !o.warningsUnavailable) }; return x }
    }
    func addFamily(who: String, place: Place) {
        let id = "fam-" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        var p = place; p.id = id
        let name = who.trimmingCharacters(in: .whitespaces)
        saveFamily(loadFamily() + [FamilyPlace(id: id, who: name.isEmpty ? place.name : name, place: p)])
    }
    func removeFamily(_ id: String) { saveFamily(loadFamily().filter { $0.id != id }) }

    // MARK: the shared circle

    private func parse(_ code: String, _ j: JSON) -> Info {
        let m = j.o("members") ?? [:]
        let members = m.compactMap { k, v -> Member? in
            guard let o = v as? JSON else { return nil }
            var p: Place?
            if let pl = o.o("place") {
                let lat = pl.d("lat"), lon = pl.d("lon")
                if !lat.isNaN && !lon.isNaN { p = Place(id: "m-\(k)", name: pl.s("name"), region: pl.s("region"), lat: lat, lon: lon) }
            }
            return Member(uid: k, name: o.s("name").isEmpty ? "Someone" : o.s("name"), place: p, safeAt: o.d("safeAt", 0), safeNote: o.s("safeNote"))
        }.sorted { $0.name.lowercased() < $1.name.lowercased() }
        return Info(code: code, name: j.s("name").isEmpty ? "Family" : j.s("name"), owner: j.s("owner"), members: members)
    }

    /// Town-level place for the circle: the last GPS fix or the place on screen, rounded to about a mile.
    private func myPlace() -> JSON? {
        let pr = Prefs.shared
        guard let p = pr.lastGps ?? pr.places.first(where: { $0.id == pr.selected }) ?? pr.places.first else { return nil }
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return ["name": p.name, "region": p.region, "lat": r(p.lat), "lon": r(p.lon)]
    }
    private func meJson(_ name: String) -> JSON {
        var j: JSON = ["name": String(name.trimmingCharacters(in: .whitespaces).prefix(30)), "joined": Int(Date().timeIntervalSince1970 * 1000)]
        if let p = myPlace() { j["place"] = p }
        return j
    }

    /// Reads the circle this account is in and refreshes this phone's town in it.
    func sync() async {
        let fresh = loadFamily()
        let old = Dictionary(family.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        family = fresh.map { f in var x = f; if let o = old[f.id], o.place == f.place { x.set(o.warnings, ok: !o.warningsUnavailable) }; return x }
        guard let s = Account.shared.session else { info = nil; return }
        do {
            var c = code
            if c == nil { c = try await Rtdb.get("users/\(s.uid)/circle") as? String; code = c }
            guard let c else { info = nil; return }
            guard let j = try await Rtdb.get("circles/\(c)") as? JSON, j.o("members")?[s.uid] != nil else { code = nil; info = nil; return }
            if let p = myPlace() { try? await Rtdb.put("circles/\(c)/members/\(s.uid)/place", p) }
            let prev = Dictionary((info?.members ?? []).map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            var i = parse(c, j)
            i.members = i.members.map { m in
                var x = m
                if let o = prev[m.uid], o.place == m.place { x.warnings = o.warnings; x.warningsUnavailable = o.warningsUnavailable }
                return x
            }
            info = i
        } catch {}
    }

    private func newCode() -> String { String((0..<6).map { _ in FamilyCircle.codeChars.randomElement()! }) }

    func create(name circleName: String, me: String) async throws {
        guard let s = Account.shared.session else { throw Failure("Sign in first.") }
        var c = newCode()
        for _ in 0..<4 { if try await Rtdb.get("circles/\(c)/owner") != nil { c = newCode() } }
        let n = circleName.trimmingCharacters(in: .whitespaces)
        try await Rtdb.put("circles/\(c)", ["name": String((n.isEmpty ? "Family" : n).prefix(30)), "owner": s.uid, "created": Int(Date().timeIntervalSince1970 * 1000),
                                             "members": [s.uid: meJson(me)]] as JSON)
        try? await Rtdb.put("users/\(s.uid)/circle", c)
        code = c
        await sync()
    }

    func join(_ raw: String, me: String) async throws {
        guard let s = Account.shared.session else { throw Failure("Sign in first.") }
        let c = FamilyCircle.cleanCode(raw)
        guard c.count == 6 else { throw Failure("Codes are 6 letters and numbers.") }
        guard try await Rtdb.get("circles/\(c)/owner") != nil else { throw Failure("No circle has that code. Check it and try again.") }
        try await Rtdb.put("circles/\(c)/members/\(s.uid)", meJson(me))
        try? await Rtdb.put("users/\(s.uid)/circle", c)
        code = c
        await sync()
    }

    func leave() async throws {
        guard let s = Account.shared.session, let c = code ?? info?.code else { return }
        try await Rtdb.delete("circles/\(c)/members/\(s.uid)")
        try? await Rtdb.delete("users/\(s.uid)/circle")
        code = nil; info = nil
    }

    /// "I'm safe". With [owner]/[circle] (a queued check-in from shelter mode) it only writes if nothing newer is saved.
    func safe(note: String, at: Double = Date().timeIntervalSince1970 * 1000, owner: String? = nil, circle: String? = nil) async throws {
        guard let s = Account.shared.session else { throw Failure("Sign in first.") }
        guard let c = code else { throw Failure("Join a circle first.") }
        if let owner, s.uid != owner || c != circle { throw Failure("The family circle changed.") }
        let path = "circles/\(c)/members/\(s.uid)", text = String(note.trimmingCharacters(in: .whitespaces).prefix(80))
        if owner == nil {
            try await Rtdb.patch(path, ["safeAt": Int(at), "safeNote": text])
        } else {
            let newer = "A newer check-in is already saved."
            let failure = try await Rtdb.transaction(path) { m in
                if m.isEmpty { return "Your circle membership is unavailable." }
                if m.d("safeAt", 0) >= at { return newer }
                m["safeAt"] = Int(at); m["safeNote"] = text
                return nil
            }
            if let failure, failure != newer { throw Failure(failure) }
        }
        await sync()
    }

    // MARK: warnings

    private func warningsAt(_ p: Place, _ previous: [WxAlert]) async -> ([WxAlert], Bool) {
        do { return (try await Weather.alerts(p.lat, p.lon).filter { $0.kind == .warning }, true) }
        catch { return (previous.filter { $0.ends > Date() }, false) }
    }

    func refreshWarnings() async {
        let fam = family
        var readings: [String: ([WxAlert], Bool)] = [:]
        for f in fam { readings[f.id] = await warningsAt(f.place, f.warnings) }
        family = family.map { cur in
            guard let r = readings[cur.id], fam.contains(where: { $0.id == cur.id && $0.place == cur.place }) else { return cur }
            var x = cur; x.set(r.0, ok: r.1); return x
        }
        guard let i = info else { return }
        var mr: [String: ([WxAlert], Bool)] = [:]
        for m in i.members { if let p = m.place { mr[m.uid] = await warningsAt(p, m.warnings) } }
        guard var cur = info, cur.code == i.code else { return }
        cur.members = cur.members.map { m in
            guard let r = mr[m.uid], i.members.contains(where: { $0.uid == m.uid && $0.place == m.place }) else { return m }
            var x = m; x.warnings = r.0; x.warningsUnavailable = !r.1; return x
        }
        info = cur
    }

    var hasAny: Bool { info != nil || !family.isEmpty }
}

/// "I'm safe" from shelter mode. If the phone is offline it waits and is sent when the app opens again.
@MainActor enum SafeCheckIn {
    enum Sent { case sent, queued, signIn, noCircle }
    private static let note = "Checked in from shelter mode"
    private static var d: UserDefaults { Prefs.shared.d }

    static func imSafe() async -> Sent {
        guard let owner = Account.shared.session?.uid else { return .signIn }
        guard let circle = FamilyCircle.shared.code else { return .noCircle }
        let at = Date().timeIntervalSince1970 * 1000
        d.set(owner, forKey: "safePendingOwner"); d.set(circle, forKey: "safePendingCircle"); d.set(at, forKey: "safePending")
        return await send(at, owner, circle) ? .sent : .queued
    }

    /// Sends a check-in that was made offline (within 6 hours).
    @discardableResult static func flush() async -> Bool {
        guard let owner = Account.shared.session?.uid, let circle = FamilyCircle.shared.code else { return false }
        let at = d.double(forKey: "safePending")
        guard at > 0, Date().timeIntervalSince1970 * 1000 - at < 6 * 3_600_000,
              (d.string(forKey: "safePendingOwner") ?? owner) == owner, (d.string(forKey: "safePendingCircle") ?? circle) == circle else { return false }
        return await send(at, owner, circle)
    }

    private static func send(_ at: Double, _ owner: String, _ circle: String) async -> Bool {
        do { try await FamilyCircle.shared.safe(note: note, at: at, owner: owner, circle: circle); d.set(0, forKey: "safePending"); return true }
        catch { return false }
    }
}

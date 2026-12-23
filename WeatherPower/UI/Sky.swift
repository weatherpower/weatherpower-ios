import SwiftUI

/// What the sky is doing, worked out from the live forecast (or forced from the Sky lab).
struct SkyState: Equatable {
    var sun: Double        // -1 night .. 0 horizon .. 1 high noon
    var sunX: Double       // 0..1 across the sky, sunrise to sunset
    var moonX: Double, moonPhase: Double, night: Bool
    var cloud: Double      // 0..1
    var rain: Double, snow: Double, storm: Bool, fog: Bool
    var windX: Double      // signed drift, screen widths per minute
}

/// Values the developer Sky lab can force onto the sky.
struct SkyDev: Equatable {
    var hour = 13.0, cloud = 0.2, rain = 0.0, snow = 0.0
    var storm = false, fog = false
    var wind = 0.3, moonPhase = 0.5, speed = 1.0
}

/// The Sky lab: only the developer account sees it. While `override` is set, every live sky in the app uses it.
@MainActor final class SkyLab: ObservableObject {
    static let shared = SkyLab()
    @Published var override: SkyDev?
    @Published var strike = 0

    static let presets: [(String, SkyDev)] = [
        ("Clear day", SkyDev()),
        ("Sunrise", SkyDev(hour: 7.3, cloud: 0.25)),
        ("Sunset", SkyDev(hour: 18.6, cloud: 0.3)),
        ("Clear night", SkyDev(hour: 23, cloud: 0, moonPhase: 0.28)),
        ("Full moon", SkyDev(hour: 22, cloud: 0.12, moonPhase: 0.5)),
        ("Partly cloudy", SkyDev(cloud: 0.5, wind: 0.5)),
        ("Overcast", SkyDev(cloud: 1, wind: 0.2)),
        ("Fog", SkyDev(hour: 8, cloud: 0.7, fog: true, wind: 0.05)),
        ("Rain", SkyDev(cloud: 1, rain: 0.6, wind: 0.4)),
        ("Downpour", SkyDev(cloud: 1, rain: 1, wind: 0.7)),
        ("Thunderstorm", SkyDev(hour: 17, cloud: 1, rain: 0.95, storm: true, wind: 0.8)),
        ("Night storm", SkyDev(hour: 23, cloud: 1, rain: 0.9, storm: true, wind: 0.6)),
        ("Snow", SkyDev(cloud: 0.95, snow: 0.6, wind: 0.2)),
        ("Blizzard", SkyDev(cloud: 1, snow: 1, wind: 1)),
    ]
}

enum SkyMath {
    static let hour = 3600.0
    static let synodic = 29.530588 * 86400.0

    static func moonPhase(_ now: Date) -> Double {
        let x = (now.timeIntervalSince1970 - 947_182_440).truncatingRemainder(dividingBy: synodic)
        return (x < 0 ? x + synodic : x) / synodic
    }

    static func sunAndMoon(_ rise: Date, _ set: Date, _ now: Date) -> (Double, Double, Double) {
        let r = rise.timeIntervalSince1970, s = set.timeIntervalSince1970, n = now.timeIntervalSince1970
        let day = n >= r && n <= s
        let sunX = min(max((n - r) / max(1, s - r), 0), 1)
        let sun = day ? sin(sunX * .pi) : -min(1, min(abs(n - s), abs(n - r)) / hour / 1.5)
        let nightLen = 24 * hour - (s - r)
        var since = (n - s).truncatingRemainder(dividingBy: 24 * hour); if since < 0 { since += 24 * hour }
        return (sun, sunX, min(max(since / max(1, nightLen), 0), 1))
    }

    static func state(_ f: Forecast, now: Date = Date()) -> SkyState {
        let today = f.days.first { now >= $0.sunrise.addingTimeInterval(-12 * hour) && now <= $0.sunset.addingTimeInterval(12 * hour) } ?? f.days[0]
        let (sun, sunX, moonX) = sunAndMoon(today.sunrise, today.sunset, now)
        let c = f.current, code = c.code
        let rain: Double = switch code { case 51, 53, 56: 0.25; case 55, 57, 61, 80: 0.45; case 63, 66, 81: 0.7; case 65, 67, 82, 95: 0.95; case 96, 99: 1; default: 0 }
        let snow: Double = switch code { case 71, 85: 0.35; case 73: 0.6; case 75, 86: 0.95; case 77: 0.3; default: 0 }
        let cloud = max(min(max(c.cloud / 100, 0), 1), rain > 0 || snow > 0 ? 0.85 : 0)
        let windMs = f.units == .us ? c.wind * 0.447 : c.wind / 3.6
        // Wind from the west (270°) pushes clouds to the right.
        let dir = -sin(c.windDir * .pi / 180)
        let up = now >= today.sunrise && now <= today.sunset
        return SkyState(sun: sun, sunX: sunX, moonX: moonX, moonPhase: moonPhase(now), night: sun <= 0 && !up, cloud: cloud, rain: rain, snow: snow,
                        storm: code >= 95, fog: code == 45 || code == 48, windX: dir * (0.04 + windMs * 0.012))
    }

    /// The Sky lab's forced sky, using today's real sunrise and sunset when there is a forecast.
    static func state(_ d: SkyDev, _ f: Forecast?) -> SkyState {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = f?.zone ?? .current
        let midnight = cal.startOfDay(for: Date())
        let today = f?.days.first { $0.sunrise >= midnight && $0.sunrise < midnight.addingTimeInterval(24 * hour) }
        let rise = today?.sunrise ?? midnight.addingTimeInterval(7 * hour)
        let set = today?.sunset ?? midnight.addingTimeInterval(18.75 * hour)
        let now = midnight.addingTimeInterval(d.hour * hour)
        let (sun, sunX, moonX) = sunAndMoon(rise, set, now)
        return SkyState(sun: sun, sunX: sunX, moonX: moonX, moonPhase: d.moonPhase, night: !(now >= rise && now <= set),
                        cloud: max(d.cloud, d.rain > 0 || d.snow > 0 ? 0.85 : 0), rain: d.rain, snow: d.snow, storm: d.storm, fog: d.fog, windX: d.wind * 0.16)
    }
}

/// A small seeded generator so the sky is the same every time the screen comes back.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    mutating func f() -> Double { Double(next() % 1_000_000) / 1_000_000 }
}

final class SkyScene {
    struct Particle { var x, y, speed, size, seed: Double }
    struct Puff { var x: Double; let y, w, h, seed, depth: Double }
    var stars: [Particle] = [], drops: [Particle] = [], puffs: [Puff] = []
    /// next random strike, last strike, bolt x
    var nextFlash = 0.0, lastFlash = -99.0, boltX = 0.5
    var last = -1.0
    var strikeSeen = 0

    init() {
        var r = SeededRandom(7)
        stars = (0..<90).map { _ in Particle(x: r.f(), y: r.f() * 0.75, speed: 0, size: 0.6 + r.f() * 1.4, seed: r.f() * 6.28) }
        drops = (0..<160).map { _ in Particle(x: r.f(), y: r.f(), speed: 0.8 + r.f() * 0.6, size: 0.6 + r.f(), seed: r.f()) }
        puffs = (0..<14).map { i in Puff(x: r.f() * 1.4 - 0.2, y: 0.06 + r.f() * 0.42, w: 0.35 + r.f() * 0.45, h: 0.10 + r.f() * 0.08, seed: r.f(), depth: i % 3 == 0 ? 0.6 : 1) }
    }
}

/// A live, animated sky: real sun and moon position and phase, clouds moving with the real wind, rain, snow, fog and lightning.
struct LiveSky: View {
    let forecast: Forecast?
    var ground = true
    /// The Christmas theme: light snow falling in the Today sky.
    var holidaySnow = false
    @ObservedObject private var lab = SkyLab.shared
    @State private var scene = SkyScene()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if forecast != nil || lab.override != nil {
            TimelineView(.animation(paused: phase != .active)) { tl in
                Canvas { ctx, size in
                    var s = lab.override.map { SkyMath.state($0, forecast) } ?? SkyMath.state(forecast!)
                    if holidaySnow && lab.override == nil && s.snow < 0.25 { s.snow = 0.25 }
                    let speed = lab.override?.speed ?? 1
                    let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000)
                    let dt = scene.last < 0 ? 0 : min(max(t - scene.last, 0), 0.1)
                    scene.last = t
                    if lab.strike != scene.strikeSeen { scene.strikeSeen = lab.strike; scene.lastFlash = t * speed; scene.boltX = 0.2 + Double.random(in: 0...0.6) }
                    SkyPainter.paint(&ctx, size, s, scene, t * speed, dt * speed, ground: ground)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

enum SkyPainter {
    static func mix(_ a: UInt32, _ b: UInt32, _ k: Double) -> Color {
        let k = min(max(k, 0), 1)
        func c(_ v: UInt32, _ s: UInt32) -> Double { Double((v >> s) & 0xFF) / 255 }
        return Color(.sRGB, red: c(a, 16) + (c(b, 16) - c(a, 16)) * k, green: c(a, 8) + (c(b, 8) - c(a, 8)) * k, blue: c(a, 0) + (c(b, 0) - c(a, 0)) * k)
    }
    static func mixHex(_ a: UInt32, _ b: UInt32, _ k: Double) -> UInt32 {
        let k = min(max(k, 0), 1)
        func ch(_ s: UInt32) -> UInt32 { let x = Double((a >> s) & 0xFF), y = Double((b >> s) & 0xFF); return UInt32((x + (y - x) * k).rounded()) << s }
        return ch(16) | ch(8) | ch(0)
    }

    static func paint(_ ctx: inout GraphicsContext, _ size: CGSize, _ s: SkyState, _ scene: SkyScene, _ t: Double, _ dt: Double, ground: Bool, orbY: Double? = nil) {
        let w = size.width, h = size.height
        let full = Path(CGRect(origin: .zero, size: size))
        // gradient
        let night: [UInt32] = [0x0B1220, 0x111B2E, 0x16233A], dawn: [UInt32] = [0x233457, 0x6B5A86, 0xE59A6B]
        let day: [UInt32] = [0x3F7FC1, 0x6FA6DA, 0xA9CDEB], grey: [UInt32] = [0x59636F, 0x727C88, 0x8A939D], nightGrey: [UInt32] = [0x0E1218, 0x151A22, 0x1B212A]
        let k = s.sun
        let clear: [UInt32] = k <= -0.6 ? night : k < 0 ? (0..<3).map { mixHex(night[$0], dawn[$0], (k + 0.6) / 0.6) } : k < 0.25 ? (0..<3).map { mixHex(dawn[$0], day[$0], k / 0.25) } : day
        let over = k < 0 ? nightGrey : grey
        let m = min(max(s.cloud - 0.45, 0), 0.55) / 0.55
        ctx.fill(full, with: .linearGradient(Gradient(colors: (0..<3).map { mix(clear[$0], over[$0], m) }), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))

        if s.night && s.cloud < 0.8 {
            for p in scene.stars {
                let a = min(max(1 - s.cloud * 1.2, 0), 1) * (0.45 + 0.55 * (0.5 + 0.5 * sin(t * 1.3 + p.seed * 9)))
                let r = p.size * 0.7
                ctx.fill(Path(ellipseIn: CGRect(x: p.x * w - r, y: p.y * h * 0.8 - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(a * 0.85)))
            }
        }
        if !s.night { sun(&ctx, size, s, orbY) } else { moon(&ctx, size, s, orbY) }

        // clouds drift with the wind and wrap around
        let n = Int(s.cloud * Double(scene.puffs.count))
        let dark = min(s.rain * 0.6 + s.snow * 0.2 + (s.storm ? 0.25 : 0), 0.8)
        let base: UInt32 = s.night ? 0x2A3342 : s.sun < 0.15 ? 0xB9A3A8 : 0xF2F5F8
        let cloudHex = mixHex(base, 0x4A515B, dark)
        for i in 0..<min(scene.puffs.count, max(n, s.cloud > 0.05 ? 2 : 0)) {
            scene.puffs[i].x += s.windX * scene.puffs[i].depth * dt / 60
            if scene.puffs[i].x > 1.3 { scene.puffs[i].x = -0.5 }
            if scene.puffs[i].x < -0.5 { scene.puffs[i].x = 1.3 }
            cloud(&ctx, size, scene.puffs[i], cloudHex, (0.55 + s.cloud * 0.35) * scene.puffs[i].depth)
        }
        if s.fog {
            for i in 0..<5 {
                let y = h * (0.35 + Double(i) * 0.13), dx = sin(t * 0.05 + Double(i)) * w * 0.1
                let fogC = Color(hex: 0xC9D2DC, alpha: 0x55 / 255)
                ctx.fill(Path(CGRect(x: 0, y: y, width: w, height: h * 0.09)),
                         with: .linearGradient(Gradient(colors: [.clear, fogC, .clear]), startPoint: CGPoint(x: dx - w * 0.2, y: 0), endPoint: CGPoint(x: dx + w * 1.2, y: 0)))
            }
        }
        if s.rain > 0 {
            let count = Int(Double(scene.drops.count) * s.rain), slant = s.windX * 6
            var path = Path()
            for p in scene.drops.prefix(count) {
                let y = (p.y + t * p.speed * 1.4).truncatingRemainder(dividingBy: 1) * h
                var xf = (p.x + slant * (y / h) * 0.1).truncatingRemainder(dividingBy: 1); if xf < 0 { xf += 1 }
                let x = xf * w, len = 16 * p.size
                path.move(to: CGPoint(x: x, y: y)); path.addLine(to: CGPoint(x: x + slant * len * 0.4, y: y + len))
            }
            ctx.stroke(path, with: .color(Color(hex: 0xBFD4EA, alpha: 0x99 / 255)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        }
        if s.snow > 0 {
            let count = Int(Double(scene.drops.count) * s.snow * 0.7)
            for p in scene.drops.prefix(count) {
                let y = (p.y + t * p.speed * 0.12).truncatingRemainder(dividingBy: 1) * h
                var xf = (p.x + sin(t * 0.8 + p.seed * 12) * 0.015 + s.windX * t * 0.02).truncatingRemainder(dividingBy: 1); if xf < 0 { xf += 1 }
                let r = 1.2 + p.size * 1.4
                ctx.fill(Path(ellipseIn: CGRect(x: xf * w - r, y: y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.85)))
            }
        }
        if s.storm && dt > 0 && t > scene.nextFlash {
            if scene.nextFlash > 0 { scene.lastFlash = t; scene.boltX = 0.2 + Double.random(in: 0...0.6) }
            scene.nextFlash = t + 4 + Double.random(in: 0...7)
        }
        let since = t - scene.lastFlash
        if since >= 0 && since <= 0.45 {
            let a = since < 0.08 ? 0.55 : (since >= 0.14 && since <= 0.2) ? 0.35 : max(0, 0.3 - since * 0.6)
            ctx.fill(full, with: .color(.white.opacity(a)))
            if since < 0.2 { bolt(&ctx, size, scene.boltX, scene.lastFlash) }
        }
        // blend into the page so the cards sit on solid ground
        if ground { ctx.fill(full, with: .linearGradient(Gradient(colors: [.clear, Wp.ground]), startPoint: CGPoint(x: 0, y: h * 0.55), endPoint: CGPoint(x: 0, y: h))) }
    }

    static func sun(_ ctx: inout GraphicsContext, _ size: CGSize, _ s: SkyState, _ orbY: Double? = nil) {
        // upper right, between the search button and the condition icon: never over the temperature
        let x = size.width * (0.52 + 0.36 * s.sunX)
        // kept in the open band above the temperature so it never sits on text
        let y = orbY ?? size.height * (0.225 - 0.02 * max(0, s.sun))
        let a = min(max(1 - s.cloud * 0.85, 0.08), 1)
        let core: UInt32 = s.sun < 0.25 ? 0xFFC27A : 0xFFF4D6
        let glow = size.width * 0.32
        ctx.fill(Path(ellipseIn: CGRect(x: x - glow, y: y - glow, width: glow * 2, height: glow * 2)),
                 with: .radialGradient(Gradient(colors: [Color(hex: core, alpha: 0.55 * a), .clear]), center: CGPoint(x: x, y: y), startRadius: 0, endRadius: glow))
        let r = size.width * 0.036 * 1.35
        ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                 with: .radialGradient(Gradient(colors: [.white.opacity(a), Color(hex: core, alpha: a), Color(hex: core, alpha: 0)]), center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r))
    }

    static func moon(_ ctx: inout GraphicsContext, _ size: CGSize, _ s: SkyState, _ orbY: Double? = nil) {
        let x = size.width * (0.52 + 0.36 * s.moonX)
        let y = orbY ?? size.height * (0.225 - 0.02 * sin(s.moonX * .pi))
        let r = size.width * 0.04
        let a = min(max(1 - s.cloud * 0.9, 0.05), 1)
        ctx.fill(Path(ellipseIn: CGRect(x: x - r * 5, y: y - r * 5, width: r * 10, height: r * 10)),
                 with: .radialGradient(Gradient(colors: [Color(hex: 0xDCE6F5, alpha: 0.2), .clear]), center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r * 5))
        let disk = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        ctx.fill(disk, with: .color(Color(hex: 0xE9EEF5, alpha: a * 0.12)))
        // only the lit part for the real phase (0 new, .5 full)
        let p = s.moonPhase, lit = 1 - abs(p - 0.5) * 2
        if lit > 0.97 { ctx.fill(disk, with: .color(Color(hex: 0xE9EEF5, alpha: a))); return }
        let sx = x + (p < 0.5 ? -1 : 1) * r * 2 * lit, sr = r * 1.02
        let shadow = Path(ellipseIn: CGRect(x: sx - sr, y: y - sr, width: sr * 2, height: sr * 2))
        ctx.fill(disk.subtracting(shadow), with: .color(Color(hex: 0xE9EEF5, alpha: a)))
    }

    static func cloud(_ ctx: inout GraphicsContext, _ size: CGSize, _ c: SkyScene.Puff, _ hex: UInt32, _ alpha: Double) {
        let cx = c.x * size.width, cy = c.y * size.height, w = c.w * size.width, h = c.h * size.height
        for i in 0..<5 {
            let fx = (Double(i) - 2) / 5
            let r = h * (0.75 + 0.35 * sin(c.seed * 10 + Double(i) * 1.7)) * (1 - abs(fx) * 0.6) * 1.25
            let o = CGPoint(x: cx + fx * w, y: cy - r / 1.25 * 0.25)
            ctx.fill(Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: r * 2, height: r * 2)),
                     with: .radialGradient(Gradient(colors: [Color(hex: hex, alpha: alpha), Color(hex: hex, alpha: alpha * 0.6), .clear]), center: o, startRadius: 0, endRadius: r))
        }
    }

    static func bolt(_ ctx: inout GraphicsContext, _ size: CGSize, _ xFrac: Double, _ seed: Double) {
        var r = SeededRandom(UInt64(abs(seed * 1000)) + 1)
        var path = Path()
        var x = xFrac * size.width, y = size.height * 0.12
        path.move(to: CGPoint(x: x, y: y))
        while y < size.height * 0.7 { x += (r.f() - 0.5) * size.width * 0.08; y += size.height * (0.05 + r.f() * 0.06); path.addLine(to: CGPoint(x: x, y: y)) }
        ctx.stroke(path, with: .color(Color(hex: 0xB9C7FF, alpha: 0x55 / 255)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
        ctx.stroke(path, with: .color(.white.opacity(0.93)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    /// One still frame for widgets.
    @MainActor static func image(_ s: SkyState, _ size: CGSize) -> UIImage? {
        let v = Canvas { ctx, sz in
            paint(&ctx, sz, s, SkyScene(), 2.4, 0, ground: false)
            ctx.fill(Path(CGRect(origin: .zero, size: sz)), with: .linearGradient(Gradient(colors: [.clear, .black.opacity(0.4)]), startPoint: CGPoint(x: 0, y: sz.height * 0.35), endPoint: CGPoint(x: 0, y: sz.height)))
        }.frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: v); r.scale = 2
        return r.uiImage
    }
}

import WidgetKit
import SwiftUI

/// Home screen widgets: Now (live sky, temperature, hourly, days) and Alerts. They read the snapshot the app saves to the App Group.
struct SnapEntry: TimelineEntry { let date: Date; let snap: WidgetSnap? }

struct SnapProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapEntry { SnapEntry(date: Date(), snap: nil) }
    func getSnapshot(in context: Context, completion: @escaping (SnapEntry) -> Void) { completion(SnapEntry(date: Date(), snap: WidgetShare.load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapEntry>) -> Void) {
        completion(Timeline(entries: [SnapEntry(date: Date(), snap: WidgetShare.load())], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

private let spcNames = ["No severe risk", "Thunderstorms", "Marginal risk", "Slight risk", "Enhanced risk", "Moderate risk", "High risk"]
private func hourLabel(_ d: Date) -> String { Fmt.time(d, "ha").lowercased() }

struct NowWidgetView: View {
    let e: SnapEntry
    @Environment(\.widgetFamily) var family
    var body: some View {
        if let s = e.snap {
            let wide = family != .systemSmall, big = family == .systemLarge
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.place).font(.footnote.weight(.semibold)).lineLimit(1)
                        Text(Fmt.deg(s.temp)).font(.system(size: wide ? 44 : 38, weight: .regular))
                        Text(WxCode.label(s.code)).font(.footnote).lineLimit(1).opacity(0.9)
                        Text("H \(Fmt.deg(s.hi))  L \(Fmt.deg(s.lo))").font(.caption).opacity(0.8)
                    }
                    if wide {
                        Spacer()
                        HStack(spacing: 10) {
                            ForEach(s.hours.filter { $0.t > e.date }.prefix(5), id: \.t) { h in
                                VStack(spacing: 2) {
                                    Text(hourLabel(h.t)).font(.caption2).opacity(0.75)
                                    Text(Fmt.deg(h.temp)).font(.subheadline.weight(.medium))
                                    Text(h.pop >= 10 ? "\(h.pop)%" : " ").font(.caption2).foregroundStyle(Wp.rain)
                                }
                            }
                        }
                    }
                }
                if big {
                    ForEach(Array(s.days.dropFirst().prefix(6).enumerated()), id: \.offset) { _, d in
                        HStack {
                            Text(Fmt.time(d.t, "EEE")).frame(width: 40, alignment: .leading)
                            Image(systemName: WxCode.symbol(d.code, day: true)).symbolRenderingMode(.multicolor).frame(width: 22)
                            Text(WxCode.label(d.code)).lineLimit(1).opacity(0.8)
                            Spacer()
                            if d.pop >= 10 { Text("\(d.pop)%").foregroundStyle(Wp.rain) }
                            Text("\(Fmt.deg(d.hi)) \(Fmt.deg(d.lo))")
                        }.font(.footnote).frame(height: 22)
                    }
                }
                Spacer(minLength: 0)
                if let w = s.alerts.first(where: \.warning) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Wp.alertColor(w.event)).frame(width: 3, height: 14)
                        Text("\(w.event) · until \(Fmt.time(w.ends))").font(.caption.weight(.medium)).lineLimit(1)
                    }.padding(.horizontal, 8).padding(.vertical, 5).background(Color(hex: 0x3A1618, alpha: 0.9), in: RoundedRectangle(cornerRadius: 10))
                }
                if big { Text("Updated \(Fmt.time(s.saved))").font(.caption2).opacity(0.5) }
            }
            .padding(14)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .containerBackground(for: .widget) {
                // the sun or moon sits below the hourly row so it never covers text
                Canvas { ctx, size in
                    SkyPainter.paint(&ctx, size, s.sky.state, SkyScene(), 2.4, 0, ground: false, orbY: wide ? min(size.height * 0.62, 92) : size.height * 0.3)
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [.clear, .black.opacity(0.4)]), startPoint: CGPoint(x: 0, y: size.height * 0.35), endPoint: CGPoint(x: 0, y: size.height)))
                }
            }
        } else {
            Text("Open WeatherPower once to set up this widget.").font(.footnote).foregroundStyle(Wp.text2)
                .containerBackground(Wp.surface, for: .widget)
        }
    }
}

struct AlertsWidgetView: View {
    let e: SnapEntry
    var body: some View {
        if let s = e.snap {
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("Alerts · \(s.place)").font(.footnote.weight(.semibold)).foregroundStyle(Wp.accentText).lineLimit(1); Spacer(); Text(Fmt.time(s.saved)).font(.caption2).foregroundStyle(.white.opacity(0.5)) }
                let live = s.alerts.filter { $0.ends > e.date }
                if live.isEmpty {
                    Text("No warnings or watches").font(.headline).foregroundStyle(.white)
                    Text("Nothing active for \(s.place) right now.").font(.caption).foregroundStyle(.white.opacity(0.6))
                } else {
                    ForEach(live.prefix(3), id: \.event) { a in
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(Wp.alertColor(a.event)).frame(width: 4, height: 28)
                            VStack(alignment: .leading, spacing: 0) { Text(a.event).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1); Text("until \(Fmt.time(a.ends))").font(.caption2).foregroundStyle(.white.opacity(0.6)) }
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(Wp.spc[min(max(s.outlook, 0), 6)]).frame(width: 10, height: 10)
                    Text("Today: \(spcNames[min(max(s.outlook, 0), 6)]) (SPC)").font(.caption).foregroundStyle(.white.opacity(0.75))
                }
            }
            .containerBackground(Color(hex: 0x151A21), for: .widget)
            .widgetURL(URL(string: "weatherpower://warnings"))
        } else {
            Text("Open WeatherPower once to set up this widget.").font(.footnote).foregroundStyle(Wp.text2).containerBackground(Wp.surface, for: .widget)
        }
    }
}

struct NowWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "now", provider: SnapProvider()) { NowWidgetView(e: $0).widgetURL(URL(string: "weatherpower://today")) }
            .configurationDisplayName("Now").description("The live sky, temperature and what's next.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

struct AlertsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "alerts", provider: SnapProvider()) { AlertsWidgetView(e: $0) }
            .configurationDisplayName("Alerts").description("Warnings and watches for your place, and today's SPC risk.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct WPWidgets: WidgetBundle {
    var body: some Widget { NowWidget(); AlertsWidget() }
}

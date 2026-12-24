import SwiftUI
import UserNotifications

@main
struct WeatherPowerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared
    @StateObject private var account = Account.shared
    @StateObject private var theme = ThemeChoice.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(theme.version)   // a new palette redraws everything
                .environmentObject(model)
                .environmentObject(account)
                .preferredColorScheme(theme.scheme)
                .tint(Wp.accent)
                .onOpenURL { url in
                    RadarJump.from(url)
                    model.deepLink = url.host
                }
        }
        .onChange(of: phase) { _, p in
            if p == .active { model.start(); Task { await account.loadAvatar(); await theme.loadOwned(); await SafeCheckIn.flush(); try? await Viewers.sync() } } else { model.stop(); Notify.schedule() }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Notify.register()
        UNUserNotificationCenter.current().delegate = self
        Notify.ask()
        return true
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound, .list] }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let link = r.notification.request.content.userInfo["link"] as? String
        await MainActor.run { AppModel.shared.deepLink = link ?? "warnings" }
    }
}

enum Tab: Hashable { case today, radar, warnings, details, more }

/// The native iOS tab bar: Today, Radar, Warnings, Details, More.
struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .today

    var body: some View {
        TabView(selection: $tab) {
            TodayView(openRadar: { tab = .radar }, openWarnings: { tab = .warnings })
                .tabItem { Label("Today", systemImage: "sun.max") }.tag(Tab.today)
            RadarView()
                .environment(\.colorScheme, .dark)   // the radar map is dark, so the Radar tab never uses light colors
                .tabItem { Label("Radar", systemImage: "dot.radiowaves.left.and.right") }.tag(Tab.radar)
            WarningsView()
                .tabItem { Label("Warnings", systemImage: "exclamationmark.triangle") }.tag(Tab.warnings)
                .badge(model.alerts.filter { $0.kind == .warning }.count)
            DetailsView()
                .tabItem { Label("Details", systemImage: "thermometer.medium") }.tag(Tab.details)
            MoreView()
                .tabItem { Label("More", systemImage: "ellipsis.circle") }.tag(Tab.more)
        }
        .onChange(of: model.deepLink) { _, l in
            switch l ?? "" { case "radar": tab = .radar; case "warnings", "alerts": tab = .warnings; case "today": tab = .today; default: break }
            model.deepLink = nil
        }
        .onAppear {
            let a = UITabBarAppearance(); a.configureWithOpaqueBackground()
            a.backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)
            a.backgroundColor = UIColor(Wp.ground).withAlphaComponent(0.94)
            a.shadowColor = UIColor.black.withAlphaComponent(0.18)
            UITabBar.appearance().standardAppearance = a; UITabBar.appearance().scrollEdgeAppearance = a
        }
    }
}

// MARK: - light glass

/// A light glass surface: thin blur, a faint top highlight and a hairline edge. Not heavy, not shiny.
struct Glass: ViewModifier {
    var radius: CGFloat = 22
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(.ultraThinMaterial.opacity(0.72), in: shape)
            .background(Wp.surface.opacity(0.82), in: shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
    }
}
extension View { func glass(_ r: CGFloat = 22) -> some View { modifier(Glass(radius: r)) } }

/// A card on glass with the usual side margin.
struct GlassCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .glass().padding(.horizontal, 16)
    }
}

extension Units { var speed: String { self == .us ? "mph" : "km/h" } }

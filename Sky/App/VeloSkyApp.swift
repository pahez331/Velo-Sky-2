import SwiftUI

@main
struct VeloSkyApp: App {
    @StateObject private var store = WeatherStore()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .task { await store.refresh() }
                .onChange(of: phase) { _, p in
                    if p == .active { Task { await store.refreshIfNeeded() } }
                    if p == .background { BackgroundRefresh.schedule() }
                }
        }
        .backgroundTask(.appRefresh(BackgroundRefresh.id)) { await BackgroundRefresh.run() }
    }
}

enum AppTab: CaseIterable {
    case weather, rain, map, warnings, settings
    var title: String {
        switch self { case .weather: "Wetter"; case .rain: "Regen"; case .map: "Karten"; case .warnings: "Warnungen"; case .settings: "Einstellungen" }
    }
    var icon: String {
        switch self {
        case .weather: "cloud.sun.fill"
        case .rain: "cloud.rain.fill"
        case .map: "square.3.layers.3d"
        case .warnings: "exclamationmark.triangle"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: WeatherStore
    @State private var tab: AppTab = .weather

    var body: some View {
        ZStack(alignment: .bottom) {
            WeatherBackground(condition: store.backgroundCondition, icon: store.nowState.icon,
                              night: store.isNight, animate: (tab == .weather || tab == .rain) && !store.lowPower)
            Group {
                switch tab {
                case .weather: WeatherView(openMap: { tab = .map }, openWarnings: { tab = .warnings })
                case .rain: PrecipView(openMap: { tab = .map })
                case .map: MapTab()
                case .warnings: WarningsView()
                case .settings: SettingsView()
                }
            }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 76) }
            tabBar
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).font(.system(size: 24)).symbolRenderingMode(.multicolor).frame(height: 28)
                        Text(t.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, minHeight: 58)
                    .foregroundStyle(.white)
                    .background(Capsule().fill(tab == t ? Theme.tabSelected : .clear))
                    .overlay(alignment: .topTrailing) {
                        if t == .warnings, !store.warnings.isEmpty {
                            Circle().fill(Theme.warn).frame(width: 9, height: 9).offset(x: -18, y: 6)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.title)
            }
        }
        .padding(6)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .overlay(Capsule().stroke(Color(hex: 0x6E93B6), lineWidth: 1))
        .padding(.horizontal, 14)
        .padding(.bottom, 2)
    }
}

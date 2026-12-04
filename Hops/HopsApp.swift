import SwiftUI

@main
struct HopsApp: App {
    @StateObject private var player = PlayerService()
    @StateObject private var auth = AuthService()
    @StateObject private var theme = Theme()
    @StateObject private var ui = UIState()
    @StateObject private var toasts = ToastCenter()
    @StateObject private var nav = NavModel()
    @StateObject private var actions = SongActionCenter()
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("perfOverlay") private var perfOverlay = false

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "system": return nil
        default: return .dark
        }
    }

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Covers are fetched once and kept: scrolling and tab switches don't download them again.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 400 << 20)
        // Lists sit on the animated backdrop: their rows must not paint the opaque system
        // background (the black bands seen over the cover glow).
        UITableView.appearance().backgroundColor = .clear
        UITableViewCell.appearance().backgroundColor = .clear
        UICollectionView.appearance().backgroundColor = .clear
        UICollectionViewCell.appearance().backgroundColor = .clear
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
                .environmentObject(ui)
                .environmentObject(toasts)
                .environmentObject(nav)
                .environment(\.toasts, toasts)
                .environment(\.songActions, actions)
                .tint(theme.accent)
                .accentColor(theme.accent)
                .toggleStyle(AccentToggleStyle())
                .preferredColorScheme(scheme)
                .onAppear {
                    actions.attach(player: player, auth: auth, ui: ui, toasts: toasts, nav: nav)
                    PerfOverlayController.shared.setEnabled(perfOverlay, ui: ui, player: player)
                }
                .onChange(of: scenePhase) { PlaybackLog.shared.add("app \($0)") }
                .onChange(of: perfOverlay) { PerfOverlayController.shared.setEnabled($0, ui: ui, player: player) }
        }
    }
}

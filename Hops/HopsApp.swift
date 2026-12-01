import SwiftUI

@main
struct HopsApp: App {
    @StateObject private var player = PlayerService()
    @StateObject private var auth = AuthService()
    @StateObject private var theme = Theme()
    @StateObject private var ui = UIState()
    @StateObject private var toasts = ToastCenter()
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("perfOverlay") private var perfOverlay = false

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "system": return nil
        default: return .dark
        }
    }

    init() {
        // Covers are fetched once and kept: scrolling and tab switches don't download them again.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 400 << 20)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
                .environmentObject(ui)
                .environmentObject(toasts)
                .environment(\.toasts, toasts)
                .tint(theme.accent)
                .accentColor(theme.accent)
                .toggleStyle(AccentToggleStyle())
                .preferredColorScheme(scheme)
                .onAppear { PerfOverlayController.shared.setEnabled(perfOverlay, ui: ui, player: player) }
                .onChange(of: perfOverlay) { PerfOverlayController.shared.setEnabled($0, ui: ui, player: player) }
        }
    }
}

import SwiftUI

@main
struct HopsApp: App {
    @StateObject private var player = PlayerService()
    @StateObject private var auth = AuthService()
    @StateObject private var theme = Theme()
    @StateObject private var ui = UIState()
    @AppStorage("appearance") private var appearance = "dark"

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "system": return nil
        default: return .dark
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
                .environmentObject(ui)
                .tint(theme.accent)
                .preferredColorScheme(scheme)
        }
    }
}

import SwiftUI

@main
struct HopsApp: App {
    @StateObject private var player = PlayerService()
    @StateObject private var auth = AuthService()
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
                .preferredColorScheme(scheme)
        }
    }
}

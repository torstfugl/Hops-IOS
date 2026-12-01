import SwiftUI

@main
struct HopsApp: App {
    @StateObject private var player = PlayerService()
    @StateObject private var auth = AuthService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(auth)
        }
    }
}

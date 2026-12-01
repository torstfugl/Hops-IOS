import SwiftUI

@main
struct HopsApp: App {
    @StateObject private var player = PlayerService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
        }
    }
}

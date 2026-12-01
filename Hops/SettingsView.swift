import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("autoplay") private var autoplay = true
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    if auth.signedIn {
                        Label("Signed in to YouTube Music", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                        if auth.expired {
                            Button("Sign in again") { auth.showSignIn = true }
                        }
                        Button("Sign out", role: .destructive) { confirmSignOut = true }
                    } else {
                        Button { auth.showSignIn = true } label: { Label("Sign in with Google", systemImage: "person.crop.circle") }
                        Text("Your library, liked songs and personalised Home.").font(.footnote).foregroundColor(.secondary)
                    }
                }

                Section("Appearance") {
                    Picker("Theme", selection: $appearance) {
                        Text("Dark").tag("dark")
                        Text("Light").tag("light")
                        Text("System").tag("system")
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle("Autoplay similar songs", isOn: $autoplay)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("When the queue runs out, keep playing songs like the last one.")
                }

                Section("Privacy") {
                    Button("Clear recently played") { player.clearRecent() }
                    Button("Clear search history") { UserDefaults.standard.removeObject(forKey: "recentSearches") }
                }

                Section("Lyrics") {
                    Text("Word-by-word lyrics from Unison, line-synced lyrics from LRCLib, and YouTube Music's own as a fallback.")
                        .font(.footnote).foregroundColor(.secondary)
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Text("An unofficial iPhone port of Hops (ytm-rs), GPL-3.0. Not affiliated with YouTube or Google.")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Sign out of YouTube Music?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { auth.signOut() }
            }
        }
    }
}

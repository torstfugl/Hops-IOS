import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService
    @EnvironmentObject var theme: Theme
    @Environment(\.toasts) private var toasts
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("audioMode") private var audioMode = "pause"
    @AppStorage("coverBackground") private var coverBackground = true
    @AppStorage("ambientLight") private var ambientLight = true
    @AppStorage("autoHideControls") private var autoHideControls = true
    @AppStorage("seekKnobAlways") private var seekKnobAlways = false
    @AppStorage("perfOverlay") private var perfOverlay = false
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true
    @State private var confirmSignOut = false
    @State private var confirmClearRecent = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    if auth.signedIn {
                        Label("Signed in to YouTube Music", systemImage: "checkmark.circle.fill")
                        if auth.expired {
                            Button("Sign in again") { auth.showSignIn = true }
                        }
                        Button("Sign out") { confirmSignOut = true }
                    } else {
                        Button { auth.showSignIn = true } label: { Label("Sign in with Google", systemImage: "person.crop.circle") }
                        Text("Your library, liked songs and personalised Home.").font(.footnote).foregroundColor(.secondary)
                    }
                }

                Section("Accent colour") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 14) {
                        ForEach(AccentChoice.allCases.filter { $0 != .custom }) { choice in
                            Button {
                                if theme.choice != choice { Haptics.selection() }
                                theme.choice = choice
                            } label: {
                                VStack(spacing: 5) {
                                    swatch(choice)
                                        .frame(width: 34, height: 34)
                                        .overlay(Circle().stroke(Color.primary, lineWidth: theme.choice == choice ? 3 : 0).padding(-3))
                                    Text(choice.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                    ColorPicker("Custom colour", selection: $theme.custom, supportsOpacity: false)
                }

                Section("Appearance") {
                    Picker("Theme", selection: $appearance) {
                        Text("Dark").tag("dark")
                        Text("Light").tag("light")
                        Text("System").tag("system")
                    }
                    .pickerStyle(.segmented)
                }

                Section("Now playing") {
                    Toggle("Animated cover background", isOn: $coverBackground)
                    Toggle("Ambient light", isOn: $ambientLight)
                    Toggle("Auto-hide controls on lyrics", isOn: $autoHideControls)
                    Toggle("Always show the seek knob", isOn: $seekKnobAlways)
                }

                Section {
                    Toggle("Autoplay similar songs", isOn: $autoplay)
                    Toggle("Haptics", isOn: $hapticsEnabled)
                    Picker("Other apps' audio", selection: $audioMode) {
                        Text("Pause it").tag("pause")
                        Text("Play together").tag("mix")
                        Text("Lower its volume").tag("duck")
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Autoplay keeps playing songs like the last one when the queue runs out. \"Play together\" lets Hops play over another app's audio instead of pausing it; the lock screen controls may then stay with the other app, and an app that doesn't allow mixing (most music and video apps) still stops Hops if it starts after.")
                }

                DownloadsSettingsSection()

                Section("Privacy") {
                    Button("Clear recently played") { confirmClearRecent = true }
                        .confirmationDialog("Clear recently played?", isPresented: $confirmClearRecent, titleVisibility: .visible) {
                            Button("Clear recently played", role: .destructive) {
                                player.clearRecent()
                                toasts?.show("Recently played cleared", icon: "trash")
                            }
                        } message: {
                            Text("The songs under Library › Recently played are removed from this iPhone.")
                        }
                    Button("Clear search history") {
                        UserDefaults.standard.removeObject(forKey: "recentSearches")
                        toasts?.show("Search history cleared", icon: "trash")
                    }
                }

                Section("Lyrics") {
                    Text("Word-by-word lyrics from Unison, line-synced lyrics from LRCLib, and YouTube Music's own as a fallback.")
                        .font(.footnote).foregroundColor(.secondary)
                }

                Section("Developer") {
                    Toggle("Performance overlay", isOn: $perfOverlay)
                    Text("Frame rate, dropped frames, main-thread stalls and the animated background's cost, in a small box at the top.")
                        .font(.footnote).foregroundColor(.secondary)
                    NavigationLink("Playback log") { PlaybackLogView() }
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Text("An unofficial iPhone port of Hops (ytm-rs), GPL-3.0. Not affiliated with YouTube or Google.")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .bottomBarInset()
            .background(AmbientTint(tab: .settings))
            .navigationTitle("Settings")
            .confirmationDialog("Sign out of YouTube Music?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { auth.signOut() }
            }
        }
    }

    @ViewBuilder private func swatch(_ choice: AccentChoice) -> some View {
        if let c = choice.preset {
            Circle().fill(c)
        } else {
            Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .teal, .blue, .purple, .red], center: .center))
        }
    }
}

import SwiftUI

/// Settings: the account at the top, then frosted glass cards of rows (see
/// SettingsComponents.swift) over the animated cover backdrop.
struct SettingsView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService
    @EnvironmentObject var theme: Theme
    @Environment(\.toasts) private var toasts
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("audioMode") private var audioMode = "pause"
    @AppStorage("duckLevel") private var duckLevel = 0.4
    @AppStorage("musicGain") private var musicGain = 1.0
    @AppStorage("coverBackground") private var coverBackground = true
    @AppStorage("backdropPulse") private var backdropPulse = true
    @AppStorage("ambientLight") private var ambientLight = true
    @AppStorage("autoHideControls") private var autoHideControls = true
    @AppStorage("seekKnobAlways") private var seekKnobAlways = false
    @AppStorage("perfOverlay") private var perfOverlay = false
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true
    @AppStorage("lyricLetterWave") private var lyricLetterWave = true
    @State private var confirmSignOut = false
    @State private var confirmClearRecent = false

    private static let themeOptions: [SettingsOption] = [
        SettingsOption(tag: "dark", title: "Dark", icon: "moon.fill"),
        SettingsOption(tag: "light", title: "Light", icon: "sun.max.fill"),
        SettingsOption(tag: "system", title: "System", icon: "circle.lefthalf.filled"),
    ]

    private static let audioModeOptions: [SettingsOption] = [
        SettingsOption(tag: "pause", title: "Pause it"),
        SettingsOption(tag: "mix", title: "Play together"),
        SettingsOption(tag: "duck", title: "Lower its volume"),
    ]

    var body: some View {
        NavigationStack {
            scroll
                .bottomBarInset()
                .background(AmbientTint(tab: .settings))
                .navigationTitle("Settings")
                .confirmationDialog("Sign out of YouTube Music?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                    Button("Sign out", role: .destructive) { auth.signOut() }
                }
                .onChange(of: audioMode) { _ in Haptics.selection() }
        }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                SettingsAccountCard(signOut: { confirmSignOut = true })
                appearanceSection
                nowPlayingSection
                playbackSection
                DownloadsSettingsCard()
                privacySection
                lyricsSection
                developerSection
                aboutSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        SettingsSection("Appearance") {
            themeRow
            SettingsDivider()
            accentRows
            SettingsDivider()
            customColourRow
        }
    }

    private var themeRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsRowLabel(icon: "circle.lefthalf.filled", tint: SettingsTint.theme, title: "Theme")
            SettingsSegmented(options: Self.themeOptions, selection: $appearance)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private var accentRows: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRowLabel(icon: "paintpalette.fill", tint: SettingsTint.appearance, title: "Accent colour",
                             subtitle: "Switches, buttons, the seek bar and highlights.")
            AccentPreview()
            AccentSwatchGrid()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private var customColourRow: some View {
        ColorPicker(selection: $theme.custom, supportsOpacity: false) {
            SettingsRowLabel(icon: "eyedropper.halffull", tint: SettingsTint.appearance, title: "Custom colour",
                             subtitle: theme.choice == .custom ? "In use" : "Pick any colour")
        }
        .settingsRowFrame()
    }

    // MARK: Now playing

    private var nowPlayingSection: some View {
        SettingsSection("Now Playing") {
            SettingsToggleRow(icon: "sparkles.rectangle.stack.fill", tint: SettingsTint.nowPlaying,
                              title: "Animated cover background", isOn: $coverBackground)
            SettingsDivider()
            SettingsToggleRow(icon: "waveform", tint: SettingsTint.nowPlaying,
                              title: "Pulse with the music",
                              subtitle: "The animated background swells with the beat.", isOn: $backdropPulse)
            SettingsDivider()
            SettingsToggleRow(icon: "light.max", tint: SettingsTint.nowPlaying,
                              title: "Ambient light", isOn: $ambientLight)
            SettingsDivider()
            SettingsToggleRow(icon: "quote.bubble.fill", tint: SettingsTint.nowPlaying,
                              title: "Auto-hide controls on lyrics", isOn: $autoHideControls)
            SettingsDivider()
            SettingsToggleRow(icon: "slider.horizontal.below.rectangle", tint: SettingsTint.nowPlaying,
                              title: "Always show the seek knob", isOn: $seekKnobAlways)
        }
    }

    // MARK: Playback

    private static let playbackFooter = "Autoplay keeps playing songs like the last one when the queue runs out. \"Play together\" lets Hops play over another app's audio instead of pausing it, turned down to the level you choose while the other app plays; the lock screen controls may then stay with the other app, and an app that doesn't allow mixing (most music and video apps) still stops Hops if it starts after. Music level turns all of Hops' music down, under the system volume."

    private var playbackSection: some View {
        SettingsSection("Playback", footer: Self.playbackFooter) {
            SettingsToggleRow(icon: "infinity", tint: SettingsTint.playback,
                              title: "Autoplay similar songs", isOn: $autoplay)
            SettingsDivider()
            SettingsToggleRow(icon: "hand.tap.fill", tint: SettingsTint.playback,
                              title: "Haptics", isOn: $hapticsEnabled)
            SettingsDivider()
            SettingsMenuRow(icon: "speaker.wave.2.fill", tint: SettingsTint.playback,
                            title: "Other apps' audio", options: Self.audioModeOptions, selection: $audioMode)
            if audioMode == "mix" {
                SettingsDivider()
                SettingsSliderRow(icon: "speaker.wave.1.fill", tint: SettingsTint.playback,
                                  title: "Music volume while other audio plays",
                                  subtitle: "Hops turns down to this while another app plays alongside it.",
                                  value: $duckLevel, range: 0.1...1.0)
            }
            SettingsDivider()
            SettingsSliderRow(icon: "slider.horizontal.3", tint: SettingsTint.playback,
                              title: "Music level", value: $musicGain, range: 0.3...1.0)
        }
        .animation(.easeInOut(duration: 0.2), value: audioMode)
    }

    // MARK: Privacy

    private var privacySection: some View {
        SettingsSection("Privacy") {
            clearRecentRow
            SettingsDivider()
            SettingsButtonRow(icon: "magnifyingglass", tint: SettingsTint.privacy, title: "Clear search history") {
                clearSearchHistory()
            }
        }
    }

    private var clearRecentRow: some View {
        SettingsButtonRow(icon: "clock.arrow.circlepath", tint: SettingsTint.privacy, title: "Clear recently played") {
            confirmClearRecent = true
        }
        .confirmationDialog("Clear recently played?", isPresented: $confirmClearRecent, titleVisibility: .visible) {
            Button("Clear recently played", role: .destructive) { clearRecent() }
        } message: {
            Text("The songs under Library › Recently played are removed from this iPhone.")
        }
    }

    private func clearRecent() {
        player.clearRecent()
        Haptics.success()
        toasts?.show("Recently played cleared", icon: "trash")
    }

    private func clearSearchHistory() {
        UserDefaults.standard.removeObject(forKey: "recentSearches")
        Haptics.success()
        toasts?.show("Search history cleared", icon: "trash")
    }

    // MARK: Lyrics

    private var lyricsSection: some View {
        SettingsSection("Lyrics") {
            SettingsRowLabel(icon: "music.mic", tint: SettingsTint.lyrics, title: "Sources",
                             subtitle: "Word-by-word lyrics from Unison, line-synced lyrics from LRCLib, and YouTube Music's own as a fallback.")
                .settingsRowFrame()
                .accessibilityElement(children: .combine)
            SettingsDivider()
            SettingsToggleRow(icon: "textformat.abc", tint: SettingsTint.lyrics,
                              title: "Letter animation",
                              subtitle: "Letters rise as they're sung and words pop in. Off with Reduce Motion.",
                              isOn: $lyricLetterWave)
        }
    }

    // MARK: Developer

    private var developerSection: some View {
        SettingsSection("Developer") {
            SettingsToggleRow(icon: "gauge.with.dots.needle.33percent", tint: SettingsTint.developer,
                              title: "Performance overlay",
                              subtitle: "Frame rate, dropped frames, main-thread stalls and the animated background's cost, in a small box at the top.",
                              isOn: $perfOverlay)
            SettingsDivider()
            SettingsLinkRow(icon: "doc.text.magnifyingglass", tint: SettingsTint.developer, title: "Playback log") {
                PlaybackLogView()
            }
            SettingsDivider()
            SettingsValueRow(icon: "app.badge", tint: SettingsTint.developer, title: "Bundle ID",
                             value: Bundle.main.bundleIdentifier ?? "unknown")
        }
    }

    // MARK: About

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var aboutSection: some View {
        SettingsSection("About", footer: "An unofficial iPhone port of Hops (ytm-rs), GPL-3.0. Not affiliated with YouTube or Google.") {
            SettingsValueRow(icon: "info.circle.fill", tint: SettingsTint.about, title: "Version", value: version)
            SettingsDivider()
            SettingsValueRow(icon: "checkmark.seal.fill", tint: SettingsTint.about, title: "Licence", value: "GPL-3.0")
        }
    }
}

// MARK: Account

/// The card at the top: who is signed in (with Sign in again when the session has expired,
/// and Sign out), or the invitation to sign in.
private struct SettingsAccountCard: View {
    @EnvironmentObject private var auth: AuthService
    @EnvironmentObject private var theme: Theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let signOut: () -> Void

    init(signOut: @escaping () -> Void) {
        self.signOut = signOut
    }

    private var animation: Animation? {
        reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85)
    }

    var body: some View {
        SettingsCard {
            if auth.signedIn {
                signedIn
            } else {
                signedOut
            }
        }
        .animation(animation, value: auth.signedIn)
        .animation(animation, value: auth.expired)
    }

    // Signed in

    private var signedIn: some View {
        VStack(spacing: 0) {
            profile
            if auth.expired {
                SettingsDivider(inset: 16)
                SettingsButtonRow(icon: "arrow.clockwise", tint: SettingsTint.warning, title: "Sign in again",
                                  subtitle: "YouTube Music signed this iPhone out.") {
                    Haptics.impact()
                    auth.showSignIn = true
                }
            }
            SettingsDivider(inset: 16)
            SettingsButtonRow(icon: "rectangle.portrait.and.arrow.right", tint: SettingsTint.destructive,
                              title: "Sign out", destructive: true) {
                signOut()
            }
        }
    }

    private var profile: some View {
        HStack(spacing: 14) {
            avatar
            VStack(alignment: .leading, spacing: 4) {
                Text("YouTube Music")
                    .font(.title3.weight(.bold))
                    .foregroundColor(.primary)
                status
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }

    private var avatar: some View {
        Circle()
            .fill(theme.accent)
            .frame(width: 58, height: 58)
            .overlay(
                Image(systemName: "person.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(theme.onAccent)
            )
            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .accessibilityHidden(true)
    }

    private var statusColor: Color { auth.expired ? SettingsTint.warning : Color.green }
    private var statusText: String { auth.expired ? "Session expired" : "Signed in with Google" }

    private var status: some View {
        HStack(spacing: 6) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            Text(statusText)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    // Signed out

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                placeholderAvatar
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sign in to YouTube Music")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("Your library, liked songs and personalised Home.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            signInButton
        }
        .padding(16)
    }

    private var placeholderAvatar: some View {
        Circle()
            .fill(Color.primary.opacity(0.1))
            .frame(width: 58, height: 58)
            .overlay(
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundColor(.secondary)
            )
            .accessibilityHidden(true)
    }

    private var signInButton: some View {
        Button {
            Haptics.impact()
            auth.showSignIn = true
        } label: {
            Label("Sign in with Google", systemImage: "person.crop.circle.badge.plus")
        }
        .buttonStyle(AccentButtonStyle())
    }
}

// MARK: Downloads

/// Settings › Downloads: the switch, how many songs and how much space, and Remove all.
/// A view of its own so only it redraws as downloads progress. (The card version of
/// `DownloadsSettingsSection`, with the same key and behaviour.)
private struct DownloadsSettingsCard: View {
    @ObservedObject private var store = DownloadStore.shared
    @AppStorage(DownloadsFeature.key) private var enabled = true
    @Environment(\.toasts) private var toasts
    @State private var confirmRemoveAll = false

    private static let footer = "Downloaded songs play without a connection, from Library › Downloads. Turning downloads off hides the Download buttons; songs already downloaded stay until you remove them."

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file)
    }

    private var hasAny: Bool { !store.items.isEmpty || !store.active.isEmpty }

    var body: some View {
        SettingsSection("Downloads", footer: Self.footer) {
            SettingsToggleRow(icon: "arrow.down.circle.fill", tint: SettingsTint.downloads,
                              title: "Downloads", badge: "Beta", isOn: $enabled)
            SettingsDivider()
            SettingsValueRow(icon: "music.note.list", tint: SettingsTint.downloads,
                             title: "Downloaded songs", value: "\(store.items.count)")
            SettingsDivider()
            SettingsValueRow(icon: "internaldrive.fill", tint: SettingsTint.downloads,
                             title: "Space used", value: sizeText)
            if hasAny {
                SettingsDivider()
                removeAllRow
            }
        }
    }

    private var removeAllRow: some View {
        SettingsButtonRow(icon: "trash.fill", tint: SettingsTint.destructive, title: "Remove all downloads", destructive: true) {
            confirmRemoveAll = true
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove all downloads", role: .destructive) { removeAll() }
        } message: {
            Text("The downloaded songs are deleted from this iPhone. They still play with a connection.")
        }
    }

    private func removeAll() {
        let running: [String] = Array(store.active.keys)
        for id in running { store.cancel(id) }
        store.removeAll()
        Haptics.success()
        toasts?.show("All downloads removed", icon: "trash")
    }
}

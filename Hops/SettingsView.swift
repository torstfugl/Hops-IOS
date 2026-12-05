import SwiftUI

/// Settings: the account card at the top, then frosted glass cards of plain rows (see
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
        SettingsOption(tag: "dark", title: "Dark"),
        SettingsOption(tag: "light", title: "Light"),
        SettingsOption(tag: "system", title: "System"),
    ]

    private static let audioModeOptions: [SettingsOption] = [
        SettingsOption(tag: "pause", title: "Pause"),
        SettingsOption(tag: "mix", title: "Mix"),
        SettingsOption(tag: "duck", title: "Lower others"),
    ]

    var body: some View {
        NavigationStack {
            scroll
                .bottomBarInset()
                .background(AmbientTint(tab: .settings))
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.large)
                .confirmationDialog("Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                    Button("Sign out", role: .destructive) { auth.signOut() }
                }
                .onChange(of: audioMode) { _ in Haptics.selection() }
        }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                SettingsAccountCard(signOut: { confirmSignOut = true })
                    .fadeIn(delay: 0)
                Group {
                    themeSection
                    accentSection
                }
                .fadeIn(delay: 0.05)
                Group {
                    nowPlayingSection
                    playbackSection
                }
                .fadeIn(delay: 0.1)
                Group {
                    DownloadsSettingsCard()
                    privacySection
                    lyricsSection
                    developerSection
                    aboutSection
                }
                .fadeIn(delay: 0.15)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    // MARK: Appearance

    private var themeSection: some View {
        SettingsSection("Theme") {
            SettingsSegmented(options: Self.themeOptions, selection: $appearance)
                .padding(8)
        }
    }

    private var accentSection: some View {
        SettingsSection("Accent") {
            VStack(spacing: 18) {
                AccentPreview()
                AccentSwatchGrid()
            }
            .padding(SettingsMetrics.rowPadding)
            SettingsDivider()
            customColourRow
        }
    }

    private var customColourRow: some View {
        ColorPicker(selection: $theme.custom, supportsOpacity: false) {
            SettingsRowLabel(title: "Custom", badge: theme.choice == .custom ? "In use" : nil)
        }
        .settingsRowFrame()
    }

    // MARK: Now playing

    private var nowPlayingSection: some View {
        SettingsSection("Now Playing") {
            SettingsToggleRow(title: "Animated background", isOn: $coverBackground)
            SettingsDivider()
            SettingsToggleRow(title: "Beat pulse", isOn: $backdropPulse)
            SettingsDivider()
            SettingsToggleRow(title: "Ambient light", isOn: $ambientLight)
            SettingsDivider()
            SettingsToggleRow(title: "Auto-hide on lyrics", isOn: $autoHideControls)
            SettingsDivider()
            SettingsToggleRow(title: "Show seek knob", isOn: $seekKnobAlways)
        }
    }

    // MARK: Playback

    private var playbackSection: some View {
        SettingsSection("Playback") {
            SettingsToggleRow(title: "Autoplay", isOn: $autoplay)
            SettingsDivider()
            SettingsToggleRow(title: "Haptics", isOn: $hapticsEnabled)
            SettingsDivider()
            SettingsMenuRow(title: "Other audio", options: Self.audioModeOptions, selection: $audioMode)
            if audioMode == "mix" {
                SettingsDivider()
                SettingsSliderRow(title: "Mix level", value: $duckLevel, range: 0.1...1.0)
            }
            SettingsDivider()
            SettingsSliderRow(title: "Music level", value: $musicGain, range: 0.3...1.0)
        }
        .animation(.easeInOut(duration: 0.2), value: audioMode)
    }

    // MARK: Privacy

    private var privacySection: some View {
        SettingsSection("Privacy") {
            clearRecentRow
            SettingsDivider()
            SettingsButtonRow(title: "Clear search history") {
                clearSearchHistory()
            }
        }
    }

    private var clearRecentRow: some View {
        SettingsButtonRow(title: "Clear recently played") {
            confirmClearRecent = true
        }
        .confirmationDialog("Clear recently played?", isPresented: $confirmClearRecent, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { clearRecent() }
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
            SettingsToggleRow(title: "Letter animation", isOn: $lyricLetterWave)
            SettingsDivider()
            SettingsValueRow(title: "Sources", value: "Unison, LRCLib, YouTube")
        }
    }

    // MARK: Developer

    private var developerSection: some View {
        SettingsSection("Developer") {
            SettingsToggleRow(title: "Performance overlay", isOn: $perfOverlay)
            SettingsDivider()
            SettingsLinkRow(title: "Playback log") {
                PlaybackLogView()
            }
            SettingsDivider()
            SettingsValueRow(title: "Bundle ID", value: Bundle.main.bundleIdentifier ?? "unknown")
        }
    }

    // MARK: About

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var aboutSection: some View {
        SettingsSection("About", footer: "Not affiliated with YouTube or Google.") {
            SettingsValueRow(title: "Version", value: version)
            SettingsDivider()
            SettingsValueRow(title: "Licence", value: "GPL-3.0")
        }
    }
}

// MARK: Account

/// The hero card at the top: the avatar, YouTube Music and whether it's signed in, then
/// Sign in, Sign in again (when the session has expired) or Sign out.
private struct SettingsAccountCard: View {
    @EnvironmentObject private var auth: AuthService
    @EnvironmentObject private var theme: Theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    let signOut: () -> Void

    init(signOut: @escaping () -> Void) {
        self.signOut = signOut
    }

    private var animation: Animation? {
        reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85)
    }

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 18) {
                profile
                actions
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(glow)
        }
        .animation(animation, value: auth.signedIn)
        .animation(animation, value: auth.expired)
    }

    /// A faint wash of the accent from the top corner.
    private var glow: some View {
        LinearGradient(
            colors: [theme.accent.opacity(0.16), theme.accent.opacity(0)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .allowsHitTesting(false)
    }

    // Profile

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
        .accessibilityElement(children: .combine)
    }

    private var avatar: some View {
        Circle()
            .fill(avatarFill)
            .frame(width: 60, height: 60)
            .overlay(
                Image(systemName: "person.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(auth.signedIn ? theme.onAccent : Color.secondary)
            )
            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.2), radius: 6, x: 0, y: 3)
            .accessibilityHidden(true)
    }

    private var avatarFill: Color {
        auth.signedIn ? theme.accent : Color.primary.opacity(0.1)
    }

    private var statusColor: Color {
        if !auth.signedIn { return Color.secondary }
        return auth.expired ? SettingsTint.warning : Color.green
    }

    private var statusText: String {
        if !auth.signedIn { return "Not signed in" }
        return auth.expired ? "Session expired" : "Signed in"
    }

    private var status: some View {
        HStack(spacing: 6) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            Text(statusText)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    // Buttons

    @ViewBuilder
    private var actions: some View {
        if !auth.signedIn {
            signInButton(title: "Sign in")
        } else if auth.expired {
            // Side by side, or stacked at accessibility text sizes so neither label truncates.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                signInButton(title: "Sign in again")
                signOutButton
            }
        } else {
            signOutButton
        }
    }

    private func signInButton(title: String) -> some View {
        Button {
            Haptics.impact()
            auth.showSignIn = true
        } label: {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .buttonStyle(AccentButtonStyle())
    }

    private var signOutButton: some View {
        Button {
            Haptics.selection()
            signOut()
        } label: {
            Text("Sign out")
        }
        .buttonStyle(SettingsGlassButtonStyle(destructive: true))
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

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file)
    }

    private var hasAny: Bool { !store.items.isEmpty || !store.active.isEmpty }

    var body: some View {
        SettingsSection("Downloads") {
            SettingsToggleRow(title: "Downloads", badge: "Beta", isOn: $enabled)
            SettingsDivider()
            SettingsValueRow(title: "Songs", value: "\(store.items.count)")
            SettingsDivider()
            SettingsValueRow(title: "Space used", value: sizeText)
            if hasAny {
                SettingsDivider()
                removeAllRow
            }
        }
    }

    private var removeAllRow: some View {
        SettingsButtonRow(title: "Remove all", destructive: true) {
            confirmRemoveAll = true
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { removeAll() }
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

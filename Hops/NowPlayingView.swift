import SwiftUI

private enum NowPlayingPane { case art, lyrics, queue }

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var theme: Theme
    @AppStorage("autoHideControls") private var autoHide = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("ambientLight") private var ambientLight = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Room kept for the title and artist under the big cover; it grows with the text size.
    @ScaledMetric(relativeTo: .title3) private var titleReserve: CGFloat = 74
    @State private var pane: NowPlayingPane = .art
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var editMode: EditMode = .inactive
    /// The pane whose content (lyrics, queue) is mounted. It follows `pane` a moment after the
    /// morph has started, so the lyrics' timeline, their network load and the queue's list are
    /// not set up in the frames the cover and title are moving in.
    @State private var mounted: NowPlayingPane = .art
    @State private var revealTask: Task<Void, Never>?
    @State private var showRouteSheet = false
    @StateObject private var routes = AirPlayRouteController()
    @Namespace private var morph

    /// Space above the content, under the sheet's grabber.
    private static let topInset: CGFloat = 22
    /// What the big layout needs besides the cover and the title: the gaps, the seek bar,
    /// the transport row and the bottom row (see `layout(in:)`), with some slack for an
    /// error line under the title.
    private static let chromeHeight: CGFloat = 240

    var body: some View {
        ZStack {
            backdrop
            GeometryReader { geo in
                layout(in: geo.size)
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .simultaneousGesture(TapGesture().onEnded { poke() })
        .onAppear { poke() }
        .onDisappear { revealTask?.cancel() }
        .onChange(of: pane) { _ in poke() }
        .onChange(of: player.isPlaying) { _ in poke() }
        // The "⋯" menu's playlist picker and toasts.
        .nowPlayingSongActions()
    }

    private var backdrop: some View {
        ZStack {
            AmbientTint(dim: 0.55, onTop: true)
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    /// The big layout keeps the cover, title, seek bar and transport together in the upper
    /// part of the sheet, where a thumb reaches play without stretching; what height is left
    /// goes under the transport, above the compact bottom row. The cover is sized to the
    /// sheet's width and height both, so a small iPhone shrinks it rather than clip anything.
    /// With lyrics or the queue up, their pane takes the middle and the transport sits low.
    private func layout(in size: CGSize) -> some View {
        let side = artSide(for: size)
        return VStack(spacing: 0) {
            if pane == .art {
                Spacer(minLength: 4).frame(maxHeight: 30)
            }
            header(side: side).padding(.horizontal, 28)
            if pane != .art {
                paneArea
            }
            transport
            if pane == .art {
                Spacer(minLength: 12)
            }
            bottomBar
        }
        .padding(.top, Self.topInset)
        .frame(width: size.width, height: size.height, alignment: .top)
        // The morph's spring covers the header, the pane content and the transport moving
        // between the layouts, not the backdrop.
        .animation(paneAnimation, value: pane)
    }

    /// The big cover's side: the sheet's width less its margins, at most 460 pt, and no more
    /// than the height leaves once the title and the controls have their room.
    private func artSide(for size: CGSize) -> CGFloat {
        let byWidth = min(size.width - 56, 460)
        let byHeight = size.height - Self.topInset - Self.chromeHeight - titleReserve
        return max(120, min(byWidth, byHeight))
    }

    private var paneArea: some View {
        Group {
            if mounted == pane {
                paneContent.transition(.opacity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 10)
    }

    /// The seek bar and the transport row.
    private var transport: some View {
        VStack(spacing: 12) {
            ProgressSection(clock: player.clock, duration: player.duration, buffering: player.isBuffering) {
                player.seek(to: $0, precise: false)
            }
                .padding(.horizontal, 28)
            controls
        }
        .padding(.top, pane == .art ? 20 : 6)
        .opacity(controlsVisible ? 1 : 0)
        .allowsHitTesting(controlsVisible)
    }

    /// The cover and title morph between the layouts; with Reduce Motion the panes just switch.
    private var paneAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86)
    }

    /// Switches pane. The new pane's content fades in once the morph is mostly done (with
    /// Reduce Motion there is no morph: it shows at once).
    private func select(_ target: NowPlayingPane) {
        revealTask?.cancel()
        revealTask = nil
        pane = target
        if target == .art || reduceMotion {
            mounted = target
            return
        }
        mounted = .art
        revealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.3)) { mounted = target }
        }
    }

    @ViewBuilder private var paneContent: some View {
        if pane == .lyrics {
            // The lyrics fade out at their top and bottom edges themselves.
            LyricsView()
        } else {
            queuePane
        }
    }

    /// Controls show on any touch and, on the lyrics, fade away after a few seconds.
    private func poke() {
        hideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.25)) { controlsVisible = true }
        guard autoHide, !voiceOver, pane == .lyrics, player.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.4)) { controlsVisible = false } }
        }
    }

    // MARK: Header: the cover and title morph between the big and the compact layout

    @ViewBuilder private func header(side: CGFloat) -> some View {
        if pane == .art {
            VStack(alignment: .leading, spacing: 16) {
                // Centred when the height, not the width, sets its size.
                bigCover(side: side)
                    .frame(maxWidth: .infinity)
                HStack(alignment: .top, spacing: 8) {
                    titleBlock
                    songButtons
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 12) {
                smallCover
                titleBlock
                Spacer(minLength: 0)
                songButtons
            }
        }
    }

    /// The heart (a tap likes, a press and hold dislikes) and the song's "⋯" menu.
    private var songButtons: some View {
        HStack(spacing: 2) {
            NowPlayingLikeButton(track: player.current)
            NowPlayingMoreButton(track: player.current)
        }
    }

    /// The cover itself, the one view that morphs between the layouts. Both layouts ask for
    /// the same decoded image (one `pixels`), so the morph never waits on a load or a decode.
    private func coverArt(shown: CGFloat, corner: CGFloat) -> some View {
        Artwork(url: player.current?.thumbnail, pixels: 900)
            .matchedGeometryEffect(id: "cover", in: morph)
            .frame(width: shown, height: shown)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    /// Paused, the big cover eases back a little (as in Apple Music). The shrink is the
    /// matched view's own frame, so a pane switch while paused morphs from the size shown
    /// (no jump); the outer frame keeps the slot's size, so the title below doesn't move.
    /// The glow is a view of its own behind the cover that stays where it is and fades with
    /// the layout, so the moving cover carries no large shadow to blur again every frame.
    private func bigCover(side: CGFloat) -> some View {
        let shown = side * coverScale(big: true)
        return ZStack {
            coverGlow(side: shown)
            coverArt(shown: shown, corner: 14)
        }
        .frame(width: side, height: side)
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.wantsPlayback)
    }

    private var smallCover: some View {
        coverArt(shown: 52, corner: 8)
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
            .frame(width: 52, height: 52)
    }

    /// The ambient light behind the big cover (a dark shadow when it is switched off).
    private func coverGlow(side: CGFloat) -> some View {
        let color: Color = ambientLight ? theme.glow.opacity(0.55) : .black.opacity(0.35)
        return RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(color)
            .frame(width: side, height: side)
            .offset(y: 12)
            .blur(radius: 40)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func coverScale(big: Bool) -> CGFloat {
        guard big, !reduceMotion, player.current != nil, !player.wantsPlayback else { return 1 }
        return 0.9
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(player.current?.title ?? "Nothing playing").font(.title3.bold()).lineLimit(2)
            Text(player.current?.subtitle ?? "").foregroundColor(.white.opacity(0.65)).lineLimit(1)
            if let e = player.errorMessage { Text(e).font(.caption).foregroundColor(.red) }
        }
        // Only its position follows the morph: the text keeps its own size, so it isn't
        // wrapped and laid out again at every frame's width (the two copies cross-fade).
        .matchedGeometryEffect(id: "title", in: morph, properties: .position, anchor: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Playing next

    private var queuePane: some View {
        let upcoming = Array(player.queue.enumerated()).filter { $0.offset > player.index }
        return List {
            if let cur = player.current {
                Section {
                    TrackRow(track: cur, highlighted: true).listRowBackground(Color.clear)
                } header: { sectionLabel("Now playing") }
            }
            Section {
                ForEach(upcoming, id: \.offset) { i, track in
                    VStack(alignment: .leading, spacing: 8) {
                        if track.id == player.radioStart {
                            Label("Autoplay: similar songs", systemImage: "sparkles")
                                .font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.55)).padding(.top, 6)
                        }
                        Button { player.jump(to: i) } label: { TrackRow(track: track) }
                            .buttonStyle(.plain)
                            .songMenu(track, in: .queue(index: i), player: player, toasts: nil)
                    }
                    .listRowBackground(Color.clear)
                }
                .onMove { player.moveUpcoming(from: $0, to: $1) }
                .onDelete { player.removeUpcoming(at: $0) }
            } header: {
                HStack {
                    sectionLabel("Playing next")
                    Spacer()
                    Button(editMode == .active ? "Done" : "Edit") {
                        withAnimation { editMode = editMode == .active ? .inactive : .active }
                    }
                    .font(.subheadline.weight(.semibold)).textCase(nil)
                }
            } footer: {
                if upcoming.isEmpty { Text("Nothing queued. Autoplay adds similar songs when this runs out.").font(.footnote) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, $editMode)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundColor(.white.opacity(0.6)).textCase(nil)
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 34) {
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle").foregroundColor(player.shuffle ? .accentColor : .white.opacity(0.6))
            }
            .accessibilityLabel("Shuffle")
            .accessibilityValue(player.shuffle ? "On" : "Off")
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                .accessibilityLabel("Previous")
            Button { player.togglePlay() } label: { playGlyph }
                .accessibilityLabel(player.wantsPlayback ? "Pause" : "Play")
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                .accessibilityLabel("Next")
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundColor(player.repeatMode == .off ? .white.opacity(0.6) : .accentColor)
            }
            .accessibilityLabel("Repeat")
            .accessibilityValue(repeatValue)
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .font(.title3)
    }

    /// Play and pause morph into each other (scale and fade) instead of snapping; a spinner
    /// stands in while the song loads.
    private var playGlyph: some View {
        ZStack {
            if player.isLoading {
                ProgressView().tint(.white).transition(.opacity)
            } else {
                Image(systemName: player.wantsPlayback ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 64))
                    .id(player.wantsPlayback)
                    .transition(glyphTransition)
            }
        }
        .frame(width: 64, height: 64)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: player.wantsPlayback)
        .animation(.easeInOut(duration: 0.2), value: player.isLoading)
    }

    private var glyphTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity)
    }

    private var repeatValue: String {
        switch player.repeatMode {
        case .off: return "Off"
        case .all: return "All"
        case .one: return "One"
        }
    }

    // MARK: Bottom row: the lyrics and queue toggles, with the rarely used options between

    private var sleepActive: Bool { player.sleepDeadline != nil || player.sleepAtEnd }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            paneButton("text.quote", .lyrics, label: "Lyrics")
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                SleepTimerChip()
                playbackOptionsMenu
            }
            Spacer(minLength: 8)
            paneButton("list.bullet", .queue, label: "Queue")
        }
        .font(.title3)
        .padding(.horizontal, 32)
        .padding(.bottom, 8)
        .animation(.easeInOut(duration: 0.2), value: sleepActive)
        .opacity(controlsVisible ? 1 : 0)
        .allowsHitTesting(controlsVisible)
        .sheet(isPresented: $showRouteSheet) { routeSheet }
    }

    /// Where the audio plays and the sleep timer, behind one button: neither is used often.
    private var playbackOptionsMenu: some View {
        Menu {
            Button { openRoutes() } label: {
                Label("AirPlay & Bluetooth", systemImage: "airplayaudio")
            }
            Menu {
                SleepTimerMenuItems()
            } label: {
                Label(sleepActive ? "Sleep Timer (On)" : "Sleep Timer", systemImage: sleepActive ? "moon.zzz.fill" : "moon.zzz")
            }
        } label: {
            optionsGlyph
        }
        // The speaker list opens from here (on iPad, a popover pointing at the button).
        .background(routeAnchor)
        .accessibilityLabel("Playback options")
        .accessibilityHint("AirPlay and the sleep timer")
    }

    private var optionsGlyph: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.bold))
            .foregroundColor(.white.opacity(0.8))
            .frame(width: 44, height: 36)
            .contentShape(Rectangle())
    }

    private var routeAnchor: some View {
        AirPlayRouteAnchor(controller: routes)
            .frame(width: 28, height: 28)
            .opacity(0.02)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var routeSheet: some View {
        if #available(iOS 16.4, *) {
            AirPlaySheet()
                .presentationDetents([.height(260), .medium])
                .presentationBackground(.ultraThinMaterial)
        } else {
            AirPlaySheet()
                .presentationDetents([.height(260), .medium])
        }
    }

    /// Opens the system's speaker list once the menu has gone (it can't open over the menu
    /// while that is still closing), or the sheet with a picker when that list can't be had.
    private func openRoutes() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !routes.present() { showRouteSheet = true }
        }
    }

    private func paneButton(_ icon: String, _ target: NowPlayingPane, label: String) -> some View {
        let on = pane == target
        let traits: AccessibilityTraits = on ? [.isButton, .isSelected] : .isButton
        return Button {
            Haptics.selection()
            select(on ? .art : target)
        } label: {
            Image(systemName: icon)
                .foregroundColor(on ? .black : .white.opacity(0.85))
                .frame(width: 44, height: 36)
                .background(Capsule().fill(Color.white.opacity(on ? 0.9 : 0.12)))
                // Only the toggle's own tint changes here on a pane switch: a short fade,
                // not the morph's spring.
                .animation(.easeInOut(duration: 0.2), value: on)
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .accessibilityLabel(label)
        .accessibilityAddTraits(traits)
    }
}

/// The seek bar. It watches the playback clock itself, so the rest of the screen isn't
/// redrawn as the position moves. The knob only shows while you touch it, unless Settings says otherwise.
private struct ProgressSection: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    /// The player waits for data (after a seek past what has loaded, say): a small spinner
    /// between the times shows it is loading, not frozen.
    let buffering: Bool
    let seek: (Double) -> Void
    @AppStorage("seekKnobAlways") private var knobAlways = false
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0

    private var shown: Double { scrubbing ? scrubPosition : clock.position }

    var body: some View {
        VStack(spacing: 2) {
            SeekBar(
                value: shown, total: duration, alwaysKnob: knobAlways, dragging: scrubbing,
                onScrub: {
                    // The first change of a drag is the grab.
                    if !scrubbing { Haptics.selection() }
                    scrubPosition = $0
                    scrubbing = true
                },
                onCommit: {
                    seek($0)
                    scrubbing = false
                    Haptics.impact(.soft)
                }
            )
            HStack {
                Text(formatTime(shown))
                Spacer()
                if buffering && !scrubbing {
                    ProgressView()
                        .tint(.white.opacity(0.7))
                        .scaleEffect(0.6)
                        .frame(height: 12)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
                Spacer()
                Text("-" + formatTime(max(0, duration - shown)))
            }
            .font(.caption).monospacedDigit().foregroundColor(.white.opacity(0.6))
            .animation(.easeInOut(duration: 0.2), value: buffering)
        }
        // One adjustable element for VoiceOver: swipe up or down to skip 10 s either way.
        .accessibilityElement()
        .accessibilityLabel("Seek")
        .accessibilityValue("\(formatTime(shown)) of \(formatTime(duration))\(buffering ? ", loading" : "")")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if duration > 0 { seek(min(duration, clock.position + 10)) }
            case .decrement: seek(max(0, clock.position - 10))
            default: break
            }
        }
    }
}

private struct SeekBar: View {
    let value: Double
    let total: Double
    let alwaysKnob: Bool
    let dragging: Bool
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    var body: some View {
        GeometryReader { g in
            let w = max(g.size.width, 1)
            let frac = total > 0 ? min(1, max(0, value / total)) : 0
            let h: CGFloat = dragging ? 8 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22)).frame(height: h)
                Capsule().fill(Color.accentColor).frame(width: w * frac, height: h)
                if dragging || alwaysKnob {
                    Circle().fill(Color.white).frame(width: 14, height: 14).offset(x: w * frac - 7).transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { onScrub(total * min(1, max(0, $0.location.x / w))) }
                    .onEnded { onCommit(total * min(1, max(0, $0.location.x / w))) }
            )
        }
        .frame(height: 24)
        .animation(.easeOut(duration: 0.15), value: dragging)
    }
}

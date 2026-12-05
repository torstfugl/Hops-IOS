import QuartzCore
import SwiftUI

/// Loads lyrics for the song that's playing and keeps the last few.
@MainActor
final class LyricsModel: ObservableObject {
    enum State {
        case loading
        case found(PreparedLyrics)
        case none
    }

    @Published private(set) var state: State = .loading
    /// Shared by every lyrics view, so closing and reopening the lyrics (each opening is a
    /// new view) shows a song's lyrics at once instead of fetching them again.
    private static var cache: [String: Lyrics] = [:]
    /// Songs every source cleanly said it has no lyrics for, and when. Only a sure "none"
    /// is kept (a timeout or an error is asked again), and only for `missingFor`: a source's
    /// hiccup that looked like "none" doesn't hide a song's lyrics for the whole session.
    private static var missing: [String: Date] = [:]
    private static let missingFor: TimeInterval = 10 * 60

    /// The song's length isn't known yet (it is needed to match lyrics): show it loading.
    func waitForDuration() { state = .loading }

    /// No length is coming (the song couldn't be loaded): show none, without remembering it.
    func giveUp() { state = .none }

    /// Shows what is already known about this song's lyrics; false when nothing is yet.
    func showKnown(_ id: String) -> Bool {
        if let hit = Self.cache[id] { state = .found(PreparedLyrics(hit)); return true }
        if let at = Self.missing[id] {
            if Date().timeIntervalSince(at) < Self.missingFor { state = .none; return true }
            Self.missing[id] = nil
        }
        return false
    }

    /// Asks every source (see `LyricsService.search`); when one couldn't be asked and none
    /// had lyrics, asks once more a few seconds later before showing none.
    func load(_ track: Track, duration: Double) async {
        if showKnown(track.id) { return }
        state = .loading
        // The list's length first (AVPlayer's own figure can be off for these streams), then
        // the player's settled one: lyrics may match either.
        var durations = [Double]()
        if let d = track.duration { durations.append(d) }
        durations.append(duration)
        var attempt = 1
        while true {
            let result = await LyricsService.search(track, durations: durations)
            if Task.isCancelled { return }
            logSearch(track, durations: durations, result: result, attempt: attempt)
            if let lyrics = result.best {
                if Self.cache.count >= 50 { Self.cache.removeAll() }
                Self.cache[track.id] = lyrics
                state = .found(PreparedLyrics(lyrics))
                return
            }
            if !result.failed {
                // A search without a length is less sure (Unison matches by it): not kept.
                if durations.contains(where: { $0.isFinite && $0 > 0 }) { Self.rememberMissing(track.id) }
                state = .none
                return
            }
            // A source couldn't be reached: none for now, asked again when the lyrics reopen.
            if attempt >= 2 {
                state = .none
                return
            }
            attempt += 1
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled { return }
        }
    }

    private static func rememberMissing(_ id: String) {
        let now = Date()
        missing = missing.filter { now.timeIntervalSince($0.value) < missingFor }
        if missing.count >= 200 { missing.removeAll() }
        missing[id] = now
    }

    /// One line in the playback log: which source answered, and what each one said.
    private func logSearch(_ track: Track, durations: [Double], result: LyricsSearch, attempt: Int) {
        let title = track.title.count > 40 ? String(track.title.prefix(40)) + "…" : track.title
        let lengths = durations.filter { $0.isFinite && $0 > 0 }.map { "\(Int($0.rounded()))" }.joined(separator: "/")
        let outcome: String
        if let b = result.best {
            outcome = "\(b.source) \(b.sync == .word ? "word" : (b.sync == .line ? "line" : "plain"))"
        } else {
            outcome = result.failed ? "none (unsure)" : "none"
        }
        let took = String(format: "%.1f", result.elapsed)
        let again = attempt > 1 ? " (retry)" : ""
        PlaybackLog.shared.add("lyrics \"\(title)\" [\(lengths)s]\(again): \(outcome) in \(took)s | " + result.notes.joined(separator: " | "))
    }
}

struct LyricsView: View {
    @EnvironmentObject var player: PlayerService
    @StateObject private var model = LyricsModel()

    var body: some View {
        content
            .animation(.easeInOut(duration: 0.25), value: stateKey)
            .task(id: loadKey) {
                guard let t = player.current else { return }
                // Already loaded (a replay of the same song): no spinner while its length comes.
                if await model.showKnown(t.id) { return }
                // A song played from a card has no length until its stream is resolved; asking
                // without one finds nothing on LRCLib and would remember the song as having none.
                let length = t.duration ?? player.duration
                guard length > 0 else {
                    if lengthStalled { await model.load(t, duration: 0) } else { await model.waitForDuration() }
                    return
                }
                await model.load(t, duration: length)
            }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            LyricsLoadingView().transition(.opacity)
        case .none:
            NoLyricsView().transition(.opacity)
        case .found(let prepared):
            if prepared.lyrics.sync == .none {
                PlainLyricsView(lyrics: prepared.lyrics).transition(.opacity)
            } else {
                SyncedLyricsView(prepared: prepared).transition(.opacity)
            }
        }
    }

    /// Which of the states shows, for the fade between them.
    private var stateKey: Int {
        switch model.state {
        case .loading: return 0
        case .none: return 1
        case .found: return 2
        }
    }

    /// The song's length isn't known and won't be: it failed, or it isn't loading.
    private var lengthStalled: Bool {
        player.errorMessage != nil || !player.isLoading
    }

    /// Changes with the song, once more when its length becomes known, and when it stops
    /// coming.
    private var loadKey: String {
        let known = (player.current?.duration ?? player.duration) > 0
        return "\(player.current?.id ?? "")|\(known)|\(!known && lengthStalled)"
    }
}

// MARK: Look

/// Type sizes for the lyrics, from the width they have (the desktop's 3 rem, scaled to a
/// phone) and the reader's text size.
struct LyricMetrics: Equatable {
    var size: CGFloat

    /// Between one line and the next (the desktop's 2 rem of padding, a touch more).
    var lineGap: CGFloat { (size * 0.72).rounded() }
    /// Between the rows of one wrapped line.
    var rowSpacing: CGFloat { (size * 0.1).rounded() }
    /// Background vocals: a little under the desktop's three quarters of the line.
    var backingSize: CGFloat { (size * 0.7).rounded() }
    /// The glow on a word being sung: the desktop's `drop-shadow(0 0 0.8rem)` is a blur of
    /// sigma 0.4 rem, about 6 pt; a SwiftUI shadow's radius is about its sigma, so 0.2 of
    /// the type size gives the same ~6 pt here (0.27, as before, spread it a third wider
    /// and fainter).
    var glow: Double { Double(size) * 0.2 }

    static func forWidth(_ width: CGFloat, typeScale: CGFloat) -> LyricMetrics {
        let base = min(44, max(26, width * 0.092))
        return LyricMetrics(size: min(60, (base * typeScale).rounded()))
    }
}

/// How a line looks by its distance from the one being sung: lines coming up are dim,
/// lines sung dimmer, both smaller and, further off, softly out of focus.
enum LyricFalloff {
    private static let upcoming: [Double] = [0.36, 0.3, 0.25, 0.21, 0.18, 0.16]
    private static let past: [Double] = [0.3, 0.24, 0.2, 0.17, 0.15, 0.14]

    /// `rel`: the line's place against the one being sung (0), clamped to -6...6.
    static func opacity(_ rel: Int) -> Double {
        if rel == 0 { return 1 }
        let k = min(abs(rel), 6) - 1
        return rel > 0 ? upcoming[k] : past[k]
    }

    static func scale(_ rel: Int, reduceMotion: Bool) -> CGFloat {
        if rel == 0 || reduceMotion { return 1 }
        return max(0.92, 0.96 - 0.008 * CGFloat(abs(rel)))
    }

    /// Only lines two or more away blur, and only a little: a soft focus, cheap to draw.
    static func blur(_ rel: Int) -> CGFloat {
        let d = abs(rel)
        // Only lines two or three away: the rest are too dim to show it, and every blurred row
        // under the edge fade is redrawn each frame.
        if d < 2 || d > 3 { return 0 }
        return CGFloat(d - 1) * 0.6
    }
}

/// Fades the lyrics out at the top and bottom edges.
private struct LyricsEdgeFade: ViewModifier {
    func body(content: Content) -> some View {
        content.mask {
            LinearGradient(
                stops: [
                    Gradient.Stop(color: .clear, location: 0),
                    Gradient.Stop(color: .black, location: 0.08),
                    Gradient.Stop(color: .black, location: 0.84),
                    Gradient.Stop(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

// MARK: States

private struct LyricsLoadingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private static let widths: [CGFloat] = [0.82, 0.62, 0.9, 0.52, 0.74]

    var body: some View {
        GeometryReader { geo in
            bars(width: max(0, geo.size.width - 56))
                .padding(.horizontal, 28)
                .padding(.top, geo.size.height * 0.28)
        }
        .opacity(pulse ? 0.5 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading lyrics")
    }

    private func bars(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(Self.widths.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.white.opacity(i == 0 ? 0.2 : 0.1))
                    .frame(width: width * Self.widths[i], height: 24)
            }
        }
    }
}

private struct NoLyricsView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 34, weight: .semibold))
                .foregroundColor(.white.opacity(0.45))
            Text("No lyrics for this song")
                .font(.title3.bold())
                .foregroundColor(.white.opacity(0.85))
            Text("Lyrics come from Unison, LRCLib and YouTube Music.")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.5))
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct LyricsCredit: View {
    let lyrics: Lyrics
    var body: some View {
        Text("Lyrics: \(lyrics.credit ?? lyrics.source)")
            .font(.footnote.weight(.medium))
            .foregroundColor(.white.opacity(0.4))
    }
}

// MARK: Unsynced

private struct PlainLyricsView: View {
    let lyrics: Lyrics
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 24

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: (size * 0.5).rounded()) {
                Text("Not synced to the song")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white.opacity(0.45))
                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { _, line in
                    lineText(line.text)
                }
                LyricsCredit(lyrics: lyrics).padding(.top, 20)
            }
            .padding(.horizontal, 28)
            .padding(.top, 32)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(LyricsEdgeFade())
    }

    private func lineText(_ text: String) -> some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: size, weight: .bold))
            .lineSpacing((size * 0.12).rounded())
            .foregroundColor(.white.opacity(0.88))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Synced

/// Time-synced lyrics, drawn as on the desktop: big bold lines on the left, the one being
/// sung bright and full size near the upper third, word by word when the source times its
/// words, the others dimmer, smaller and softer the further they are from it.
///
/// The timeline only runs while music plays, at 60 fps (words are swept letter by letter,
/// on line-synced lyrics by estimated timing). Paused, the view still redraws when the clock moves (a seek), so the highlighted
/// line follows it. Each line redraws only when its own state changes; only the line being
/// sung follows the time from frame to frame.
private struct SyncedLyricsView: View {
    let prepared: PreparedLyrics
    @EnvironmentObject var player: PlayerService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var typeScale: CGFloat = 1
    /// Settings › Lyrics › Letter animation.
    @AppStorage("lyricLetterWave") private var letterWave = true

    var body: some View {
        GeometryReader { geo in
            SyncedLyricsTimeline(
                prepared: prepared,
                clock: player.clock,
                player: player,
                reduceMotion: reduceMotion,
                waves: letterWave && !reduceMotion,
                metrics: LyricMetrics.forWidth(geo.size.width - 56, typeScale: typeScale),
                viewport: geo.size.height
            )
        }
        .modifier(LyricsEdgeFade())
    }
}

private struct SyncedLyricsTimeline: View {
    let prepared: PreparedLyrics
    /// When the reader last dragged the lyrics: auto-scroll waits a few seconds after it.
    @State private var draggedAt = Date.distantPast
    /// Smooths the song's time from frame to frame. A reference, not observed: advancing it
    /// while the timeline draws is not a change of state.
    @State private var smoother = LyricClock()
    /// The line being sung is still moving (a line-synced line until it settles): 60 fps.
    @State private var moving = true
    /// Watched so a seek while paused (no timeline ticks then) still moves the highlight.
    @ObservedObject var clock: PlaybackClock
    @ObservedObject var player: PlayerService
    let reduceMotion: Bool
    /// Letters float and words pop on the line being sung.
    let waves: Bool
    let metrics: LyricMetrics
    let viewport: CGFloat

    /// Where the line being sung settles: the upper third.
    private static let anchor = UnitPoint(x: 0, y: 0.3)

    private var lyrics: Lyrics { prepared.lyrics }

    /// As on the desktop, the clock is shown a little ahead: 150 ms for word timing, 115 ms
    /// for line timing, so the highlight lands with the voice rather than after it.
    private var leadMs: Int { lyrics.sync == .word ? 150 : 115 }

    /// Every frame while the line being sung moves: words are swept letter by letter on
    /// line-synced lyrics too (their timing estimated). Once a line-synced line is still,
    /// 30 (only a break's dots and the next line's start are left to follow).
    private var frameInterval: Double { (lyrics.sync == .word || moving) ? 1.0 / 60.0 : 1.0 / 30.0 }

    /// Whether the line being sung at `ms` still moves.
    private func isMoving(ms: Int, active: Int?) -> Bool {
        guard let i = active, i >= 0, i < prepared.lines.count else { return false }
        let line = prepared.lines[i]
        return line.lineSynced && ms < line.settleMs
    }

    private var follow: Animation? {
        reduceMotion ? nil : Animation.spring(response: 0.6, dampingFraction: 0.86)
    }

    /// A long intro gets a row of dots before the first line, filling until it is sung.
    private var hasLeadIn: Bool { (lyrics.lines.first?.start ?? 0) >= 4000 }

    var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval, paused: !player.isPlaying)) { _ in
            scroller(ms: Int((smoother.time(raw: player.now(), playing: player.isPlaying) * 1000).rounded()) + leadMs)
        }
    }

    private func scroller(ms: Int) -> some View {
        let active = lyrics.activeIndex(at: ms)
        let nowMoving = isMoving(ms: ms, active: active)
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                lineStack(ms: ms, active: active)
                    .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in draggedAt = Date() })
            }
            .onChange(of: active) { new in
                // Hands off while the reader drags; the next line change after 3 s re-centres.
                guard Date().timeIntervalSince(draggedAt) > 3 else { return }
                let target = scrollTarget(new)
                withAnimation(follow) { proxy.scrollTo(target, anchor: Self.anchor) }
            }
            // After the update, not during it: the frame rate follows the line being sung.
            .onChange(of: nowMoving) { moving = $0 }
            // Opened mid-song: start at the line being sung, not at the top.
            // (On the next turn of the run loop: before layout, iOS 16 often ignores it.)
            .onAppear {
                moving = nowMoving
                let target = scrollTarget(active)
                DispatchQueue.main.async { proxy.scrollTo(target, anchor: Self.anchor) }
            }
        }
    }

    private func scrollTarget(_ active: Int?) -> Int {
        if let active { return active }
        return hasLeadIn ? -1 : 0
    }

    private func lineStack(ms: Int, active: Int?) -> some View {
        LazyVStack(alignment: .leading, spacing: metrics.lineGap) {
            // Room above the first line, so it starts where the line being sung settles.
            Color.clear.frame(height: max(0, viewport * 0.3 - metrics.lineGap))
            if hasLeadIn {
                leadIn(ms: ms, active: active)
            }
            ForEach(prepared.lines.indices, id: \.self) { i in
                row(i, ms: ms, active: active)
            }
            LyricsCredit(lyrics: lyrics)
            // Room below the last line, so it too can rise to the upper third.
            Color.clear.frame(height: max(0, viewport * 0.6))
        }
        .padding(.horizontal, 28)
    }

    private func leadIn(ms: Int, active: Int?) -> some View {
        let first = max(1, lyrics.lines.first?.start ?? 1)
        let waiting = active == nil
        let progress = waiting ? min(1, max(0, Double(ms) / Double(first))) : 1
        let rel = waiting ? 0 : -min(6, (active ?? 0) + 1)
        return LyricLeadInRow(progress: progress, seconds: waiting ? Double(ms) / 1000 : 0, rel: rel,
                              metrics: metrics, reduceMotion: reduceMotion)
            .equatable()
            .id(-1)
            .accessibilityHidden(true)
    }

    private func row(_ i: Int, ms: Int, active: Int?) -> some View {
        let line = prepared.lines[i]
        let rel = LyricLineView.relative(i, active: active)
        // Only the line being sung follows the time, and only if something in it does.
        let timed = rel == 0 && (!line.groups.isEmpty || !line.backing.isEmpty || line.isBreak)
        var lineMs = timed ? ms : 0
        // A line-synced line is still once its words have lit: no more redrawing it.
        if timed && line.lineSynced { lineMs = min(ms, line.settleMs) }
        return LyricLineView(line: line, index: i, rel: rel, ms: lineMs,
                             metrics: metrics, reduceMotion: reduceMotion, waves: waves)
            .equatable()
            .id(i)
            .contentShape(Rectangle())
            .onTapGesture { seek(to: line.line) }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Plays from this line")
    }

    private func seek(to line: LyricLine) {
        Haptics.selection()
        player.seek(to: Double(line.start) / 1000)
    }
}

/// The song's time for the lyrics, smooth from frame to frame. The player's own clock is
/// right on average but can arrive in steps (it follows the audio's buffers), and a letter's
/// rise lasts a few frames: the time shown runs on with the wall clock between frames and
/// is pulled toward the player's (by the time elapsed, so alike at any frame rate), never
/// backwards. A jump (a seek, a stall, a pause, a gap between frames) is followed at once.
/// Not observable on purpose: the timeline advances it as it draws.
final class LyricClock {
    private var shown: Double = -1
    private var wall: Double = 0

    /// The time to show (s), for the player's time `raw` (s) now.
    func time(raw: Double, playing: Bool) -> Double {
        let now = CACurrentMediaTime()
        let dt = now - wall
        wall = now
        guard raw.isFinite else { return max(0, shown) }
        guard playing, shown >= 0, dt >= 0, dt < 0.1 else {
            shown = raw
            return raw
        }
        let predicted = shown + dt
        let error = raw - predicted
        if abs(error) > 0.25 {
            shown = raw
            return raw
        }
        // 15% of the error per 60th of a second.
        let pull = 1 - pow(0.85, dt * 60)
        shown = max(shown, predicted + error * pull)
        return shown
    }
}

/// One line. Equatable, so SwiftUI skips redrawing it while nothing it shows has changed:
/// its text, its place against the line being sung, the type size and, for the line being
/// sung only, the time.
private struct LyricLineView: View, Equatable {
    let line: PreparedLyricLine
    let index: Int
    /// Against the line being sung: 0 for it, negative above, positive below (-6...6).
    let rel: Int
    /// The time in ms; 0 for every line but the one being sung.
    let ms: Int
    let metrics: LyricMetrics
    let reduceMotion: Bool
    /// Letters float and words pop while the line is sung.
    let waves: Bool

    nonisolated static func == (a: LyricLineView, b: LyricLineView) -> Bool {
        guard a.index == b.index, a.rel == b.rel, a.ms == b.ms else { return false }
        guard a.reduceMotion == b.reduceMotion, a.waves == b.waves, a.metrics == b.metrics else { return false }
        guard a.line.line.start == b.line.line.start, a.line.line.dur == b.line.line.dur,
              a.line.line.text == b.line.line.text else { return false }
        guard a.line.lineSynced == b.line.lineSynced, a.line.settleMs == b.line.settleMs else { return false }
        return a.line.groups.count == b.line.groups.count && a.line.backing.count == b.line.backing.count
    }

    static func relative(_ index: Int, active: Int?) -> Int {
        let a = active ?? -1
        return max(-6, min(6, index - a))
    }

    private var isActive: Bool { rel == 0 }

    /// Words not yet sung on the line being sung (the desktop's `dim_alpha` 0.3).
    static let unlit = 0.3

    private var lineAnimation: Animation {
        reduceMotion ? Animation.easeInOut(duration: 0.2) : Animation.spring(response: 0.45, dampingFraction: 0.86)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.rowSpacing + 2) {
            mainRow
            if !line.backing.isEmpty {
                wordFlow(line.backing, size: metrics.backingSize, weight: .semibold, strength: 0.78)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(LyricFalloff.opacity(rel))
        .scaleEffect(LyricFalloff.scale(rel, reduceMotion: reduceMotion), anchor: .leading)
        .blur(radius: LyricFalloff.blur(rel))
        .animation(lineAnimation, value: rel)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.isBreak ? "Instrumental" : line.line.text)
    }

    @ViewBuilder private var mainRow: some View {
        if line.isBreak {
            LyricBreakDots(progress: breakProgress, seconds: Double(ms) / 1000, active: isActive,
                           metrics: metrics, reduceMotion: reduceMotion)
        } else if !line.groups.isEmpty {
            // Line-synced lines too (their words timed by estimate): laid out by word whether sung
            // or not, so a line doesn't reflow as it starts.
            wordFlow(line.groups, size: metrics.size, weight: .bold, strength: 1)
        } else if !line.line.text.isEmpty {
            Text(line.line.text)
                .font(.system(size: metrics.size, weight: .bold))
                .lineSpacing(metrics.rowSpacing)
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// How far through an instrumental break the song is.
    private var breakProgress: Double {
        if rel < 0 { return 1 }
        guard isActive, line.line.dur > 0 else { return 0 }
        return min(1, max(0, Double(ms - line.line.start) / Double(line.line.dur)))
    }

    private func wordFlow(_ groups: [LyricWordGroup], size: CGFloat, weight: Font.Weight, strength: Double) -> some View {
        let font = Font.system(size: size, weight: weight)
        let spacing = size * 0.26
        let semibold = weight == Font.Weight.semibold
        return LyricFlowLayout(spacing: spacing, rowSpacing: metrics.rowSpacing) {
            ForEach(groups.indices, id: \.self) { g in
                groupView(groups[g], font: font, size: size, semibold: semibold, strength: strength)
            }
        }
    }

    private func groupView(_ group: LyricWordGroup, font: Font, size: CGFloat, semibold: Bool, strength: Double) -> some View {
        let pop = wobble(group, size: size)
        return HStack(spacing: 0) {
            ForEach(group.tokens.indices, id: \.self) { t in
                tokenView(group.tokens[t], font: font, size: size, semibold: semibold, strength: strength)
            }
        }
        .scaleEffect(x: pop.sx, y: 1, anchor: .center)
        .offset(x: pop.tx, y: 0)
    }

    /// The word's sideways pop as it starts (shift in points, horizontal scale); none on
    /// other lines, for long words, or with Reduce Motion.
    private func wobble(_ group: LyricWordGroup, size: CGFloat) -> (tx: CGFloat, sx: CGFloat) {
        guard isActive, waves, let first = group.tokens.first else { return (0, 1) }
        var chars = 0
        for t in group.tokens { chars += t.text.count }
        guard chars <= LyricWobble.maxChars else { return (0, 1) }
        let w = LyricWobble.at(Double(ms - first.start) / 1000)
        return (CGFloat(w.tx * LetterWave.phoneGain) * size, CGFloat(w.sx))
    }

    /// The line being sung: unsung words dim, sung ones lit by the sweep, their letters
    /// floating as it reaches them. Any other line: all of it in one colour, its dimming
    /// done by the line's opacity.
    @ViewBuilder
    private func tokenView(_ token: LyricToken, font: Font, size: CGFloat, semibold: Bool, strength: Double) -> some View {
        if isActive && waves, let shape = LetterShapes.shape(token.text, size: size, semibold: semibold) {
            KaraokeLetters(
                shape: shape,
                font: font,
                base: LyricLineView.unlit * strength,
                litOpacity: strength,
                sweep: LyricSweep.at(ms, token: token, glowRadius: metrics.glow),
                pose: LetterWave.pose(count: shape.letters.count, token: token, ms: ms, size: size),
                pad: (size * 0.15).rounded()
            )
            .transition(.identity)
        } else {
            KaraokeToken(
                text: token.text,
                font: font,
                base: (isActive ? LyricLineView.unlit : 1) * strength,
                litOpacity: isActive ? strength : 0,
                sweep: sweep(token)
            )
            .transition(.identity)
        }
    }

    private func sweep(_ token: LyricToken) -> LyricSweep {
        if isActive { return LyricSweep.at(ms, token: token, glowRadius: metrics.glow) }
        return rel < 0 ? LyricSweep.lit : LyricSweep.unlit
    }
}

/// An instrumental break: three dots that fill one by one as it runs and breathe while
/// it lasts, shrinking away just before the singing comes back.
private struct LyricBreakDots: View {
    let progress: Double
    let seconds: Double
    let active: Bool
    let metrics: LyricMetrics
    let reduceMotion: Bool

    private var dot: CGFloat { (metrics.size * 0.32).rounded() }

    var body: some View {
        HStack(spacing: (metrics.size * 0.26).rounded()) {
            ForEach(0..<3, id: \.self) { k in
                Circle()
                    .fill(Color.white)
                    .frame(width: dot, height: dot)
                    .opacity(dotOpacity(k))
            }
        }
        .scaleEffect(breath, anchor: .leading)
        .frame(height: metrics.size * 1.2, alignment: .leading)
    }

    private func dotOpacity(_ k: Int) -> Double {
        guard active else { return 1 }
        let p = min(1, max(0, progress * 3 - Double(k)))
        return 0.3 + 0.7 * p
    }

    private var breath: CGFloat {
        guard active, !reduceMotion else { return 1 }
        var s = 1 + 0.06 * sin(seconds * 2 * Double.pi / 2.4)
        if progress > 0.9 { s *= 1 - (progress - 0.9) * 2.5 }
        return CGFloat(max(0.6, s))
    }
}

/// The dots before the first line of a song with a long intro.
private struct LyricLeadInRow: View, Equatable {
    let progress: Double
    /// The time in s while the intro runs; 0 after.
    let seconds: Double
    let rel: Int
    let metrics: LyricMetrics
    let reduceMotion: Bool

    nonisolated static func == (a: LyricLeadInRow, b: LyricLeadInRow) -> Bool {
        a.progress == b.progress && a.seconds == b.seconds && a.rel == b.rel
            && a.metrics == b.metrics && a.reduceMotion == b.reduceMotion
    }

    var body: some View {
        LyricBreakDots(progress: progress, seconds: seconds, active: rel == 0, metrics: metrics, reduceMotion: reduceMotion)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(LyricFalloff.opacity(rel))
            .scaleEffect(LyricFalloff.scale(rel, reduceMotion: reduceMotion), anchor: .leading)
            .animation(rowAnimation, value: rel)
    }

    private var rowAnimation: Animation {
        reduceMotion ? Animation.easeInOut(duration: 0.2) : Animation.spring(response: 0.45, dampingFraction: 0.86)
    }
}

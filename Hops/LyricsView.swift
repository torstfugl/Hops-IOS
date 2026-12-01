import SwiftUI

/// Loads lyrics for the song that's playing and keeps the last few.
@MainActor
final class LyricsModel: ObservableObject {
    enum State {
        case loading
        case found(Lyrics)
        case none
    }

    @Published private(set) var state: State = .loading
    /// Shared by every lyrics view, so closing and reopening the lyrics (each opening is a
    /// new view) shows a song's lyrics at once instead of fetching them again.
    private static var cache: [String: Lyrics] = [:]
    private static var missing: Set<String> = [] {
        didSet { if missing.count > 200 { missing.removeAll() } }
    }

    /// The song's length isn't known yet (it is needed to match lyrics): show it loading.
    func waitForDuration() { state = .loading }

    /// No length is coming (the song couldn't be loaded): show none, without remembering it.
    func giveUp() { state = .none }

    /// Shows what is already known about this song's lyrics; false when nothing is yet.
    func showKnown(_ id: String) -> Bool {
        if let hit = Self.cache[id] { state = .found(hit); return true }
        if Self.missing.contains(id) { state = .none; return true }
        return false
    }

    func load(_ track: Track, duration: Double) async {
        if showKnown(track.id) { return }
        state = .loading
        do {
            let lyrics = try await LyricsService.fetch(track, duration: track.duration ?? duration)
            if Task.isCancelled { return }
            if let lyrics {
                if Self.cache.count >= 50 { Self.cache.removeAll() }
                Self.cache[track.id] = lyrics
                state = .found(lyrics)
            } else {
                Self.missing.insert(track.id)
                state = .none
            }
        } catch {
            // A source couldn't be reached: none for now, asked again when the lyrics reopen.
            if Task.isCancelled { return }
            state = .none
        }
    }
}

struct LyricsView: View {
    @EnvironmentObject var player: PlayerService
    @StateObject private var model = LyricsModel()

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .none:
                VStack(spacing: 8) {
                    Image(systemName: "text.quote").font(.largeTitle)
                    Text("No lyrics for this song")
                }
                .foregroundColor(.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .found(let lyrics):
                if lyrics.sync == .none { PlainLyricsView(lyrics: lyrics) } else { SyncedLyricsView(lyrics: lyrics) }
            }
        }
        .task(id: loadKey) {
            guard let t = player.current else { return }
            // Already loaded (a replay of the same song): no spinner while its length comes.
            if await model.showKnown(t.id) { return }
            // A song played from a card has no length until its stream is resolved; asking
            // without one finds nothing on LRCLib and would remember the song as having none.
            let length = t.duration ?? player.duration
            guard length > 0 else {
                if lengthStalled { await model.giveUp() } else { await model.waitForDuration() }
                return
            }
            await model.load(t, duration: length)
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

private struct PlainLyricsView: View {
    let lyrics: Lyrics

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text.isEmpty ? " " : line.text).font(.system(size: 22, weight: .semibold))
                }
                Credit(lyrics: lyrics)
            }
            .foregroundColor(.white.opacity(0.9))
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Credit: View {
    let lyrics: Lyrics
    var body: some View {
        Text("Lyrics: \(lyrics.credit ?? lyrics.source)")
            .font(.caption).foregroundColor(.white.opacity(0.4)).padding(.top, 24)
    }
}

/// Time-synced lyrics: the line being sung is bright and big, word by word when the
/// source times its words, and the view follows it.
///
/// The 30 fps timeline only runs while music plays. Paused, the view still redraws when the
/// clock moves (a seek), so the highlighted line follows it. Each line redraws only when its
/// own state changes; only the line being sung follows the time from frame to frame.
private struct SyncedLyricsView: View {
    let lyrics: Lyrics
    @EnvironmentObject var player: PlayerService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SyncedLyricsTimeline(lyrics: lyrics, clock: player.clock, player: player, reduceMotion: reduceMotion)
    }
}

private struct SyncedLyricsTimeline: View {
    let lyrics: Lyrics
    /// Watched so a seek while paused (no timeline ticks then) still moves the highlight.
    @ObservedObject var clock: PlaybackClock
    @ObservedObject var player: PlayerService
    let reduceMotion: Bool

    private var follow: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.55) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying)) { _ in
            let ms = Int(player.now() * 1000)
            let active = lyrics.activeIndex(at: ms)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        Color.clear.frame(height: 40)
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                            LyricLineView(line: line, index: i, state: LyricLineState(index: i, active: active),
                                          ms: (i == active && !line.parts.isEmpty) ? ms : 0, reduceMotion: reduceMotion)
                                .equatable()
                                .id(i)
                                .onTapGesture { seek(to: line) }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityHint("Plays from this line")
                        }
                        Credit(lyrics: lyrics)
                        Color.clear.frame(height: 160)
                    }
                    .padding(.horizontal, 24)
                }
                .onChange(of: active) { new in
                    guard let new else { return }
                    withAnimation(follow) { proxy.scrollTo(new, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
                // Opened mid-song: start at the line being sung, not at the top.
                // (On the next turn of the run loop: before layout, iOS 16 often ignores it.)
                .onAppear {
                    guard let active else { return }
                    DispatchQueue.main.async { proxy.scrollTo(active, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
            }
        }
    }

    private func seek(to line: LyricLine) {
        player.seek(to: Double(line.start) / 1000)
    }
}

/// Where a line stands against the one being sung.
private enum LyricLineState: Equatable {
    case past, active, future

    init(index: Int, active: Int?) {
        let a = active ?? -1
        if index == a { self = .active } else if index < a { self = .past } else { self = .future }
    }
}

/// One line. Equatable, so SwiftUI skips redrawing it while nothing it shows has changed:
/// its text, its state and, for the line being sung only, the time.
private struct LyricLineView: View, Equatable {
    let line: LyricLine
    let index: Int
    let state: LyricLineState
    /// The time in ms; 0 for every line but the one being sung.
    let ms: Int
    let reduceMotion: Bool

    nonisolated static func == (a: LyricLineView, b: LyricLineView) -> Bool {
        a.index == b.index && a.state == b.state && a.ms == b.ms && a.reduceMotion == b.reduceMotion
            && a.line.start == b.line.start && a.line.text == b.line.text && a.line.parts.count == b.line.parts.count
    }

    private var isActive: Bool { state == .active }
    private var isPast: Bool { state == .past }
    private var scale: CGFloat { isActive || reduceMotion ? 1 : 0.94 }
    private var scaleAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.35) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if line.text.isEmpty && line.parts.isEmpty {
                Text("♪").font(.system(size: 28, weight: .bold)).foregroundColor(.white.opacity(isActive ? 0.9 : 0.3))
                    .accessibilityLabel("Instrumental")
            } else {
                main
                if line.parts.contains(where: { $0.bg }) { bgRow }
            }
        }
        .scaleEffect(scale, anchor: .leading)
        .animation(scaleAnimation, value: isActive)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var main: some View {
        Group {
            let words = line.parts.filter { !$0.bg }
            if isActive, !words.isEmpty {
                words.reduce(Text("")) { $0 + Text($1.text).foregroundColor(.white.opacity(opacity(for: $1))) }
            } else {
                Text(line.text).foregroundColor(.white.opacity(isActive ? 1 : isPast ? 0.4 : 0.3))
            }
        }
        .font(.system(size: 30, weight: .bold))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var bgRow: some View {
        let words = line.parts.filter { $0.bg }
        return words.reduce(Text("")) { $0 + Text($1.text).foregroundColor(.white.opacity(isActive ? opacity(for: $1) * 0.8 : 0.25)) }
            .font(.system(size: 20, weight: .semibold))
    }

    /// A word fades in as it's sung: dim before, bright after, in between along its length.
    private func opacity(for part: LyricPart) -> Double {
        let dim = 0.38
        if ms >= part.start + max(part.dur, 1) { return 1 }
        if ms <= part.start { return dim }
        return dim + (1 - dim) * Double(ms - part.start) / Double(max(part.dur, 1))
    }
}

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
    private var cache: [String: Lyrics] = [:]
    private var missing: Set<String> = []

    /// The song's length isn't known yet (it is needed to match lyrics): show it loading.
    func waitForDuration() { state = .loading }

    func load(_ track: Track, duration: Double) async {
        if let hit = cache[track.id] { state = .found(hit); return }
        if missing.contains(track.id) { state = .none; return }
        state = .loading
        let lyrics = await LyricsService.fetch(track, duration: track.duration ?? duration)
        if Task.isCancelled { return }
        if let lyrics {
            cache[track.id] = lyrics
            state = .found(lyrics)
        } else {
            missing.insert(track.id)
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
            // A song played from a card has no length until its stream is resolved; asking
            // without one finds nothing on LRCLib and would remember the song as having none.
            let length = t.duration ?? player.duration
            guard length > 0 else { await model.waitForDuration(); return }
            await model.load(t, duration: length)
        }
    }

    /// Changes with the song, and once more when its length becomes known.
    private var loadKey: String {
        let known = (player.current?.duration ?? player.duration) > 0
        return "\(player.current?.id ?? "")|\(known)"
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
private struct SyncedLyricsView: View {
    let lyrics: Lyrics
    @EnvironmentObject var player: PlayerService

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
            let ms = Int(player.now() * 1000)
            let active = lyrics.activeIndex(at: ms)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        Color.clear.frame(height: 40)
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                            LyricLineView(line: line, index: i, active: active, ms: ms)
                                .id(i)
                                .onTapGesture { player.seek(to: Double(line.start) / 1000) }
                        }
                        Credit(lyrics: lyrics)
                        Color.clear.frame(height: 160)
                    }
                    .padding(.horizontal, 24)
                }
                .onChange(of: active) { new in
                    guard let new else { return }
                    withAnimation(.easeInOut(duration: 0.55)) { proxy.scrollTo(new, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
                // Opened mid-song: start at the line being sung, not at the top.
                .onAppear {
                    if let active { proxy.scrollTo(active, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
            }
        }
    }
}

private struct LyricLineView: View {
    let line: LyricLine
    let index: Int
    let active: Int?
    let ms: Int

    private var isActive: Bool { active == index }
    private var isPast: Bool { (active ?? -1) > index }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if line.text.isEmpty && line.parts.isEmpty {
                Text("♪").font(.system(size: 28, weight: .bold)).foregroundColor(.white.opacity(isActive ? 0.9 : 0.3))
            } else {
                main
                if line.parts.contains(where: { $0.bg }) { bgRow }
            }
        }
        .scaleEffect(isActive ? 1 : 0.94, anchor: .leading)
        .animation(.easeOut(duration: 0.35), value: isActive)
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

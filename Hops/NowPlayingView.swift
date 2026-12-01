import AVKit
import SwiftUI

/// The cover as a living background, like the desktop's: the cover shrunk to a handful of
/// pixels (so it's already a soft blur), scaled up well past the screen, and slowly drifting,
/// turning and breathing while music plays. Falls back to a plain tint until the cover is here.
struct AnimatedBackdrop: View {
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var player: PlayerService
    @AppStorage("animatedBackground") private var animated = true

    var body: some View {
        ZStack {
            Color.black
            if let image = theme.artSmall {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !(animated && player.isPlaying))) { ctx in
                    let t = animated ? ctx.date.timeIntervalSinceReferenceDate : 0
                    GeometryReader { g in
                        let side = max(g.size.width, g.size.height)
                        ZStack {
                            layer(image, side: side * 1.7, x: sin(t / 11) * 0.16, y: cos(t / 13) * 0.12, turn: t * 3.0, breathe: 1 + 0.035 * sin(t / 2.3), size: g.size)
                            layer(image, side: side * 1.4, x: cos(t / 9) * 0.2, y: sin(t / 12) * 0.16, turn: -t * 4.5, breathe: 1 + 0.03 * cos(t / 1.9), size: g.size)
                                .opacity(0.55)
                        }
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                    }
                }
                .saturation(1.5)
                .transition(.opacity)
            } else {
                theme.ambient.opacity(0.6)
            }
            LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: theme.artSmall != nil)
    }

    private func layer(_ image: UIImage, side: CGFloat, x: Double, y: Double, turn: Double, breathe: Double, size: CGSize) -> some View {
        Image(uiImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: side, height: side)
            .scaleEffect(breathe)
            .rotationEffect(.degrees(turn))
            .offset(x: size.width * x, y: size.height * y)
    }
}

/// The system's AirPlay speaker picker.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .systemRed
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private enum NowPlayingPane { case art, lyrics, queue }

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerService
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var theme: Theme
    @AppStorage("autoHideControls") private var autoHide = true
    @AppStorage("ambientLight") private var ambientLight = true
    @State private var pane: NowPlayingPane = .art
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            AnimatedBackdrop()
            VStack(spacing: 14) {
                topBar
                Group {
                    switch pane {
                    case .art: artPane
                    case .lyrics: lyricsPane
                    case .queue: queuePane
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)

                VStack(spacing: 14) {
                    ProgressSection(clock: player.clock, duration: player.duration) { player.seek(to: $0) }
                        .padding(.horizontal, 28)
                    controls
                    bottomBar
                }
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: pane)
        .simultaneousGesture(TapGesture().onEnded { poke() })
        .onAppear { poke() }
        .onChange(of: pane) { _ in poke() }
        .onChange(of: player.isPlaying) { _ in poke() }
    }

    /// Controls show on any touch and, on the lyrics, fade away after a few seconds.
    private func poke() {
        hideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.25)) { controlsVisible = true }
        guard autoHide, pane == .lyrics, player.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.4)) { controlsVisible = false } }
        }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).padding(8) }
            Spacer()
            Capsule().fill(Color.white.opacity(0.35)).frame(width: 40, height: 5)
            Spacer()
            Color.clear.frame(width: 36, height: 36)
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private var artPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            Artwork(url: player.current?.thumbnail)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: ambientLight ? theme.glow.opacity(0.55) : .black.opacity(0.5), radius: ambientLight ? 46 : 24, y: 12)
            titleBlock
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
    }

    private var lyricsPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Artwork(url: player.current?.thumbnail).frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 8))
                titleBlock
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28).padding(.bottom, 4)
            LyricsView()
                .mask(
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                           .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                )
        }
    }

    private var queuePane: some View {
        List {
            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, track in
                Button { player.jump(to: i) } label: { TrackRow(track: track, highlighted: i == player.index) }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
            }
            .onDelete { player.remove(at: $0) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(player.current?.title ?? "Nothing playing").font(.title3.bold()).lineLimit(2)
            Text(player.current?.subtitle ?? "").foregroundColor(.white.opacity(0.65)).lineLimit(1)
            if let e = player.errorMessage { Text(e).font(.caption).foregroundColor(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 34) {
            Button { player.shuffle.toggle() } label: {
                Image(systemName: "shuffle").foregroundColor(player.shuffle ? .accentColor : .white.opacity(0.6))
            }
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
            Button { player.togglePlay() } label: {
                if player.isLoading { ProgressView().tint(.white).frame(width: 64, height: 64) }
                else { Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 64)) }
            }
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundColor(player.repeatMode == .off ? .white.opacity(0.6) : .accentColor)
            }
        }
        .buttonStyle(.plain)
        .font(.title3)
    }

    private var bottomBar: some View {
        HStack {
            paneButton("text.quote", .lyrics)
            Spacer()
            AirPlayButton().frame(width: 32, height: 32)
            Spacer()
            paneButton("list.bullet", .queue)
        }
        .font(.title3)
        .padding(.horizontal, 40).padding(.bottom, 12)
    }

    private func paneButton(_ icon: String, _ target: NowPlayingPane) -> some View {
        Button { pane = pane == target ? .art : target } label: {
            Image(systemName: icon)
                .foregroundColor(pane == target ? .accentColor : .white.opacity(0.8))
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.plain)
    }
}

/// The seek bar. It watches the playback clock itself, so the rest of the screen isn't
/// redrawn as the position moves. The knob only shows while you touch it, unless Settings says otherwise.
private struct ProgressSection: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let seek: (Double) -> Void
    @AppStorage("seekKnobAlways") private var knobAlways = false
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0

    private var shown: Double { scrubbing ? scrubPosition : clock.position }

    var body: some View {
        VStack(spacing: 2) {
            SeekBar(
                value: shown, total: duration, alwaysKnob: knobAlways, dragging: scrubbing,
                onScrub: { scrubPosition = $0; scrubbing = true },
                onCommit: { seek($0); scrubbing = false }
            )
            HStack {
                Text(formatTime(shown))
                Spacer()
                Text("-" + formatTime(max(0, duration - shown)))
            }
            .font(.caption).monospacedDigit().foregroundColor(.white.opacity(0.6))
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

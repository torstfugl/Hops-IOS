import AVKit
import SwiftUI

/// The album art, blurred and tinted, behind the whole screen.
struct AmbientBackground: View {
    let url: URL?

    var body: some View {
        ZStack {
            Color.black
            AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.6))) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill().blur(radius: 70).saturation(1.4).opacity(0.6).transition(.opacity)
                }
            }
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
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
    @State private var pane: NowPlayingPane = .art

    var body: some View {
        ZStack {
            AmbientBackground(url: player.current?.thumbnail)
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

                ProgressSection(clock: player.clock, duration: player.duration) { player.seek(to: $0) }
                    .padding(.horizontal, 28)
                controls
                bottomBar
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: pane)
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
                .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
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
/// redrawn as the position moves.
private struct ProgressSection: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let seek: (Double) -> Void
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0

    private var shown: Double { scrubbing ? scrubPosition : clock.position }

    var body: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(get: { shown }, set: { scrubPosition = $0 }),
                in: 0...max(duration, 1),
                onEditingChanged: { editing in
                    if editing { scrubPosition = clock.position; scrubbing = true }
                    else { seek(scrubPosition); scrubbing = false }
                }
            )
            .tint(.white)
            HStack {
                Text(formatTime(shown))
                Spacer()
                Text("-" + formatTime(max(0, duration - shown)))
            }
            .font(.caption).monospacedDigit().foregroundColor(.white.opacity(0.6))
        }
    }
}

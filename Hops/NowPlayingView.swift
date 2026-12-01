import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerService
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var showQueue = false

    var body: some View {
        VStack(spacing: 20) {
            Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 40, height: 5).padding(.top, 8)

            if showQueue {
                queueList
            } else {
                Spacer(minLength: 0)
                Artwork(url: player.current?.thumbnail)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(radius: 16, y: 8)
                    .padding(.horizontal, 28)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(player.current?.title ?? "Nothing playing").font(.title3.bold()).lineLimit(2)
                Text(player.current?.subtitle ?? "").foregroundStyle(.secondary).lineLimit(1)
                if let e = player.errorMessage { Text(e).font(.caption).foregroundStyle(.red) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)

            VStack(spacing: 4) {
                Slider(
                    value: Binding(get: { scrubbing ? scrubPosition : player.position }, set: { scrubPosition = $0 }),
                    in: 0...max(player.duration, 1),
                    onEditingChanged: { editing in
                        if editing { scrubPosition = player.position; scrubbing = true }
                        else { player.seek(to: scrubPosition); scrubbing = false }
                    }
                )
                HStack {
                    Text(formatTime(scrubbing ? scrubPosition : player.position))
                    Spacer()
                    Text("-" + formatTime(max(0, player.duration - (scrubbing ? scrubPosition : player.position))))
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)

            HStack(spacing: 34) {
                Button { player.shuffle.toggle() } label: {
                    Image(systemName: "shuffle").foregroundStyle(player.shuffle ? Color.accentColor : .secondary)
                }
                Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                Button { player.togglePlay() } label: {
                    if player.isLoading { ProgressView().frame(width: 64, height: 64) }
                    else { Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 64)) }
                }
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                Button { player.cycleRepeat() } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.accentColor)
                }
            }
            .buttonStyle(.plain)
            .font(.title3)

            HStack {
                Button { dismiss() } label: { Image(systemName: "chevron.down") }
                Spacer()
                Button { showQueue.toggle() } label: {
                    Image(systemName: "list.bullet").foregroundStyle(showQueue ? Color.accentColor : .primary)
                }
            }
            .buttonStyle(.plain)
            .font(.title3)
            .padding(.horizontal, 28).padding(.bottom, 12)
        }
    }

    private var queueList: some View {
        List {
            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, track in
                Button { player.jump(to: i) } label: { TrackRow(track: track, highlighted: i == player.index) }
                    .buttonStyle(.plain)
            }
            .onDelete { player.remove(at: $0) }
        }
        .listStyle(.plain)
    }
}

import SwiftUI

struct ArtistView: View {
    let id: String
    @EnvironmentObject var player: PlayerService
    @State private var page: ArtistPage?
    @State private var error: String?

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        banner(page)
                        if !page.top.isEmpty { topSongs(page) }
                        ForEach(page.shelves) { ShelfView(shelf: $0) }
                        if let d = page.description {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("About").font(.title2.bold())
                                Text(d).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.bottom, 16)
                }
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
            } else {
                ProgressView()
            }
        }
        .bottomBarInset()
        .background(AmbientTint())
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { await load() } }
    }

    private func banner(_ page: ArtistPage) -> some View {
        VStack(spacing: 12) {
            Artwork(url: page.banner)
                .frame(width: 180, height: 180)
                .clipShape(Circle())
                .shadow(radius: 8, y: 4)
            Text(page.name).font(.largeTitle.bold()).multilineTextAlignment(.center)
            if !page.top.isEmpty {
                HStack(spacing: 12) {
                    Button { player.playCollection(page.top, shuffled: false) } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AccentButtonStyle())
                    Button { player.playCollection(page.top, shuffled: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private func topSongs(_ page: ArtistPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Songs").font(.title2.bold()).padding(.horizontal, 16)
            ForEach(Array(page.top.enumerated()), id: \.offset) { _, t in
                Button { player.play(t, in: page.top) } label: {
                    TrackRow(track: t, highlighted: player.current?.id == t.id).padding(.horizontal, 16)
                }
                .buttonStyle(PressableStyle(scale: 0.98))
            }
        }
    }

    private func load() async {
        error = nil
        do { page = try await YTMClient.shared.artist(id) }
        catch { if !isCancellation(error) { self.error = error.localizedDescription } }
    }
}

import SwiftUI

struct ArtistView: View {
    let id: String
    @EnvironmentObject var player: PlayerService
    @State private var page: ArtistPage?
    @State private var error: String?
    /// A pull to refresh that failed: said in a banner, the page already shown stays.
    @State private var banner: String?

    var body: some View {
        ZStack {
            if let page {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        hero(page)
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
                .refreshable { await refresh() }
                .transition(.opacity)
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
            } else {
                ArtistSkeleton().transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: page == nil)
        .inlineBanner($banner)
        .bottomBarInset()
        .background(AmbientTint())
        .navigationTitle(page?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { shareItem }
        .task { if page == nil { await load() } }
    }

    private var shareItem: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            if let url = MusicLinks.artist(id) {
                ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share artist")
            }
        }
    }

    private func hero(_ page: ArtistPage) -> some View {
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
                topSongRow(t, in: page.top)
            }
        }
    }

    private func topSongRow(_ t: Track, in songs: [Track]) -> some View {
        let highlighted: Bool = player.current?.id == t.id
        return HStack(spacing: 4) {
            Button { player.play(t, in: songs) } label: {
                TrackRow(track: t, highlighted: highlighted)
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            SongMoreButton(track: t, context: .page(.artist(id)))
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .songMenu(t, in: .page(.artist(id)))
    }

    /// Loads the page, or reloads it keeping the current one on screen until the new one arrives.
    private func load() async {
        if page == nil { error = nil }
        do {
            let loaded = try await YTMClient.shared.artist(id)
            page = loaded
            error = nil
        } catch {
            if isCancellation(error) { return }
            if page == nil {
                self.error = friendlyMessage(error)
            } else {
                banner = "Couldn't refresh. " + friendlyMessage(error)
                Haptics.failure()
            }
        }
    }

    /// Pull to refresh, in its own task so a redraw of the page can't cancel it halfway.
    private func refresh() async {
        await Task { await load() }.value
    }
}

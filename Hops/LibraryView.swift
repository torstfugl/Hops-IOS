import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var player: PlayerService

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Liked songs", systemImage: "heart").foregroundStyle(.secondary)
                    Label("Playlists", systemImage: "music.note.list").foregroundStyle(.secondary)
                    Label("Downloads", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
                } header: {
                    Text("Your music")
                } footer: {
                    Text("Sign-in, your library and downloads are coming.")
                }

                if !player.recent.isEmpty {
                    Section {
                        ForEach(player.recent) { track in
                            Button { player.play(track, in: player.recent) } label: {
                                TrackRow(track: track, highlighted: player.current?.id == track.id)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        HStack {
                            Text("Recently played")
                            Spacer()
                            Button("Clear") { player.clearRecent() }.font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("Library")
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
            .safeAreaInset(edge: .bottom) { MiniPlayer() }
        }
    }
}

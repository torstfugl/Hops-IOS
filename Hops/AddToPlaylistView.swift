import SwiftUI

/// "Add to playlist…": a new playlist, or one of the account's own. A song the playlist has
/// already asks first ("Add anyway?"). Gets everything it needs passed in: it is shown in a
/// sheet, over the app or over Now Playing.
struct AddToPlaylistView: View {
    let track: Track
    @ObservedObject var center: SongActionCenter
    @Environment(\.dismiss) private var dismiss

    @State private var playlists: [Card]?
    @State private var loadError: String?
    /// A failed add or create: said in a banner, the sheet stays.
    @State private var banner: String?
    /// The playlist an add is running for, or "new" while one is being made.
    @State private var busy: String?
    @State private var duplicate: Card?
    @State private var showDuplicate = false
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Add to playlist")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { cancelItem }
                .inlineBanner($banner)
                .alert("Already there", isPresented: $showDuplicate, presenting: duplicate) { card in
                    duplicateButtons(card)
                } message: { card in
                    Text("“\(track.title)” is already in “\(card.title)”. Add it anyway?")
                }
                .alert("New playlist", isPresented: $naming) {
                    nameButtons
                } message: {
                    Text("A private playlist with “\(track.title)” in it.")
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
    }

    // MARK: Pieces

    private var cancelItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
        }
    }

    @ViewBuilder private var content: some View {
        if let playlists {
            list(playlists)
        } else if let loadError {
            ErrorView(message: loadError) { Task { await load() } }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func list(_ cards: [Card]) -> some View {
        List {
            Button { startNaming() } label: { newRow }
                .disabled(busy != nil)
            ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                Button { add(to: card, duplicates: .ask) } label: { row(card) }
                    .disabled(busy != nil)
            }
            if cards.isEmpty {
                Text("You have no playlists of your own yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
    }

    private var newRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus")
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
            Text("New playlist…")
            Spacer(minLength: 0)
            if busy == Self.newKey { ProgressView() }
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }

    private func row(_ card: Card) -> some View {
        HStack(spacing: 12) {
            Artwork(url: card.thumbnail, pixels: 150)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).lineLimit(1)
                if !card.subtitle.isEmpty {
                    Text(card.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let id = playlistId(card), busy == id { ProgressView() }
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func duplicateButtons(_ card: Card) -> some View {
        Button("Add anyway") { add(to: card, duplicates: .add) }
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder private var nameButtons: some View {
        TextField("Name", text: $newName)
        Button("Create") { create() }
        Button("Cancel", role: .cancel) {}
    }

    // MARK: Actions

    private static let newKey = "\u{0}new"

    private func playlistId(_ card: Card) -> String? {
        if case .route(.playlist(let id)) = card.kind { return id }
        return nil
    }

    private func load() async {
        if playlists == nil, let cached = center.cachedPlaylists { playlists = cached }
        do {
            let loaded = try await center.loadPlaylists()
            playlists = loaded
            loadError = nil
        } catch {
            if isCancellation(error) { return }
            if playlists == nil { loadError = friendlyMessage(error) }
        }
    }

    private func startNaming() {
        newName = ""
        naming = true
    }

    private func add(to card: Card, duplicates: YTMClient.DuplicatePolicy) {
        guard busy == nil, let id = playlistId(card) else { return }
        busy = id
        Task { @MainActor in
            do {
                let result = try await center.add(track, to: id, title: card.title, duplicates: duplicates)
                busy = nil
                switch result {
                case .added:
                    Haptics.success()
                    dismiss()
                case .alreadyThere:
                    duplicate = card
                    showDuplicate = true
                }
            } catch {
                busy = nil
                Haptics.failure()
                banner = "Couldn't add to “\(card.title)”. " + friendlyMessage(error)
            }
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busy == nil, !name.isEmpty else { return }
        busy = Self.newKey
        Task { @MainActor in
            do {
                try await center.createPlaylist(name, with: track)
                busy = nil
                Haptics.success()
                dismiss()
            } catch {
                busy = nil
                Haptics.failure()
                banner = "Couldn't make the playlist. " + friendlyMessage(error)
            }
        }
    }
}

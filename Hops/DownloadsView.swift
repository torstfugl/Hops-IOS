import Combine
import SwiftUI

/// Settings › Downloads (beta): off hides the ways to download (song menus, album and
/// playlist pages, Library › Downloads). Songs already downloaded still play from their files.
enum DownloadsFeature {
    static let key = "downloadsEnabled"

    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}

/// One song's download state, for one row: it publishes only when that song's state changes
/// (progress in steps of 2 %, or, `coarse`, not at all while it downloads), so a download's
/// progress redraws only the rows of that song, not every row watching the store.
@MainActor
final class DownloadStateWatcher: ObservableObject {
    @Published private(set) var state: DownloadState = .none
    /// The song watched (nil until `watch`).
    private(set) var id: String?
    private let coarse: Bool

    init(coarse: Bool = false) {
        self.coarse = coarse
    }

    /// Watches `id` (again a no-op).
    func watch(_ id: String) {
        if self.id == id { return }
        self.id = id
        refresh()
        DownloadWatchHub.shared.add(self)
    }

    /// The state to show for `id` now: this watcher's when it watches `id`, else read at once.
    func shown(for id: String) -> DownloadState {
        if self.id == id { return state }
        return Self.shown(DownloadStore.shared.state(id), coarse: coarse)
    }

    fileprivate func refresh() {
        guard let id else { return }
        let next: DownloadState = Self.shown(DownloadStore.shared.state(id), coarse: coarse)
        if next != state { state = next }
    }

    static func shown(_ state: DownloadState, coarse: Bool) -> DownloadState {
        switch state {
        case .downloading(let p):
            if coarse { return .downloading(0) }
            let clamped: Double = min(max(p, 0), 1)
            return .downloading((clamped * 50).rounded() / 50)
        default:
            return state
        }
    }
}

/// One subscription to the store for all the watchers: the changes of a run-loop turn are
/// read once, after they are made (`objectWillChange` comes before), and each watcher
/// publishes only if its own song's state changed. Watchers are held weakly.
@MainActor
private final class DownloadWatchHub {
    static let shared = DownloadWatchHub()
    private let watchers = NSHashTable<DownloadStateWatcher>.weakObjects()
    private var subscription: AnyCancellable?
    private var pending = false

    func add(_ watcher: DownloadStateWatcher) {
        watchers.add(watcher)
        if subscription == nil {
            subscription = DownloadStore.shared.objectWillChange
                .sink { [weak self] _ in self?.schedule() }
        }
    }

    private func schedule() {
        if pending { return }
        pending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pending = false
            for watcher in self.watchers.allObjects { watcher.refresh() }
        }
    }
}

/// The small mark at the end of a song row: a ring filling as it downloads, an arrow once it
/// is downloaded, nothing otherwise.
struct DownloadBadge: View {
    let state: DownloadState

    var body: some View {
        switch state {
        case .none:
            EmptyView()
        case .queued:
            queuedRing.accessibilityLabel("Waiting to download")
        case .downloading(let p):
            ring(p).accessibilityLabel("Downloading")
        case .done:
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Downloaded")
        }
    }

    private var queuedRing: some View {
        Circle()
            .stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [2, 2]))
            .frame(width: 13, height: 13)
    }

    private func ring(_ progress: Double) -> some View {
        let shown: CGFloat = CGFloat(min(max(progress, 0.03), 1))
        return ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
    }
}

// MARK: Library › Downloads

/// The songs downloaded to this iPhone, newest first. Drawn from the store alone, so it
/// works with no network (covers come from the image cache when they are in it).
struct DownloadsView: View {
    @EnvironmentObject var player: PlayerService
    @ObservedObject private var store = DownloadStore.shared
    @Environment(\.toasts) private var toasts

    var body: some View {
        list
            .bottomBarInset()
            .background(AmbientTint())
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
    }

    private var list: some View {
        let items: [DownloadItem] = store.sorted
        let tracks: [Track] = items.map { $0.track }
        return List {
            if items.isEmpty {
                EmptyStateView(icon: "arrow.down.circle", title: "No downloads yet", message: emptyHint)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                header(tracks).listRowSeparator(.hidden)
                ForEach(items) { item in
                    row(item.track, in: tracks)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var emptyHint: String {
        "Choose Download in a song's menu, or on an album or playlist, to play it without a connection."
    }

    /// "12 songs, 48 MB" and, while some are on their way, how many.
    private func details(_ count: Int) -> String {
        let songs: String = count == 1 ? "1 song" : "\(count) songs"
        let size: String = ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file)
        var line: String = "\(songs), \(size)"
        let active: Int = store.active.count
        if active > 0 { line += " · \(active) downloading" }
        return line
    }

    private func header(_ tracks: [Track]) -> some View {
        VStack(spacing: 10) {
            Text(details(tracks.count))
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button { player.playCollection(tracks, shuffled: false) } label: {
                    Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(AccentButtonStyle())
                Button { player.playCollection(tracks, shuffled: true) } label: {
                    Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// A song plays when tapped, the downloads after it as the queue; swiped left it is
    /// removed from this iPhone.
    private func row(_ track: Track, in tracks: [Track]) -> some View {
        let highlighted: Bool = player.current?.id == track.id
        return HStack(spacing: 4) {
            Button { player.play(track, in: tracks) } label: {
                TrackRow(track: track, highlighted: highlighted).foregroundStyle(.primary)
            }
            .buttonStyle(.borderless)
            SongMoreButton(track: track)
        }
        .songMenu(track)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) { remove(track) } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    private func remove(_ track: Track) {
        store.remove(track.id)
        toasts?.show("Download removed", icon: "trash")
    }
}

/// Library's link to Downloads, with how many there are (only this label watches the store).
struct DownloadsLinkLabel: View {
    @ObservedObject private var store = DownloadStore.shared

    var body: some View {
        HStack {
            Label("Downloads", systemImage: "arrow.down.circle")
            Spacer()
            if !store.items.isEmpty {
                Text("\(store.items.count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Albums and playlists

/// Download an album's or playlist's songs, or, once some are, a menu to download the rest,
/// cancel or remove them. Only this button watches the store.
struct CollectionDownloadButton: View {
    let tracks: [Track]
    @ObservedObject private var store = DownloadStore.shared
    @Environment(\.toasts) private var toasts

    private struct Summary {
        var total = 0
        var done = 0
        var active = 0
        var missing: [Track] = []
        var activeIds: [String] = []
        var doneIds: [String] = []
    }

    /// Each song once (a playlist can hold one twice).
    private var summary: Summary {
        var s = Summary()
        var seen = Set<String>()
        for t in tracks {
            if seen.contains(t.id) { continue }
            seen.insert(t.id)
            s.total += 1
            switch store.state(t.id) {
            case .done:
                s.done += 1
                s.doneIds.append(t.id)
            case .queued, .downloading:
                s.active += 1
                s.activeIds.append(t.id)
            case .none:
                s.missing.append(t)
            }
        }
        return s
    }

    var body: some View {
        content(summary)
    }

    @ViewBuilder private func content(_ s: Summary) -> some View {
        if s.total == 0 {
            EmptyView()
        } else if s.done == 0 && s.active == 0 {
            Button { download(s.missing) } label: {
                Label("Download", systemImage: "arrow.down.circle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        } else {
            Menu {
                menuItems(s)
            } label: {
                Label(title(s), systemImage: icon(s)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func menuItems(_ s: Summary) -> some View {
        if !s.missing.isEmpty {
            Button { download(s.missing) } label: {
                Label("Download all", systemImage: "arrow.down.circle")
            }
        }
        if !s.activeIds.isEmpty {
            Button { cancel(s.activeIds) } label: {
                Label("Cancel downloads", systemImage: "xmark.circle")
            }
        }
        if !s.doneIds.isEmpty {
            Button(role: .destructive) { remove(s.doneIds) } label: {
                Label("Remove downloads", systemImage: "trash")
            }
        }
    }

    private func title(_ s: Summary) -> String {
        if s.active > 0 { return "Downloading \(s.done) of \(s.total)" }
        if s.done == s.total { return "Downloaded" }
        return "Downloaded \(s.done) of \(s.total)"
    }

    private func icon(_ s: Summary) -> String {
        if s.active > 0 { return "arrow.down.circle.dotted" }
        return "arrow.down.circle.fill"
    }

    private func download(_ missing: [Track]) {
        guard !missing.isEmpty else { return }
        store.download(missing)
        Haptics.success()
        let what: String = missing.count == 1 ? "1 song" : "\(missing.count) songs"
        toasts?.show("Downloading \(what)", icon: "arrow.down.circle")
    }

    private func cancel(_ ids: [String]) {
        for id in ids { store.cancel(id) }
        toasts?.show("Downloads cancelled", icon: "xmark.circle")
    }

    private func remove(_ ids: [String]) {
        for id in ids { store.remove(id) }
        toasts?.show("Downloads removed", icon: "trash")
    }
}

// MARK: Settings

/// Settings › Downloads: the switch, how many songs and how much space, and Remove all.
/// A view of its own so only it redraws as downloads progress.
struct DownloadsSettingsSection: View {
    @ObservedObject private var store = DownloadStore.shared
    @AppStorage(DownloadsFeature.key) private var enabled = true
    @Environment(\.toasts) private var toasts
    @State private var confirmRemoveAll = false

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file)
    }

    private var hasAny: Bool { !store.items.isEmpty || !store.active.isEmpty }

    var body: some View {
        Section {
            Toggle("Downloads (beta)", isOn: $enabled)
            LabeledContent("Downloaded songs", value: "\(store.items.count)")
            LabeledContent("Space used", value: sizeText)
            if hasAny {
                removeAllButton
            }
        } header: {
            Text("Downloads")
        } footer: {
            Text("Downloaded songs play without a connection, from Library › Downloads. Turning downloads off hides the Download buttons; songs already downloaded stay until you remove them.")
        }
    }

    private var removeAllButton: some View {
        Button("Remove all downloads", role: .destructive) { confirmRemoveAll = true }
            .confirmationDialog("Remove all downloads?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
                Button("Remove all downloads", role: .destructive) { removeAll() }
            } message: {
                Text("The downloaded songs are deleted from this iPhone. They still play with a connection.")
            }
    }

    private func removeAll() {
        let running: [String] = Array(store.active.keys)
        for id in running { store.cancel(id) }
        store.removeAll()
        toasts?.show("All downloads removed", icon: "trash")
    }
}

// MARK: Home, offline

/// Under Home's "You're offline" (no feed saved either): a way to the songs that play
/// without a connection, when there are any.
struct OfflineDownloadsLink: View {
    @ObservedObject private var store = DownloadStore.shared
    @AppStorage(DownloadsFeature.key) private var enabled = true

    var body: some View {
        if enabled && !store.items.isEmpty {
            NavigationLink {
                DownloadsView()
            } label: {
                Label("Play your downloads", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
        }
    }
}

import SwiftUI

/// What you can do with a song wherever it is listed: the long-press menu and, in lists,
/// the swipe actions. The player and the toast center are passed in rather than read from
/// the environment, so the menu works however the system hosts it.
@MainActor
enum SongActions {
    static func playNext(_ track: Track, player: PlayerService, toasts: ToastCenter?) {
        // With nothing queued it simply plays: no toast needed, the mini player shows it.
        let starts = player.queue.isEmpty
        player.playNext(track)
        Haptics.success()
        if !starts { toasts?.show("Will play next", icon: "text.insert") }
    }

    static func addToQueue(_ track: Track, player: PlayerService, toasts: ToastCenter?) {
        let starts = player.queue.isEmpty
        player.addToQueue(track)
        Haptics.success()
        if !starts { toasts?.show("Added to queue", icon: "text.append") }
    }
}

/// Where a song is listed: anywhere (search, an album, a shelf), or at position `index` of
/// the play queue, after the song playing.
enum SongMenuContext {
    case list
    case queue(index: Int)
}

/// The items of a song's long-press menu. No `@EnvironmentObject` here (see `SongActions`).
struct SongMenuItems: View {
    let track: Track
    let context: SongMenuContext
    let player: PlayerService
    let toasts: ToastCenter?

    var body: some View {
        switch context {
        case .list:
            Button { SongActions.playNext(track, player: player, toasts: toasts) } label: {
                Label("Play next", systemImage: "text.insert")
            }
            Button { SongActions.addToQueue(track, player: player, toasts: toasts) } label: {
                Label("Add to queue", systemImage: "text.append")
            }
        case .queue(let index):
            Button { playNow(index) } label: { Label("Play now", systemImage: "play.fill") }
            Button(role: .destructive) { remove(index) } label: { Label("Remove from queue", systemImage: "minus.circle") }
        }
    }

    /// Only if the song is still where the menu found it (the queue may have moved on).
    private func stillAt(_ index: Int) -> Bool {
        player.queue.indices.contains(index) && player.queue[index].id == track.id && index > player.index
    }

    private func playNow(_ index: Int) {
        guard stillAt(index) else { return }
        player.jump(to: index)
    }

    /// `removeUpcoming` counts from the song after the one playing.
    private func remove(_ index: Int) {
        guard stillAt(index) else { return }
        player.removeUpcoming(at: IndexSet(integer: index - player.index - 1))
    }
}

/// Swipe a song row in a List to the left: Add to queue (a full swipe) or Play next.
struct SongSwipeActions: View {
    let track: Track
    let player: PlayerService
    let toasts: ToastCenter?

    var body: some View {
        Button { SongActions.addToQueue(track, player: player, toasts: toasts) } label: {
            Label("Add to queue", systemImage: "text.append")
        }
        .tint(.indigo)
        Button { SongActions.playNext(track, player: player, toasts: toasts) } label: {
            Label("Play next", systemImage: "text.insert")
        }
        .tint(.orange)
    }
}

extension View {
    /// The song's long-press menu.
    func songMenu(_ track: Track, in context: SongMenuContext = .list, player: PlayerService, toasts: ToastCenter?) -> some View {
        contextMenu { SongMenuItems(track: track, context: context, player: player, toasts: toasts) }
    }

    /// The long-press menu and, for a row of a List, the swipe actions.
    func songRowActions(_ track: Track, player: PlayerService, toasts: ToastCenter?) -> some View {
        songMenu(track, player: player, toasts: toasts)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                SongSwipeActions(track: track, player: player, toasts: toasts)
            }
    }
}

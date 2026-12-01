import UIKit

/// Taps you feel: grabbing and letting go of the seek bar, a swipe on the mini player that
/// commits, a switch flipping. Settings › Playback › Haptics turns them off ("hapticsEnabled",
/// on by default). Called from views only, never from PlayerService: its own automatic skips
/// (a song that fails moves on by itself) would buzz with nobody touching the phone.
@MainActor
enum Haptics {
    private static var enabled: Bool {
        UserDefaults.standard.object(forKey: "hapticsEnabled") as? Bool ?? true
    }

    /// A light tick: something was picked up or switched.
    static func selection() {
        guard enabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// A tap of the given weight: something was let go of, or a gesture committed.
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard enabled else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    static func success() { notify(.success) }
    static func failure() { notify(.error) }

    private static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}

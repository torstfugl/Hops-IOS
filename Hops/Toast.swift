import SwiftUI
import UIKit

/// Short confirmations ("Added to queue") and problems you'd otherwise miss (a song that
/// couldn't play while you browse), shown one at a time in a small pill above the bottom
/// bars. Kept apart from `UIState`: only the toast overlay watches it, so a toast doesn't
/// redraw every screen. Views that only post a toast read it from the environment
/// (`\.toasts`), which doesn't make them redraw either.
@MainActor
final class ToastCenter: ObservableObject {
    struct Toast: Equatable {
        let id = UUID()
        let text: String
        let icon: String
    }

    @Published private(set) var current: Toast?
    private var hideTask: Task<Void, Never>?

    /// Shows `text`, replacing any toast already shown, and hides it after 2.5 s.
    func show(_ text: String, icon: String = "checkmark.circle.fill") {
        let toast = Toast(text: text, icon: icon)
        current = toast
        UIAccessibility.post(notification: .announcement, argument: text)
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, self.current?.id == toast.id else { return }
            self.current = nil
        }
    }

    func dismiss() {
        hideTask?.cancel()
        current = nil
    }
}

private struct ToastCenterKey: EnvironmentKey {
    static let defaultValue: ToastCenter? = nil
}

extension EnvironmentValues {
    /// The app's toast center, for views that post toasts without watching them.
    var toasts: ToastCenter? {
        get { self[ToastCenterKey.self] }
        set { self[ToastCenterKey.self] = newValue }
    }
}

/// The toast, just above the mini player and tab bar (or at the bottom while they are
/// hidden). Also turns a playback failure that stays (the player gave up) into a toast when
/// Now Playing, which shows it itself, is closed.
struct ToastOverlay: View {
    @EnvironmentObject private var center: ToastCenter
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var player: PlayerService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The download failure last shown, so the same one isn't shown twice.
    @State private var shownDownloadFailure: UUID?

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.85)
    }

    var body: some View {
        ZStack {
            if let toast = center.current {
                ToastPill(toast: toast)
                    .id(toast.id)
                    .transition(transition)
                    .onTapGesture { center.dismiss() }
            }
        }
        .animation(animation, value: center.current)
        .padding(.bottom, ui.bottomInset + 10)
        .onChange(of: player.errorMessage) { message in
            guard message != nil, let track = player.current else { return }
            watchFailure(of: track)
        }
        // Only this closure runs as the store changes: the overlay doesn't redraw with it.
        .onReceive(DownloadStore.shared.$failure) { failure in
            showDownloadFailure(failure)
        }
    }

    private func showDownloadFailure(_ failure: (id: UUID, message: String)?) {
        guard let failure, failure.id != shownDownloadFailure else { return }
        shownDownloadFailure = failure.id
        center.show(failure.message, icon: "exclamationmark.triangle.fill")
    }

    /// A failure the player recovers from on its own (it skips to the next song) clears the
    /// message at once; only one that is still there a moment later is worth a toast.
    private func watchFailure(of track: Track) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard player.errorMessage != nil, player.current?.id == track.id, !player.showNowPlaying else { return }
            center.show("Couldn't play “\(track.title)”", icon: "exclamationmark.triangle.fill")
        }
    }
}

struct ToastPill: View {
    let toast: ToastCenter.Toast

    var body: some View {
        Label(toast.text, systemImage: toast.icon)
            .font(.footnote.weight(.semibold))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            .padding(.horizontal, 24)
            .accessibilityElement(children: .combine)
    }
}

/// The toast over a sheet (Now Playing), which covers the app's own toast: at the top, the
/// same pill. It only shows toasts; the playback-failure watch stays with `ToastOverlay`.
struct SheetToastOverlay: View {
    @ObservedObject var center: ToastCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    var body: some View {
        ZStack {
            if let toast = center.current {
                ToastPill(toast: toast)
                    .id(toast.id)
                    .transition(transition)
                    .onTapGesture { center.dismiss() }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: center.current)
        .padding(.top, 8)
    }
}

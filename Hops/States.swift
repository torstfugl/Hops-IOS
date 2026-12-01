import SwiftUI

// MARK: Loading placeholders

/// The gentle pulse of a loading placeholder. Only the fill colour animates: `dim` flips on
/// the next turn of the run loop and the repeating animation is tied to it alone, so the
/// placeholder doesn't bob along with a navigation push. Still with Reduce Motion.
struct SkeletonPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    private var fill: Color { Color.secondary.opacity(dim ? 0.12 : 0.24) }
    private var pulse: Animation? {
        reduceMotion ? nil : Animation.easeInOut(duration: 0.8).repeatForever(autoreverses: true)
    }

    func body(content: Content) -> some View {
        content
            .foregroundStyle(fill)
            .animation(pulse, value: dim)
            .onAppear {
                guard !reduceMotion else { return }
                DispatchQueue.main.async { dim = true }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
    }
}

extension View {
    func skeletonPulse() -> some View { modifier(SkeletonPulse()) }

    /// A whole-page placeholder: pinned to the top (in a scroll view that doesn't scroll, so a
    /// placeholder taller than a small screen is cut at the bottom instead of being centred).
    func topAlignedSkeleton() -> some View {
        ScrollView { self }
            .disabled(true)
            .skeletonPulse()
    }
}

/// A placeholder song or page row: a cover and two lines of text.
struct SkeletonRow: View {
    var art: CGFloat = 48
    var round = false

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: round ? art / 2 : 6).frame(width: art, height: art)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).frame(width: 170, height: 13)
                RoundedRectangle(cornerRadius: 4).frame(width: 110, height: 11)
            }
            Spacer(minLength: 0)
        }
    }
}

/// An album or playlist page while it loads: the cover, title, buttons and a few rows.
struct CollectionSkeleton: View {
    var body: some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10).frame(width: 230, height: 230)
            RoundedRectangle(cornerRadius: 5).frame(width: 190, height: 22)
            RoundedRectangle(cornerRadius: 4).frame(width: 130, height: 13)
            HStack(spacing: 12) {
                Capsule().frame(height: 42)
                Capsule().frame(height: 42)
            }
            .padding(.top, 4)
            VStack(spacing: 14) {
                ForEach(0..<8, id: \.self) { _ in SkeletonRow() }
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .topAlignedSkeleton()
    }
}

/// An artist page while it loads: the round picture, the name, the buttons and the songs.
struct ArtistSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 12) {
                Circle().frame(width: 180, height: 180)
                RoundedRectangle(cornerRadius: 6).frame(width: 200, height: 30)
                HStack(spacing: 12) {
                    Capsule().frame(height: 42)
                    Capsule().frame(height: 42)
                }
            }
            .frame(maxWidth: .infinity)
            RoundedRectangle(cornerRadius: 5).frame(width: 90, height: 22).padding(.top, 14)
            ForEach(0..<5, id: \.self) { _ in SkeletonRow() }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .topAlignedSkeleton()
    }
}

/// A list of pages (library playlists, albums, artists) while it loads.
struct ListSkeleton: View {
    var round = false

    var body: some View {
        VStack(spacing: 16) {
            ForEach(0..<9, id: \.self) { _ in SkeletonRow(art: 56, round: round) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .frame(maxWidth: .infinity)
        .topAlignedSkeleton()
    }
}

// MARK: Empty states

/// Nothing to show yet: an icon, a line saying so, and a hint about what would fill it.
struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.headline).multilineTextAlignment(.center)
            if let message {
                Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Inline banner

/// A small frosted capsule at the top of a page that says something went wrong without
/// replacing what's there (a pull to refresh that failed, say). It fades away by itself.
struct InlineBanner: View {
    let text: String
    var icon: String = "exclamationmark.triangle.fill"

    var body: some View {
        Label(text, systemImage: icon)
            .font(.footnote.weight(.semibold))
            .lineLimit(2)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            .padding(.horizontal, 16)
            .padding(.top, 8)
    }
}

/// Shows `text` as an `InlineBanner` at the top while it is set, and clears it after a few seconds.
struct InlineBannerHost: ViewModifier {
    @Binding var text: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                ZStack {
                    if let text {
                        InlineBanner(text: text)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .onTapGesture { self.text = nil }
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: text)
            }
            .task(id: text) {
                guard text != nil else { return }
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                if !Task.isCancelled { text = nil }
            }
    }
}

extension View {
    func inlineBanner(_ text: Binding<String?>) -> some View { modifier(InlineBannerHost(text: text)) }
}

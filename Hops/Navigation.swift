import SwiftUI

/// The pages open in each tab (its navigation stack's path), kept apart from `UIState` so a
/// push redraws only the stacks, not every screen's backdrop. Anything can open a page on
/// the tab in front ("Go to artist" from a song menu, or from Now Playing) through
/// `SongActionCenter.open(_:)`, which ends up in `push(_:on:)`.
@MainActor
final class NavModel: ObservableObject {
    @Published var home: [Route] = []
    @Published var search: [Route] = []
    @Published var library: [Route] = []
    /// Bumped when the tab you are on is tapped again while already at its first page: that
    /// tab's first page scrolls back to the top.
    @Published private(set) var topTicks: [AppTab: Int] = [:]

    /// The path of a tab's stack; nil for Settings, which keeps its own.
    func path(for tab: AppTab) -> ReferenceWritableKeyPath<NavModel, [Route]>? {
        switch tab {
        case .home: return \NavModel.home
        case .search: return \NavModel.search
        case .library: return \NavModel.library
        case .settings: return nil
        }
    }

    func topTick(_ tab: AppTab) -> Int {
        topTicks[tab] ?? 0
    }

    /// The tab you are on was tapped again: back to its first page, or, already there, to the top.
    func reselect(_ tab: AppTab) {
        guard let key = path(for: tab) else { return }
        if self[keyPath: key].isEmpty {
            let next: Int = (topTicks[tab] ?? 0) + 1
            topTicks[tab] = next
        } else {
            self[keyPath: key] = []
        }
    }

    /// Opens `route` on `tab`'s stack, unless it is the page already on top.
    func push(_ route: Route, on tab: AppTab) {
        guard let key = path(for: tab) else { return }
        if self[keyPath: key].last == route { return }
        self[keyPath: key].append(route)
    }
}

/// One tab's navigation stack, bound to its path in `NavModel`. Every page a tab can open
/// is a `Route`, so `NavigationLink(value:)` in any list pushes onto the bound path.
struct TabStack<Root: View>: View {
    @ObservedObject var nav: NavModel
    let tab: AppTab
    let root: Root

    init(nav: NavModel, tab: AppTab, @ViewBuilder root: () -> Root) {
        self.nav = nav
        self.tab = tab
        self.root = root()
    }

    /// Settings has no path of its own (it keeps its own stack); it never gets a TabStack.
    private var binding: Binding<[Route]> {
        let key: ReferenceWritableKeyPath<NavModel, [Route]> = nav.path(for: tab) ?? \NavModel.home
        return $nav[dynamicMember: key]
    }

    var body: some View {
        NavigationStack(path: binding) {
            root
                .navigationDestination(for: Route.self) { route in
                    RouteView(route: route)
                }
        }
        .environment(\.scrollToTopTick, nav.topTick(tab))
    }
}

private struct ScrollToTopTickKey: EnvironmentKey {
    static let defaultValue: Int = 0
}

extension EnvironmentValues {
    /// Changes when the tab bar asks a tab's first page to scroll back to its top.
    var scrollToTopTick: Int {
        get { self[ScrollToTopTickKey.self] }
        set { self[ScrollToTopTickKey.self] = newValue }
    }
}

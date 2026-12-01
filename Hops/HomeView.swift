import SwiftUI

struct HomeView: View {
    @EnvironmentObject var auth: AuthService

    private struct Cached {
        var page: HomePage
        var at: Date
    }

    /// Pages already fetched, by chip title ("" is the plain feed): switching back to one
    /// is instant instead of waiting on the network again.
    @State private var cache: [String: Cached] = [:]
    @State private var chips: [Chip] = []
    @State private var selected = ""
    @State private var shown: HomePage?
    @State private var loadingKey: String?
    @State private var error: String?

    private var busy: Bool { loadingKey != nil && loadingKey == selected }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if !chips.isEmpty { chipRow }
                    if let shown {
                        Group {
                            ForEach(shown.shelves) { ShelfView(shelf: $0) }
                            if shown.continuation != nil {
                                ProgressView().frame(maxWidth: .infinity).padding()
                                    .task(id: shown.continuation) { await loadMore() }
                            }
                        }
                        .opacity(busy ? 0.35 : 1)
                    } else if let error {
                        ErrorView(message: error) { Task { await reload() } }.padding(.top, 80)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                    }
                }
                .padding(.vertical, 8)
                .animation(.easeOut(duration: 0.15), value: busy)
            }
            .overlay(alignment: .top) { if busy && shown != nil { ProgressView().padding(.top, 52) } }
            .navigationTitle("Home")
            .refreshable { await fetch(selected, params(for: selected)) }
            .task(id: auth.epoch) { await reload() }
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
            .safeAreaInset(edge: .bottom) { MiniPlayer() }
        }
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                    let on = selected == chip.title
                    Button { tap(chip) } label: {
                        Text(chip.title)
                            .font(.subheadline)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(on ? Color.accentColor : Color.secondary.opacity(0.18), in: Capsule())
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Loading

    private func params(for key: String) -> String? {
        key.isEmpty ? nil : chips.first { $0.title == key }?.params
    }

    /// Start over (first open, signing in or out).
    private func reload() async {
        cache = [:]
        chips = []
        shown = nil
        error = nil
        selected = ""
        await fetch("", nil)
    }

    /// The chip lights up at once; its page comes from the cache when there is one.
    private func tap(_ chip: Chip) {
        let key = selected == chip.title ? "" : chip.title
        selected = key
        if let c = cache[key], Date().timeIntervalSince(c.at) < 600 {
            shown = c.page
            return
        }
        Task { await fetch(key, params(for: key)) }
    }

    private func fetch(_ key: String, _ params: String?) async {
        loadingKey = key
        defer { if loadingKey == key { loadingKey = nil } }
        do {
            let page = try await YTMClient.shared.home(params: params)
            cache[key] = Cached(page: page, at: Date())
            if key.isEmpty && !page.chips.isEmpty { chips = page.chips }
            if selected == key { shown = page; error = nil }
        } catch {
            if selected == key && shown == nil { self.error = error.localizedDescription }
        }
    }

    private func loadMore() async {
        guard let token = shown?.continuation else { return }
        let key = selected
        do {
            let more = try await YTMClient.shared.homeMore(token)
            guard selected == key else { return }
            shown?.shelves.append(contentsOf: more.shelves)
            shown?.continuation = more.continuation
            if var c = cache[key] {
                c.page = shown ?? c.page
                cache[key] = c
            }
        } catch {
            shown?.continuation = nil
        }
    }
}

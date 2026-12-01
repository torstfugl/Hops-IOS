import SwiftUI

struct HomeView: View {
    @State private var page: HomePage?
    @State private var loading = false
    @State private var error: String?
    @State private var params: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if let page {
                        if !page.chips.isEmpty { chips(page.chips) }
                        ForEach(page.shelves) { ShelfView(shelf: $0) }
                        if page.continuation != nil {
                            ProgressView().frame(maxWidth: .infinity).padding()
                                .task(id: page.continuation) { await loadMore() }
                        }
                    } else if let error {
                        ErrorView(message: error) { Task { await load() } }.padding(.top, 80)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                    }
                }
                .padding(.vertical, 8)
            }
            .navigationTitle("Home")
            .refreshable { await load() }
            .task { if page == nil { await load() } }
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
            .safeAreaInset(edge: .bottom) { MiniPlayer() }
        }
    }

    private func chips(_ chips: [Chip]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                    Button {
                        params = chip.selected ? nil : chip.params
                        Task { await load() }
                    } label: {
                        Text(chip.title)
                            .font(.subheadline)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(chip.selected ? Color.accentColor : Color.secondary.opacity(0.18), in: Capsule())
                            .foregroundStyle(chip.selected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            page = try await YTMClient.shared.home(params: params)
            error = nil
        } catch {
            if page == nil { self.error = error.localizedDescription }
        }
    }

    private func loadMore() async {
        guard let token = page?.continuation else { return }
        do {
            let more = try await YTMClient.shared.homeMore(token)
            page?.shelves.append(contentsOf: more.shelves)
            page?.continuation = more.continuation
        } catch {
            page?.continuation = nil
        }
    }
}

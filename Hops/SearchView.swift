import SwiftUI

struct SearchView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var ui: UIState
    @EnvironmentObject var theme: Theme
    @Environment(\.toasts) private var toasts
    /// Bumped by a tap on Search in the tab bar while this page is in front: results to the top.
    @Environment(\.scrollToTopTick) private var scrollToTopTick
    @State private var text = ""
    @State private var submitted = ""
    @State private var filter: SearchFilter = .all
    @State private var rows: [SearchRow] = []
    @State private var suggestions: [String] = []
    @State private var recents: [String] = SearchView.loadRecents()
    @State private var loading = false
    @State private var error: String?
    /// Bumped by every search, so that only the latest one's answer is shown.
    @State private var searchRun = 0
    /// Bumped when a search's answer lands (not while it loads), so the results list starts
    /// afresh: back at the top, with no row keeping the cover of the result it showed before.
    @State private var resultsVersion = 0
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                field
                if !submitted.isEmpty && !focused { filterChips }
                content
            }
            .bottomBarInset()
            .background(AmbientTint(tab: .search))
            .navigationTitle("Search")
            .task(id: text) { await loadSuggestions() }
            .onChange(of: focused) { isFocused in
                ui.searching = isFocused
                // Settings can clear the history while this tab keeps its old copy.
                if isFocused { recents = Self.loadRecents(); Task { await loadSuggestions() } }
            }
            .onDisappear { ui.searching = false }
        }
    }

    // MARK: Pieces

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Songs, albums, artists", text: $text)
                .focused($focused)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { submit(text) }
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel("Clear text")
            }
            if focused {
                Button("Cancel") { focused = false; text = submitted }.font(.subheadline)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases, id: \.self) { f in
                    Button {
                        filter = f
                        Task { await runSearch() }
                    } label: {
                        Text(f.title)
                            .font(.subheadline)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(filter == f ? Color.accentColor : Color.secondary.opacity(0.18), in: Capsule())
                            .foregroundStyle(filter == f ? theme.onAccent : Color.primary)
                    }
                    .buttonStyle(PressableStyle(scale: 0.94))
                    .accessibilityAddTraits(filterTraits(f))
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }

    @ViewBuilder private var content: some View {
        if focused || submitted.isEmpty {
            suggestionList
        } else if loading && rows.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
            Spacer()
        } else if let error {
            ErrorView(message: error) { Task { await runSearch() } }.padding(.top, 40)
            Spacer()
        } else if rows.isEmpty {
            EmptyStateView(icon: "magnifyingglass", title: "No results for “\(submitted)”", message: noResultsHint)
                .padding(.top, 20)
            Spacer()
        } else {
            // One results view whether or not a search is running, so a filter change doesn't
            // rebuild the list: while the next answer loads the old results stay, dimmed and
            // out of reach, under a small spinner, instead of the page blanking.
            results
                .id(resultsVersion)
                .opacity(resultsOpacity)
                .allowsHitTesting(!loading)
                .overlay(alignment: .top) { resultsSpinner }
        }
    }

    private var resultsOpacity: Double { loading ? 0.45 : 1 }

    private func filterTraits(_ f: SearchFilter) -> AccessibilityTraits {
        filter == f ? [.isButton, .isSelected] : .isButton
    }

    @ViewBuilder private var resultsSpinner: some View {
        if loading { ProgressView().padding(.top, 24) }
    }

    private var noResultsHint: String {
        filter == .all ? "Check the spelling, or try other words." : "Try another filter, or check the spelling."
    }

    private var suggestionList: some View {
        List {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                if recents.isEmpty {
                    EmptyStateView(icon: "magnifyingglass", title: "Search YouTube Music",
                                   message: "Songs, albums, artists and playlists. Your recent searches show up here.")
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    Section {
                        ForEach(recents, id: \.self) { r in
                            Button { text = r; submit(r) } label: {
                                Label(r, systemImage: "clock.arrow.circlepath").foregroundStyle(.primary)
                            }
                        }
                    } header: {
                        HStack {
                            Text("Recent")
                            Spacer()
                            Button("Clear") {
                                recents = []
                                Self.saveRecents([])
                                toasts?.show("Search history cleared", icon: "trash")
                            }
                            .font(.caption)
                        }
                    }
                }
            } else {
                ForEach(suggestions, id: \.self) { s in suggestionRow(s) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// A suggestion searches when tapped; its arrow puts it in the field to keep typing.
    /// Both buttons are borderless: in a List row a plain button takes the tap for the whole
    /// row, so a tap on the arrow would fire both.
    private func suggestionRow(_ s: String) -> some View {
        HStack(spacing: 8) {
            Button { text = s; submit(s) } label: {
                Label(s, systemImage: "magnifyingglass")
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            Button { text = s + " "; focused = true } label: {
                Image(systemName: "arrow.up.left")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit “\(s)”")
            .accessibilityHint("Puts the suggestion in the search field")
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
    }

    private var results: some View {
        let songs: [Track] = rows.compactMap { if case .track(let t) = $0 { return t } else { return nil } }
        return ScrollViewReader { proxy in
            List {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .track(let t):
                        songRow(t, in: songs)
                    case .card(let c):
                        if case .route(let r) = c.kind {
                            NavigationLink(value: r) { CardRow(card: c) }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: scrollToTopTick) { _ in
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(0, anchor: .top) }
            }
        }
    }

    /// A song plays when tapped; its "⋯" (a button of its own: both are borderless, so a
    /// List row doesn't hand one's tap to the other) opens the song menu.
    private func songRow(_ t: Track, in songs: [Track]) -> some View {
        HStack(spacing: 4) {
            Button { player.play(t, in: songs) } label: { TrackRow(track: t, highlighted: player.current?.id == t.id).foregroundStyle(.primary) }
                .buttonStyle(.borderless)
            SongMoreButton(track: t)
        }
        .songRowActions(t)
    }

    // MARK: Actions

    private func submit(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        text = q
        submitted = q
        focused = false
        recents.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        recents.insert(q, at: 0)
        if recents.count > 12 { recents.removeLast() }
        Self.saveRecents(recents)
        Task { await runSearch() }
    }

    private func runSearch() async {
        let query = submitted, chosen = filter
        guard !query.isEmpty else { return }
        searchRun += 1
        let run = searchRun
        loading = true
        error = nil
        do {
            let found = try await YTMClient.shared.search(query, filter: chosen)
            // A newer search (a retry, another filter or query) has started: its answer wins.
            guard run == searchRun else { return }
            rows = found
            resultsVersion += 1
        } catch {
            guard run == searchRun else { return }
            rows = []
            if !isCancellation(error) { self.error = friendlyMessage(error) }
        }
        loading = false
    }

    private func loadSuggestions() async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard focused, !q.isEmpty else { suggestions = []; return }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        if let s = try? await YTMClient.shared.suggestions(q) { suggestions = s }
    }

    private static let recentsKey = "recentSearches"
    private static func loadRecents() -> [String] { UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] }
    private static func saveRecents(_ r: [String]) { UserDefaults.standard.set(r, forKey: recentsKey) }
}

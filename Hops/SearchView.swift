import SwiftUI

/// Search, as the desktop app does it: an unfiltered search asks YouTube Music for each kind
/// of result on its own (songs, videos, albums, artists, playlists), so every section holds a
/// full page, and each section's See all (or a filter chip) lists that kind in full, a page
/// at a time. Suggestions show while typing; while the field is empty, the search home
/// (SearchHomeView.swift): past searches, recent plays, moods and genres.
struct SearchView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var ui: UIState
    @EnvironmentObject var theme: Theme
    @Environment(\.toasts) private var toasts
    @State private var text = ""
    @State private var submitted = ""
    @State private var filter: SearchFilter = .all
    /// The last unfiltered search's results (kept while a filter is shown, so All is instant).
    @State private var overview: SearchResults?
    /// The last filtered search's results.
    @State private var filtered: FilteredSearch?
    @State private var suggestions = SearchSuggestions()
    @State private var recents: [String] = SearchView.loadRecents()
    @State private var loading = false
    @State private var error: String?
    /// A pull to refresh that failed: said in a banner, the results already shown stay.
    @State private var banner: String?
    /// Bumped by every search, so that only the latest one's answer is shown.
    @State private var searchRun = 0
    /// Bumped when a search's answer lands (not while it loads, nor when a page is added), so
    /// the results list starts afresh: back at the top, with no row keeping the cover of the
    /// result it showed before.
    @State private var resultsVersion = 0
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            page
                .inlineBanner($banner)
                .task(id: suggestionKey) { await loadSuggestions() }
                .onChange(of: focused) { isFocused in
                    ui.searching = isFocused
                    // Settings can clear the history while this tab keeps its old copy.
                    if isFocused { recents = Self.loadRecents() }
                    // The field emptied and left (the search home scrolled, or Return): stay on
                    // the search home rather than flip back to the old results under an empty field.
                    if !isFocused && trimmedText.isEmpty && !submitted.isEmpty { leaveResults() }
                }
                .onChange(of: ui.tab) { tab in
                    // Back from Settings, which can clear the history: the search home shows it as it is.
                    if tab == .search { recents = Self.loadRecents() }
                }
                .onDisappear { ui.searching = false }
        }
    }

    private var page: some View {
        VStack(spacing: 0) {
            field
            if !submitted.isEmpty && !focused { filterChips }
            content
        }
        .bottomBarInset()
        .background(AmbientTint(tab: .search))
        .navigationTitle("Search")
    }

    // MARK: Pieces

    /// The frosted search box (the cards' glass), with Cancel beside it while it is in use.
    private var field: some View {
        HStack(spacing: 10) {
            searchBox
            if focused {
                Button("Cancel") { focused = false; text = submitted }
                    .font(.subheadline.weight(.medium))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: focused)
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    private var searchBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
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
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(SearchFieldGlass(focused: focused))
    }

    private var filterChips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SearchFilter.allCases, id: \.self) { f in
                        chip(f).id(f)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            .onChange(of: filter) { f in
                // A See all can pick a chip that is out of sight.
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(f, anchor: .center) }
            }
        }
    }

    private func chip(_ f: SearchFilter) -> some View {
        let on: Bool = filter == f
        return Button { pick(f) } label: {
            Text(f.title)
                .font(.subheadline)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.18), in: Capsule())
                .foregroundStyle(on ? theme.onAccent : Color.primary)
        }
        .buttonStyle(PressableStyle(scale: 0.94))
        .accessibilityAddTraits(filterTraits(f))
    }

    @ViewBuilder private var content: some View {
        if showsHome {
            SearchHomeView(recents: recents,
                           onSearch: { submit($0) },
                           onEdit: { edit($0) },
                           onRemove: { forget($0) },
                           onClear: { clearRecents() })
        } else if focused || submitted.isEmpty {
            suggestionList
        } else if let error {
            ErrorView(message: error) { startSearch(force: true) }.padding(.top, 40)
            Spacer()
        } else if filter == .all {
            overviewContent
        } else {
            filteredContent
        }
    }

    @ViewBuilder private var overviewContent: some View {
        if let results = overview, !(results.isEmpty && loading) {
            if results.isEmpty {
                noResults
            } else {
                // One results view whether or not a search is running, so a new search doesn't
                // blank the page: while its answer loads the old results stay, dimmed and out
                // of reach, under a small spinner.
                SearchOverviewList(results: results,
                                   onSeeAll: { seeAll($0) },
                                   onSearch: { searchFor($0) },
                                   onRefresh: { await refresh() })
                    .id(resultsVersion)
                    .opacity(resultsOpacity)
                    .allowsHitTesting(!loading)
                    .overlay(alignment: .top) { resultsSpinner }
            }
        } else {
            ListSkeleton()
        }
    }

    @ViewBuilder private var filteredContent: some View {
        if let shown = shownFiltered, !(shown.rows.isEmpty && loading) {
            if shown.rows.isEmpty && shown.continuation == nil {
                noResults
            } else {
                SearchFilteredList(search: shown,
                                   onLoadMore: { loadMore() },
                                   onRetryMore: { retryMore() },
                                   onSearch: { searchFor($0) },
                                   onRefresh: { await refresh() })
                    .id(resultsVersion)
                    .opacity(resultsOpacity)
                    .allowsHitTesting(!loading)
                    .overlay(alignment: .top) { resultsSpinner }
            }
        } else {
            ListSkeleton(round: filter == .artists)
        }
    }

    /// The filtered results for the chip picked (they may still be the previous query's,
    /// dimmed, while the new answer loads).
    private var shownFiltered: FilteredSearch? {
        guard let f = filtered, f.filter == filter, f.query == submitted || loading else { return nil }
        return f
    }

    @ViewBuilder private var noResults: some View {
        EmptyStateView(icon: "magnifyingglass", title: "No results for “\(submitted)”", message: noResultsHint)
            .padding(.top, 20)
        Spacer()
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

    // MARK: Suggestions and history

    private var trimmedText: String { text.trimmingCharacters(in: .whitespaces) }

    /// Suggestions follow what is typed while the field is in use.
    private var suggestionKey: String { focused ? "typing:" + text : "idle" }

    /// Nothing typed, and no results to go back to (or the field is in use): the search home,
    /// with the recent searches, recent plays and moods and genres to start from.
    private var showsHome: Bool {
        trimmedText.isEmpty && (focused || submitted.isEmpty)
    }

    private var suggestionList: some View {
        List {
            suggestionsContent
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
    }

    /// A recent search put back in the field, to change it before searching.
    private func edit(_ r: String) {
        text = r
        focused = true
    }

    /// Forgets the search shown (its results stay cached), for the search home.
    private func leaveResults() {
        searchTask?.cancel()
        searchRun += 1
        loading = false
        error = nil
        submitted = ""
    }

    private func clearRecents() {
        recents = []
        Self.saveRecents([])
        toasts?.show("Search history cleared", icon: "trash")
    }

    @ViewBuilder private var suggestionsContent: some View {
        // What is typed, searched as it is: there even before the suggestions arrive.
        suggestionRow(SearchTerm(text: trimmedText, fromHistory: false), typed: true)
        ForEach(shownTerms, id: \.self) { term in
            suggestionRow(term, typed: false)
        }
        if !suggestions.hits.isEmpty {
            Section {
                ForEach(suggestions.hits, id: \.key) { hit in hitRow(hit) }
            } header: {
                Text("Top matches")
            }
        }
    }

    /// The suggested terms, without the one already typed.
    private var shownTerms: [SearchTerm] {
        let typed: String = trimmedText.lowercased()
        return Array(suggestions.terms.filter { $0.text.lowercased() != typed }.prefix(8))
    }

    /// A suggestion searches when tapped; its arrow puts it in the field to keep typing.
    /// Both buttons are borderless: in a List row a plain button takes the tap for the whole
    /// row, so a tap on the arrow would fire both.
    private func suggestionRow(_ term: SearchTerm, typed: Bool) -> some View {
        let s: String = term.text
        let icon: String = term.fromHistory ? "clock.arrow.circlepath" : "magnifyingglass"
        return HStack(spacing: 8) {
            Button { text = s; submit(s) } label: {
                Label(s, systemImage: icon)
                    .foregroundStyle(.primary)
                    .fontWeight(typed ? Font.Weight.semibold : Font.Weight.regular)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            if !typed {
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
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
    }

    /// A song the words likely mean plays at once (autoplay carries on from it, as the
    /// desktop starts its radio); an artist or album opens its page.
    @ViewBuilder private func hitRow(_ hit: SearchRow) -> some View {
        if let t = hit.track {
            HStack(spacing: 4) {
                Button { playHit(t) } label: {
                    TrackRow(track: t, highlighted: player.current?.id == t.id).foregroundStyle(.primary)
                }
                .buttonStyle(.borderless)
                SongMoreButton(track: t)
            }
            .songRowActions(t)
        } else if let c = hit.card, case .route(let r) = c.kind {
            NavigationLink(value: r) { CardRow(card: c) }
        }
    }

    private func playHit(_ t: Track) {
        player.play(t, in: [t])
        Haptics.impact()
    }

    private func loadSuggestions() async {
        let q: String = trimmedText
        guard focused, !q.isEmpty else {
            suggestions = SearchSuggestions()
            return
        }
        // Typing on: wait for a pause before asking (a new letter cancels this task).
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        do {
            let found = try await YTMClient.shared.searchSuggestions(q)
            guard !Task.isCancelled, q == trimmedText else { return }
            suggestions = found
        } catch {
            // Suggestions are a help, not the search: the old ones stay.
        }
    }

    private func forget(_ r: String) {
        recents.removeAll { $0 == r }
        Self.saveRecents(recents)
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
        startSearch(force: true)
    }

    /// "Did you mean …" tapped.
    private func searchFor(_ q: String) {
        submit(q)
    }

    private func pick(_ f: SearchFilter) {
        guard f != filter else { return }
        Haptics.selection()
        filter = f
        startSearch(force: false)
    }

    /// A section's See all: its filter, listed in full.
    private func seeAll(_ f: SearchFilter) {
        Haptics.selection()
        filter = f
        startSearch(force: false)
    }

    /// Shows the results for the query and filter now picked: those already here at once
    /// (unless `force`), else a new search. A search still running for an earlier pick stops.
    private func startSearch(force: Bool) {
        searchTask?.cancel()
        searchRun += 1
        let run: Int = searchRun
        searchTask = Task { await performSearch(run: run, force: force, refreshing: false) }
    }

    /// Pull to refresh, in its own task so a redraw of the page can't cancel it halfway.
    private func refresh() async {
        searchTask?.cancel()
        searchRun += 1
        let run: Int = searchRun
        await Task { await performSearch(run: run, force: true, refreshing: true) }.value
    }

    private func performSearch(run: Int, force: Bool, refreshing: Bool) async {
        let query: String = submitted
        let chosen: SearchFilter = filter
        guard !query.isEmpty, run == searchRun else { return }
        error = nil
        if !force && showKept(query: query, filter: chosen) {
            loading = false
            return
        }
        if !refreshing { loading = true }
        do {
            if chosen == .all {
                let found = try await YTMClient.shared.searchAll(query)
                // A newer search (a retry, another filter or query) has started: its answer wins.
                guard run == searchRun else { return }
                overview = found
            } else {
                let page = try await YTMClient.shared.searchPage(query, filter: chosen)
                guard run == searchRun else { return }
                filtered = FilteredSearch(query: query, filter: chosen, page: page)
            }
            // A pull to refresh keeps the list where it is; a new search starts it afresh.
            if !refreshing { resultsVersion += 1 }
        } catch {
            guard run == searchRun else { return }
            if !isCancellation(error) {
                let message: String = friendlyMessage(error)
                if refreshing && hasResults(query: query, filter: chosen) {
                    banner = "Couldn't refresh. " + message
                    Haptics.failure()
                } else {
                    self.error = message
                }
            }
        }
        loading = false
    }

    /// Shows results already here for this query and filter: the filter's own list, else
    /// the first page the unfiltered search got for it. False when there are none.
    private func showKept(query: String, filter chosen: SearchFilter) -> Bool {
        if chosen == .all {
            return overview?.query == query
        }
        if let f = filtered, f.query == query, f.filter == chosen { return true }
        if let o = overview, o.query == query, let first = o.page(for: chosen) {
            filtered = FilteredSearch(query: query, filter: chosen, page: first)
            resultsVersion += 1
            return true
        }
        return false
    }

    private func hasResults(query: String, filter chosen: SearchFilter) -> Bool {
        if chosen == .all { return overview?.query == query }
        guard let f = filtered else { return false }
        return f.query == query && f.filter == chosen
    }

    // MARK: More results

    /// Asks for the next page of the filter shown, while there is one and none is on its way.
    private func loadMore() {
        guard var f = filtered, f.filter == filter, let token = f.continuation,
              f.query == submitted, !loading,
              !f.loadingMore, f.moreFailed == nil else { return }
        f.loadingMore = true
        filtered = f
        let query: String = f.query
        let chosen: SearchFilter = f.filter
        Task { await fetchMore(query: query, filter: chosen, token: token) }
    }

    private func retryMore() {
        guard var f = filtered else { return }
        f.moreFailed = nil
        filtered = f
        loadMore()
    }

    /// Adds the page after `token` to the list, if the list is still the one it was asked
    /// for. A page that brings nothing new is skipped, a few at most.
    private func fetchMore(query: String, filter chosen: SearchFilter, token: String) async {
        var current: String = token
        var asked = 0
        while true {
            asked += 1
            do {
                let page = try await YTMClient.shared.searchMore(current)
                guard var f = filtered, f.query == query, f.filter == chosen, f.continuation == current else { return }
                let added: Int = f.append(page)
                if added == 0, let next = f.continuation, asked < 3 {
                    filtered = f
                    current = next
                    continue
                }
                if added == 0 { f.continuation = nil }
                f.loadingMore = false
                filtered = f
                return
            } catch {
                guard var f = filtered, f.query == query, f.filter == chosen, f.continuation == current else { return }
                f.loadingMore = false
                if !isCancellation(error) { f.moreFailed = "Couldn't load more. " + friendlyMessage(error) }
                filtered = f
                return
            }
        }
    }

    private static let recentsKey = "recentSearches"
    private static func loadRecents() -> [String] { UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] }
    private static func saveRecents(_ r: [String]) { UserDefaults.standard.set(r, forKey: recentsKey) }
}

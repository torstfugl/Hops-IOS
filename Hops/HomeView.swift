import SwiftUI

struct HomeView: View {
    @EnvironmentObject var auth: AuthService
    @EnvironmentObject var theme: Theme
    @Environment(\.toasts) private var toasts
    @Environment(\.scenePhase) private var scenePhase
    /// Bumped by a tap on Home in the tab bar while this page is in front: back to the top.
    @Environment(\.scrollToTopTick) private var scrollToTopTick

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
    /// Chip pages being fetched (a tap, a refresh or the background prefetch).
    @State private var inFlight: Set<String> = []
    @State private var error: String?
    /// Bumped by every reload, so that fetches from before it don't write over the new state.
    @State private var generation = 0
    /// The sign-in epoch the feed was last loaded for; nil until the first load (launch).
    @State private var loadedEpoch: Int?
    /// At launch, until the feed saved on disk has been looked for: nothing shows rather than
    /// placeholders that the saved feed would replace a moment later.
    @State private var readingDisk = true
    /// The background fetch of the chips' pages, started a while after the feed shows.
    @State private var prefetch: Task<Void, Never>?
    /// Whether the app is in use (kept in state so the prefetch, which runs outside `body`,
    /// reads the current value).
    @State private var appActive = true

    /// The page for the chosen chip isn't here yet: placeholders stand in for it.
    private var waiting: Bool { inFlight.contains(selected) && cache[selected] == nil }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if !chips.isEmpty { chipRow.id(Self.topID) }
                    if waiting || (shown == nil && error == nil) {
                        if !readingDisk { SkeletonShelves() }
                    } else if let shown {
                        ForEach(Array(shown.shelves.enumerated()), id: \.element.id) { i, shelf in
                            ShelfView(shelf: shelf).fadeIn(delay: Double(min(i, 4)) * 0.06)
                        }
                        if shown.continuation != nil {
                            Color.clear.frame(height: 1)
                                .task(id: shown.continuation) { await loadMore() }
                        }
                    } else if let error {
                        errorView(error)
                    }
                }
                .padding(.vertical, 8)
                .animation(.easeInOut(duration: 0.25), value: waiting)
                .animation(.easeInOut(duration: 0.25), value: selected)
            }
            .bottomBarInset()
            .background(AmbientTint(tab: .home))
            .navigationTitle("Home")
            .refreshable { await refresh() }
            .task(id: auth.epoch) { await reload() }
            .onChange(of: scenePhase) { appActive = $0 == .active }
            .onChange(of: scrollToTopTick) { _ in scrollToTop(proxy) }
        }
    }

    private static let topID = "home-top"

    /// The feed couldn't load and none was saved. Offline, the downloads (if any) still play.
    private func errorView(_ message: String) -> some View {
        VStack(spacing: 4) {
            ErrorView(message: message) { Task { await reload() } }
            if message == offlineMessage {
                OfflineDownloadsLink()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    /// To the chips (or the first shelf when there are none).
    private func scrollToTop(_ proxy: ScrollViewProxy) {
        if !chips.isEmpty {
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(Self.topID, anchor: .top) }
        } else if let first = shown?.shelves.first {
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(first.id, anchor: .top) }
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
                            .foregroundStyle(on ? theme.onAccent : Color.primary)
                    }
                    .buttonStyle(PressableStyle(scale: 0.94))
                    .accessibilityAddTraits(chipTraits(on))
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chipTraits(_ on: Bool) -> AccessibilityTraits {
        on ? [.isButton, .isSelected] : .isButton
    }

    // MARK: Loading

    private func params(for key: String) -> String? {
        key.isEmpty ? nil : chips.first { $0.title == key }?.params
    }

    /// Start over (first open, signing in or out). Fetches still running from before
    /// belong to an older generation and write nothing when they finish. At launch the feed
    /// saved last time shows at once, until the fresh one replaces it.
    private func reload() async {
        generation += 1
        let gen = generation
        prefetch?.cancel()
        prefetch = nil
        cache = [:]
        chips = []
        shown = nil
        error = nil
        selected = ""
        inFlight = []
        let launch = loadedEpoch == nil
        // Signed in or out since: the saved feed belongs to the other state (or account).
        if let last = loadedEpoch, last != auth.epoch { HomeCache.clear() }
        loadedEpoch = auth.epoch
        if launch {
            let saved = await HomeCache.load(signedIn: auth.signedIn)
            if gen == generation, shown == nil, let saved {
                cache[""] = Cached(page: saved, at: .distantPast)
                if !saved.chips.isEmpty { chips = saved.chips }
                shown = saved
            }
        }
        readingDisk = false
        if Task.isCancelled || gen != generation { return }
        await auth.whenReady()
        if Task.isCancelled { return }
        let ok = await fetch("", nil, retries: 1)
        if ok, gen == generation, !Task.isCancelled { schedulePrefetch(gen) }
        if !ok, gen == generation, !Task.isCancelled, shown != nil {
            toasts?.show("Offline: showing your last Home", icon: "wifi.slash")
        }
    }

    /// The chip lights up at once; its page comes from the cache when there is one,
    /// else placeholders show until it arrives.
    private func tap(_ chip: Chip) {
        let key = selected == chip.title ? "" : chip.title
        selected = key
        error = nil
        if let c = cache[key] {
            withAnimation(.easeInOut(duration: 0.22)) { shown = c.page }
            // Quietly refresh a page that has gone stale.
            if Date().timeIntervalSince(c.at) > 600 { Task { await fetch(key, params(for: key)) } }
            return
        }
        if !inFlight.contains(key) { Task { await fetch(key, params(for: key)) } }
    }

    /// Fetch the first chips' pages in the background so tapping them is instant: a while
    /// after the feed shows (its covers load first), one at a time, and only while the app
    /// is in use. A reload cancels it.
    private func schedulePrefetch(_ gen: Int) {
        prefetch?.cancel()
        prefetch = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await prefetchChips(gen)
        }
    }

    private func prefetchChips(_ gen: Int) async {
        for chip in chips.prefix(5) {
            if Task.isCancelled || gen != generation || !appActive { return }
            guard cache[chip.title] == nil, !inFlight.contains(chip.title) else { continue }
            await fetch(chip.title, chip.params)
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Pull to refresh. A failure while a page is on screen would otherwise go unnoticed
    /// (the error view only replaces an empty page): it is said in a toast.
    private func refresh() async {
        let hadPage = shown != nil
        let ok = await fetch(selected, params(for: selected))
        if !ok && hadPage {
            Haptics.failure()
            toasts?.show("Couldn't refresh Home", icon: "exclamationmark.triangle.fill")
        }
    }

    /// Load a chip's page ("" is the plain feed). `retries`: how many times to try again,
    /// placeholders still showing, before an error is shown. False only when the fetch
    /// failed (not when it was cancelled, superseded or already running).
    @discardableResult
    private func fetch(_ key: String, _ params: String?, retries: Int = 0) async -> Bool {
        guard !inFlight.contains(key) else { return true }
        let gen = generation
        inFlight.insert(key)
        defer { if gen == generation { inFlight.remove(key) } }
        var retriesLeft = retries
        while true {
            do {
                let page = try await YTMClient.shared.home(params: params)
                guard gen == generation else { return true }
                cache[key] = Cached(page: page, at: Date())
                if key.isEmpty && !page.chips.isEmpty { chips = page.chips }
                if key.isEmpty { HomeCache.save(page, signedIn: auth.signedIn) }
                if selected == key { withAnimation(.easeOut(duration: 0.3)) { shown = page }; error = nil }
                return true
            } catch {
                // Cancelled (a reload replaced this one): not a failure, show nothing.
                guard gen == generation, !isCancellation(error) else { return true }
                // Only a network failure that tends to pass is worth another try (not a timeout).
                if retriesLeft > 0, isTransient(error) {
                    retriesLeft -= 1
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled || gen != generation { return true }
                    continue
                }
                if selected == key && shown == nil { self.error = friendlyMessage(error) }
                return false
            }
        }
    }

    private func loadMore() async {
        guard let token = shown?.continuation else { return }
        let key = selected
        let gen = generation
        do {
            let more = try await YTMClient.shared.homeMore(token)
            guard gen == generation, selected == key else { return }
            shown?.shelves.append(contentsOf: more.shelves)
            shown?.continuation = more.continuation
            if var c = cache[key] {
                c.page = shown ?? c.page
                cache[key] = c
            }
        } catch {
            // Cancelled when the chip changed: the page shown now is another one, keep its token.
            guard !isCancellation(error), gen == generation, selected == key else { return }
            shown?.continuation = nil
        }
    }
}

/// Grey placeholder shelves, pulsing gently, while a page loads.
struct SkeletonShelves: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 5).frame(width: 180, height: 22).padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(0..<4, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 6) {
                                    RoundedRectangle(cornerRadius: 8).frame(width: 150, height: 150)
                                    RoundedRectangle(cornerRadius: 4).frame(width: 110, height: 13)
                                    RoundedRectangle(cornerRadius: 4).frame(width: 70, height: 11)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .disabled(true)
                }
            }
        }
        .skeletonPulse()
    }
}

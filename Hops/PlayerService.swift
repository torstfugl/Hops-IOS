import AVFoundation
import Combine
import MediaPlayer
import os
import UIKit

/// Diagnostics for background playback (readable in Console.app with the phone connected).
private let playerLog = Logger(subsystem: "dev.hops.ios", category: "player")

/// The play position, kept apart from `PlayerService` so that only the views that show it
/// (the seek bar) redraw as it moves, not every screen that watches the player.
final class PlaybackClock: ObservableObject {
    @Published var position: Double = 0
}

/// Queue and playback. Audio keeps going with the screen locked or the app in the
/// background (UIBackgroundModes `audio` plus an `.playback` audio session), and the
/// lock screen / Control Center / headphone buttons drive it through MPRemoteCommandCenter.
@MainActor
final class PlayerService: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    private(set) var position: Double = 0
    let clock = PlaybackClock()
    @Published private(set) var duration: Double = 0
    @Published var errorMessage: String?
    @Published var showNowPlaying = false
    /// The first song autoplay added to the queue (shown under an "Autoplay" label).
    @Published private(set) var radioStart: String?
    @Published private(set) var recent: [Track] = PlayerService.loadRecent()
    /// Shuffle puts the song playing first and the others in random order, as the desktop
    /// app does; turning it off puts the whole queue back in its first order.
    @Published private(set) var shuffle = false
    @Published var repeatMode: RepeatMode = .off

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    private let player = AVPlayer()
    private var loadTask: Task<Void, Never>?
    private var statusObservers = Set<AnyCancellable>()
    private var itemObservers = Set<AnyCancellable>()
    /// The current item's notifications (its end, a failure mid-song).
    private var itemNotes: [NSObjectProtocol] = []
    /// Watches a stream that stopped coming (see `watchStall`).
    private var stallTask: Task<Void, Never>?
    /// Watches an item that never becomes ready (see `watchLoad`).
    private var loadWatch: Task<Void, Never>?
    /// A seek asked for while the song (or its HLS fallback) was loading: done once it's ready.
    private var pendingSeek: Double?
    /// The item `begin` waits on to seek before playing: the status sink leaves the pending
    /// seek to it.
    private weak var seekingItem: AVPlayerItem?
    /// From a load's start until `begin` decides whether to play the new item: Play meanwhile
    /// only records the wish (the item in the player may be the old, dead one).
    private var itemPending = false
    /// Keeps the app running in the background while the next song is fetched (see `holdBackground`).
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var timeObserver: Any?
    private var usingProgressive = false
    private var currentStream: ResolvedStream?
    private var artwork: (id: String, art: MPMediaItemArtwork)?
    /// The radio fetch running for a queue (its `queueGeneration`): a top-up and the end of
    /// the queue share it rather than fetch twice.
    private var radioFetch: (generation: Int, task: Task<Void, Never>)?
    private var failuresInARow = 0
    /// Bumped whenever the queue is replaced, so radio songs fetched for an older queue
    /// aren't added to the new one.
    private var queueGeneration = 0
    /// The queue as it was before shuffling, to put the order back.
    private var unshuffled: [Track]?
    /// Whether the user wants music playing: an interruption (a call, Siri) only resumes
    /// what was playing, and a pause by the user stays paused. The play/pause buttons show it
    /// (a song loading or buffering shows as playing). Set it with `setWantsPlayback`.
    @Published private(set) var wantsPlayback = false
    /// Whether music was wanted when the current interruption began: only then may its end resume it.
    private var resumeAfterInterruption = false
    /// Streams resolved lately, by video id: the next song's is fetched while the current one
    /// plays (see `prefetchNextIfNeeded`), so that when a song ends in the background the next
    /// one starts with no network call in between, while iOS might suspend the app. Kept for
    /// `streamTTL` only (googlevideo links expire, and may be tied to the network address);
    /// failures are never kept.
    private var streams: [String: (stream: ResolvedStream, at: Date)] = [:]
    private static let streamTTL: TimeInterval = 15 * 60
    private static let maxStreams = 6
    /// The one prefetch for the song playing: which song it fetches, and its task. Cleared when
    /// a song starts, so each song tries each next song once (an error is not tried again).
    private var prefetch: (id: String, task: Task<Void, Never>)?
    /// When `prefetch` began.
    private var prefetchAt = Date.distantPast
    /// The song loading now came from `streams`, and has not played yet: if it fails, it is
    /// fetched afresh once (see `retryUncached`) instead of skipped.
    private var startedFromCache = false
    /// The song loading or playing comes from its downloaded file (see `start`): none of the
    /// stream's fallbacks (HLS, a fresh resolve, the early-end checks) apply to it, and if the
    /// file fails it is removed and the song loaded from the network instead.
    private var playingLocal = false
    /// The song whose downloaded file just failed: loaded from the network, not the file, so
    /// a bad file is tried only once.
    private var skipLocal: String?
    /// Must match `YTMClient.playerUA` (the stream URLs are fetched for that client); a
    /// constant here so `begin` needn't hop to the YTMClient actor on its way to playing.
    private static let playbackUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    /// The sleep timer's wall-clock deadline (time in the background counts), or nil.
    @Published private(set) var sleepDeadline: Date?
    /// The sleep timer pauses when the song playing ends, instead of going on to the next.
    @Published private(set) var sleepAtEnd = false
    private var sleepTask: Task<Void, Never>?
    /// A sleep fade is running: `sleepFade` goes from 1 down to 0, and is put back to 1 once
    /// it is over or cancelled.
    private var sleepFading = false

    // Volume: the player's volume is always `musicGain * duckGain * sleepFade` (see `applyVolume`).
    /// Settings › Playback › Music level: a ceiling on Hops' own volume.
    private var musicGain: Float = PlayerService.storedMusicGain
    /// Lowered to Settings' "Music volume while other audio plays" while another app plays
    /// alongside Hops ("Play together"); 1 otherwise. Ramped, never jumped, while audible.
    private var duckGain: Float = 1
    /// Where `duckGain` is going (the ramp's end).
    private var duckTarget: Float = 1
    private var duckRamp: Task<Void, Never>?
    /// Checks every 1.5 s whether another app plays (iOS posts nothing when a mixable one starts).
    private var duckPoll: Task<Void, Never>?
    /// Whether Hops is lowered for another app's audio now (for the log).
    private var duckedForOthers = false
    /// The audio mode and duck level `defaultsChanged` last saw.
    private var seenAudioMode: String?
    private var seenDuckLevel: Float?
    private var volumeLogTask: Task<Void, Never>?
    /// The sleep timer's fade: 1, or going down to 0 over its last seconds.
    private var sleepFade: Float = 1

    // Timing, for the playback log (Settings › Developer).
    /// When the song loading now was asked for, and how (resolve, cached, file, HLS fallback).
    private var loadMark: (at: Date, kind: String)?
    /// The seek in flight or waiting to play again: its token, where from and to, whether the
    /// target was already loaded, when it was asked for and when AVPlayer finished it.
    private var seekMark: SeekMark?
    private struct SeekMark {
        let token: Int
        let from: Double
        let to: Double
        let inBuffer: String
        let at: Date
        var done: Date?
    }
    private var seekToken = 0
    /// A seek not finished yet (its token): the periodic observer leaves the position shown alone.
    private var seekInFlight: Int?
    /// When the last seek was asked for (see `watchStall`).
    private var lastSeekAt: Date?
    /// Since when the player waits for data while music is wanted.
    private var waitingSince: Date?
    /// Network errors logged for the current item (a few at most).
    private var netErrorsLogged = 0
    private var seekNudge: Task<Void, Never>?
    /// The player waits for data while music is wanted (shown after 0.4 s, so a short wait
    /// doesn't flash a spinner): the seek bar shows it is loading, not frozen.
    @Published private(set) var isBuffering = false
    private var bufferingTask: Task<Void, Never>?
    /// The song just started has not played yet: autoplay's top-up waits for it to play, so
    /// its fetch doesn't compete with the song's own load.
    private var radioTopUpDue = false

    /// The song and position restored from the last launch, not loaded yet: Play loads it
    /// from there. Cleared by any `start`.
    private var restored: (id: String, at: Double)?
    private var saveTask: Task<Void, Never>?
    private var positionSavedAt = Date.distantPast

    init() {
        restoreSession()
        configureAudioSession()
        observePlayer()
        observeSystem()
        observeSession()
        Self.installRemoteCommands(self)
        seenAudioMode = Self.audioMode
        seenDuckLevel = Self.duckLevel
        applyVolume()
    }

    // MARK: Queue control

    func play(_ track: Track, in tracks: [Track]) {
        let i = tracks.firstIndex(of: track) ?? 0
        replaceQueue(tracks, startingAt: i, shuffled: shuffle)
    }

    /// Play an album or playlist from its start, or shuffled.
    func playCollection(_ tracks: [Track], shuffled: Bool) {
        guard !tracks.isEmpty else { return }
        replaceQueue(tracks, startingAt: shuffled ? Int.random(in: 0..<tracks.count) : 0, shuffled: shuffled)
    }

    /// A new queue, played from `i`. Shuffled, the chosen song comes first and the rest follow
    /// in random order.
    private func replaceQueue(_ tracks: [Track], startingAt i: Int, shuffled: Bool) {
        guard tracks.indices.contains(i) else { return }
        queueGeneration += 1
        failuresInARow = 0
        update(\.radioStart, nil)
        shuffle = shuffled
        if shuffled {
            unshuffled = tracks
            var rest = tracks
            let first = rest.remove(at: i)
            queue = [first] + rest.shuffled()
            start(index: 0)
        } else {
            unshuffled = nil
            queue = tracks
            start(index: i)
        }
    }

    /// As the desktop app (src/ui/queue.rs): on, the song playing first, then all the others
    /// shuffled, those already played too; off, the whole queue back in its first order, going
    /// on from the song playing in its own place. The song playing never changes.
    func toggleShuffle() {
        shuffle.toggle()
        guard queue.indices.contains(index) else {
            unshuffled = nil
            return
        }
        if shuffle {
            unshuffled = queue
            var rest = queue
            let playing = rest.remove(at: index)
            queue = [playing] + rest.shuffled()
            update(\.index, 0)
        } else {
            let original = unshuffled ?? []
            unshuffled = nil
            unshuffle(to: original)
        }
        // The song playing may now be the last: start autoplay's top-up as start() would.
        topUpRadioIfNeeded()
    }

    /// Put the queue in `order`'s order (the songs as they were before shuffling), the song
    /// playing in its place there. Songs that joined while shuffled (Play next, Add to queue,
    /// autoplay) stay beside it: those that were to come right after it, those that played
    /// right before. Ported from `unshuffle` in src/ui/queue.rs.
    private func unshuffle(to order: [Track]) {
        let cur = index
        // Each song's place in `order`, a song in it twice taking its places in turn.
        var places = [String: [Int]]()
        for (i, t) in order.enumerated() { places[t.id, default: []].append(i) }
        var place = [Int?]()
        for t in queue {
            if var p = places[t.id], !p.isEmpty {
                place.append(p.removeFirst())
                places[t.id] = p
            } else {
                place.append(nil)
            }
        }
        // Where the song playing goes: its place, or (one that joined) after the nearest
        // song before it that has one.
        let at: (Int, Int)
        if let p = place[cur] {
            at = (p, 1)
        } else if let p = place[..<cur].reversed().compactMap({ $0 }).first {
            at = (p, 2)
        } else {
            at = (0, 0)
        }
        func key(_ i: Int) -> (Int, Int) {
            if let p = place[i] { return (p, 1) }
            if at.1 != 1 { return at }
            return (at.0, i < cur ? 0 : 2)
        }
        // Songs with the same key keep the order they had.
        let newOrder = queue.indices.sorted { a, b in
            let ka = key(a), kb = key(b)
            return ka != kb ? ka < kb : a < b
        }
        let old = queue
        queue = newOrder.map { old[$0] }
        update(\.index, newOrder.firstIndex(of: cur) ?? 0)
    }

    func playNext(_ track: Track) {
        guard !queue.isEmpty else { play(track, in: [track]); return }
        queue.insert(track, at: min(index + 1, queue.count))
    }

    func addToQueue(_ track: Track) {
        if queue.isEmpty { play(track, in: [track]) } else { queue.append(track) }
    }

    /// Reorder the songs after the one playing.
    func moveUpcoming(from source: IndexSet, to destination: Int) {
        guard index + 1 <= queue.count else { return }
        var upcoming = Array(queue[(index + 1)...])
        upcoming.move(fromOffsets: source, toOffset: destination)
        queue.replaceSubrange((index + 1)..., with: upcoming)
    }

    func removeUpcoming(at offsets: IndexSet) {
        queue.remove(atOffsets: IndexSet(offsets.map { $0 + index + 1 }))
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        failuresInARow = 0
        start(index: i)
    }

    func remove(at offsets: IndexSet) {
        let currentID = current?.id
        queue.remove(atOffsets: offsets)
        if let currentID, let i = queue.firstIndex(where: { $0.id == currentID }) { update(\.index, i) }
    }

    /// By what the user asked for, not `isPlaying`: while a song loads nothing plays yet,
    /// and the button should pause it, not load it again.
    func togglePlay() { wantsPlayback ? pause() : resume() }

    func resume() {
        resumeAfterInterruption = false
        // Still loading (or falling back to HLS): begin() plays it once ready. The item in the
        // player meanwhile may be the old one, which mustn't play.
        if current != nil, itemPending { setWantsPlayback(true); holdBackground(); return }
        if current != nil, player.currentItem == nil || player.currentItem?.status == .failed {
            // Still loading: it plays once ready. A failed item is loaded again instead of "played".
            if isLoading { setWantsPlayback(true); holdBackground(); return }
            // The song restored from the last launch goes on where it was left.
            var from = 0.0
            if let r = restored, r.id == current?.id { from = r.at }
            start(index: index, from: from)
            return
        }
        // Play on a song that already reached its end plays it again (AVPlayer would do nothing).
        if current != nil, let item = player.currentItem, item.status == .readyToPlay, atEnd(item) {
            plog("play at end of song: moving on")
            sleepAtEnd = false
            setWantsPlayback(true)
            activateSession()
            itemEnded()
            return
        }
        setWantsPlayback(true)
        activateSession()
        player.play()
    }

    /// Sets a published value only when it differs: every assignment, even of the same value,
    /// redraws every view that watches the player.
    private func update<T: Equatable>(_ key: ReferenceWritableKeyPath<PlayerService, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    /// Changes `wantsPlayback` only when it differs, so the views redraw only on a real change.
    /// Also starts or stops watching for other apps' audio (see `updateDuckPolling`).
    private func setWantsPlayback(_ on: Bool) {
        guard wantsPlayback != on else { return }
        wantsPlayback = on
        updateDuckPolling()
        updateBuffering()
    }

    func pause() {
        plog("pause (was wanting \(wantsPlayback))")
        loadMark = nil
        seekMark = nil
        seekNudge?.cancel()
        seekNudge = nil
        setWantsPlayback(false)
        resumeAfterInterruption = false
        player.pause()
        releaseBackground()
        releaseDuckingSoon()
        saveSession()
    }

    func next() {
        failuresInARow = 0
        advance(auto: false)
    }

    func previous() {
        failuresInARow = 0
        if position > 3 || index == 0 { seek(to: 0) } else { start(index: index - 1) }
    }

    /// How far a seek that need not be exact may land from its target. AAC needs no long run
    /// of decoding before a frame, but a little room lets AVPlayer land on what it has (an
    /// HLS segment's start, a buffered sample) instead of insisting on the exact frame.
    private static let scrubTolerance = CMTime(seconds: 0.4, preferredTimescale: 600)

    /// Seeks to `seconds`. `precise` (the default, for a tapped lyric line) lands on the exact
    /// time; the seek bar, the lock screen and VoiceOver pass false (see `scrubTolerance`).
    func seek(to seconds: Double, precise: Bool = true) {
        let target = seconds.isFinite ? max(0, seconds) : 0
        // Show the new position at once, so the seek bar doesn't jump back while AVPlayer seeks.
        position = target
        clock.position = target
        // AVFoundation can throw when seeking an item that isn't ready (or has failed). While
        // the song loads, the seek waits for it (begin or the status sink applies it).
        guard let item = player.currentItem, item.status == .readyToPlay, !itemPending else {
            if current != nil {
                pendingSeek = target
                // The restored song, not loaded yet: Play loads it from here.
                if let r = restored { restored = (id: r.id, at: target) }
                updateNowPlayingTiming()
            }
            return
        }
        pendingSeek = nil
        let was = player.currentTime().seconds
        let inBuffer = Self.bufferNote(item, at: target)
        seekToken += 1
        let token = seekToken
        seekInFlight = token
        lastSeekAt = Date()
        seekMark = SeekMark(token: token, from: was.isFinite ? was : 0, to: target, inBuffer: inBuffer, at: Date(), done: nil)
        let t = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance: CMTime = precise ? .zero : Self.scrubTolerance
        player.seek(to: t, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                if self.seekInFlight == token { self.seekInFlight = nil }
                // A later seek (or a new song) took over: its own completion sets the position.
                // (A new song doesn't bump the token: its item no longer being in the player says so.)
                guard finished, self.seekToken == token, self.player.currentItem === item else { return }
                self.position = target
                self.clock.position = target
                self.updateNowPlayingTiming()
                self.seekDone(token: token, item: item)
            }
        }
    }

    /// A seek finished: logged now if it plays on (or isn't meant to play), else once it plays.
    private func seekDone(token: Int, item: AVPlayerItem) {
        guard var mark = seekMark, mark.token == token else { return }
        mark.done = Date()
        if !wantsPlayback || player.timeControlStatus == .playing {
            plog(seekLine(mark, playingAt: wantsPlayback ? Date() : nil))
            seekMark = nil
        } else {
            seekMark = mark
            nudgeAfterSeek(item)
        }
    }

    private func seekLine(_ m: SeekMark, playingAt: Date?) -> String {
        var line = "seek \(Int(m.from))→\(Int(m.to))s \(m.inBuffer)"
        if let done = m.done { line += ", seeked \(Self.ms(since: m.at, to: done))ms" }
        if let playing = playingAt { line += ", playing \(Self.ms(since: m.at, to: playing))ms" }
        return line
    }

    private static func ms(since start: Date, to end: Date = Date()) -> Int {
        Int((end.timeIntervalSince(start) * 1000).rounded())
    }

    /// For the log: whether `t` lies in what the item has loaded, and what that is
    /// ("in buffer (0-58s)", "not in buffer (0-58s)").
    private static func bufferNote(_ item: AVPlayerItem, at t: Double) -> String {
        var parts: [String] = []
        for value in item.loadedTimeRanges.prefix(3) {
            let r = value.timeRangeValue
            let s = r.start.seconds, e = r.end.seconds
            if s.isFinite, e.isFinite { parts.append("\(Int(s))-\(Int(e))s") }
        }
        let inside: Bool = bufferedAhead(item, at: t) != nil
        let ranges = parts.isEmpty ? "nothing" : parts.joined(separator: ",")
        return "\(inside ? "in" : "not in") buffer (\(ranges))"
    }

    /// Seconds loaded past `t`, when `t` lies in a loaded range; nil when it doesn't.
    private static func bufferedAhead(_ item: AVPlayerItem, at t: Double) -> Double? {
        for value in item.loadedTimeRanges {
            let r = value.timeRangeValue
            let s = r.start.seconds, e = r.end.seconds
            if s.isFinite, e.isFinite, t >= s - 0.25, t < e { return e - t }
        }
        return nil
    }

    /// After a seek AVPlayer can sit waiting "to minimize stalls" with plenty already loaded
    /// past the target (it judges the network afresh after each new range request). With 4 s
    /// or more loaded there and still waiting 1.2 s on, it plays from what it has; if the data
    /// then runs out it simply waits again (and `watchStall` watches that as ever).
    private func nudgeAfterSeek(_ item: AVPlayerItem) {
        seekNudge?.cancel()
        seekNudge = Task { [weak self, weak item] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, let item, !Task.isCancelled else { return }
            self.seekNudge = nil
            guard self.wantsPlayback, !self.itemPending, !self.isLoading,
                  self.player.currentItem === item, item.status == .readyToPlay,
                  self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                  self.player.reasonForWaitingToPlay == AVPlayer.WaitingReason.toMinimizeStalls else { return }
            let t = self.player.currentTime().seconds
            guard t.isFinite, let ahead = Self.bufferedAhead(item, at: t), ahead >= 4 else { return }
            self.plog("seek: \(Int(ahead))s loaded but AVPlayer still waiting: playing now")
            self.player.playImmediately(atRate: 1)
        }
    }

    /// The exact position right now, for the lyrics to follow word by word.
    func now() -> Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : position
    }

    func cycleRepeat() {
        repeatMode = RepeatMode(rawValue: (repeatMode.rawValue + 1) % 3) ?? .off
    }

    // MARK: Starting a song

    /// Load and play song `i`; with `play` false, load it ready for Play without playing.
    /// `from` > 0 goes on from there (the song restored from the last launch), by the
    /// pending-seek path `begin` already takes for a scrub made while a song loads.
    private func start(index i: Int, play: Bool = true, from: Double = 0) {
        guard queue.indices.contains(i) else { return }
        plog("start #\(i) \(queue[i].title) play \(play) cached \(cachedStream(queue[i].id) != nil)\(from > 0 && from.isFinite ? " from \(Int(from))s" : "")")
        restored = nil
        update(\.index, i)
        loadTask?.cancel()
        setWantsPlayback(play)
        if play { resumeAfterInterruption = false }
        // The old item's observers go with it: a late failure of it mustn't act on this song.
        dropItemObservers()
        holdBackground()
        update(\.isLoading, true)
        update(\.errorMessage, nil)
        updateBuffering()
        seekMark = nil
        waitingSince = nil
        pendingSeek = nil
        itemPending = true
        position = 0
        clock.position = 0
        if from > 0, from.isFinite {
            pendingSeek = from
            position = from
            clock.position = from
        }
        update(\.duration, queue[i].duration ?? 0)
        player.pause()
        player.replaceCurrentItem(with: nil)
        updateNowPlayingInfo()
        let track = queue[i]
        remember(track)
        // The last song's prefetch is over: a stale one mustn't run on (its result would only
        // ever be stored under its own song's id, never used for another). One still fetching
        // this very song is waited for instead of fetching it a second time.
        // (Only a fetch begun lately: one running for long is stuck, and a fresh one is better.)
        let recent: Bool = Date().timeIntervalSince(prefetchAt) < 8
        let inflight: Task<Void, Never>? = recent && prefetch?.id == track.id ? prefetch?.task : nil
        if inflight == nil { prefetch?.task.cancel() }
        prefetch = nil
        // Autoplay's top-up waits until this song plays (see the player's status sink).
        radioTopUpDue = true
        // Downloaded: played from the file, with no network call at all. Nothing of a stream
        // is left from the song before (`currentStream`, `usingProgressive`), so no fallback
        // meant for a stream can act on the file. The load goes through `loadTask` and `begin`
        // as a stream's does, so pause, a seek while it loads and interruptions work the same.
        if skipLocal != track.id { skipLocal = nil }
        let local: URL? = skipLocal == track.id ? nil : DownloadStore.shared.localURL(for: track.id)
        if let local {
            plog("playing #\(i) from its download")
            playingLocal = true
            currentStream = nil
            usingProgressive = false
            startedFromCache = false
            loadMark = (at: Date(), kind: "file")
            if let inflight { inflight.cancel() }
            update(\.duration, Self.settle(list: listDuration(track), stream: nil, item: nil, fallback: duration))
            loadTask = Task { [weak self] in
                guard let self, !Task.isCancelled, self.current?.id == track.id else { return }
                await self.begin(url: local, progressive: false, from: 0)
            }
            return
        }
        playingLocal = false
        // Prefetched (or played lately): no network call before the song starts.
        let cached = cachedStream(track.id)
        startedFromCache = cached != nil
        loadMark = (at: Date(), kind: cached != nil ? "cached" : (inflight != nil ? "prefetching" : "resolve"))
        loadTask = Task { [weak self] in
            do {
                let stream: ResolvedStream
                var resolveMs: Int? = nil
                if let cached {
                    stream = cached
                } else {
                    let asked = Date()
                    // The prefetch already on its way for this song: its answer, if it brings one.
                    // Not for long: one stuck on a dead connection (up to the session's 15 s
                    // request timeout) is cancelled, and the song resolved afresh below.
                    if let inflight {
                        let giveUp = Task {
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            if !Task.isCancelled { inflight.cancel() }
                        }
                        await inflight.value
                        giveUp.cancel()
                    }
                    try Task.checkCancellation()
                    if inflight != nil, let fetched = self?.cachedStream(track.id) {
                        stream = fetched
                    } else {
                        stream = try await YTMClient.shared.resolve(track.id)
                    }
                    resolveMs = Self.ms(since: asked)
                }
                try Task.checkCancellation()
                guard let self, self.current?.id == track.id else { return }
                if let resolveMs { self.plog("resolved in \(resolveMs)ms\(inflight != nil ? " (waited for prefetch)" : "")") }
                if cached == nil { self.keepStream(stream, for: track.id) }
                self.currentStream = stream
                self.update(\.duration, Self.settle(list: track.duration, stream: stream.duration, item: nil, fallback: self.duration))
                if let url = stream.progressive {
                    await self.begin(url: url, progressive: true, from: 0)
                } else if let manifest = stream.hlsManifest {
                    let asked = Date()
                    let hls = try await YTMClient.shared.hlsAudioPlaylist(manifest)
                    try Task.checkCancellation()
                    self.plog("no progressive stream: HLS playlist in \(Self.ms(since: asked))ms")
                    await self.begin(url: hls, progressive: false, from: 0)
                }
            } catch {
                // A newer song cancelled this load (URLSession reports that as URLError
                // .cancelled): not a failure, and no reason to skip ahead.
                if isCancellation(error) || Task.isCancelled { return }
                guard let self, self.current?.id == track.id else { return }
                self.failed(error)
            }
        }
    }

    /// The list's length of `track`; for a downloaded song without one, its download's.
    private func listDuration(_ track: Track?) -> Double? {
        guard let track else { return nil }
        if let d = track.duration { return d }
        guard playingLocal else { return nil }
        return DownloadStore.shared.items[track.id]?.track.duration
    }

    /// How long the song is. AVPlayer's own figure can be wrong for these streams (a song that
    /// ends at 3:00 showing 7:00), so it is checked against YouTube's and the list's: with
    /// three figures the middle one wins, with two YouTube's, and AVPlayer's only when it
    /// is all there is.
    private static func settle(list: Double?, stream: Double?, item: Double?, fallback: Double) -> Double {
        let usable = { (d: Double?) -> Double? in d.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        let (l, s, i) = (usable(list), usable(stream), usable(item))
        let known = [l, s, i].compactMap { $0 }
        switch known.count {
        case 0: return fallback
        case 1: return known[0]
        case 2: return s ?? l ?? i ?? fallback
        default: return known.sorted()[1]
        }
    }

    private func begin(url: URL, progressive: Bool, from seconds: Double) async {
        let ua = Self.playbackUA
        // Another song started meanwhile: leave the player to it.
        guard !Task.isCancelled else { return }
        usingProgressive = progressive
        // "AVURLAssetHTTPHeaderFieldsKey" is the long-standing (undocumented) option for request
        // headers. A downloaded file needs none.
        let asset: AVURLAsset
        if url.isFileURL {
            asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        } else {
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": ua]])
        }
        let item = AVPlayerItem(asset: asset)
        dropItemObservers()

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .readyToPlay:
                    self.update(\.isLoading, false)
                    self.updateBuffering()
                    let d = item.duration.seconds
                    let took: String = self.loadMark.map { " +\(Self.ms(since: $0.at))ms" } ?? ""
                    self.plog("ready\(took): player says \(d.isFinite ? Int(d) : -1)s, list \(Int(self.current?.duration ?? 0))s, stream \(Int(self.currentStream?.duration ?? 0))s")
                    self.update(\.duration, Self.settle(list: self.listDuration(self.current), stream: self.currentStream?.duration, item: d.isFinite ? d : nil, fallback: self.duration))
                    self.updateNowPlayingInfo()
                    self.watchStall()
                    // A seek asked for while it loaded (begin applies it itself when it waits).
                    if self.seekingItem !== item, !self.itemPending, let target = self.pendingSeek {
                        self.pendingSeek = nil
                        self.seek(to: target)
                    }
                case .failed:
                    self.itemFailed(item.error)
                default: break
                }
            }
            .store(in: &itemObservers)

        let nc = NotificationCenter.default
        itemNotes.append(nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                // Only for the item still in the player (a Next handled meanwhile has moved on)
                // and not while it is being replaced (the HLS fallback).
                guard let self, let item, self.player.currentItem === item, !self.isLoading else { return }
                self.itemEnded()
            }
        })
        // A network failure mid-song is reported here only (the item's status can stay ready).
        itemNotes.append(nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, !self.isLoading else { return }
                self.itemFailed(error ?? PlaybackError.noStream)
            }
        })
        // For the log: the network's answers AVPlayer didn't like (an HTTP 403 on a range
        // request past the first MiB, a dropped connection), the first few per song.
        itemNotes.append(nc.addObserver(forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, self.netErrorsLogged < 4,
                      let event = item.errorLog()?.events.last else { return }
                self.netErrorsLogged += 1
                let comment: String = event.errorComment.map { ": " + String($0.prefix(80)) } ?? ""
                self.plog("net error \(event.errorStatusCode) \(event.errorDomain)\(comment) at \(Int(self.position))s")
            }
        })

        netErrorsLogged = 0
        var startedAt = 0.0
        // The HLS fallback goes on mid-song: nothing may play from its start meanwhile.
        if seconds > 0 { player.pause() }
        player.replaceCurrentItem(with: item)
        watchLoad(item)
        // An HLS stream's asset has no tracks to tap: left alone (no track loading on it at all).
        attachPulseTap(item, tappable: progressive || url.isFileURL)
        if seconds > 0 || pendingSeek != nil {
            // Going on where the song stopped, or where the user scrubbed while it loaded:
            // wait until the item is ready (a failed one is handled by the status sink above).
            seekingItem = item
            for await _ in item.publisher(for: \.status).first(where: { $0 != .unknown }).values {}
            guard !Task.isCancelled, item.status == .readyToPlay else { return }
            seekingItem = nil
            let target = pendingSeek ?? seconds
            pendingSeek = nil
            // At (or past) this stream's end: the song has ended.
            let end = item.duration.seconds
            if target > 0, end.isFinite, end > 0, target >= end - 1 {
                update(\.isLoading, false)
                itemPending = false
                itemEnded()
                return
            }
            if target > 0 {
                // A seek that doesn't finish (interrupted by the user's own) just plays from there.
                // Within `scrubTolerance` of the target (the default tolerance may land an HLS
                // fallback seconds away, at a segment's start).
                let asked = Date()
                let tolerance = Self.scrubTolerance
                _ = await player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance)
                guard !Task.isCancelled else { return }
                plog("load seek to \(Int(target))s: \(Self.ms(since: asked))ms")
                startedAt = target
            }
        }
        guard !Task.isCancelled else { return }
        itemPending = false
        // A scrub that came while begin's own seek ran (seek(to:) could only record it).
        if let late = pendingSeek {
            pendingSeek = nil
            seek(to: late)
        }
        // Paused while it loaded (from the lock screen, say): it stays paused, ready to play.
        guard wantsPlayback else {
            loadMark = nil
            saveSession()
            releaseBackground()
            return
        }
        activateSession()
        player.play()
        // Started part way in (a restored song, the HLS fallback): AVPlayer may wait there
        // with enough loaded, as after any seek.
        if startedAt > 0 { nudgeAfterSeek(item) }
    }

    /// The progressive URL died (some networks cut it off after 1 MiB): continue on HLS.
    private func fallBackToHLS(at seconds: Double) {
        plog("HLS fallback at \(Int(seconds))s")
        guard usingProgressive, let manifest = currentStream?.hlsManifest, let id = current?.id else {
            failed(PlaybackError.noStream)
            return
        }
        usingProgressive = false
        update(\.isLoading, true)
        loadMark = (at: Date(), kind: "HLS fallback")
        seekMark = nil
        // The dead item stays in the player until HLS replaces it: it mustn't play meanwhile.
        player.pause()
        itemPending = true
        // The old item mustn't report an end or failure while HLS takes over.
        dropItemObservers()
        holdBackground()
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            do {
                let hls = try await YTMClient.shared.hlsAudioPlaylist(manifest)
                try Task.checkCancellation()
                guard let self, self.current?.id == id else { return }
                await self.begin(url: hls, progressive: false, from: seconds)
            } catch {
                if isCancellation(error) || Task.isCancelled { return }
                guard let self, self.current?.id == id else { return }
                self.failed(error)
            }
        }
    }

    private func itemFailed(_ error: Error?) {
        if playingLocal {
            localFileFailed(error)
            return
        }
        if retryUncached() { return }
        // Not kept for a replay: its stream has just failed.
        if let id = current?.id { streams[id] = nil }
        if usingProgressive, currentStream?.hlsManifest != nil {
            fallBackToHLS(at: position)
        } else {
            failed(error ?? PlaybackError.noStream)
        }
    }

    /// The downloaded file wouldn't play (damaged, or deleted under it): it is removed, and
    /// the song loaded from the network instead, once (`skipLocal`), from where it was.
    private func localFileFailed(_ error: Error?) {
        guard let track = current else { return }
        // Only a file that never became ready is damaged: a failure later on (a stall, a
        // fake end) says nothing about the file, so it stays.
        let neverReady: Bool = isLoading || player.currentItem?.status != .readyToPlay
        let t = player.currentTime().seconds
        let at: Double = pendingSeek ?? (t.isFinite ? max(position, t) : position)
        if !neverReady, duration > 10, at >= duration - 3 {
            plog("downloaded \(track.title) failed at its end: moving on")
            itemEnded()
            return
        }
        plog("download of \(track.title) failed (\(error?.localizedDescription ?? "no error"))\(neverReady ? ": removed" : ""), loading it from the network")
        playingLocal = false
        skipLocal = track.id
        if neverReady { DownloadStore.shared.remove(track.id) }
        start(index: index, play: wantsPlayback, from: at.isFinite && at > 0 ? at : 0)
    }

    private func plog(_ text: String) { PlaybackLog.shared.add(text) }

    // MARK: Pulse with the music (the backdrop's level, see Pulse.swift)

    /// The item the level tap was last put on, and the task putting it on (then watching it
    /// for the log).
    private weak var pulseItem: AVPlayerItem?
    private var pulseTask: Task<Void, Never>?

    /// Settings › Now Playing › Pulse with the music (on by default), with the animated
    /// background it moves: off, nothing is measured.
    private static var pulseWanted: Bool {
        let d = UserDefaults.standard
        let pulse: Bool = d.object(forKey: "backdropPulse") as? Bool ?? true
        let cover: Bool = d.object(forKey: "coverBackground") as? Bool ?? true
        // Never shown with Reduce Motion or in Low Power Mode (see `AmbientTint.pulse`).
        let still: Bool = UIAccessibility.isReduceMotionEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled
        return pulse && cover && !still
    }

    /// Puts the level tap on `item` (just put in the player), the one before it taken off.
    /// Strictly on the side: it waits until the item is ready to play, so it can never hold up
    /// the song's start; it only ever sets the item's `audioMix`, only while the item is still
    /// the player's; and whatever fails (no audio track, as for HLS, or no tap) leaves the
    /// level at 0, the backdrop as it is without the setting.
    private func attachPulseTap(_ item: AVPlayerItem, tappable: Bool) {
        pulseTask?.cancel()
        pulseTask = nil
        PulseMeter.shared.stop()
        if let old = pulseItem, old !== item { old.audioMix = nil }
        pulseItem = nil
        guard tappable, Self.pulseWanted else { return }
        pulseTask = Task { [weak self, weak item] in
            var ready = false
            for _ in 0..<120 {
                guard !Task.isCancelled, let self, let item, self.player.currentItem === item else { return }
                if item.status == .failed { return }
                // Ready, and `begin` done with it (its load seek and play): the audio mix is
                // never changed under that seek.
                if item.status == .readyToPlay, !self.itemPending {
                    ready = true
                    break
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard ready, !Task.isCancelled, let item else { return }
            let tracks: [AVAssetTrack]
            do {
                tracks = try await item.asset.loadTracks(withMediaType: .audio)
            } catch {
                guard !Task.isCancelled, let self, self.player.currentItem === item else { return }
                self.plog("pulse tap: failed (\(error.localizedDescription))")
                return
            }
            guard !Task.isCancelled, let self, self.player.currentItem === item else { return }
            guard let track = tracks.first else {
                self.plog("pulse tap: no audio track")
                return
            }
            let id: Int32 = PulseMeter.shared.begin()
            guard let mix = PulseTap.audioMix(for: track, id: id) else {
                PulseMeter.shared.stop()
                self.plog("pulse tap: failed")
                return
            }
            item.audioMix = mix
            self.pulseItem = item
            self.plog("pulse tap: attached")
            await self.watchPulse(id)
        }
    }

    /// For the log, once per song: the first time the tap measures sound, or that it hasn't
    /// after 10 s of play (and whether it was called at all).
    private func watchPulse(_ id: Int32) async {
        var played = 0
        for _ in 0..<240 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, PulseMeter.shared.isActive(id) else { return }
            if let level = PulseMeter.shared.heard(id) {
                plog("pulse: first nonzero level (\(String(format: "%.3f", Double(level))))")
                return
            }
            if isPlaying { played += 1 }
            if played >= 20 {
                plog("pulse: no level after 10 s of play (\(PulseMeter.shared.diagnosis(id)))")
                return
            }
        }
    }

    private var endCheck: Task<Void, Never>?
    /// The item whose end was last handled, so the safety net and a late notification skip it.
    private weak var endedItem: AVPlayerItem?

    /// Whether the item sits at its end (by its own length or the settled one).
    private func atEnd(_ item: AVPlayerItem) -> Bool {
        let d = item.duration.seconds
        let ends = [d, duration].filter { $0.isFinite && $0 > 1 }
        guard let end = ends.min() else { return false }
        let t = player.currentTime().seconds
        return t.isFinite && t >= end - 0.75
    }

    /// Safety net: a song that reached its end and stopped, with nothing having moved on
    /// (the end notification was missed, or acted on nothing), moves on after a moment.
    /// AVPlayer can report a file twice as long as it is (337 s for a 168 s song): the audio
    /// runs out, and no end notification ever comes. YouTube's own length is trusted for where
    /// the song ends, so move on as it reaches it while the item claims to have much more.
    private func endIfStreamEnded(at t: Double) {
        // Where the audio really ends: YouTube's length for a stream, the list's (or the
        // download's) for a downloaded file, which has the same too-long header.
        let known: Double? = usingProgressive ? currentStream?.duration : (playingLocal ? listDuration(current) : nil)
        guard wantsPlayback, !itemPending, !isLoading,
              let item = player.currentItem, item.status == .readyToPlay, endedItem !== item,
              let end = known, end > 10,
              item.duration.seconds.isFinite, item.duration.seconds > end + 3,
              t >= end - 0.2 else { return }
        plog("stream ended at \(Int(t))s but the player says \(Int(item.duration.seconds))s: moving on")
        itemEnded()
    }

    private func scheduleEndCheck() {
        endCheck?.cancel()
        endCheck = nil
        guard player.timeControlStatus != .playing, !isLoading, !itemPending,
              let item = player.currentItem, item.status == .readyToPlay, atEnd(item),
              endedItem !== item else { return }
        // Nothing plays while this waits: keep the app awake in the background meanwhile.
        holdBackground()
        endCheck = Task { [weak self, weak item] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, let item,
                  self.player.currentItem === item, !self.isLoading, !self.itemPending,
                  self.player.timeControlStatus != .playing, item.status == .readyToPlay, self.atEnd(item),
                  self.endedItem !== item else {
                if let self, !self.wantsPlayback { self.releaseBackground() }
                return
            }
            self.plog("song end was not handled (wants \(self.wantsPlayback)): moving on")
            self.itemEnded()
        }
    }

    private func itemEnded() {
        if let item = player.currentItem, endedItem === item { return }
        endedItem = player.currentItem
        plog("ended #\(index) \(current?.title ?? "?") wants \(wantsPlayback) pos \(Int(position))/\(Int(duration)) next \(upcomingTrack()?.title ?? "none")")
        // First of all, before anything else runs: nothing plays from here until the next song
        // does, and iOS suspends a background app that plays nothing. Every path below either
        // keeps it (a new load, the HLS fallback, autoplay's fetch) or releases it (pause, or
        // begin finding playback no longer wanted).
        if current != nil { holdBackground() }
        // Cut off early on the progressive stream: carry on over HLS where it stopped. Judged by
        // YouTube's or the list's length only: AVPlayer's can be far too long (7:00 for a 3:00
        // song), which would send a song that really ended to HLS at its end. After one
        // fallback `usingProgressive` is false, so the next end always advances.
        // Where it stopped by the player's own clock too, in case the periodic observer that
        // keeps `position` fell behind (in the background, say).
        let played = player.currentTime().seconds
        let at = played.isFinite ? max(position, played) : position
        let length = currentStream?.duration ?? current?.duration ?? 0
        if usingProgressive, length > 10, at < length - 5, currentStream?.hlsManifest != nil {
            fallBackToHLS(at: at)
            return
        }
        advance(auto: true)
    }

    /// A stream from `streams` that fails before it ever played may have gone stale (its link
    /// expired, or the phone's network address changed since it was fetched): load the song
    /// again with a fresh `resolve`, once, rather than fail or skip it. Returns whether it did.
    private func retryUncached() -> Bool {
        guard startedFromCache, isLoading, let id = current?.id else { return false }
        startedFromCache = false
        streams[id] = nil
        // A scrub made while it loaded still applies to the new load.
        let seekTo = pendingSeek
        start(index: index, play: wantsPlayback)
        if let seekTo {
            pendingSeek = seekTo
            position = seekTo
            clock.position = seekTo
        }
        return true
    }

    private func failed(_ error: Error) {
        plog("failed: \(error.localizedDescription)")
        if retryUncached() { return }
        // Never kept: a replay fetches it afresh.
        if let id = current?.id { streams[id] = nil }
        update(\.isLoading, false)
        itemPending = false
        failuresInARow += 1
        update(\.errorMessage, error.localizedDescription)
        // Skip an unplayable song, but not forever, and not when the user has paused. Stopping
        // here also hands back the other app's volume and keeps an interruption's end from
        // restarting this song.
        if wantsPlayback, failuresInARow < 3 {
            // On to the next song as Next would (not repeat-one's same song): the last one
            // goes on to autoplay or repeat-all, not a stop.
            advance(auto: false)
        } else {
            failuresInARow = 0
            if player.currentItem?.status != .readyToPlay {
                // Nothing playable stays in the player: Play loads the song again (resume -> start).
                loadTask?.cancel()
                dropItemObservers()
                player.replaceCurrentItem(with: nil)
            }
            // A load that failed during a call: the call's end still resumes (trying it again).
            let keep = resumeAfterInterruption
            pause()
            resumeAfterInterruption = keep
        }
    }

    private func advance(auto: Bool) {
        guard !queue.isEmpty else { return }
        // Sleep timer "End of song": stop here. The next song is still made ready (not
        // played), as for a song ending while music isn't wanted, so Play goes on from it.
        if auto, sleepAtEnd {
            sleepAtEnd = false
            plog("sleep timer: song ended, pausing")
            pause()
        }
        // Next plays; a song ending on its own goes on only if music is still wanted (not
        // during a call, say): otherwise the next song is made ready, not played.
        let play = !auto || wantsPlayback
        if auto && repeatMode == .one { start(index: index, play: play); return }
        if index + 1 < queue.count {
            start(index: index + 1, play: play)
        } else if repeatMode == .all {
            start(index: 0, play: play)
        } else if Self.autoplay, let last = current {
            // End of the queue: keep going with songs like the last one (waiting for the
            // top-up's fetch if one is already running).
            let generation = queueGeneration
            let fetch = radioTask(after: last)
            holdBackground()
            Task { [weak self] in
                await fetch.value
                guard let self else { return }
                // Something else was chosen meanwhile: that wins.
                guard self.queueGeneration == generation, self.current?.id == last.id else { return }
                if !self.queue.indices.contains(self.index + 1) {
                    // Nothing came (a network blip, say): one more try before stopping.
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard self.queueGeneration == generation, self.current?.id == last.id else { return }
                    await self.radioTask(after: last).value
                    guard self.queueGeneration == generation, self.current?.id == last.id else { return }
                }
                // Paused while waiting (headphones out, Siri): the next song is made ready, not played.
                if self.queue.indices.contains(self.index + 1) { self.start(index: self.index + 1, play: self.wantsPlayback) }
                else { self.pause(); self.seek(to: 0); self.savePosition() }
            }
        } else {
            pause()
            seek(to: 0)
            savePosition()
        }
    }

    /// Stop listening to the item in the player: what it reports later mustn't act on what follows.
    private func dropItemObservers() {
        itemObservers.removeAll()
        for note in itemNotes { NotificationCenter.default.removeObserver(note) }
        itemNotes.removeAll()
        stallTask?.cancel()
        stallTask = nil
        loadWatch?.cancel()
        loadWatch = nil
        seekNudge?.cancel()
        seekNudge = nil
        // A seek of the old item finishes (unfinished) on its own; the position is the new one's.
        seekInFlight = nil
    }

    /// A stream that stops coming (cut off, a dead connection) can leave AVPlayer waiting for
    /// data for ever, reporting neither an end nor a failure. Still waiting after a while (3 s
    /// near the song's end, else 12 s: longer than buffering after a seek or a network blip),
    /// the song is taken as ended near its end, else as failed (on to HLS, else the next song).
    /// Re-armed on every change of the player's state; a pause or a new song cancels it.
    private func watchStall() {
        stallTask?.cancel()
        stallTask = nil
        guard wantsPlayback, player.timeControlStatus == .waitingToPlayAtSpecifiedRate, let item = player.currentItem else { return }
        // Not suspended while it waits with the screen locked.
        holdBackground()
        let before = Self.loadProgress(item)
        // Right after a seek on the progressive stream, a range request that brings nothing
        // (networks that cut these URLs off past the first MiB) goes over to HLS after 6 s, not
        // 12: data still arriving makes it wait again as ever, and HLS goes on from here.
        let afterSeek: Bool = usingProgressive && currentStream?.hlsManifest != nil
            && (lastSeekAt.map { Date().timeIntervalSince($0) < 8 } ?? false)
        let grace: UInt64 = duration > 0 && position >= duration - 3 ? 3 : (afterSeek ? 6 : 12)
        stallTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: grace * 1_000_000_000)
            // Still loading (the first time, or HLS taking over) is the load's to settle.
            guard let self, !Task.isCancelled, self.wantsPlayback, !self.isLoading,
                  self.player.currentItem === item,
                  self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            // Data still arriving: a slow network, not a dead stream. Wait again.
            if Self.loaded(item, since: before) {
                self.watchStall()
                return
            }
            self.stallTask = nil
            if self.duration > 0, self.position >= self.duration - 3 {
                self.itemEnded()
            } else {
                self.itemFailed(PlaybackError.network("The song stopped loading."))
            }
        }
    }

    /// How much of the item has loaded: seconds in all, and the end of the loaded range that
    /// holds the play position (after a seek into a gap, the other ranges don't grow).
    private static func loadProgress(_ item: AVPlayerItem) -> (total: Double, here: Double) {
        let now = item.currentTime().seconds
        var total = 0.0, here = 0.0
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            let length = range.duration.seconds
            if length.isFinite { total += length }
            let start = range.start.seconds, end = range.end.seconds
            if now.isFinite, start.isFinite, end.isFinite, start <= now + 0.5, now <= end + 0.5 { here = max(here, end) }
        }
        return (total, here)
    }

    /// Whether more has loaded than `before`: data is still arriving.
    private static func loaded(_ item: AVPlayerItem, since before: (total: Double, here: Double)) -> Bool {
        let now = loadProgress(item)
        return now.total > before.total + 0.5 || now.here > before.here + 0.5
    }

    /// An item that never becomes ready (stuck loading, no data arriving) would leave the song
    /// loading for ever: 20 s on, if nothing more has loaded, it counts as failed. Cancelled
    /// with the item's observers (a new song or fallback); while the user has paused it only
    /// keeps watching.
    private func watchLoad(_ item: AVPlayerItem) {
        loadWatch?.cancel()
        let before = Self.loadProgress(item)
        loadWatch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled, self.player.currentItem === item,
                  self.isLoading, item.status == .unknown else { return }
            if !self.wantsPlayback || Self.loaded(item, since: before) {
                self.watchLoad(item)
                return
            }
            self.loadWatch = nil
            self.itemFailed(PlaybackError.network("The song didn't load."))
        }
    }

    /// Between songs nothing plays while the next one is fetched, and iOS suspends a
    /// background app that plays nothing: a background task keeps Hops running from the end
    /// of one song until the next one plays (or playback stops).
    private func holdBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Next song") { [weak self] in
            // Out of background time before the next song played: iOS suspends Hops now.
            playerLog.error("Background time ran out before the next song played")
            self?.releaseBackground()
        }
        if backgroundTask == .invalid { playerLog.error("No background time granted for the next song") }
    }

    private func releaseBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Settings › Playback › Autoplay (on by default).
    private static var autoplay: Bool { UserDefaults.standard.object(forKey: "autoplay") as? Bool ?? true }

    // MARK: Next song's stream, fetched ahead

    /// The song that plays when this one ends on its own, as `advance(auto: true)` picks it:
    /// itself on repeat-one, the next in the queue (already in shuffled order), the first on
    /// repeat-all; none at the end of the queue (autoplay's songs are prefetched once added).
    private func upcomingTrack() -> Track? {
        guard queue.indices.contains(index) else { return nil }
        if repeatMode == .one { return queue[index] }
        if index + 1 < queue.count { return queue[index + 1] }
        if repeatMode == .all { return queue[0] }
        return nil
    }

    /// A stored stream for `id`, if it is still fresh `ahead` seconds from now.
    private func cachedStream(_ id: String, ahead: TimeInterval = 0) -> ResolvedStream? {
        guard let entry = streams[id] else { return nil }
        guard Date().timeIntervalSince(entry.at) + ahead < Self.streamTTL else {
            if Date().timeIntervalSince(entry.at) >= Self.streamTTL { streams[id] = nil }
            return nil
        }
        return entry.stream
    }

    private func keepStream(_ stream: ResolvedStream, for id: String) {
        guard stream.progressive != nil || stream.hlsManifest != nil else { return }
        streams[id] = (stream: stream, at: Date())
        while streams.count > Self.maxStreams, let oldest = streams.min(by: { $0.value.at < $1.value.at })?.key {
            streams[oldest] = nil
        }
    }

    /// Called as the song plays (from the periodic time observer): once it has played a little
    /// (a quick skip fetches nothing), resolve the song that comes next, so it can start the
    /// moment this one ends. Only stores the stream: it never touches the player, the current
    /// item or `wantsPlayback`. One try per next song while this one plays; errors are dropped.
    /// The next song changing (shuffle, a queue edit, repeat) cancels a fetch for the old one.
    private func prefetchNextIfNeeded() {
        guard wantsPlayback, isPlaying, !itemPending, !isLoading, failuresInARow == 0,
              let next = upcomingTrack() else { return }
        // 5 s in: late enough that a quick skip fetches nothing, early enough that a Next
        // a little later finds the song ready (a fetch still running is waited for, see `start`).
        let lead = duration > 0 ? min(5, duration / 2) : 5
        guard position >= lead else { return }
        // Fresh enough to still be when this song ends (with a margin).
        let remaining = max(0, duration - position)
        guard remaining + 60 < Self.streamTTL else { return }
        guard cachedStream(next.id, ahead: remaining + 30) == nil else { return }
        if let running = prefetch {
            if running.id == next.id { return }
            running.task.cancel()
        }
        // Downloaded: it plays from its file, nothing to fetch. (Checked after the early
        // return above, so the disk is not touched on every tick.)
        guard DownloadStore.shared.localURL(for: next.id) == nil else { return }
        let id = next.id
        let task = Task { [weak self] in
            guard let stream = try? await YTMClient.shared.resolve(id) else { return }
            guard let self, !Task.isCancelled else { return }
            self.keepStream(stream, for: id)
        }
        prefetch = (id: id, task: task)
        prefetchAt = Date()
    }

    // MARK: Session kept across launches

    /// The queue as saved for the next launch (at most `maxSavedTracks` songs around the one
    /// playing). `unshuffled` is the first order, cut to the saved songs, while shuffled.
    private struct SavedSession: Codable {
        var queue: [Track]
        var index: Int
        var position: Double
        var shuffle: Bool
        var unshuffled: [Track]?
        var repeatMode: Int
        var radioStart: String?
    }

    private static let sessionKey = "savedSession"
    /// The play position, saved apart (it changes often): `["id": video id, "t": seconds]`.
    private static let sessionPositionKey = "savedSessionPosition"
    private static let maxSavedTracks = 100

    /// The last launch's queue, paused and not loaded: nothing plays or is fetched until Play
    /// (`resume` then loads it from the saved position). Unreadable data is ignored.
    private func restoreSession() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: Self.sessionKey),
              let saved = try? JSONDecoder().decode(SavedSession.self, from: data),
              saved.queue.indices.contains(saved.index) else { return }
        let track = saved.queue[saved.index]
        queue = saved.queue
        index = saved.index
        repeatMode = RepeatMode(rawValue: saved.repeatMode) ?? .off
        shuffle = saved.shuffle
        if saved.shuffle, let order = saved.unshuffled, !order.isEmpty {
            unshuffled = order
        } else {
            unshuffled = nil
        }
        if let id = saved.radioStart, saved.queue.contains(where: { $0.id == id }) {
            radioStart = id
        }
        var at = saved.position
        if let entry = defaults.dictionary(forKey: Self.sessionPositionKey),
           (entry["id"] as? String) == track.id,
           let t = entry["t"] as? Double {
            at = t
        }
        if !at.isFinite || at < 0 { at = 0 }
        let length = track.duration ?? 0
        // Not at (or past) the end: the song may have changed length since.
        if length > 10 { at = min(at, length - 5) }
        duration = length
        position = at
        clock.position = at
        restored = (id: track.id, at: at)
        plog("restored queue of \(saved.queue.count), #\(saved.index) \(track.title) at \(Int(at))s")
    }

    /// Saves on queue, song, shuffle and repeat changes (a second after the last one), on
    /// pause, and when the app goes to the background; the position also every 15 s of play.
    private func observeSession() {
        let changes: [AnyPublisher<Void, Never>] = [
            $queue.map { _ in () }.eraseToAnyPublisher(),
            $index.map { _ in () }.eraseToAnyPublisher(),
            $shuffle.map { _ in () }.eraseToAnyPublisher(),
            $repeatMode.map { _ in () }.eraseToAnyPublisher(),
            $radioStart.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            // Each sends its current value at once: not a change.
            .dropFirst(changes.count)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.saveSoon() }
            .store(in: &statusObservers)

        let nc = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.saveSession() }
            }
        }
    }

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saveSession()
        }
    }

    private func saveSession() {
        saveTask?.cancel()
        saveTask = nil
        let defaults = UserDefaults.standard
        guard queue.indices.contains(index) else {
            defaults.removeObject(forKey: Self.sessionKey)
            defaults.removeObject(forKey: Self.sessionPositionKey)
            return
        }
        var lo = 0
        var hi = queue.count
        if queue.count > Self.maxSavedTracks {
            lo = max(0, min(index - 20, queue.count - Self.maxSavedTracks))
            hi = lo + Self.maxSavedTracks
        }
        let kept = Array(queue[lo..<hi])
        let keptIDs = Set(kept.map { $0.id })
        // `unshuffle` places only the songs in the queue: the first order of those is enough.
        var order: [Track]? = nil
        if shuffle, let original = unshuffled {
            let cut = original.filter { keptIDs.contains($0.id) }
            if !cut.isEmpty { order = cut }
        }
        var radio: String? = nil
        if let r = radioStart, keptIDs.contains(r) { radio = r }
        let saved = SavedSession(queue: kept, index: index - lo, position: savedPosition,
                                 shuffle: shuffle, unshuffled: order,
                                 repeatMode: repeatMode.rawValue, radioStart: radio)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data, forKey: Self.sessionKey)
        savePosition()
    }

    private var savedPosition: Double { position.isFinite ? max(0, position) : 0 }

    private func savePosition() {
        positionSavedAt = Date()
        guard let id = current?.id else { return }
        let entry: [String: Any] = ["id": id, "t": savedPosition]
        UserDefaults.standard.set(entry, forKey: Self.sessionPositionKey)
    }

    // MARK: Sleep timer

    /// Pauses `minutes` from now (fading out over 3 s). Replaces any timer set before.
    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        guard minutes > 0 else { return }
        let deadline = Date().addingTimeInterval(TimeInterval(minutes) * 60)
        sleepDeadline = deadline
        plog("sleep timer set: \(minutes) min")
        sleepTask = Task { [weak self] in
            // Checked against the clock in steps, so time the app spent suspended counts.
            while true {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { break }
                try? await Task.sleep(nanoseconds: UInt64(min(left, 30) * 1_000_000_000))
                if Task.isCancelled { return }
            }
            await self?.sleepTimerFired(deadline: deadline)
        }
    }

    /// Pauses when the song playing ends (see `advance`). Replaces any timer set before.
    func setSleepAtEndOfSong() {
        cancelSleepTimer()
        sleepAtEnd = true
        plog("sleep timer set: end of song")
    }

    func cancelSleepTimer() {
        let active = sleepDeadline != nil || sleepAtEnd || sleepFading
        sleepTask?.cancel()
        sleepTask = nil
        restoreSleepVolume()
        if sleepDeadline != nil { sleepDeadline = nil }
        if sleepAtEnd { sleepAtEnd = false }
        if active { plog("sleep timer off") }
    }

    private func sleepTimerFired(deadline: Date) async {
        sleepDeadline = nil
        let late = -deadline.timeIntervalSinceNow
        // Nothing playing, or the deadline passed while the app was suspended (so nothing
        // played): nothing to stop. A call's end mustn't start the music again either.
        guard wantsPlayback else {
            plog("sleep timer fired (nothing playing): nothing to pause")
            resumeAfterInterruption = false
            return
        }
        // Overdue (the app was suspended): music that started since is stopped without a fade.
        if late >= 60 {
            plog("sleep timer fired \(Int(late))s late: pausing")
            pause()
            return
        }
        plog("sleep timer fired: fading out")
        // A multiplier of its own on top of the music level and any lowering for another
        // app (see `applyVolume`), so putting it back restores those, not full volume.
        sleepFading = true
        let steps = 15
        for step in 1...steps {
            try? await Task.sleep(nanoseconds: 200_000_000)
            // Cancelled (cancelSleepTimer has put the volume back already).
            if Task.isCancelled || !sleepFading { return }
            // Paused meanwhile (by the user, a call): leave it so.
            if !wantsPlayback {
                restoreSleepVolume()
                resumeAfterInterruption = false
                plog("sleep timer: paused during the fade")
                return
            }
            sleepFade = Float(steps - step) / Float(steps)
            applyVolume()
        }
        pause()
        restoreSleepVolume()
        plog("sleep timer: paused")
    }

    private func restoreSleepVolume() {
        guard sleepFading || sleepFade != 1 else { return }
        sleepFading = false
        sleepFade = 1
        applyVolume()
    }

    // MARK: Recently played

    private static let recentKey = "recentlyPlayed"

    private static func loadRecent() -> [Track] {
        guard let data = UserDefaults.standard.data(forKey: recentKey) else { return [] }
        return (try? JSONDecoder().decode([Track].self, from: data)) ?? []
    }

    private func remember(_ track: Track) {
        // Built apart and published once.
        var list = recent
        list.removeAll { $0.id == track.id }
        list.insert(track, at: 0)
        if list.count > 50 { list.removeLast(list.count - 50) }
        recent = list
        if let data = try? JSONEncoder().encode(recent) { UserDefaults.standard.set(data, forKey: Self.recentKey) }
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }

    // MARK: Radio (autoplay)

    private func topUpRadioIfNeeded() {
        guard Self.autoplay, let track = current, queue.count - index <= 2 else { return }
        _ = radioTask(after: track)
    }

    /// The radio fetch for this queue: the one already running, else a new one. One still
    /// running for an older queue is left to finish (its songs are dropped).
    private func radioTask(after track: Track) -> Task<Void, Never> {
        let generation = queueGeneration
        if let running = radioFetch, running.generation == generation { return running.task }
        let task = Task { await self.appendRadio(after: track, generation: generation) }
        radioFetch = (generation, task)
        return task
    }

    private func appendRadio(after track: Track, generation: Int) async {
        defer { if radioFetch?.generation == generation { radioFetch = nil } }
        guard queueGeneration == generation else { return }
        guard let songs = try? await YTMClient.shared.radio(for: track.id), queueGeneration == generation else { return }
        let known = Set(queue.map(\.id))
        let fresh = songs.filter { !known.contains($0.id) }
        if radioStart == nil, let first = fresh.first { radioStart = first.id }
        queue.append(contentsOf: fresh)
    }

    // MARK: Player state

    private func observePlayer() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.update(\.isPlaying, status == .playing)
                if status == .playing {
                    self.update(\.isLoading, false)
                    // A song counts as playable only once it actually plays.
                    self.failuresInARow = 0
                    // A stored stream that plays has proved good (see `retryUncached`).
                    self.startedFromCache = false
                    self.releaseBackground()
                    // Autoplay's top-up, held back while the song loaded (see `start`).
                    if self.radioTopUpDue {
                        self.radioTopUpDue = false
                        self.topUpRadioIfNeeded()
                    }
                    // Playing: lowered at once if another app plays (see `checkOtherAudio`).
                    self.checkOtherAudio()
                }
                if status == .paused { self.plog("player paused at \(Int(self.position))/\(Int(self.duration)) wants \(self.wantsPlayback)") }
                if status == .waitingToPlayAtSpecifiedRate { self.plog("player waiting (\(self.waitingReason)) at \(Int(self.position))/\(Int(self.duration)) wants \(self.wantsPlayback)") }
                self.noteTiming(status)
                self.updateBuffering()
                self.updateNowPlayingTiming()
                self.watchStall()
                self.scheduleEndCheck()
            }
            .store(in: &statusObservers)

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                // Nothing loaded yet for the restored song: its saved position stays shown. While
                // a seek runs the target stays shown (the old time mustn't flash back).
                guard let self, !self.itemPending, self.restored == nil, time.seconds.isFinite else { return }
                if self.seekInFlight != nil {
                    // A seek never reported back (it always should): don't freeze the position for it.
                    guard let asked = self.lastSeekAt, Date().timeIntervalSince(asked) > 5 else { return }
                    self.seekInFlight = nil
                }
                self.position = time.seconds
                self.clock.position = time.seconds
                self.prefetchNextIfNeeded()
                self.endIfStreamEnded(at: time.seconds)
                if self.isPlaying, Date().timeIntervalSince(self.positionSavedAt) >= 15 { self.savePosition() }
            }
        }
    }

    /// Why the player waits, in a word (for the log).
    private var waitingReason: String {
        guard let reason = player.reasonForWaitingToPlay else { return "no reason" }
        if reason == AVPlayer.WaitingReason.toMinimizeStalls { return "buffering" }
        if reason == AVPlayer.WaitingReason.evaluatingBufferingRate { return "judging network" }
        if reason == AVPlayer.WaitingReason.noItemToPlay { return "no item" }
        return reason.rawValue
    }

    /// Logs how long the song took to first play, a seek to play again, and a wait for data
    /// to end, as the player's state changes. One line each, never per tick.
    private func noteTiming(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .playing:
            let now = Date()
            if let mark = loadMark {
                plog("first play +\(Self.ms(since: mark.at, to: now))ms (\(mark.kind))")
                loadMark = nil
            } else if let mark = seekMark, mark.done != nil {
                plog(seekLine(mark, playingAt: now))
                seekMark = nil
            } else if let since = waitingSince {
                let waited = Self.ms(since: since, to: now)
                if waited >= 200 { plog("waited \(waited)ms for data") }
            }
            waitingSince = nil
        case .waitingToPlayAtSpecifiedRate:
            if waitingSince == nil, wantsPlayback { waitingSince = Date() }
        default:
            waitingSince = nil
        }
    }

    /// Shows `isBuffering` once the player has waited 0.4 s for data while music is wanted
    /// (not while a song loads: the play button has its own spinner then).
    private func updateBuffering() {
        let waiting: Bool = wantsPlayback && !isLoading && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        guard waiting else {
            bufferingTask?.cancel()
            bufferingTask = nil
            update(\.isBuffering, false)
            return
        }
        guard !isBuffering, bufferingTask == nil else { return }
        bufferingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            self.bufferingTask = nil
            if self.wantsPlayback, !self.isLoading, self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                self.update(\.isBuffering, true)
            }
        }
    }

    // MARK: Audio session, interruptions, routes

    /// Settings › Playback › Other apps' audio: "pause" (the default: Hops takes over),
    /// "mix" (both play) or "duck" (the other app plays quieter while Hops does).
    private static var audioMode: String { UserDefaults.standard.string(forKey: "audioMode") ?? "pause" }
    private var appliedAudioMode: String?

    /// The audio session's category. It is set when Hops starts and whenever the setting
    /// changes, but only activated when a song plays: opening the app doesn't stop
    /// another app's music.
    private func configureAudioSession() {
        applyAudioMode()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.defaultsChanged() }
        }
    }

    /// Any UserDefaults write (Settings, but also the log and the saved position): applies
    /// what changed of the audio settings, and only that.
    private func defaultsChanged() {
        applyAudioMode()
        var changed = false
        let gain = Self.storedMusicGain
        if gain != musicGain {
            musicGain = gain
            applyVolume()
            changed = true
        }
        let mode = Self.audioMode
        let level = Self.duckLevel
        if mode != seenAudioMode || level != seenDuckLevel {
            if level != seenDuckLevel { changed = true }
            seenAudioMode = mode
            seenDuckLevel = level
            // Out of "Play together": back to full at once (if lowered); a new level: to it.
            updateDuckPolling()
        }
        if changed { logVolumeSoon() }
    }

    /// Logs the volume settings once a slider has rested for a second (not every step).
    private func logVolumeSoon() {
        volumeLogTask?.cancel()
        volumeLogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.volumeLogTask = nil
            self.plog("volume: music level \(Self.percent(self.musicGain)), while others play \(Self.percent(Self.duckLevel))")
        }
    }

    private static func percent(_ v: Float) -> String { "\(Int((v * 100).rounded()))%" }

    // MARK: Volume: music level, other apps' audio, sleep fade

    /// Settings › Playback › Music level (0.3...1, 1 by default).
    private nonisolated static var storedMusicGain: Float {
        let v = UserDefaults.standard.object(forKey: "musicGain") as? Double ?? 1
        return Float(v.isFinite ? min(1, max(0.3, v)) : 1)
    }

    /// Settings › Playback › Music volume while other audio plays (0.1...1, 0.4 by default).
    private nonisolated static var duckLevel: Float {
        let v = UserDefaults.standard.object(forKey: "duckLevel") as? Double ?? 0.4
        return Float(v.isFinite ? min(1, max(0.1, v)) : 0.4)
    }

    /// The one place the player's volume is set.
    private func applyVolume() {
        let v = max(0, min(1, musicGain * duckGain * sleepFade))
        if player.volume != v { player.volume = v }
    }

    /// With "Play together", watches for another app playing alongside while music is wanted
    /// (every 1.5 s: iOS posts nothing when a mixable app starts); otherwise stops, and the
    /// lowering goes (see `checkOtherAudio`).
    private func updateDuckPolling() {
        let watch: Bool = wantsPlayback && Self.audioMode == "mix"
        if watch, duckPoll == nil {
            duckPoll = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if Task.isCancelled { return }
                    guard let self else { return }
                    self.checkOtherAudio()
                }
            }
        } else if !watch, let poll = duckPoll {
            poll.cancel()
            duckPoll = nil
        }
        checkOtherAudio()
    }

    /// Lowers Hops to the duck level while another app plays alongside it ("Play together",
    /// music wanted), and puts it back otherwise: ramped (down in 0.5 s, up in 0.8 s) while
    /// Hops is heard, at once while it is silent (so a song never starts loud, then drops).
    private func checkOtherAudio() {
        let lower: Bool = wantsPlayback && Self.audioMode == "mix" && AVAudioSession.sharedInstance().isOtherAudioPlaying
        let target: Float = lower ? Self.duckLevel : 1
        if lower != duckedForOthers {
            duckedForOthers = lower
            plog(lower ? "other audio playing: music to \(Self.percent(target))" : "music back to full (no other audio, or not playing)")
        }
        guard abs(target - duckTarget) > 0.001 else { return }
        // Still playing as a pause comes in counts as heard: the rise back up is a ramp then too
        // (on a player that stops a moment later, so nothing of it is heard).
        let audible: Bool = player.timeControlStatus == .playing
        rampDuck(to: target, over: audible ? (target < duckGain ? 0.5 : 0.8) : 0)
    }

    private func rampDuck(to target: Float, over seconds: Double) {
        duckRamp?.cancel()
        duckRamp = nil
        duckTarget = target
        let from = duckGain
        let steps = Int((seconds / 0.04).rounded())
        guard steps > 1, abs(from - target) > 0.001 else {
            duckGain = target
            applyVolume()
            return
        }
        duckRamp = Task { [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: 40_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                // Eased, so the change is heard as a smooth fade rather than steps.
                let x = Float(step) / Float(steps)
                let eased = x * x * (3 - 2 * x)
                self.duckGain = from + (target - from) * eased
                self.applyVolume()
            }
            if Task.isCancelled { return }
            guard let self else { return }
            self.duckGain = target
            self.applyVolume()
            self.duckRamp = nil
        }
    }

    private func applyAudioMode() {
        let mode = Self.audioMode
        guard mode != appliedAudioMode else { return }
        appliedAudioMode = mode
        let options: AVAudioSession.CategoryOptions
        switch mode {
        case "mix": options = [.mixWithOthers]
        case "duck": options = [.duckOthers]
        default: options = []
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: options)
    }

    private func activateSession() {
        applyAudioMode()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Can fail from the background (another app took the audio meanwhile). play() still
            // goes ahead: AVPlayer activates the session itself when it can. Logged for Console.
            let state = UIApplication.shared.applicationState == .active ? "active" : "in background"
            let reason = error.localizedDescription
            playerLog.error("Audio session not activated (app \(state, privacy: .public)): \(reason, privacy: .public)")
        }
    }

    /// With "Lower its volume", the other app stays quiet for as long as Hops' audio session
    /// is active: once paused, hand the volume back (after a moment, so the player has stopped).
    private func releaseDuckingSoon() {
        guard Self.audioMode == "duck" else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !self.wantsPlayback, !self.isPlaying else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func observeSystem() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let opts = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in
                guard let self, let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                switch type {
                case .began:
                    PlaybackLog.shared.add("interruption began (wants \(self.wantsPlayback))")
                    // Nothing may start playing during it (a load finishing, autoplay), and if
                    // it never ends (another app took over) it stays stopped.
                    // Never lowered here: a second began (a call, then Siri) mustn't forget it.
                    if self.wantsPlayback { self.resumeAfterInterruption = true }
                    self.setWantsPlayback(false)
                case .ended:
                    // Resume only what the interruption stopped, not a song the user had paused.
                    let shouldResume = opts.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
                    // Also when the user pressed play during the call: it could not start then.
                    PlaybackLog.shared.add("interruption ended (shouldResume \(shouldResume))")
                    let playAgain = shouldResume && (self.resumeAfterInterruption || self.wantsPlayback)
                    self.resumeAfterInterruption = false
                    if playAgain { self.resume() }
                @unknown default:
                    break
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                // Headphones unplugged: stop, don't blast the speaker.
                if let raw, AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable { PlaybackLog.shared.add("output device removed: paused"); self?.pause() }
            }
        }
        // Moments another app's audio may have started or stopped: look again at once, rather
        // than at the next 1.5 s check.
        let otherAudioMoments: [Notification.Name] = [
            AVAudioSession.routeChangeNotification,
            AVAudioSession.interruptionNotification,
            AVAudioSession.silenceSecondaryAudioHintNotification,
            UIApplication.willEnterForegroundNotification,
        ]
        for name in otherAudioMoments {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkOtherAudio() }
            }
        }
    }

    // MARK: Lock screen / Control Center

    private nonisolated static func installRemoteCommands(_ player: PlayerService) {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak player] _ in Task { @MainActor in player?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak player] _ in Task { @MainActor in player?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak player] _ in Task { @MainActor in player?.togglePlay() }; return .success }
        c.nextTrackCommand.addTarget { [weak player] _ in Task { @MainActor in player?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak player] _ in Task { @MainActor in player?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak player] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in player?.seek(to: t, precise: false) }
            return .success
        }
    }

    private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func updateNowPlayingInfo() {
        guard let t = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let a = t.album { info[MPMediaItemPropertyAlbumTitle] = a }
        if let art = artwork, art.id == t.id { info[MPMediaItemPropertyArtwork] = art.art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused

        if artwork?.id != t.id, let url = t.thumbnail {
            let id = t.id
            Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
                let art = Self.makeArtwork(image)
                guard let self, self.current?.id == id else { return }
                self.artwork = (id, art)
                self.updateNowPlayingInfo()
            }
        }
    }

    private func updateNowPlayingTiming() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPMediaItemPropertyPlaybackDuration] = duration
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

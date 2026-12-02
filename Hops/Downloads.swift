import Foundation
import UIKit
import os

// Songs saved on the device for offline playback.
//
// Files live in Documents/Downloads/<videoId>.m4a (AAC in MP4, as YouTube serves it), or
// <videoId>.aac (raw ADTS AAC, see HLS below), excluded from iCloud backup.
// Documents/Downloads/index.json maps video ids to their entries; a file that went missing
// just stops counting as downloaded.
//
// A song is fetched from the progressive AAC stream (itag 140) in 512 KiB ranged chunks
// (googlevideo's `&range=a-b` query parameter, as the desktop client does) appended to a
// temp `.part` file in the same folder, because some networks cut a progressive googlevideo
// URL off after 1 MiB. Only an atomic move of the finished, checked temp file to its final
// name marks a song done, and the index entry is written after that move: a half-written
// file is never taken for a whole one.
//
// Where YouTube refuses the visionOS client's progressive URLs past 1 MiB (it wants a PO
// token there; a fresh URL is refused too), or offers no progressive URL, the song comes
// from the HLS audio rendition (234, the same AAC) instead, whose segments get through:
// the temp file starts over and gets the segments in order. Fragmented MP4 segments (an
// `#EXT-X-MAP` init section, then fragments) make a fragmented .m4a; packed audio (an ID3
// timestamp tag, then ADTS frames, which is what the desktop client sees from this
// client) makes an .aac of the ADTS frames, the tags left out. AVPlayer plays both from a
// file URL.
//
// One song downloads at a time. The queue is not persisted: songs queued or downloading
// when the app is killed (or runs out of background time) are dropped, and their temp
// files are deleted at the next launch; the listener downloads them again.
//
// Downloads are device files, not account data: signing out (AuthService's epoch) leaves
// them alone on purpose.
//
// Logs never carry stream URLs or URLError descriptions (those hold signed URLs with the
// client's IP address): only video ids, error codes and the engine's own messages.

private let downloadLog = Logger(subsystem: "Hops", category: "Downloads")

/// A finished download.
struct DownloadItem: Codable, Hashable, Identifiable {
    var id: String { track.id }
    var track: Track
    /// The file's name inside the downloads folder ("<videoId>.m4a", or "<videoId>.aac" for
    /// a song saved from packed-audio HLS), never a full path: the app's container path
    /// changes between installs and updates.
    var file: String
    var bytes: Int64
    var addedAt: Date
}

enum DownloadState: Equatable {
    case none, queued, downloading(Double), done
}

@MainActor
final class DownloadStore: ObservableObject {
    static let shared = DownloadStore()

    /// Finished downloads by video id.
    @Published private(set) var items: [String: DownloadItem] = [:]
    /// In flight: video id -> 0...1 (queued = 0).
    @Published private(set) var active: [String: Double] = [:]
    /// The last failure, for a toast. A new id per failure, so the same message twice still
    /// shows twice.
    @Published private(set) var failure: (id: UUID, message: String)? = nil

    /// Songs waiting their turn, in order, each once. Each also has an `active` entry.
    private var pending: [Track] = []
    /// The song downloading now.
    private var current: Current?
    /// The loop working through `pending`, while there is work.
    private var worker: Task<Void, Never>?
    /// Keeps the app running for a while in the background while there is work.
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private struct Current {
        let id: String
        /// Tells this download's progress updates apart from a later download of the same song.
        let token: UUID
        let task: Task<DownloadJob.Saved, Error>
        /// Cancelled or removed by the listener (or out of background time): its end is not a
        /// failure. The same song may be queued again meanwhile; that is a new download.
        var cancelled = false
    }

    private init() {
        items = DownloadPaths.loadIndex()
    }

    // MARK: Reading

    var totalBytes: Int64 {
        items.values.reduce(Int64(0)) { $0 + $1.bytes }
    }

    /// Newest first.
    var sorted: [DownloadItem] {
        items.values.sorted { a, b in
            if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
            return a.track.title.localizedCaseInsensitiveCompare(b.track.title) == .orderedAscending
        }
    }

    func state(_ id: String) -> DownloadState {
        if let progress = active[id] {
            // A cancelled download still winding down is not this song's: queued again.
            if let job = current, job.id == id, !job.cancelled { return .downloading(progress) }
            return .queued
        }
        if items[id] != nil { return .done }
        return .none
    }

    /// The song's file, only if it is there and has the size it was saved with.
    func localURL(for id: String) -> URL? {
        guard let item = items[id] else { return nil }
        let url = DownloadPaths.folder.appendingPathComponent(item.file, isDirectory: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              size > 0, size == item.bytes
        else { return nil }
        return url
    }

    // MARK: Changing

    /// Queues the songs, skipping ones downloaded or already queued.
    func download(_ tracks: [Track]) {
        var added = false
        for track in tracks where items[track.id] == nil && active[track.id] == nil {
            pending.append(track)
            active[track.id] = 0
            added = true
        }
        guard added else { return }
        beginBackground()
        startWorkerIfNeeded()
    }

    /// Stops a queued or downloading song; its temp file is deleted.
    func cancel(_ id: String) {
        pending.removeAll { $0.id == id }
        // A download already cancelled (and maybe queued again since) is left to finish
        // winding down.
        if let job = current, job.id == id, !job.cancelled {
            current?.cancelled = true
            job.task.cancel()
        }
        if active[id] != nil { active[id] = nil }
    }

    /// Stops the song if it is downloading and deletes its file.
    func remove(_ id: String) {
        cancel(id)
        let item = items[id]
        if item != nil { items[id] = nil }
        let folder = DownloadPaths.folder
        let names = item.map { [$0.file] } ?? DownloadPaths.fileNames(id)
        DownloadPaths.queue.async {
            for name in names {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: false))
            }
        }
        if item != nil { saveIndex() }
    }

    /// Stops all downloads and deletes every downloaded file.
    func removeAll() {
        for track in pending { active[track.id] = nil }
        pending.removeAll()
        if let id = current?.id {
            cancel(id)
        }
        if !active.isEmpty { active = [:] }
        if !items.isEmpty { items = [:] }
        saveIndex()
        let folder = DownloadPaths.folder
        DownloadPaths.queue.async {
            let fm = FileManager.default
            let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            // Temp files belong to a download being cancelled: it deletes its own.
            for name in names where DownloadPaths.isAudioFile(name) {
                try? fm.removeItem(at: folder.appendingPathComponent(name, isDirectory: false))
            }
            // No file is left for a lost index to have listed: the sweep may run again.
            try? fm.removeItem(at: DownloadPaths.unreadableIndexURL)
            DownloadPaths.indexNeedsPreserving = false
        }
    }

    // MARK: The queue

    private func startWorkerIfNeeded() {
        guard worker == nil, !pending.isEmpty else { return }
        worker = Task { [weak self] in
            await self?.runQueue()
        }
    }

    private func runQueue() async {
        while !pending.isEmpty {
            let track = pending.removeFirst()
            await runOne(track)
        }
        // No suspension between the loop's last check and here: a song queued meanwhile
        // either was seen by the loop or finds `worker` nil and starts a new one.
        worker = nil
        endBackground()
    }

    private func isPending(_ id: String) -> Bool {
        pending.contains { $0.id == id }
    }

    private func runOne(_ track: Track) async {
        let id = track.id
        // Downloaded already, or not wanted any more: nothing to do.
        guard items[id] == nil, active[id] != nil else {
            if active[id] != nil, !isPending(id) { active[id] = nil }
            return
        }
        let token = UUID()
        let report: @Sendable (Double) -> Void = { [self] progress in
            Task { @MainActor in
                self.setProgress(id, token: token, progress)
            }
        }
        let job: Task<DownloadJob.Saved, Error> = Task.detached(priority: .utility) {
            try await DownloadJob.run(track: track, progress: report)
        }
        current = Current(id: id, token: token, task: job)
        if active[id] != 0 { active[id] = 0 }

        var saved: DownloadJob.Saved?
        var failureError: Error?
        do {
            saved = try await job.value
        } catch {
            failureError = error
        }
        let cancelled = current?.cancelled ?? true
        current = nil
        // Cancelled and queued again meanwhile: the song keeps its entry and runs again.
        if active[id] != nil, !isPending(id) { active[id] = nil }

        if cancelled {
            // Cancelled or removed while it finished: its file mustn't stay unlisted. (A new
            // download of the same song moves its file in later, on the same queue.)
            if let saved {
                let file = DownloadPaths.folder.appendingPathComponent(saved.file, isDirectory: false)
                DownloadPaths.queue.async {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            return
        }
        if let error = failureError {
            if DownloadJob.isCancellation(error) { return }
            downloadLog.error("Download of \(id, privacy: .public) failed: \(DownloadJob.logDescription(error), privacy: .public)")
            if DownloadJob.isOffline(error) {
                // Offline: the rest of the queue would fail the same way, one toast each.
                for queued in pending { active[queued.id] = nil }
                pending.removeAll()
            }
            failure = (id: UUID(), message: "Couldn't download \(track.title). \(DownloadJob.message(for: error))")
            return
        }
        guard let finished = saved else { return }
        // The file is in place (moved atomically by the job): only now does the index list it.
        items[id] = DownloadItem(track: track, file: finished.file, bytes: finished.bytes, addedAt: Date())
        saveIndex()
    }

    private func setProgress(_ id: String, token: UUID, _ progress: Double) {
        guard let job = current, job.token == token, job.id == id, !job.cancelled,
              let old = active[id]
        else { return }
        let value = min(max(progress, 0), 1)
        if old != value { active[id] = value }
    }

    /// Writes the index off the main thread, in order with the folder's other file work.
    private func saveIndex() {
        let snapshot = items
        let url = DownloadPaths.indexURL
        let data: Data
        do {
            data = try JSONEncoder().encode(snapshot)
        } catch {
            downloadLog.error("Couldn't encode the downloads index: \(String(describing: error), privacy: .public)")
            return
        }
        DownloadPaths.queue.async {
            DownloadPaths.ensureFolder()
            DownloadPaths.preserveUnreadableIndex()
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                downloadLog.error("Couldn't save the downloads index: \(DownloadJob.logDescription(error), privacy: .public)")
            }
        }
    }

    // MARK: Background time

    /// Lets a download go on for the ~30 s iOS grants after the app leaves the foreground.
    private func beginBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in
            self?.backgroundExpired()
        }
    }

    private func endBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Out of background time: iOS suspends the app now. The queue is dropped (it isn't
    /// resumed later); the song downloading deletes its temp file as it stops.
    private func backgroundExpired() {
        let stopped = !pending.isEmpty || current != nil
        for track in pending { active[track.id] = nil }
        pending.removeAll()
        if let id = current?.id {
            cancel(id)
        }
        if stopped {
            failure = (id: UUID(), message: "Downloads stopped while Hops was in the background.")
        }
        endBackground()
    }
}

// MARK: - Files

/// How a saved song's audio is stored.
private enum AudioFormat: CaseIterable {
    /// AAC in MP4 (progressive itag 140, or fragmented MP4 from HLS).
    case mp4
    /// Raw ADTS AAC, from packed-audio HLS segments.
    case adts

    var fileExtension: String {
        switch self {
        case .mp4: return "m4a"
        case .adts: return "aac"
        }
    }
}

/// Where downloads live, and the serial queue for file work at their final names (moves,
/// deletes, the index), so those happen in the order they were asked for.
private enum DownloadPaths {
    static let queue = DispatchQueue(label: "Hops.downloads.files", qos: .utility)

    static let folder: URL = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Downloads", isDirectory: true)
    }()

    static var indexURL: URL { folder.appendingPathComponent("index.json", isDirectory: false) }

    /// A copy of an index that couldn't be read. While it exists, files the index doesn't
    /// list are never swept: they may be the songs the lost index listed.
    static var unreadableIndexURL: URL { folder.appendingPathComponent("index.unreadable.json", isDirectory: false) }

    /// The index couldn't be read at launch and no copy of it was made then: the first
    /// index write copies it (or leaves an empty marker) before replacing it. Set once in
    /// `loadIndex`, before any work on `queue`; afterwards only touched on `queue`.
    static var indexNeedsPreserving = false

    static func fileName(_ id: String, _ format: AudioFormat = .mp4) -> String {
        "\(id).\(format.fileExtension)"
    }

    /// Every name the song's file can have.
    static func fileNames(_ id: String) -> [String] {
        AudioFormat.allCases.map { fileName(id, $0) }
    }

    static func isAudioFile(_ name: String) -> Bool {
        AudioFormat.allCases.contains { name.hasSuffix(".\($0.fileExtension)") }
    }

    /// Creates the folder if needed and keeps it (and so everything in it) out of backups.
    static func ensureFolder() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: nil)
            } catch {
                downloadLog.error("Couldn't create the downloads folder: \(String(describing: error), privacy: .public)")
                return
            }
        }
        excludeFromBackup(folder)
    }

    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// On `queue`, before the index is written: keeps a copy of an index that couldn't be
    /// read at launch, so its songs are never swept as unlisted.
    static func preserveUnreadableIndex() {
        guard indexNeedsPreserving else { return }
        indexNeedsPreserving = false
        let fm = FileManager.default
        guard !fm.fileExists(atPath: unreadableIndexURL.path) else { return }
        do {
            try fm.copyItem(at: indexURL, to: unreadableIndexURL)
        } catch {
            // Still unreadable: an empty marker keeps the songs from being swept all the same.
            if !fm.createFile(atPath: unreadableIndexURL.path, contents: Data(), attributes: nil) {
                downloadLog.error("Couldn't keep the unreadable downloads index")
            }
        }
    }

    /// Reads the index at launch: drops entries whose file is gone, and deletes temp files
    /// left by downloads that never finished (the queue isn't resumed across launches).
    /// Runs before any download can start, so no temp file in use is touched.
    static func loadIndex() -> [String: DownloadItem] {
        ensureFolder()
        let fm = FileManager.default
        var items: [String: DownloadItem] = [:]
        // A missing index is just no downloads yet; one that can't be read or decoded
        // stands for songs that are still on disk.
        var readable = true
        var data: Data?
        do {
            data = try Data(contentsOf: indexURL)
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
            readable = false
            indexNeedsPreserving = true
            downloadLog.error("Couldn't read the downloads index: \(DownloadJob.logDescription(error), privacy: .public)")
        }
        if let data {
            do {
                items = try JSONDecoder().decode([String: DownloadItem].self, from: data)
            } catch {
                readable = false
                downloadLog.error("Couldn't decode the downloads index: \(String(describing: error), privacy: .public)")
                // Kept across launches: the next index write replaces this one.
                if !fm.fileExists(atPath: unreadableIndexURL.path) {
                    do {
                        try data.write(to: unreadableIndexURL, options: .atomic)
                    } catch {
                        indexNeedsPreserving = true
                        downloadLog.error("Couldn't keep the unreadable downloads index: \(DownloadJob.logDescription(error), privacy: .public)")
                    }
                }
            }
        }
        var dropped = false
        for (id, item) in items {
            let path = folder.appendingPathComponent(item.file, isDirectory: false).path
            if item.file.contains("/") || !fm.fileExists(atPath: path) {
                items[id] = nil
                dropped = true
            }
        }
        // Unlisted songs are swept only when the index read fine and no earlier index was
        // lost: an unreadable index mustn't cost every download, now or at a later launch.
        let sweep = readable && !fm.fileExists(atPath: unreadableIndexURL.path)
        let listed = Set(items.values.map { $0.file })
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            let url = folder.appendingPathComponent(name, isDirectory: false)
            if name.hasSuffix(".part") {
                try? fm.removeItem(at: url)
            } else if sweep, isAudioFile(name), !listed.contains(name) {
                // Moved into place but never indexed (killed in between): nothing knows
                // what song it is, so it would only take space.
                try? fm.removeItem(at: url)
            }
        }
        if dropped && readable {
            if let data = try? JSONEncoder().encode(items) {
                try? data.write(to: indexURL, options: .atomic)
            }
        }
        return items
    }
}

// MARK: - Fetching

private enum DownloadError: Error {
    /// YouTube offered neither a progressive URL that works nor an HLS manifest.
    case noStream
    /// The stream URL stopped working (HTTP 403/410), even after resolving it again.
    case expired(Int)
    /// Another HTTP error.
    case http(Int)
    /// A chunk came back shorter than asked for.
    case shortRead
    /// The finished file isn't what the server said it would be.
    case incomplete
    /// A fresh stream URL is for a file of another size: offsets no longer line up.
    case changed
    case badURL
    case cannotWrite
    /// The HLS playlist is encrypted (`#EXT-X-KEY` with a method other than NONE).
    case encrypted
    /// The HLS playlist couldn't be made sense of.
    case badPlaylist
    /// The audio isn't in a form that can be saved (MPEG-TS, say), or isn't audio at all.
    case unsupportedFormat
}

/// One song's download, off the main actor.
private enum DownloadJob {
    /// A finished download: its size and its file's name in the downloads folder.
    struct Saved: Sendable {
        var bytes: Int64
        var file: String
    }

    /// PlayerService's `playbackUA` (the visionOS player client's), copied: googlevideo
    /// URLs from that client are served to it.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    static let chunkSize: Int64 = 1 << 19

    /// Tries per chunk, segment or playlist on a passing network problem.
    static let attempts = 4

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Downloads `track` to its final file and returns its size and name. On any error
    /// (cancellation included) the temp file is deleted and nothing is left at the final name.
    static func run(track: Track, progress: @escaping @Sendable (Double) -> Void) async throws -> Saved {
        let id = track.id
        let stream = try await YTMClient.shared.resolve(id)
        try Task.checkCancellation()
        let duration = track.duration ?? stream.duration

        let folder = DownloadPaths.folder
        DownloadPaths.ensureFolder()
        let temp = folder.appendingPathComponent("\(id).\(UUID().uuidString).part", isDirectory: false)
        guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: nil) else {
            throw DownloadError.cannotWrite
        }
        DownloadPaths.excludeFromBackup(temp)
        do {
            var manifest = stream.hlsManifest
            var saved: (bytes: Int64, format: AudioFormat)?

            if let url = stream.progressive {
                let outcome = try await writing(to: temp) { handle in
                    try await fetchAll(id: id, url: url, manifest: stream.hlsManifest, duration: duration, into: handle, progress: progress)
                }
                switch outcome {
                case let .done(written, total):
                    try Task.checkCancellation()
                    // The file must be non-empty, hold every byte written, (when the server
                    // said) be exactly the size it reported, and look like an MP4.
                    let size = try fileSize(temp)
                    guard size > 0, size == written else { throw DownloadError.incomplete }
                    if let total, total != size { throw DownloadError.incomplete }
                    try checkHead(of: temp, .mp4)
                    saved = (bytes: size, format: .mp4)
                case let .refused(fresh):
                    if let fresh { manifest = fresh }
                }
            } else {
                downloadLog.info("No progressive stream for \(id, privacy: .public); using HLS")
            }

            if saved == nil {
                guard let manifest else { throw DownloadError.noStream }
                let playlist = try await YTMClient.shared.hlsAudioPlaylist(manifest)
                try Task.checkCancellation()
                // `writing` starts the temp file over: nothing of the progressive try stays.
                let result = try await writing(to: temp) { handle in
                    try await fetchHLS(playlist, duration: duration, into: handle, progress: progress)
                }
                try Task.checkCancellation()
                let size = try fileSize(temp)
                guard size > 0, size == result.written else { throw DownloadError.incomplete }
                try checkHead(of: temp, result.format)
                saved = (bytes: size, format: result.format)
            }

            guard let done = saved else { throw DownloadError.incomplete }
            let name = DownloadPaths.fileName(id, done.format)
            let destination = folder.appendingPathComponent(name, isDirectory: false)
            // A file of the song in the other format (left unlisted) goes, so only one stays.
            let stale = AudioFormat.allCases.filter { $0 != done.format }.map {
                folder.appendingPathComponent(DownloadPaths.fileName(id, $0), isDirectory: false)
            }
            try await moveIntoPlace(temp, destination, removing: stale)
            return Saved(bytes: done.bytes, file: name)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// Runs `body` with a handle on `url`, which starts empty, then flushes and closes it.
    private static func writing<T>(to url: URL, _ body: (FileHandle) async throws -> T) async throws -> T {
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.truncate(atOffset: 0)
            let result = try await body(handle)
            try handle.synchronize()
            try handle.close()
            return result
        } catch {
            try? handle.close()
            throw error
        }
    }

    private static func fileSize(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// The finished file's first bytes must be what its format starts with.
    private static func checkHead(of url: URL, _ format: AudioFormat) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 16) ?? Data()
        let fine: Bool
        switch format {
        case .mp4: fine = hasBox(head, ["ftyp", "moof", "styp"])
        case .adts: fine = isADTS(head)
        }
        guard fine else { throw DownloadError.unsupportedFormat }
    }

    // MARK: Progressive

    private enum ProgressiveOutcome {
        /// The bytes written and the total size the server reported, if it did.
        case done(written: Int64, total: Int64?)
        /// The progressive URL won't do (refused past the first chunk even after resolving
        /// it again, or gone from a fresh answer): HLS is next, from this manifest if it is
        /// a fresher one.
        case refused(manifest: URL?)
    }

    /// Appends the file's ranged chunks to `handle`.
    private static func fetchAll(id: String, url start: URL, manifest manifestAtStart: URL?, duration: Double?,
                                 into handle: FileHandle,
                                 progress: @escaping @Sendable (Double) -> Void) async throws -> ProgressiveOutcome {
        var url = start
        var manifest = manifestAtStart
        var total: Int64? = contentLength(in: url)
        var offset: Int64 = 0
        var reresolved = false
        var throttle = ProgressThrottle()
        // AAC at ~130 kbit/s: only for a rough progress figure when no size is known.
        let estimate: Int64? = duration.flatMap { $0 > 0 && $0.isFinite ? Int64($0 * 16_500) : nil }
        throttle.report(0, progress)

        while true {
            try Task.checkCancellation()
            if let total, offset >= total { break }
            var end = offset + chunkSize - 1
            if let total { end = min(end, total - 1) }
            let want = end - offset + 1

            let chunk: Chunk
            do {
                chunk = try await fetchChunk(url, from: offset, to: end, exact: total != nil)
            } catch let error as DownloadError {
                guard case .expired = error else { throw error }
                if reresolved {
                    // A fresh URL refused too. Past the first chunk that is YouTube wanting a
                    // PO token for this client's file URLs (some networks): HLS gets through.
                    guard offset > 0 || manifest != nil else { throw error }
                    downloadLog.info("Stream for \(id, privacy: .public) refused again at byte \(Int(offset)); switching to HLS")
                    return .refused(manifest: manifest)
                }
                // The URL expired mid-download (a long album): resolve the song again, once,
                // and go on from the same offset.
                reresolved = true
                downloadLog.info("Stream URL for \(id, privacy: .public) refused at byte \(Int(offset)); resolving it again")
                let fresh = try await YTMClient.shared.resolve(id)
                try Task.checkCancellation()
                if let freshManifest = fresh.hlsManifest { manifest = freshManifest }
                guard let freshURL = fresh.progressive else {
                    downloadLog.info("No progressive stream for \(id, privacy: .public) any more; switching to HLS")
                    return .refused(manifest: manifest)
                }
                if let known = total, let reported = contentLength(in: freshURL), reported != known {
                    throw DownloadError.changed
                }
                url = freshURL
                if total == nil { total = contentLength(in: freshURL) }
                continue
            }

            if let reported = chunk.total {
                if let known = total, known != reported { throw DownloadError.changed }
                total = reported
            }
            let count = Int64(chunk.data.count)
            if chunk.pastEnd || count == 0 {
                // Asked past the end of a file of unknown size: done.
                guard total == nil, offset > 0 else { throw DownloadError.shortRead }
                break
            }
            if count > want {
                // The server ignored the range and sent the whole file: fine only from the
                // start, and when it matches any size it reported.
                guard offset == 0 else { throw DownloadError.incomplete }
                if let known = total, known != count { throw DownloadError.incomplete }
                try handle.write(contentsOf: chunk.data)
                offset = count
                total = count
                break
            }
            try handle.write(contentsOf: chunk.data)
            offset += count
            if let known = total {
                throttle.report(Double(offset) / Double(max(known, 1)), progress)
            } else if let estimate, estimate > 0 {
                throttle.report(min(0.95, Double(offset) / Double(estimate)), progress)
            }
            if count < want {
                // A short chunk of a file of unknown size is its last one. (With a known
                // size, `fetchChunk` already threw for it.)
                break
            }
        }
        return .done(written: offset, total: total)
    }

    private struct Chunk {
        var data: Data
        /// The file's size, from a `Content-Range: bytes a-b/total` header.
        var total: Int64?
        /// HTTP 416: the range starts past the end of the file.
        var pastEnd: Bool
    }

    /// One ranged request, tried again on a passing network problem.
    private static func fetchChunk(_ url: URL, from a: Int64, to b: Int64, exact: Bool) async throws -> Chunk {
        try await retrying {
            let answer = try await request(url, from: a, to: b)
            return try fetchOnce(answer, from: a, to: b, exact: exact)
        }
    }

    /// Runs `operation`, again (up to `attempts` times in all, a little later each time)
    /// while it fails with a passing network problem.
    private static func retrying<T>(_ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await operation()
            } catch {
                guard attempt < attempts, isTransient(error) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
            }
        }
    }

    private static func request(_ url: URL, from a: Int64, to b: Int64) async throws -> (Data, URLResponse) {
        let s = url.absoluteString
        guard let ranged = URL(string: s + (s.contains("?") ? "&" : "?") + "range=\(a)-\(b)") else {
            throw DownloadError.badURL
        }
        var req = URLRequest(url: ranged, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return try await session.data(for: req)
    }

    private static func fetchOnce(_ answer: (Data, URLResponse), from a: Int64, to b: Int64, exact: Bool) throws -> Chunk {
        let (data, response) = answer
        guard let http = response as? HTTPURLResponse else { throw DownloadError.http(0) }
        let status = http.statusCode
        if status == 403 || status == 410 { throw DownloadError.expired(status) }
        if status == 416 { return Chunk(data: Data(), total: nil, pastEnd: true) }
        guard (200..<300).contains(status) else { throw DownloadError.http(status) }
        var total: Int64?
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/") {
            total = Int64(range[range.index(after: slash)...].trimmingCharacters(in: .whitespaces))
        }
        let want = b - a + 1
        if exact && Int64(data.count) < want { throw DownloadError.shortRead }
        return Chunk(data: data, total: total, pastEnd: false)
    }

    /// googlevideo URLs carry the file's size as `clen`.
    private static func contentLength(in url: URL) -> Int64? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let value = items.first(where: { $0.name == "clen" })?.value,
              let length = Int64(value), length > 0
        else { return nil }
        return length
    }

    // MARK: HLS

    /// A resource an HLS playlist names: a whole file, or bytes `range` of it.
    private struct HLSPart {
        var url: URL
        var range: ClosedRange<Int64>?
    }

    private struct HLSPlaylist {
        /// The init section (`#EXT-X-MAP`) of fragmented MP4 segments.
        var map: HLSPart?
        var segments: [HLSPart]
        /// The `#EXTINF` durations added up (s).
        var duration: Double
        /// Has `#EXT-X-ENDLIST`: the playlist is the whole song.
        var ended: Bool
    }

    /// Appends the media playlist's init section and segments, in order, to `handle`.
    /// Returns the bytes written and the format they make.
    private static func fetchHLS(_ playlistURL: URL, duration: Double?, into handle: FileHandle,
                                 progress: @escaping @Sendable (Double) -> Void) async throws -> (written: Int64, format: AudioFormat) {
        var throttle = ProgressThrottle()
        throttle.report(0, progress)
        let playlist = try await fetchPlaylist(playlistURL)
        try Task.checkCancellation()
        if !playlist.ended {
            // Not marked complete: take it only if it covers the song's known length.
            guard let duration, duration > 0, duration.isFinite, playlist.duration >= duration * 0.9 else {
                throw DownloadError.incomplete
            }
        }

        var written: Int64 = 0
        var format: AudioFormat?
        if let map = playlist.map {
            let data = try await fetchPart(map)
            guard !data.isEmpty, hasBox(data.prefix(16), ["ftyp"]) else { throw DownloadError.unsupportedFormat }
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            format = .mp4
        }
        let count = playlist.segments.count
        for (index, segment) in playlist.segments.enumerated() {
            try Task.checkCancellation()
            var data = try await fetchPart(segment)
            if format == nil {
                // No init section: the first segment with audio tells what the rest are.
                if hasBox(data.prefix(16), ["ftyp"]) {
                    format = .mp4
                } else if hasBox(data.prefix(16), ["moof", "styp", "sidx"]) {
                    // Fragments without the init section they need.
                    throw DownloadError.unsupportedFormat
                } else {
                    let body = stripID3(data)
                    if isADTS(body) {
                        format = .adts
                    } else if !body.isEmpty {
                        // MPEG-TS (0x47 sync bytes) or anything else: not saved.
                        throw DownloadError.unsupportedFormat
                    }
                }
            }
            switch format {
            case .mp4?:
                break
            case .adts?:
                data = stripID3(data)
                if !data.isEmpty, !isADTS(data) { throw DownloadError.unsupportedFormat }
            case nil:
                // Only a tag so far, no audio: nothing to keep.
                data = Data()
            }
            if !data.isEmpty {
                try handle.write(contentsOf: data)
                written += Int64(data.count)
            }
            throttle.report(Double(index + 1) / Double(max(count, 1)), progress)
        }
        guard let found = format, written > 0 else { throw DownloadError.incomplete }
        return (written: written, format: found)
    }

    private static func fetchPlaylist(_ url: URL) async throws -> HLSPlaylist {
        let (body, base) = try await retrying { () async throws -> (Data, URL) in
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: req)
            // Relative URIs resolve against where the playlist ended up, after redirects.
            return try (partBody(data, response, range: nil), response.url ?? url)
        }
        return try parsePlaylist(String(decoding: body, as: UTF8.self), base: base)
    }

    /// One segment (or init section), tried again on a passing network problem.
    private static func fetchPart(_ part: HLSPart) async throws -> Data {
        try await retrying {
            var req = URLRequest(url: part.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if let range = part.range {
                req.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
            }
            let (data, response) = try await session.data(for: req)
            return try partBody(data, response, range: part.range)
        }
    }

    /// The body of an answer for `range` (the whole resource when nil).
    private static func partBody(_ data: Data, _ response: URLResponse, range: ClosedRange<Int64>?) throws -> Data {
        guard let http = response as? HTTPURLResponse else { throw DownloadError.http(0) }
        let status = http.statusCode
        if status == 403 || status == 410 { throw DownloadError.expired(status) }
        guard (200..<300).contains(status) else { throw DownloadError.http(status) }
        guard let range else { return data }
        let want = Int(range.upperBound - range.lowerBound + 1)
        if status == 206 {
            if data.count < want { throw DownloadError.shortRead }
            if data.count > want { throw DownloadError.incomplete }
            return data
        }
        // A 200 is the whole resource: take the range out of it.
        let start = Int(range.lowerBound)
        guard data.count >= start + want else { throw DownloadError.incomplete }
        return data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + want))
    }

    /// Reads a media playlist: the init section, the segments in order (relative URIs
    /// resolved against `base`), byte ranges, and whether it is encrypted or complete.
    private static func parsePlaylist(_ text: String, base: URL) throws -> HLSPlaylist {
        var map: HLSPart?
        var segments: [HLSPart] = []
        var duration = 0.0
        var ended = false
        var header = false
        var segmentDuration: Double?
        var segmentRange: (length: Int64, offset: Int64?)?
        // Where the last segment's byte range ended, and in which resource: a range
        // without an offset follows on from it.
        var lastRange: (url: URL, next: Int64)?

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line == "#EXTM3U" {
                header = true
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let method = attributes(String(line.dropFirst("#EXT-X-KEY:".count)))["METHOD"] ?? "NONE"
                if method != "NONE" { throw DownloadError.encrypted }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                // One init section, before the segments: a second one (a discontinuity to
                // another encoding) can't go in one file.
                guard map == nil, segments.isEmpty else { throw DownloadError.unsupportedFormat }
                let attrs = attributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                guard let uri = attrs["URI"], let url = resolve(uri, against: base) else { throw DownloadError.badPlaylist }
                var range: ClosedRange<Int64>?
                if let spec = attrs["BYTERANGE"] {
                    guard let r = byteRange(spec) else { throw DownloadError.badPlaylist }
                    let start = r.offset ?? 0
                    range = start...(start + r.length - 1)
                }
                map = HLSPart(url: url, range: range)
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                guard let r = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count))) else {
                    throw DownloadError.badPlaylist
                }
                segmentRange = r
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count)
                    .split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                let seconds = Double(value.trimmingCharacters(in: .whitespaces)) ?? 0
                segmentDuration = seconds.isFinite && seconds > 0 ? seconds : 0
            } else if line == "#EXT-X-ENDLIST" {
                ended = true
            } else if line.hasPrefix("#") {
                // Other tags (and comments) don't change what is fetched.
                continue
            } else {
                guard let url = resolve(line, against: base) else { throw DownloadError.badPlaylist }
                var range: ClosedRange<Int64>?
                if let r = segmentRange {
                    let start: Int64
                    if let offset = r.offset {
                        start = offset
                    } else {
                        guard let last = lastRange, last.url == url else { throw DownloadError.badPlaylist }
                        start = last.next
                    }
                    guard start <= Int64.max - r.length else { throw DownloadError.badPlaylist }
                    range = start...(start + r.length - 1)
                    lastRange = (url, start + r.length)
                } else {
                    lastRange = nil
                }
                segments.append(HLSPart(url: url, range: range))
                duration += segmentDuration ?? 0
                segmentDuration = nil
                segmentRange = nil
            }
        }
        guard header, !segments.isEmpty else { throw DownloadError.badPlaylist }
        return HLSPlaylist(map: map, segments: segments, duration: duration, ended: ended)
    }

    /// An http(s) URI, relative ones resolved against the playlist's URL.
    private static func resolve(_ uri: String, against base: URL) -> URL? {
        guard let url = URL(string: uri, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    /// `<length>[@<offset>]`.
    private static func byteRange(_ spec: String) -> (length: Int64, offset: Int64?)? {
        let parts = spec.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2,
              let length = Int64(parts[0].trimmingCharacters(in: .whitespaces)), length > 0
        else { return nil }
        guard parts.count == 2 else { return (length, nil) }
        guard let offset = Int64(parts[1].trimmingCharacters(in: .whitespaces)), offset >= 0,
              offset <= Int64.max - length
        else { return nil }
        return (length, offset)
    }

    /// A tag's attribute list (`NAME=value,NAME="quoted, value"`), quotes taken off.
    private static func attributes(_ list: String) -> [String: String] {
        var out: [String: String] = [:]
        var i = list.startIndex
        while i < list.endIndex {
            guard let equals = list[i...].firstIndex(of: "=") else { break }
            let name = list[i..<equals].trimmingCharacters(in: .whitespaces)
            var j = list.index(after: equals)
            let value: String
            if j < list.endIndex, list[j] == "\"" {
                let open = list.index(after: j)
                let close = list[open...].firstIndex(of: "\"") ?? list.endIndex
                value = String(list[open..<close])
                j = close < list.endIndex ? list.index(after: close) : list.endIndex
                // Past the comma after the closing quote.
                if let comma = list[j...].firstIndex(of: ",") {
                    j = list.index(after: comma)
                } else {
                    j = list.endIndex
                }
            } else {
                let end = list[j...].firstIndex(of: ",") ?? list.endIndex
                value = list[j..<end].trimmingCharacters(in: .whitespaces)
                j = end < list.endIndex ? list.index(after: end) : list.endIndex
            }
            if !name.isEmpty { out[name] = value }
            i = j
        }
        return out
    }

    // MARK: Telling formats apart

    /// Whether one of the MP4 box types appears in `head` (the first 16 bytes).
    private static func hasBox(_ head: Data, _ types: [String]) -> Bool {
        types.contains { head.range(of: Data($0.utf8)) != nil }
    }

    /// Starts with an ADTS frame header's sync word (12 bits set, layer 00).
    private static func isADTS(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        let s = data.startIndex
        return data[s] == 0xFF && (data[s + 1] & 0xF6) == 0xF0
    }

    /// `data` without the ID3v2 tags it starts with (packed audio's timestamp tag).
    private static func stripID3(_ data: Data) -> Data {
        var start = data.startIndex
        while data.endIndex - start >= 10,
              data[start] == 0x49, data[start + 1] == 0x44, data[start + 2] == 0x33 {  // "ID3"
            let sizeBytes = [data[start + 6], data[start + 7], data[start + 8], data[start + 9]]
            // A tag's size is four 7-bit bytes.
            guard sizeBytes.allSatisfy({ $0 < 0x80 }) else { break }
            var size = sizeBytes.reduce(0) { ($0 << 7) | Int($1) } + 10
            if data[start + 5] & 0x10 != 0 { size += 10 }  // a footer
            guard data.endIndex - start >= size else { break }
            start += size
        }
        return start == data.startIndex ? data : data.subdata(in: start..<data.endIndex)
    }

    // MARK: Files

    /// Moves the finished temp file to its final name, atomically, on the files queue, and
    /// deletes `stale` files (the song in another format).
    private static func moveIntoPlace(_ temp: URL, _ destination: URL, removing stale: [URL]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DownloadPaths.queue.async {
                let fm = FileManager.default
                do {
                    if fm.fileExists(atPath: destination.path) {
                        _ = try fm.replaceItemAt(destination, withItemAt: temp)
                    } else {
                        try fm.moveItem(at: temp, to: destination)
                    }
                    DownloadPaths.excludeFromBackup(destination)
                    for url in stale {
                        try? fm.removeItem(at: url)
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: Errors

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        return false
    }

    /// No network at all: every other download would fail the same way.
    static func isOffline(_ error: Error) -> Bool {
        guard let url = error as? URLError else { return false }
        return url.code == .notConnectedToInternet || url.code == .dataNotAllowed
    }

    private static func isTransient(_ error: Error) -> Bool {
        if let error = error as? DownloadError {
            switch error {
            case .shortRead: return true
            case .http(let status): return status >= 500
            default: return false
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .badServerResponse, .secureConnectionFailed:
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func isDiskFull(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            if underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOSPC) { return true }
            if underlying.domain == NSCocoaErrorDomain && underlying.code == NSFileWriteOutOfSpaceError { return true }
        }
        return false
    }

    /// For the log: never a URL. URLError's description (and its userInfo) carries the
    /// signed request URL, with the client's IP address in it.
    static func logDescription(_ error: Error) -> String {
        if let error = error as? DownloadError { return "DownloadError.\(error)" }
        if let url = error as? URLError { return "URLError \(url.code.rawValue)" }
        if error is PlaybackError || error is CancellationError { return message(for: error) }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    /// A short reason for the toast.
    static func message(for error: Error) -> String {
        if isDiskFull(error) { return "Not enough free space." }
        if let error = error as? DownloadError {
            switch error {
            case .noStream: return "YouTube gave no stream that can be saved."
            case .expired: return "YouTube stopped serving it."
            case .http(let status): return "YouTube answered HTTP \(status)."
            case .shortRead, .incomplete: return "The download was incomplete."
            case .changed: return "YouTube changed the file mid-download."
            case .badURL: return "YouTube gave a bad address."
            case .cannotWrite: return "Couldn't write the file."
            case .encrypted: return "YouTube encrypts this song's stream; it can't be saved."
            case .badPlaylist: return "YouTube sent a broken playlist."
            case .unsupportedFormat: return "YouTube sent it in a form Hops can't save."
            }
        }
        if let error = error as? PlaybackError {
            return error.errorDescription ?? "YouTube won't play it."
        }
        if error is CancellationError { return "Cancelled." }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .dataNotAllowed: return "You're offline."
            case .timedOut: return "The connection timed out."
            default: return "The connection failed."
            }
        }
        return "Something went wrong."
    }
}

/// Progress for the UI: at most ~10 updates a second, in steps of 1%, never the same twice.
private struct ProgressThrottle {
    private var last: Double = -1
    private var lastTime: UInt64 = 0

    mutating func report(_ value: Double, _ send: @Sendable (Double) -> Void) {
        let rounded = (min(max(value, 0), 1) * 100).rounded() / 100
        guard rounded != last else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard last < 0 || now &- lastTime >= 100_000_000 else { return }
        last = rounded
        lastTime = now
        send(rounded)
    }
}

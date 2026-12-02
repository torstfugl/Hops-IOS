import Foundation
import UIKit
import os

// Songs saved on the device for offline playback.
//
// Files live in Documents/Downloads/<videoId>.m4a (the progressive AAC stream, itag 140, as
// YouTube serves it), excluded from iCloud backup. Documents/Downloads/index.json maps video
// ids to their entries; a file that went missing just stops counting as downloaded.
//
// A song is fetched in ~1 MiB ranged chunks (googlevideo's `&range=a-b` query parameter,
// as the desktop client does) appended to a temp `.part` file in the same folder, because
// some networks cut a progressive googlevideo URL off after 1 MiB. Only an atomic move of
// the finished, size-checked temp file to its final name marks a song done, and the index
// entry is written after that move: a half-written file is never taken for a whole one.
//
// One song downloads at a time. The queue is not persisted: songs queued or downloading
// when the app is killed (or runs out of background time) are dropped, and their temp
// files are deleted at the next launch; the listener downloads them again.
//
// Downloads are device files, not account data: signing out (AuthService's epoch) leaves
// them alone on purpose.

private let downloadLog = Logger(subsystem: "Hops", category: "Downloads")

/// A finished download.
struct DownloadItem: Codable, Hashable, Identifiable {
    var id: String { track.id }
    var track: Track
    /// The file's name inside the downloads folder ("<videoId>.m4a"), never a full path:
    /// the app's container path changes between installs and updates.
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

    /// Songs waiting their turn, in order. Each also has an `active` entry.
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
        let task: Task<Int64, Error>
        /// Cancelled or removed by the listener (or out of background time): its end is not a failure.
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
            if let job = current, job.id == id { return .downloading(progress) }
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
        if let i = pending.firstIndex(where: { $0.id == id }) {
            pending.remove(at: i)
        }
        if current?.id == id {
            current?.cancelled = true
            current?.task.cancel()
        }
        if active[id] != nil { active[id] = nil }
    }

    /// Stops the song if it is downloading and deletes its file.
    func remove(_ id: String) {
        cancel(id)
        let item = items[id]
        if item != nil { items[id] = nil }
        let file = DownloadPaths.folder.appendingPathComponent(item?.file ?? DownloadPaths.fileName(id), isDirectory: false)
        DownloadPaths.queue.async {
            try? FileManager.default.removeItem(at: file)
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
            for name in names where name.hasSuffix(".m4a") {
                try? fm.removeItem(at: folder.appendingPathComponent(name, isDirectory: false))
            }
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

    private func runOne(_ track: Track) async {
        let id = track.id
        let token = UUID()
        let report: @Sendable (Double) -> Void = { [self] progress in
            Task { @MainActor in
                self.setProgress(id, token: token, progress)
            }
        }
        let job: Task<Int64, Error> = Task.detached(priority: .utility) {
            try await DownloadJob.run(track: track, progress: report)
        }
        current = Current(id: id, token: token, task: job)
        if active[id] != 0 { active[id] = 0 }

        var bytes: Int64 = 0
        var failureError: Error?
        do {
            bytes = try await job.value
        } catch {
            failureError = error
        }
        let cancelled = current?.cancelled ?? true
        current = nil
        if active[id] != nil { active[id] = nil }

        if cancelled {
            // Cancelled or removed while it finished: its file mustn't stay unlisted.
            if failureError == nil {
                let file = DownloadPaths.folder.appendingPathComponent(DownloadPaths.fileName(id), isDirectory: false)
                DownloadPaths.queue.async {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            return
        }
        if let error = failureError {
            if DownloadJob.isCancellation(error) { return }
            downloadLog.error("Download of \(id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            failure = (id: UUID(), message: "Couldn't download \(track.title). \(DownloadJob.message(for: error))")
            return
        }
        // The file is in place (moved atomically by the job): only now does the index list it.
        items[id] = DownloadItem(track: track, file: DownloadPaths.fileName(id), bytes: bytes, addedAt: Date())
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
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                downloadLog.error("Couldn't save the downloads index: \(String(describing: error), privacy: .public)")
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

/// Where downloads live, and the serial queue for file work at their final names (moves,
/// deletes, the index), so those happen in the order they were asked for.
private enum DownloadPaths {
    static let queue = DispatchQueue(label: "Hops.downloads.files", qos: .utility)

    static let folder: URL = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Downloads", isDirectory: true)
    }()

    static var indexURL: URL { folder.appendingPathComponent("index.json", isDirectory: false) }

    static func fileName(_ id: String) -> String { "\(id).m4a" }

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

    /// Reads the index at launch: drops entries whose file is gone, and deletes temp files
    /// left by downloads that never finished (the queue isn't resumed across launches).
    /// Runs before any download can start, so no temp file in use is touched.
    static func loadIndex() -> [String: DownloadItem] {
        ensureFolder()
        let fm = FileManager.default
        var items: [String: DownloadItem] = [:]
        var readable = true
        if let data = try? Data(contentsOf: indexURL) {
            do {
                items = try JSONDecoder().decode([String: DownloadItem].self, from: data)
            } catch {
                readable = false
                downloadLog.error("Couldn't read the downloads index: \(String(describing: error), privacy: .public)")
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
        let listed = Set(items.values.map { $0.file })
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            let url = folder.appendingPathComponent(name, isDirectory: false)
            if name.hasSuffix(".part") {
                try? fm.removeItem(at: url)
            } else if readable, name.hasSuffix(".m4a"), !listed.contains(name) {
                // Moved into place but never indexed (killed in between): nothing knows
                // what song it is, so it would only take space. Only when the index read
                // fine: an unreadable index mustn't cost every download.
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
    /// YouTube offers this song as HLS only.
    case hlsOnly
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
}

/// One song's download, off the main actor.
private enum DownloadJob {
    /// PlayerService's `playbackUA` (the visionOS player client's), copied: googlevideo
    /// URLs from that client are served to it.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    static let chunkSize: Int64 = 1 << 20

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Downloads `track` to its final file and returns its size. On any error (cancellation
    /// included) the temp file is deleted and nothing is left at the final name.
    static func run(track: Track, progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        let fm = FileManager.default
        let id = track.id
        let stream = try await YTMClient.shared.resolve(id)
        guard let url = stream.progressive else { throw DownloadError.hlsOnly }
        try Task.checkCancellation()

        let folder = DownloadPaths.folder
        DownloadPaths.ensureFolder()
        let temp = folder.appendingPathComponent("\(id).\(UUID().uuidString).part", isDirectory: false)
        let destination = folder.appendingPathComponent(DownloadPaths.fileName(id), isDirectory: false)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: nil) else {
            throw DownloadError.cannotWrite
        }
        DownloadPaths.excludeFromBackup(temp)
        do {
            let handle = try FileHandle(forWritingTo: temp)
            let result: (written: Int64, total: Int64?)
            do {
                result = try await fetchAll(id: id, url: url, duration: track.duration ?? stream.duration, into: handle, progress: progress)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            try Task.checkCancellation()
            // The file must be non-empty, hold every byte written, and (when the server said)
            // be exactly the size it reported.
            let attributes = try fm.attributesOfItem(atPath: temp.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            guard size > 0, size == result.written else { throw DownloadError.incomplete }
            if let total = result.total, total != size { throw DownloadError.incomplete }
            try await moveIntoPlace(temp, destination)
            return size
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// Appends the file's ranged chunks to `handle`. Returns the bytes written and the
    /// total size the server reported, if it did.
    private static func fetchAll(id: String, url start: URL, duration: Double?, into handle: FileHandle,
                                 progress: @escaping @Sendable (Double) -> Void) async throws -> (written: Int64, total: Int64?) {
        var url = start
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
                guard case .expired = error, !reresolved else { throw error }
                // The URL expired mid-download (a long album): resolve the song again, once,
                // and go on from the same offset.
                reresolved = true
                downloadLog.info("Stream URL for \(id, privacy: .public) refused at byte \(Int(offset)); resolving it again")
                let fresh = try await YTMClient.shared.resolve(id)
                guard let freshURL = fresh.progressive else { throw DownloadError.hlsOnly }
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
        return (offset, total)
    }

    private struct Chunk {
        var data: Data
        /// The file's size, from a `Content-Range: bytes a-b/total` header.
        var total: Int64?
        /// HTTP 416: the range starts past the end of the file.
        var pastEnd: Bool
    }

    /// One ranged request, tried up to three times on a passing network problem.
    private static func fetchChunk(_ url: URL, from a: Int64, to b: Int64, exact: Bool) async throws -> Chunk {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let answer = try await request(url, from: a, to: b)
                return try fetchOnce(answer, from: a, to: b, exact: exact)
            } catch {
                guard attempt < 3, isTransient(error) else { throw error }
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

    /// Moves the finished temp file to its final name, atomically, on the files queue.
    private static func moveIntoPlace(_ temp: URL, _ destination: URL) async throws {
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

    /// A short reason for the toast.
    static func message(for error: Error) -> String {
        if isDiskFull(error) { return "Not enough free space." }
        if let error = error as? DownloadError {
            switch error {
            case .hlsOnly: return "YouTube only streams this song; it can't be saved."
            case .expired: return "YouTube stopped serving it."
            case .http(let status): return "YouTube answered HTTP \(status)."
            case .shortRead, .incomplete: return "The download was incomplete."
            case .changed: return "YouTube changed the file mid-download."
            case .badURL: return "YouTube gave a bad address."
            case .cannotWrite: return "Couldn't write the file."
            }
        }
        if let error = error as? PlaybackError {
            return error.errorDescription ?? "YouTube won't play it."
        }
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

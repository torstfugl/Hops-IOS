import Foundation

struct Track: Identifiable, Hashable, Codable {
    let id: String            // YouTube video ID
    var title: String
    var artist: String
    var album: String?
    var duration: Double?     // seconds, when the list shows it
    var thumbnail: URL?

    var subtitle: String { [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ") }
}

enum RepeatMode: Int { case off, all, one }

/// A song's playable audio, as the visionOS InnerTube client hands it out.
struct ResolvedStream {
    /// Progressive AAC (itag 140, else 139).
    var progressive: URL?
    /// HLS master playlist, for networks that cut the progressive URL off at 1 MiB.
    var hlsManifest: URL?
    var duration: Double?
}

enum PlaybackError: LocalizedError {
    case refused(String)
    case noStream
    case network(String)

    var errorDescription: String? {
        switch self {
        case .refused(let why): return why
        case .noStream: return "YouTube gave no audio stream for this song."
        case .network(let why): return why
        }
    }
}

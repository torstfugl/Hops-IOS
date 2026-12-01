import Foundation

/// The last Home feed ("All", its first page), kept on disk: at launch it shows at once while
/// the fresh one loads. One file for signed in and one for signed out, so one is never shown
/// for the other; both are dropped on signing in or out. The file is only a cache: a missing,
/// old or unreadable one is simply not used. All file work runs on one serial queue, off the
/// main thread and in the order asked (a write after a clear is not undone by it).
enum HomeCache {
    /// Bump when the shape of `HomePage` changes: files from before are then not read.
    private static let version = 1
    private static let queue = DispatchQueue(label: "dev.hops.homecache", qos: .userInitiated)

    private static func file(signedIn: Bool) -> URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("home-v\(version)-\(signedIn ? "in" : "out").json")
    }

    /// The saved feed, or nil when there is none (or it can't be read).
    static func load(signedIn: Bool) async -> HomePage? {
        guard let url = file(signedIn: signedIn) else { return nil }
        return await withCheckedContinuation { (done: CheckedContinuation<HomePage?, Never>) in
            queue.async {
                let data = try? Data(contentsOf: url)
                let page = data.flatMap { try? JSONDecoder().decode(HomePage.self, from: $0) }
                done.resume(returning: page)
            }
        }
    }

    /// Saves the first page of the feed. Without its continuation: that token would be stale by
    /// the next launch, and the fresh page replaces this one before more is needed.
    static func save(_ page: HomePage, signedIn: Bool) {
        guard let url = file(signedIn: signedIn), !page.shelves.isEmpty else { return }
        let first: HomePage = {
            var p = page
            p.continuation = nil
            return p
        }()
        queue.async {
            guard let data = try? JSONEncoder().encode(first) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Forgets both feeds (signed in or out: the saved one belongs to the other state or account).
    static func clear() {
        let urls = [file(signedIn: true), file(signedIn: false)].compactMap { $0 }
        queue.async {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }
}

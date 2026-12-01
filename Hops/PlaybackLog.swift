import Foundation
import SwiftUI

/// A short record of what the player did (song ends, advances, failures, interruptions), kept
/// on the phone so a playback problem can be read in Settings → Developer without a Mac.
@MainActor
final class PlaybackLog: ObservableObject {
    static let shared = PlaybackLog()
    private static let key = "playbackLog"
    private static let limit = 150

    @Published private(set) var lines: [String]

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private init() {
        lines = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    func add(_ text: String) {
        lines.append("\(Self.stamp.string(from: Date())) \(text)")
        if lines.count > Self.limit { lines.removeFirst(lines.count - Self.limit) }
        UserDefaults.standard.set(lines, forKey: Self.key)
    }

    func clear() {
        lines = []
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}

struct PlaybackLogView: View {
    @ObservedObject private var log = PlaybackLog.shared

    var body: some View {
        List {
            if log.lines.isEmpty {
                Text("Nothing logged yet.").foregroundColor(.secondary)
            }
            ForEach(Array(log.lines.enumerated().reversed()), id: \.offset) { _, line in
                Text(line).font(.system(size: 12, design: .monospaced))
            }
        }
        .navigationTitle("Playback log")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Clear") { log.clear() }
            }
        }
    }
}

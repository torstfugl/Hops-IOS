import QuartzCore
import UIKit

/// Settings › Developer › Performance overlay: a small box over the app showing how smoothly
/// it runs, to find what makes it lag on the phone itself. Plain UIKit in a window of its own,
/// updated once a second, so it doesn't add to SwiftUI's work.
enum PerfOverlay {
    /// Whether the overlay is on: the backdrop records its draws only then. Written on the
    /// main thread.
    static var enabled = false
}

@MainActor
final class PerfOverlayController: NSObject {
    static let shared = PerfOverlayController()

    private weak var ui: UIState?
    private weak var player: PlayerService?
    private var window: UIWindow?
    private var label: UILabel?
    private var link: CADisplayLink?
    private var pinger: DispatchSourceTimer?

    private var frames = 0
    private var dropped = 0
    private var lastStamp: CFTimeInterval = 0
    private var periodStart: CFTimeInterval = 0
    /// The longest wait of the main thread for a ping in the current second.
    private var stallMax: Double = 0

    func setEnabled(_ on: Bool, ui: UIState, player: PlayerService) {
        self.ui = ui
        self.player = player
        if on { start() } else { stop() }
    }

    private func start() {
        if let w = window {
            // Still on screen; else its scene went away: build it again on the current one.
            if let s = w.windowScene, UIApplication.shared.connectedScenes.contains(s) { return }
            stop()
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        PerfOverlay.enabled = true

        // Just the size of the box (a full-screen window could take over the status bar),
        // under the status bar of the app's own window.
        let top = scene.windows.first?.safeAreaInsets.top ?? 47
        let w = UIWindow(windowScene: scene)
        w.frame = CGRect(x: 8, y: top + 4, width: 340, height: 64)
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        w.isUserInteractionEnabled = false
        w.accessibilityElementsHidden = true
        w.backgroundColor = .clear
        let vc = UIViewController()
        vc.view.backgroundColor = .clear
        vc.view.isUserInteractionEnabled = false
        let l = UILabel()
        l.numberOfLines = 0
        l.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        l.textColor = .white
        l.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        l.text = "…"
        l.isAccessibilityElement = false
        l.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
            l.topAnchor.constraint(equalTo: vc.view.topAnchor),
            l.trailingAnchor.constraint(lessThanOrEqualTo: vc.view.trailingAnchor),
        ])
        w.rootViewController = vc
        w.isHidden = false
        window = w
        label = l

        frames = 0
        dropped = 0
        lastStamp = 0
        periodStart = 0
        stallMax = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        pinger = Self.makePinger()
    }

    private func stop() {
        PerfOverlay.enabled = false
        link?.invalidate()
        link = nil
        pinger?.cancel()
        pinger = nil
        window?.isHidden = true
        window = nil
        label = nil
    }

    /// Every 50 ms from a background queue: how long the main thread takes to get to a ping is
    /// how long a tap would wait.
    private nonisolated static func makePinger() -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now(), repeating: .milliseconds(50))
        t.setEventHandler {
            let sent = CACurrentMediaTime()
            Task { @MainActor in
                PerfOverlayController.shared.noteStall(CACurrentMediaTime() - sent)
            }
        }
        t.resume()
        return t
    }

    private func noteStall(_ seconds: Double) {
        if seconds > stallMax { stallMax = seconds }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        if lastStamp > 0 {
            let frame = link.duration > 0 ? link.duration : 1.0 / 60
            let dt = now - lastStamp
            if dt > frame * 1.5 { dropped += max(0, Int((dt / frame).rounded()) - 1) }
        }
        lastStamp = now
        frames += 1
        if periodStart == 0 { periodStart = now }
        if now - periodStart >= 1 {
            refresh()
            periodStart = now
            frames = 0
            dropped = 0
            stallMax = 0
        }
    }

    private func refresh() {
        let s = BackdropEngine.shared.stats()
        let tab = ui.map { "\($0.tab)" } ?? "?"
        let nowPlaying = player?.showNowPlaying == true ? "open" : "closed"
        let gpu = String(format: "%.2f", s.gpuMs)
        label?.text = [
            " FPS \(frames)  dropped \(dropped)/s ",
            " main stall max \(Int(stallMax * 1000)) ms ",
            " backdrops drawing \(s.drawing)  \(Int(s.size.width))x\(Int(s.size.height)) px  GPU \(gpu) ms ",
            " tab \(tab)  Now Playing \(nowPlaying) ",
        ].joined(separator: "\n")
    }
}

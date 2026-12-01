import SwiftUI
import UIKit

/// One accent colour for the whole app (toggles, buttons, links, chips, the seek bar),
/// picked in Settings, or following the album art of the song that's playing.
enum AccentChoice: String, CaseIterable, Identifiable {
    case white, red, orange, yellow, green, teal, blue, purple, pink, art, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .art: return "Album art"
        case .custom: return "Custom"
        default: return rawValue.capitalized
        }
    }

    var preset: Color? {
        switch self {
        case .white: return Color.white
        case .red: return Color(red: 1.0, green: 0.306, blue: 0.271)
        case .orange: return Color(red: 1.0, green: 0.58, blue: 0.2)
        case .yellow: return Color(red: 1.0, green: 0.82, blue: 0.25)
        case .green: return Color(red: 0.3, green: 0.82, blue: 0.5)
        case .teal: return Color(red: 0.25, green: 0.78, blue: 0.82)
        case .blue: return Color(red: 0.32, green: 0.56, blue: 1.0)
        case .purple: return Color(red: 0.62, green: 0.4, blue: 1.0)
        case .pink: return Color(red: 1.0, green: 0.42, blue: 0.68)
        case .art, .custom: return nil
        }
    }
}

@MainActor
final class Theme: ObservableObject {
    @Published var choice: AccentChoice {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: "accentChoice") }
    }
    @Published var custom: Color {
        didSet {
            UserDefaults.standard.set(Self.hex(custom), forKey: "accentCustom")
            if choice != .custom { choice = .custom }
        }
    }
    /// The dominant colour of the playing song's cover.
    @Published private(set) var art: UIColor?
    /// The cover shrunk to a few dozen pixels: scaled back up it is the soft blur the
    /// animated background is made of.
    @Published private(set) var artSmall: UIImage?

    private var artURL: URL?
    private final class ArtInfo {
        let color: UIColor
        let small: UIImage
        init(color: UIColor, small: UIImage) { self.color = color; self.small = small }
    }
    private static let cache = NSCache<NSURL, ArtInfo>()
    private static let fallback = Color.white

    init() {
        let d = UserDefaults.standard
        choice = AccentChoice(rawValue: d.string(forKey: "accentChoice") ?? "") ?? .white
        custom = Self.color(hex: d.string(forKey: "accentCustom") ?? "FF4E45")
    }

    var accent: Color {
        switch choice {
        case .art: return art.map { Color(uiColor: $0.vivid) } ?? Self.fallback
        case .custom: return custom
        default: return choice.preset ?? Self.fallback
        }
    }

    /// The tint behind every screen: the cover's colour, darkened; the accent when nothing plays.
    var ambient: Color {
        if let art { return Color(uiColor: art.muted) }
        return accent.opacity(0.6)
    }

    /// Text and icons that sit on the accent: black on a light one, white on a dark one.
    var onAccent: Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(accent).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.6 ? .black : .white
    }

    /// The glow behind the cover on Now Playing ("ambient light").
    var glow: Color {
        if let art { return Color(uiColor: art.vivid) }
        return Color.white.opacity(0.5)
    }

    /// Follow the cover of the song that's playing.
    func follow(_ url: URL?) async {
        guard url != artURL else { return }
        artURL = url
        guard let url else {
            withAnimation(.easeInOut(duration: 0.8)) { art = nil; artSmall = nil }
            return
        }
        if let hit = Self.cache.object(forKey: url as NSURL) {
            withAnimation(.easeInOut(duration: 0.8)) { art = hit.color; artSmall = hit.small }
            return
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data), let c = ArtPalette.dominant(image) else { return }
        let small = image.shrunk(to: 48)
        Self.cache.setObject(ArtInfo(color: c, small: small), forKey: url as NSURL)
        if artURL == url { withAnimation(.easeInOut(duration: 0.8)) { art = c; artSmall = small } }
    }

    private static func hex(_ c: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    private static func color(hex: String) -> Color {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFF4E45
        return Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
}

enum ArtPalette {
    /// The colour that stands out in a cover: pixels weighted by how vivid and bright they are.
    static func dominant(_ image: UIImage) -> UIColor? {
        guard let cg = image.cgImage else { return nil }
        let size = 24
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, total = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let pr = Double(pixels[i]) / 255, pg = Double(pixels[i + 1]) / 255, pb = Double(pixels[i + 2]) / 255
            var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            UIColor(red: pr, green: pg, blue: pb, alpha: 1).getHue(&h, saturation: &s, brightness: &br, alpha: &a)
            let weight = Double(s * s * br) + 0.02
            r += pr * weight; g += pg * weight; b += pb * weight; total += weight
        }
        guard total > 0 else { return nil }
        return UIColor(red: r / total, green: g / total, blue: b / total, alpha: 1)
    }
}

extension UIColor {
    fileprivate var hsb: (h: CGFloat, s: CGFloat, b: CGFloat) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s, b)
    }

    /// Bright and saturated enough to read as an accent on a dark screen.
    var vivid: UIColor {
        let c = hsb
        if c.s < 0.15 { return UIColor(white: 0.92, alpha: 1) }
        return UIColor(hue: c.h, saturation: max(c.s, 0.55), brightness: max(c.b, 0.88), alpha: 1)
    }

    /// Dark enough to sit behind text.
    var muted: UIColor {
        let c = hsb
        if c.s < 0.15 { return UIColor(white: 0.28, alpha: 1) }
        return UIColor(hue: c.h, saturation: min(1, max(c.s, 0.35)), brightness: 0.5, alpha: 1)
    }
}

/// The screen's backdrop: the playing song's colour fading to the base background.
struct AmbientTint: View {
    @EnvironmentObject var theme: Theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(
            colors: [theme.ambient.opacity(scheme == .dark ? 0.95 : 0.3), Color(.systemBackground)],
            startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.7)
        )
        .ignoresSafeArea()
    }
}

extension UIImage {
    /// A square copy `side` pixels across.
    func shrunk(to side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// The accent-coloured button: Play, Shuffle, Sign in. Its text turns black on a light accent.
struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        AccentButtonBody(configuration: configuration)
    }
}

private struct AccentButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @EnvironmentObject var theme: Theme

    var body: some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .foregroundColor(theme.onAccent)
            .background(theme.accent, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Three bars that dance: marks the song that's playing in a list.
struct PlayingBars: View {
    let animating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !animating)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = Double(i)
                    Capsule().fill(Color.white).frame(width: 3, height: animating ? 5 + 11 * abs(sin(t * (3.2 + phase * 1.3) + phase * 1.7)) : 6)
                }
            }
            .frame(height: 18, alignment: .bottom)
        }
    }
}

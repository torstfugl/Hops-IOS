import ImageIO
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
    /// Immutable, so it can come back from the decoding task.
    private final class ArtInfo: @unchecked Sendable {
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
            BackdropEngine.shared.setCover(nil)
            return
        }
        if let hit = Self.cache.object(forKey: url as NSURL) {
            withAnimation(.easeInOut(duration: 0.8)) { art = hit.color; artSmall = hit.small }
            BackdropEngine.shared.setCover(hit.small)
            return
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        // Decoding the cover, reading its colour and shrinking it take several ms: off the
        // main thread, which would otherwise stutter on every song change.
        let decoded = await Task.detached(priority: .utility) { () -> ArtInfo? in
            guard let image = UIImage(data: data), let c = ArtPalette.dominant(image) else { return nil }
            return ArtInfo(color: c, small: image.shrunk(to: 64))
        }.value
        guard let info = decoded else { return }
        Self.cache.setObject(info, forKey: url as NSURL)
        if artURL == url {
            withAnimation(.easeInOut(duration: 0.8)) { art = info.color; artSmall = info.small }
            BackdropEngine.shared.setCover(info.small)
        }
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
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Press feedback for things you tap outside a List: cards, shelf songs, chips, the tab bar,
/// the player's buttons. While pressed the label shrinks a little and dims, then springs back.
/// Works on a NavigationLink outside a List and inside a horizontal ScrollView (the scroll
/// view delays the press a moment, so a swipe through a card doesn't flash it).
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        PressableBody(configuration: configuration, scale: scale)
    }
}

private struct PressableBody: View {
    let configuration: ButtonStyleConfiguration
    let scale: CGFloat

    private var pressed: Bool { configuration.isPressed }
    private var shownScale: CGFloat { pressed ? scale : 1 }
    private var shownOpacity: Double { pressed ? 0.7 : 1 }

    var body: some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(shownScale)
            .opacity(shownOpacity)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: pressed)
    }
}

/// A switch that stays readable whatever the accent is: on, the track is the accent and the
/// knob is the colour that sits on it (black on white); off, a grey track with a white knob.
struct AccentToggleStyle: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        AccentToggleBody(configuration: configuration)
    }
}

private struct AccentToggleBody: View {
    let configuration: ToggleStyleConfiguration
    @EnvironmentObject var theme: Theme

    var body: some View {
        HStack {
            configuration.label
            Spacer()
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? theme.accent : Color.white.opacity(0.25))
                    .frame(width: 51, height: 31)
                Circle()
                    .fill(configuration.isOn ? theme.onAccent : Color.white)
                    .frame(width: 27, height: 27)
                    .padding(2)
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: configuration.isOn)
            .onTapGesture { flip() }
        }
        // Drawn by hand, so tell VoiceOver what the system switch would: a button that's on or off.
        .accessibilityElement(children: .combine)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { flip() }
    }

    private func flip() {
        configuration.isOn.toggle()
        Haptics.selection()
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

/// Decoded, downsized covers, kept in memory: scrolling back to a row doesn't download or
/// decode it again, and decoding happens off the main thread.
enum ImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()

    private static func key(_ url: URL, _ pixels: CGFloat) -> NSString { "\(url.absoluteString)@\(Int(pixels))" as NSString }

    static func cached(_ url: URL, pixels: CGFloat) -> UIImage? { cache.object(forKey: key(url, pixels)) }

    static func load(_ url: URL, pixels: CGFloat) async -> UIImage? {
        if let hit = cached(url, pixels: pixels) { return hit }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        let image = await Task.detached(priority: .userInitiated) { downsample(data, maxPixel: pixels) }.value
        if let image {
            cache.setObject(image, forKey: key(url, pixels), cost: Int(image.size.width * image.size.height * 4 * image.scale * image.scale))
        }
        return image
    }

    private static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return nil }
        // `maxPixel` is meant for the short side (thumbnails fill a square, cropping a wide
        // cover), but the option limits the long one: scale it by the aspect ratio (at most 2).
        var maxPixel = maxPixel
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 {
            maxPixel *= CGFloat(min(2, max(w, h) / min(w, h)))
        }
        let o: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

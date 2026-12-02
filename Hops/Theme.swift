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
        // Shown dark in light mode (see AccentPalette): "white" would be wrong there.
        case .white: return "Mono"
        default: return rawValue.capitalized
        }
    }

    /// The colour as picked (the dark-mode look).
    var presetUIColor: UIColor? {
        switch self {
        case .white: return UIColor.white
        case .red: return UIColor(red: 1.0, green: 0.306, blue: 0.271, alpha: 1)
        case .orange: return UIColor(red: 1.0, green: 0.58, blue: 0.2, alpha: 1)
        case .yellow: return UIColor(red: 1.0, green: 0.82, blue: 0.25, alpha: 1)
        case .green: return UIColor(red: 0.3, green: 0.82, blue: 0.5, alpha: 1)
        case .teal: return UIColor(red: 0.25, green: 0.78, blue: 0.82, alpha: 1)
        case .blue: return UIColor(red: 0.32, green: 0.56, blue: 1.0, alpha: 1)
        case .purple: return UIColor(red: 0.62, green: 0.4, blue: 1.0, alpha: 1)
        case .pink: return UIColor(red: 1.0, green: 0.42, blue: 0.68, alpha: 1)
        case .art, .custom: return nil
        }
    }

    /// The colour as the app shows it: the same in dark mode, darkened in light mode when
    /// it is too pale to read on white (the swatches in Settings show it so).
    var preset: Color? {
        presetUIColor.map { Color(uiColor: AccentPalette.adaptive($0)) }
    }
}

/// The accent in light and dark mode. A pale accent (white, yellow, a pale cover) reads on
/// the app's dark screens but not on white: in light mode it is darkened. One rule for every
/// choice; each dynamic colour captures only plain colour values.
enum AccentPalette {
    /// How light a colour looks (0 black, 1 white).
    static func luminance(_ c: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b
    }

    static func isPale(_ c: UIColor) -> Bool { luminance(c) > 0.7 }

    /// A pale colour made dark enough to read on white: greys and white become near-black,
    /// colours keep their hue.
    static func darkened(_ c: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        if s < 0.15 { return UIColor(white: 0.1, alpha: 1) }
        return UIColor(hue: h, saturation: max(s, 0.6), brightness: min(v, 0.55), alpha: 1)
    }

    /// `base` in dark mode; darkened in light mode when it is pale.
    static func adaptive(_ base: UIColor) -> UIColor {
        guard isPale(base) else { return base }
        let dark = darkened(base)
        return UIColor { traits in traits.userInterfaceStyle == .light ? dark : base }
    }

    /// Black on a light accent, white on a dark one, in each mode.
    static func onAccent(_ base: UIColor) -> UIColor {
        let onBase: UIColor = luminance(base) > 0.6 ? .black : .white
        guard isPale(base) else { return onBase }
        let onDark: UIColor = luminance(darkened(base)) > 0.6 ? .black : .white
        return UIColor { traits in traits.userInterfaceStyle == .light ? onDark : onBase }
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
    /// The cover's middle square shrunk to a few dozen pixels, what the animated background
    /// is made from (it tints and blurs it further, see BackdropEngine).
    @Published private(set) var artSmall: UIImage?

    private var artURL: URL?
    /// Immutable, so it can come back from the decoding task.
    private final class ArtInfo: @unchecked Sendable {
        let color: UIColor
        let small: UIImage
        init(color: UIColor, small: UIImage) { self.color = color; self.small = small }
    }
    private static let cache = NSCache<NSURL, ArtInfo>()
    private static let fallback = UIColor.white
    /// The dynamic colours made for the last base colour: made again only when it changes,
    /// so the colours handed to views stay the same objects (and compare equal) between redraws.
    private var palette: (base: UIColor, accent: Color, onAccent: Color)?

    init() {
        let d = UserDefaults.standard
        choice = AccentChoice(rawValue: d.string(forKey: "accentChoice") ?? "") ?? .white
        custom = Self.color(hex: d.string(forKey: "accentCustom") ?? "FF4E45")
    }

    /// The chosen colour as picked, before any light-mode change.
    private var baseAccent: UIColor {
        switch choice {
        case .art: return art?.vivid ?? Self.fallback
        case .custom: return UIColor(custom)
        default: return choice.presetUIColor ?? Self.fallback
        }
    }

    private func resolvedPalette() -> (accent: Color, onAccent: Color) {
        let base = baseAccent
        if let p = palette, p.base.isEqual(base) { return (p.accent, p.onAccent) }
        let made = (accent: Color(uiColor: AccentPalette.adaptive(base)), onAccent: Color(uiColor: AccentPalette.onAccent(base)))
        palette = (base, made.accent, made.onAccent)
        return made
    }

    /// The accent: as chosen in dark mode, darkened in light mode when it's too pale for white.
    var accent: Color { resolvedPalette().accent }

    /// The tint behind every screen: the cover's colour, darkened; the accent when nothing plays.
    /// (The chosen colour itself, as before light mode got its own accent.)
    var ambient: Color {
        if let art { return Color(uiColor: art.muted) }
        return Color(uiColor: baseAccent).opacity(0.6)
    }

    /// Text and icons that sit on the accent: black on a light one, white on a dark one.
    var onAccent: Color { resolvedPalette().onAccent }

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
    /// A square copy `side` pixels across: the middle square, as the cover is shown (a wide
    /// video thumbnail isn't squeezed).
    func shrunk(to side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let w: CGFloat = max(self.size.width, 1)
        let h: CGFloat = max(self.size.height, 1)
        let k: CGFloat = side / min(w, h)
        let drawn = CGSize(width: w * k, height: h * k)
        let rect = CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2, width: drawn.width, height: drawn.height)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(in: rect) }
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
                    .fill(configuration.isOn ? theme.accent : Self.offTrack)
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

    /// The off track: faint white on the dark screens, a light grey (as the system's) on white.
    private static let offTrack = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .light
            ? UIColor(red: 120 / 255, green: 120 / 255, blue: 128 / 255, alpha: 0.24)
            : UIColor(white: 1, alpha: 0.25)
    })
}

/// Three bars that dance: marks the song that's playing in a list. White on a cover;
/// the text colour where they stand on the page itself (readable in light mode).
struct PlayingBars: View {
    let animating: Bool
    var color: Color = .white

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !animating)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = Double(i)
                    Capsule().fill(color).frame(width: 3, height: animating ? 5 + 11 * abs(sin(t * (3.2 + phase * 1.3) + phase * 1.7)) : 6)
                }
            }
            .frame(height: 18, alignment: .bottom)
        }
        .accessibilityHidden(true)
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

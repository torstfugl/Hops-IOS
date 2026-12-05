import SwiftUI
import UIKit
import CoreText

// The desktop's letter animations (src/ui/karaoke.rs, after Better Lyrics): each letter of
// the word being sung floats up as the sweep reaches it and settles a little above the
// line, letters of a held word swell, and each word gives a small sideways pop as it
// starts. Only the line being sung moves, and only with transforms: its letters are laid
// out once and never measured again while they move.

// MARK: Easing

/// A CSS `cubic-bezier()` timing function, solved for x as the desktop does (`Bezier::at`).
struct CSSBezier {
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    static let ease = CSSBezier(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1)
    static let easeOut = CSSBezier(x1: 0, y1: 0, x2: 0.58, y2: 1)
    static let easeInOut = CSSBezier(x1: 0.42, y1: 0, x2: 0.58, y2: 1)

    func at(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var t = x
        for _ in 0..<8 {
            let e = Self.curve(t, x1, x2) - x
            if abs(e) < 1e-6 { return Self.curve(t, y1, y2) }
            let d = Self.slope(t, x1, x2)
            if abs(d) < 1e-6 { break }
            t = min(1, max(0, t - e / d))
        }
        var lo = 0.0
        var hi = 1.0
        t = x
        for _ in 0..<40 {
            let v = Self.curve(t, x1, x2)
            if abs(v - x) < 1e-6 { break }
            if v < x { lo = t } else { hi = t }
            t = (lo + hi) * 0.5
        }
        return Self.curve(t, y1, y2)
    }

    private static func curve(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }

    private static func slope(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * a + 6 * u * t * (b - a) + 3 * t * t * (1 - b)
    }
}

// MARK: Letter wave

/// When one letter floats: from `delay` s after its word starts, for `dur` s.
struct LetterBeat {
    var delay: Double
    var dur: Double
}

/// Each letter's lift (points, up) and scale for one frame.
struct LetterPose {
    var lifts: [CGFloat]
    var scales: [CGFloat]
}

enum LetterWave {
    /// Share of a letter's float spent rising.
    static let crestShare = 0.4
    /// How high a letter rises and where it settles, in em.
    static let crest = 0.05
    static let settle = 0.02
    /// A letter's float when its word is short (or has no timing of its own), s.
    static let floatSecs = 0.9
    /// Letters of a word held longer than this (s) swell to `swell` at the crest.
    static let longWord = 1.5
    static let swell = 1.11
    /// The desktop's lifts and pops are em of 48 pt type on a monitor; a phone's lyrics are
    /// about 30 pt, where the same em is little more than a point and the wave reads flat.
    /// This brings them back to about the desktop's height in points.
    static let phoneGain = 1.6

    /// `letter_waves`: each letter starts as the sweep's soft edge first touches it and
    /// crests as it is fully lit. A word without timing (`dur` 0) hops as one.
    static func plan(count n: Int, dur d: Double) -> [LetterBeat] {
        var out = [LetterBeat]()
        guard n > 0 else { return out }
        out.reserveCapacity(n)
        let sd = d * 1.6
        let lead = d * 0.1
        let rise = floatSecs * crestShare
        for i in 0..<n {
            if sd <= 0 {
                out.append(LetterBeat(delay: 0, dur: floatSecs))
                continue
            }
            let a = Double(i) / Double(n)
            let b = Double(i + 1) / Double(n)
            let begin = min(sd, max(0, sd * (a + 0.1) / 1.6))
            let finish = min(sd, max(0, sd * (b + 0.2) / 1.6))
            let dur = max(0.001, finish - begin)
            let touched = begin - lead
            let lit = touched + dur
            if lit - rise > touched {
                out.append(LetterBeat(delay: touched, dur: (lit - touched) / crestShare))
            } else {
                out.append(LetterBeat(delay: lit - rise, dur: floatSecs))
            }
        }
        return out
    }

    /// `letter_float`: (lift in em, scale) `e` s after the word starts.
    static func float(_ e: Double, beat: LetterBeat, long: Bool) -> (lift: Double, scale: Double) {
        let raw = (e - beat.delay) / max(0.001, beat.dur)
        if raw < 0 { return (0, 1) }
        let p = min(1, raw)
        let peak = long ? swell : 1
        if p < crestShare {
            let k = CSSBezier.easeInOut.at(p / crestShare)
            return (crest * k, 1 + (peak - 1) * k)
        }
        let k = CSSBezier.easeOut.at((p - crestShare) / (1 - crestShare))
        return (crest + (settle - crest) * k, peak + (1 - peak) * k)
    }

    /// Every letter of a token at `ms`, for type `size` points.
    static func pose(count n: Int, token: LyricToken, ms: Int, size: CGFloat) -> LetterPose {
        let d = Double(max(0, token.dur)) / 1000
        let e = Double(ms - token.start) / 1000
        let long = d > longWord
        let beats = plan(count: n, dur: d)
        var lifts = [CGFloat]()
        var scales = [CGFloat]()
        lifts.reserveCapacity(n)
        scales.reserveCapacity(n)
        for beat in beats {
            let f = float(e, beat: beat, long: long)
            lifts.append(CGFloat(f.lift * phoneGain) * size)
            scales.append(CGFloat(f.scale))
        }
        return LetterPose(lifts: lifts, scales: scales)
    }
}

/// The word's sideways pop as it starts (`wobble`): (shift in em, horizontal scale).
enum LyricWobble {
    static let secs = 1.0
    /// Words longer than this (characters) stay still.
    static let maxChars = 20

    static func at(_ e: Double) -> (tx: Double, sx: Double) {
        if e < 0 || e >= secs { return (0, 1) }
        let p = CSSBezier.ease.at(e / secs)
        if p < 0.125 {
            let k = p / 0.125
            return (0.05 * k, 1 + 0.025 * k)
        }
        if p < 0.75 {
            let k = CSSBezier.easeInOut.at((p - 0.125) / 0.625)
            return (0.05 * (1 - k), 1.025 + (1 - 1.025) * k)
        }
        return (0, 1)
    }
}

// MARK: Letter shapes

/// A word cut into letters (grapheme clusters), with where each starts, measured once.
struct LetterShape {
    let text: String
    let letters: [String]
    /// x of each letter's start, in CoreText's units (scaled to the drawn word on layout).
    let offsets: [CGFloat]
    let width: CGFloat

    /// The x of a point `v` of the way through the word's letters (each letter an equal
    /// share, as the desktop's letter-mode gradient), `v` in 0...1.
    func x(atFraction v: Double) -> CGFloat {
        let n = offsets.count
        guard n > 0 else { return 0 }
        let k = min(1, max(0, v)) * Double(n)
        let i = min(n - 1, max(0, Int(k.rounded(.down))))
        let left = offsets[i]
        let right = i + 1 < n ? offsets[i + 1] : width
        return left + CGFloat(k - Double(i)) * (right - left)
    }
}

enum LetterShapes {
    /// Long enough for any word; longer runs stay whole.
    private static let maxLetters = 24
    private static var cache: [String: LetterShape] = [:]

    /// The word's letters at this size, or nil when it stays whole: a script whose letters
    /// join or reorder (Arabic, Hebrew, Indic and the like), or a very long run.
    static func shape(_ text: String, size: CGFloat, semibold: Bool) -> LetterShape? {
        let key = "\(semibold ? "s" : "b")\(size)|\(text)"
        if let hit = cache[key] {
            return hit.letters.isEmpty ? nil : hit
        }
        let made = measure(text, size: size, semibold: semibold)
        if cache.count > 1500 { cache.removeAll() }
        cache[key] = made
        return made.letters.isEmpty ? nil : made
    }

    private static func measure(_ text: String, size: CGFloat, semibold: Bool) -> LetterShape {
        let none = LetterShape(text: text, letters: [], offsets: [], width: 0)
        let count = text.count
        guard count > 0, count <= maxLetters, splits(text) else { return none }
        let font = UIFont.systemFont(ofSize: size, weight: semibold ? UIFont.Weight.semibold : UIFont.Weight.bold)
        let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key.font: font])
        let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        guard width > 0 else { return none }
        var letters = [String]()
        var offsets = [CGFloat]()
        letters.reserveCapacity(count)
        offsets.reserveCapacity(count)
        var index = 0
        for ch in text {
            letters.append(String(ch))
            offsets.append(CTLineGetOffsetForStringIndex(line, index, nil))
            index += ch.utf16.count
        }
        return LetterShape(text: text, letters: letters, offsets: offsets, width: width)
    }

    /// False for scripts drawn right to left or whose letters join or combine.
    private static func splits(_ text: String) -> Bool {
        for s in text.unicodeScalars {
            let v = s.value
            if v >= 0x0590 && v <= 0x08FF { return false }     // Hebrew, Arabic, Syriac, Thaana, N'Ko...
            if v >= 0x0900 && v <= 0x0DFF { return false }     // Indic
            if v >= 0x0E00 && v <= 0x0FFF { return false }     // Thai, Lao, Tibetan
            if v >= 0x1000 && v <= 0x109F { return false }     // Myanmar
            if v >= 0x1780 && v <= 0x18AF { return false }     // Khmer, Mongolian
            if v >= 0xA8E0 && v <= 0xABFF { return false }     // more Indic and South-East Asian
            if v >= 0xFB1D && v <= 0xFDFF { return false }     // Hebrew and Arabic presentation forms
            if v >= 0xFE70 && v <= 0xFEFF { return false }     // Arabic presentation forms
            if v >= 0x10800 && v <= 0x10FFF { return false }   // historic right-to-left scripts
            if v >= 0x1E800 && v <= 0x1EFFF { return false }   // Adlam and other right-to-left
            if v == 0x200F || v == 0x202B || v == 0x202E { return false } // right-to-left marks
        }
        return true
    }
}

// MARK: Layout

/// A word's letters placed where they sit in the whole word. The first subview is the whole
/// word (hidden): its size is the run's size, the same as the word drawn as one `Text`, so
/// a line doesn't move when it starts being sung. The letters follow, one per subview, at
/// CoreText's offsets (kerning kept) stretched to the drawn word's width. Their pose is
/// `.offset`/`.scaleEffect` only, which doesn't lay anything out again.
struct LetterRun: Layout {
    var offsets: [CGFloat]
    var width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let whole = subviews.first else { return .zero }
        return whole.sizeThatFits(.unspecified)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let whole = subviews.first else { return }
        let size = whole.sizeThatFits(.unspecified)
        let wholeProposal = ProposedViewSize(size)
        whole.place(at: bounds.origin, anchor: .topLeading, proposal: wholeProposal)
        let k: CGFloat = width > 0 ? size.width / width : 1
        var i = 1
        while i < subviews.count {
            let j = i - 1
            let sub = subviews[i]
            let own = sub.sizeThatFits(.unspecified)
            let ownProposal = ProposedViewSize(own)
            let x = j < offsets.count ? offsets[j] * k : 0
            // Same font, same height; a letter from a fallback font (an emoji) is centred.
            let y = ((size.height - own.height) * 0.5).rounded()
            let point = CGPoint(x: bounds.minX + x, y: bounds.minY + y)
            sub.place(at: point, anchor: .topLeading, proposal: ownProposal)
            i += 1
        }
    }
}

// MARK: The word being sung, by letter

/// `KaraokeToken` for the line being sung, its letters floating: dim letters, with a lit
/// copy over them (same letters, same pose) revealed by the sweep and glowing.
struct KaraokeLetters: View {
    let shape: LetterShape
    let font: Font
    /// Opacity of the unlit word.
    let base: Double
    /// Opacity of the lit copy (0: none).
    let litOpacity: Double
    let sweep: LyricSweep
    let pose: LetterPose
    /// Room around the word for the mask, so risen and swollen letters aren't cut off.
    let pad: CGFloat

    var body: some View {
        letters
            .opacity(base)
            .overlay(alignment: .topLeading) { litLayer }
    }

    private var letters: some View {
        LetterRun(offsets: shape.offsets, width: shape.width) {
            Text(shape.text).font(font).fixedSize().hidden()
            ForEach(shape.letters.indices, id: \.self) { i in
                Text(shape.letters[i])
                    .font(font)
                    .foregroundColor(.white)
                    .fixedSize()
                    .scaleEffect(i < pose.scales.count ? pose.scales[i] : 1, anchor: .center)
                    .offset(x: 0, y: i < pose.lifts.count ? -pose.lifts[i] : 0)
            }
        }
    }

    private var litStrength: Double { litOpacity * sweep.fade }

    @ViewBuilder private var litLayer: some View {
        if litStrength > 0.001 && !sweep.isUnlit {
            if sweep.glow > 0.3 {
                litLetters
                    .shadow(color: .white.opacity(LyricSweep.glowOpacity), radius: CGFloat(sweep.glow))
                    .opacity(litStrength)
            } else {
                litLetters
                    .opacity(litStrength)
            }
        }
    }

    @ViewBuilder private var litLetters: some View {
        if sweep.isFull {
            letters
        } else {
            letters.mask { sweepMask }
        }
    }

    /// The sweep through the letters (each an equal share, as on the desktop), over the
    /// word and the room around it.
    private var sweepMask: some View {
        let total = max(1, shape.width + 2 * pad)
        let a = shape.x(atFraction: sweep.from)
        var b = shape.x(atFraction: sweep.to)
        if b < a + 0.5 { b = a + 0.5 }
        let la = min(0.999, (a + pad) / total)
        var lb = min(1, (b + pad) / total)
        if sweep.to >= 1 { lb = 1 }
        if lb <= la { lb = min(1, la + 0.001) }
        return LinearGradient(
            stops: [Gradient.Stop(color: .black, location: la), Gradient.Stop(color: .clear, location: lb)],
            startPoint: .leading,
            endPoint: .trailing
        )
        .padding(-pad)
    }
}

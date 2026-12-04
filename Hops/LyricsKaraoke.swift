import SwiftUI

// The karaoke look of the desktop app's lyrics (src/ui/karaoke.rs, itself a port of Better
// Lyrics' renderer), in SwiftUI terms: provider parts are split into words with their time
// shared out by characters, words between spaces stay together on a row, and a word lights
// with a soft-edged sweep that runs a little ahead of it, with a short glow as it is sung.

// MARK: Prepared lines

/// A piece of a word with its own timing, in ms.
struct LyricToken {
    var text: String
    var start: Int
    var dur: Int
}

/// The tokens between two spaces: one word, perhaps sung in syllables. Never broken
/// across rows.
struct LyricWordGroup {
    var tokens: [LyricToken]
}

/// A line split up for drawing, once, when its lyrics arrive.
struct PreparedLyricLine {
    let line: LyricLine
    /// The lead vocals' words; empty when the line has no word timing.
    let groups: [LyricWordGroup]
    /// Background vocals' words, drawn smaller under the line.
    let backing: [LyricWordGroup]
    /// The line has no word timing: `groups` are its words without timing of their own,
    /// each starting 50 ms after the one before (the desktop's line-synced cascade).
    let lineSynced: Bool
    /// For a line-synced line: when its last word has finished lighting up (ms), after
    /// which nothing in it moves.
    let settleMs: Int

    /// A timed line with nothing to sing: an instrumental break.
    var isBreak: Bool {
        line.text.trimmingCharacters(in: .whitespaces).isEmpty && groups.isEmpty && backing.isEmpty
    }

    init(_ line: LyricLine) {
        self.line = line
        let lead = LyricWords.groups(line.parts.filter { !$0.bg })
        let back = LyricWords.groups(line.parts.filter { $0.bg })
        let cascade = (lead.isEmpty && back.isEmpty) ? LyricWords.cascade(line) : []
        if cascade.isEmpty {
            self.groups = lead
            self.lineSynced = false
            self.settleMs = line.start
        } else {
            self.groups = cascade
            self.lineSynced = true
            let last = cascade[cascade.count - 1].tokens.first?.start ?? line.start
            self.settleMs = last + LyricWords.settleAfterMs
        }
        self.backing = back
    }
}

struct PreparedLyrics {
    let lyrics: Lyrics
    let lines: [PreparedLyricLine]

    init(_ lyrics: Lyrics) {
        self.lyrics = lyrics
        self.lines = lyrics.lines.map { PreparedLyricLine($0) }
    }
}

enum LyricWords {
    /// `splitPartIntoTokens`, then grouped on whitespace: a part's time is shared among its
    /// pieces by their length in characters, and a part without a space before the next
    /// one (a syllable) joins that part's word.
    static func groups(_ parts: [LyricPart]) -> [LyricWordGroup] {
        var out = [LyricWordGroup]()
        var current = [LyricToken]()

        func close() {
            if !current.isEmpty {
                out.append(LyricWordGroup(tokens: current))
                current = []
            }
        }

        for part in parts {
            let chunks = split(part.text)
            var total = 0
            for c in chunks where !c.space { total += c.text.count }
            var cursor = 0
            for c in chunks {
                if c.space {
                    close()
                    continue
                }
                let n = c.text.count
                let from: Int
                let to: Int
                if total == 0 {
                    from = part.start
                    to = part.start
                } else {
                    from = part.start + Int((Double(part.dur) * Double(cursor) / Double(total)).rounded())
                    to = part.start + Int((Double(part.dur) * Double(cursor + n) / Double(total)).rounded())
                }
                cursor += n
                current.append(LyricToken(text: c.text, start: from, dur: max(0, to - from)))
            }
        }
        close()
        return out
    }

    /// Between one word of a line-synced line lighting and the next, ms.
    static let cascadeStaggerMs = 50
    /// How long a word without timing keeps moving after it lights (its glow, 1.2 s), ms.
    static let settleAfterMs = 1250

    /// `line_synced_parts_with`: a line without word timing as words without timing of
    /// their own, each `cascadeStaggerMs` after the one before.
    /// None (the line stays one wrapping `Text`) for a line the flow can't lay out by word:
    /// right-to-left text (the flow runs left to right) or a script written without spaces
    /// (Chinese, Japanese, Thai...: the whole line would be one unbreakable word).
    static func cascade(_ line: LyricLine) -> [LyricWordGroup] {
        guard flowsByWord(line.text) else { return [] }
        var out = [LyricWordGroup]()
        var word = 0
        for c in split(line.text) where !c.space {
            let token = LyricToken(text: c.text, start: line.start + word * cascadeStaggerMs, dur: 0)
            out.append(LyricWordGroup(tokens: [token]))
            word += 1
        }
        return out
    }

    private static func flowsByWord(_ text: String) -> Bool {
        for s in text.unicodeScalars {
            let v = s.value
            if v >= 0x0590 && v <= 0x08FF { return false }     // Hebrew, Arabic, Syriac, Thaana, N'Ko...
            if v >= 0x0E00 && v <= 0x0FFF { return false }     // Thai, Lao, Tibetan
            if v >= 0x1000 && v <= 0x109F { return false }     // Myanmar
            if v >= 0x1780 && v <= 0x17FF { return false }     // Khmer
            if v >= 0x2E80 && v <= 0xA4CF { return false }     // CJK, kana, Yi
            if v >= 0xF900 && v <= 0xFAFF { return false }     // CJK compatibility ideographs
            if v >= 0xFB1D && v <= 0xFDFF { return false }     // Hebrew and Arabic presentation forms
            if v >= 0xFE70 && v <= 0xFEFF { return false }     // Arabic presentation forms
            if v >= 0xFF00 && v <= 0xFFEF { return false }     // full and half width forms
            if v >= 0x10800 && v <= 0x10FFF { return false }   // historic right-to-left scripts
            if v >= 0x1E800 && v <= 0x1EFFF { return false }   // Adlam and other right-to-left
            if v >= 0x20000 && v <= 0x3FFFF { return false }   // more CJK ideographs
            if v == 0x200F || v == 0x202B || v == 0x202E { return false } // right-to-left marks
        }
        return true
    }

    private struct Chunk {
        var text: String
        var space: Bool
    }

    private static func split(_ text: String) -> [Chunk] {
        var out = [Chunk]()
        for ch in text {
            let ws = ch.isWhitespace
            if let last = out.last, last.space == ws {
                out[out.count - 1].text.append(ch)
            } else {
                out.append(Chunk(text: String(ch), space: ws))
            }
        }
        return out
    }
}

// MARK: The sweep

/// How much of a word is lit at a moment, and its glow.
struct LyricSweep: Equatable {
    /// Lit up to `from`, fading out to unlit at `to` (fractions of the word's width).
    var from: Double
    var to: Double
    /// Glow radius in points; 0 for none.
    var glow: Double
    /// How far the lit copy has faded in: a word without timing of its own fades in whole.
    var fade: Double = 1

    static let unlit = LyricSweep(from: -0.2, to: -0.1, glow: 0)
    static let lit = LyricSweep(from: 1.4, to: 1.5, glow: 0)

    var isUnlit: Bool { to <= 0 }
    var isFull: Bool { from >= 1 }

    /// The desktop's numbers: the sweep starts a tenth of the word's length early and takes
    /// 1.6 times its length, the soft edge a tenth of the word wide; the glow fades over
    /// 1.2 times the word's length, at least 1.2 s. A word without timing (a line-synced
    /// line's) fades in whole over 0.33 s instead, with the glow.
    static func at(_ ms: Int, token: LyricToken, glowRadius: Double) -> LyricSweep {
        let e = Double(ms - token.start) / 1000
        let d = Double(max(token.dur, 0)) / 1000
        let sweepSecs = d * 1.6
        if sweepSecs <= 0 {
            if e < 0 { return .unlit }
            var glow = 0.0
            if e < 1.2 { glow = glowRadius * (1 - ease(e / 1.2)) }
            return LyricSweep(from: 1.4, to: 1.5, glow: glow, fade: ease(e / 0.33))
        }
        let p = min(1, max(0, (e + d * 0.1) / sweepSecs))
        if p <= 0 { return .unlit }
        // From -0.2...-0.1 to 1.4...1.5 of the word.
        let from = -0.2 + 1.6 * p
        let to = -0.1 + 1.6 * p
        let glowSecs = max(d * 1.2, 1.2)
        var glow = 0.0
        if e >= 0 && e < glowSecs {
            glow = glowRadius * (1 - ease(e / glowSecs))
        }
        return LyricSweep(from: from, to: to, glow: glow)
    }

    /// CSS `ease`.
    private static func ease(_ x: Double) -> Double {
        CSSBezier.ease.at(x)
    }
}

/// One piece of a word: dim, with a lit copy over it revealed by the sweep.
struct KaraokeToken: View {
    let text: String
    let font: Font
    /// Opacity of the unlit word.
    let base: Double
    /// Opacity of the lit copy (0: none).
    let litOpacity: Double
    let sweep: LyricSweep

    var body: some View {
        Text(text)
            .font(font)
            .foregroundColor(.white)
            .opacity(base)
            .fixedSize()
            .overlay(alignment: .leading) { litLayer }
    }

    private var litStrength: Double { litOpacity * sweep.fade }

    @ViewBuilder private var litLayer: some View {
        if litStrength > 0.001 && !sweep.isUnlit {
            if sweep.glow > 0.3 {
                litText
                    .shadow(color: .white.opacity(0.5), radius: CGFloat(sweep.glow))
                    .opacity(litStrength)
            } else {
                litText
                    .opacity(litStrength)
            }
        }
    }

    @ViewBuilder private var litText: some View {
        if sweep.isFull {
            Text(text).font(font).foregroundColor(.white).fixedSize()
        } else {
            Text(text).font(font).foregroundColor(.white).fixedSize()
                .mask { sweepMask }
        }
    }

    private var sweepMask: some View {
        let a = CGFloat(max(0, sweep.from))
        let b = CGFloat(min(1, max(sweep.to, sweep.from + 0.001)))
        return LinearGradient(
            stops: [Gradient.Stop(color: .black, location: a), Gradient.Stop(color: .clear, location: b)],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

// MARK: Flow

/// Lays words out in rows, left to right, wrapping between them. A word wider than the
/// row gets a row of its own.
struct LyricFlowLayout: Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let frames = arrange(maxWidth: maxWidth, subviews: subviews)
        var width: CGFloat = 0
        var height: CGFloat = 0
        for f in frames {
            width = max(width, f.maxX)
            height = max(height, f.maxY)
        }
        if maxWidth.isFinite { width = maxWidth }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(maxWidth: bounds.width, subviews: subviews)
        for (i, f) in frames.enumerated() where i < subviews.count {
            let at = CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY)
            subviews[i].place(at: at, anchor: .topLeading, proposal: ProposedViewSize(width: f.width, height: f.height))
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [CGRect] {
        var frames = [CGRect]()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}

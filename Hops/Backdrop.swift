import MetalKit
import SwiftUI
import UIKit

/// How the backdrop is graded where it is drawn, as the desktop grades it.
struct BackdropLook: Equatable {
    var intensity: Float
    var saturation: Float
    var scale: Float
    var contrast: Float
    /// A black shade over the picture, from its top edge to its bottom (the desktop's
    /// `vgradient` over its pages, which keeps text readable).
    var shadeTop: Float
    var shadeBottom: Float
    /// How much the music swells it ("Pulse with the music"): the zoom grows by this times the
    /// level (0...1, at most 0.5 counted), as the desktop's `scale + level.min(0.5) * k`.
    var pulse: Float

    /// The desktop's pages (`shell::background`): a little less warp and colour than Now
    /// Playing, zoomed in less, and shaded darker toward the bottom.
    static let page = BackdropLook(intensity: 0.9, saturation: 1.35, scale: 1.12, contrast: 1.0, shadeTop: 0.12, shadeBottom: 0.55, pulse: 0.08)
    /// Now Playing (`nowplaying::backdrop`): that screen lays its own scrim over it.
    static let nowPlaying = BackdropLook(intensity: 1.0, saturation: 1.5, scale: 1.2, contrast: 1.0, shadeTop: 0, shadeBottom: 0, pulse: 0.12)
}

/// The desktop's animated cover background (a port of Kawarp, see src/shader.rs and
/// src/art.rs): the cover at 64×64, its dark parts tinted toward its colour and then blurred
/// heavily, once per cover, so that only soft fields of its colours are left; then, every
/// frame, domain-warped by two octaves of simplex noise, zoomed, vignetted, saturated,
/// dimmed and dithered, with covers cross-fading. One engine draws it for every screen that
/// shows it. If Metal or the shader isn't available, `ready` is false and the screens fall
/// back to a plain tint.
final class BackdropEngine {
    static let shared = BackdropEngine()

    let device = MTLCreateSystemDefaultDevice()
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var textures: [MTLTexture] = []
    /// How bright each texture's cover is (0...1), to darken bright ones behind white text.
    private var brightness: [Float] = [0, 0]
    private var cur = 0
    private var blendStart = CACurrentMediaTime() - 10
    private var clock: Float = 0
    private var pulseShown: Float = 0
    private var lastTick = CACurrentMediaTime()
    private static let side = 64
    /// The cross-fade from one cover to the next (the desktop's `crossfade_secs`).
    private static let fadeSeconds: Double = 1.4
    /// Covers are prepared (tinted and blurred) here, off the main thread.
    private let work = DispatchQueue(label: "hops.backdrop", qos: .userInitiated)
    /// The newest cover asked for (main thread): one that finishes after a newer one is dropped.
    private var generation = 0
    /// The views showing the backdrop, to redraw the still ones when the cover changes.
    private let views = NSHashTable<MTKView>.weakObjects()

    /// For the performance overlay: when each view last drew, its size, and the GPU time of a
    /// frame (written from Metal's completion thread, hence the lock).
    private var lastDraws: [ObjectIdentifier: CFTimeInterval] = [:]
    private var lastSize = CGSize.zero
    private let gpuLock = NSLock()
    private var gpuMs: Double = 0

    var ready: Bool { pipeline != nil && textures.count == 2 }

    /// The shader's uniforms: all floats, in the same order as `Params` in the shader.
    private struct Params {
        var blend: Float, time: Float, intensity: Float, scale: Float, saturation: Float
        var dim: Float, contrast: Float, dither: Float, resX: Float, resY: Float
        var shadeTop: Float, shadeBottom: Float, texel: Float
    }

    /// A cover as the backdrop draws it.
    private struct Art {
        /// side×side RGBA, already tinted and blurred.
        var rgba: [UInt8]
        /// How bright the cover is overall, 0...1.
        var brightness: Float
    }

    private init() {
        guard let device, let queue = device.makeCommandQueue() else { return }
        self.queue = queue
        do {
            let lib = try device.makeLibrary(source: Self.source, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "bd_vertex")
            d.fragmentFunction = lib.makeFunction(name: "bd_fragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            pipeline = nil
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: Self.side, height: Self.side, mipmapped: false)
        desc.usage = .shaderRead
        textures = (0..<2).compactMap { _ in device.makeTexture(descriptor: desc) }
        if textures.count == 2 {
            let idle = Self.idleArt()
            for t in textures { upload(idle.rgba, to: t) }
        }
    }

    func register(_ view: MTKView) { views.add(view) }

    /// A new cover: prepared off the main thread, then it fades in over the old one. Views
    /// drawing on demand (music paused) are asked to redraw; `draw` keeps them redrawing
    /// until the fade is done.
    @MainActor func setCover(_ image: UIImage?) {
        guard ready else { return }
        generation += 1
        let wanted = generation
        let cg: CGImage? = image?.cgImage
        work.async {
            let art = BackdropEngine.process(cg)
            DispatchQueue.main.async {
                if self.generation == wanted { self.show(art) }
            }
        }
    }

    /// Main thread.
    private func show(_ art: Art) {
        let next = cur ^ 1
        upload(art.rgba, to: textures[next])
        brightness[next] = art.brightness
        cur = next
        blendStart = CACurrentMediaTime()
        for v in views.allObjects where v.enableSetNeedsDisplay { v.setNeedsDisplay() }
    }

    /// Views that drew in the last second, the drawable size of the last one, and the GPU
    /// time of the last frame in ms. Main thread.
    func stats() -> (drawing: Int, size: CGSize, gpuMs: Double) {
        let now = CACurrentMediaTime()
        lastDraws = lastDraws.filter { now - $0.value < 1 }
        gpuLock.lock()
        let gpu = gpuMs
        gpuLock.unlock()
        return (lastDraws.count, lastSize, gpu)
    }

    private func upload(_ bytes: [UInt8], to texture: MTLTexture) {
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, Self.side, Self.side), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: Self.side * 4)
        }
    }

    // MARK: The cover, prepared once (src/art.rs)

    /// The cover's middle square at side×side, tinted and blurred; the idle backdrop for no cover.
    private static func process(_ image: CGImage?) -> Art {
        guard let image, let bytes = squarePixels(image) else { return idleArt() }
        let count = side * side
        var r = [Float](repeating: 0, count: count)
        var g = r
        var b = r
        var lumaSum: Float = 0
        for i in 0..<count {
            r[i] = Float(bytes[i * 4])
            g[i] = Float(bytes[i * 4 + 1])
            b[i] = Float(bytes[i * 4 + 2])
            lumaSum += (0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i]) / 255
        }
        let shownBrightness: Float = lumaSum / Float(count)

        // Kawarp's tint pass: near-black parts are pulled toward the cover's colour, so a
        // dark cover still gives a coloured backdrop. Scaled by how much colour the cover
        // has (a greyscale one stays grey), aimed at a dimmed colour (so black doesn't glow).
        let tint = tintColor(r, g, b)
        if tint.colour > 0 {
            for i in 0..<count {
                let luma: Float = (0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i]) / 255
                let pull: Float = (1 - smoothstep(0, 0.5, luma)) * 0.45 * tint.colour
                r[i] += (tint.r - r[i]) * pull
                g[i] += (tint.g - g[i]) * pull
                b[i] += (tint.b - b[i]) * pull
            }
        }

        // The blur: three box blurs (each across, then down) of radius 6 on 64 pixels, a wide
        // Gaussian. What's left is fields of the cover's colours, not a picture.
        for _ in 0..<3 {
            r = boxBlur(r, side, 6)
            g = boxBlur(g, side, 6)
            b = boxBlur(b, side, 6)
        }

        var rgba = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            rgba[i * 4] = byte(r[i])
            rgba[i * 4 + 1] = byte(g[i])
            rgba[i * 4 + 2] = byte(b[i])
        }
        return Art(rgba: rgba, brightness: shownBrightness)
    }

    /// RGBA bytes of the image's middle square at side×side, see-through parts on black.
    private static func squarePixels(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let s = min(w, h)
        let square: CGImage = image.cropping(to: CGRect(x: (w - s) / 2, y: (h - s) / 2, width: s, height: s)) ?? image
        let n = side
        var data = [UInt8](repeating: 0, count: n * n * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
            ctx.interpolationQuality = .high
            ctx.draw(square, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        return drawn ? data : nil
    }

    /// The colour the dark parts are pulled toward (0...255 per channel, dimmed to a luma of
    /// at most 110), and how colourful the cover is (0...1): the desktop's `analyse`, without
    /// its hue buckets (only the tint needs it here).
    private static func tintColor(_ r: [Float], _ g: [Float], _ b: [Float]) -> (r: Float, g: Float, b: Float, colour: Float) {
        let count = r.count
        var sr: Float = 0, sg: Float = 0, sb: Float = 0, chroma: Float = 0
        var vr: Float = 0, vg: Float = 0, vb: Float = 0, vw: Float = 0, vivid: Float = 0
        for i in 0..<count {
            let pr: Float = r[i] / 255
            let pg: Float = g[i] / 255
            let pb: Float = b[i] / 255
            sr += pr
            sg += pg
            sb += pb
            let mx: Float = max(pr, max(pg, pb))
            let mn: Float = min(pr, min(pg, pb))
            chroma += mx - mn
            // Vivid only where the colour can be seen: saturation runs high in the dark.
            if mx <= 0.45 { continue }
            let sat: Float = (mx - mn) / mx
            let score: Float = sat * sat * (1 - abs(mx - 0.75)) * smoothstep(0.45, 0.6, mx)
            if score > 0.05 {
                vr += pr * score
                vg += pg * score
                vb += pb * score
                vw += score
                vivid += 1
            }
        }
        let n = Float(max(count, 1))
        let raw: Float = min(1, max(0, chroma / n + vivid / n * 0.35))
        let colour: Float = smoothstep(0.05, 0.26, raw)
        var c: (Float, Float, Float)
        if vw > 0, vivid / n >= 0.015 {
            c = lift(vr / vw * 255, vg / vw * 255, vb / vw * 255, cap: 3.5)
        } else {
            // No bright, vivid area: the mean, lifted gently and faded toward grey as the
            // colour drains.
            c = lift(sr / n * 255, sg / n * 255, sb / n * 255, cap: 3.0)
            let meanLuma: Float = (0.299 * sr + 0.587 * sg + 0.114 * sb) / n
            let neutral: Float = meanLuma > 0.6 ? 140 : 210
            let keep: Float = min(1, colour * 2)
            c = (neutral + (c.0 - neutral) * keep, neutral + (c.1 - neutral) * keep, neutral + (c.2 - neutral) * keep)
        }
        let l: Float = 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2
        if l > 110 {
            let k: Float = 110 / l
            c = (c.0 * k, c.1 * k, c.2 * k)
        }
        return (c.0, c.1, c.2, colour)
    }

    /// Brighter, so it reads on the dark UI, but by no more than `cap`.
    private static func lift(_ r: Float, _ g: Float, _ b: Float, cap: Float) -> (Float, Float, Float) {
        let mx: Float = max(1, max(r, max(g, b)))
        let k: Float = min(cap, max(1, 220 / mx))
        return (min(255, r * k), min(255, g * k), min(255, b * k))
    }

    private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t: Float = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// One box blur of `radius` across, then down, edges clamped. `n`×`n` values.
    private static func boxBlur(_ src: [Float], _ n: Int, _ radius: Int) -> [Float] {
        let d = Float(2 * radius + 1)
        var across = [Float](repeating: 0, count: src.count)
        for y in 0..<n {
            let row = y * n
            for x in 0..<n {
                var acc: Float = 0
                for k in -radius...radius {
                    acc += src[row + min(n - 1, max(0, x + k))]
                }
                across[row + x] = acc / d
            }
        }
        var out = [Float](repeating: 0, count: src.count)
        for y in 0..<n {
            for x in 0..<n {
                var acc: Float = 0
                for k in -radius...radius {
                    acc += across[min(n - 1, max(0, y + k)) * n + x]
                }
                out[y * n + x] = acc / d
            }
        }
        return out
    }

    private static func byte(_ v: Float) -> UInt8 {
        UInt8(min(255, max(0, v)))
    }

    /// The desktop's backdrop for when nothing is playing: a dark violet wash.
    private static func idleArt() -> Art {
        let n = side
        var rgba = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let fx = Float(x) / Float(n)
                let fy = Float(y) / Float(n)
                let r: Float = 40 + 70 * (1 - fy) * fx
                let g: Float = 18 + 10 * fy
                let b: Float = 46 + 60 * fy * (1 - fx)
                let i = (y * n + x) * 4
                rgba[i] = byte(r)
                rgba[i + 1] = byte(g)
                rgba[i + 2] = byte(b)
            }
        }
        return Art(rgba: rgba, brightness: 0)
    }

    // MARK: Drawing

    /// The desktop's `ease_in_out`: a cubic, for the cross-fade.
    private static func easeInOut(_ t: Float) -> Float {
        let t: Float = min(1, max(0, t))
        if t < 0.5 { return 4 * t * t * t }
        let u: Float = -2 * t + 2
        return 1 - u * u * u / 2
    }

    /// How much to darken a backdrop whose overall brightness, as shown, is `shown`, for
    /// white text over it to stay readable (the desktop's `readable_dim`): 1 up to 0.2, then
    /// easing toward 0.3, never reaching it.
    static func readableDim(_ shown: Float) -> Float {
        let knee: Float = 0.2, cap: Float = 0.3
        guard shown.isFinite, shown > knee else { return 1 }
        let room: Float = cap - knee
        let eased: Float = knee + room * (1 - Float(exp(Double(-(shown - knee) / room))))
        return eased / shown
    }

    /// `pulse`: the picture swells with the music (see `PulseMeter`), read here once a frame.
    func draw(in view: MTKView, dim: Float, animate: Bool, pulse: Bool, look: BackdropLook) {
        guard ready, let pipeline, let queue,
              let drawable = view.currentDrawable, let pass = view.currentRenderPassDescriptor else { return }
        let now = CACurrentMediaTime()
        let dt = now - lastTick
        lastTick = now
        if animate { clock += Float(min(dt, 0.1)) }

        let t = Float(min(1, max(0, (now - blendStart) / Self.fadeSeconds)))
        let eased = Self.easeInOut(t)
        let old = brightness[cur ^ 1]
        let shown: Float = old + (brightness[cur] - old) * eased
        // As the desktop does: darker still where a bright cover would show too bright
        // (the shade drawn over it counted in).
        let shade: Float = 1 - (look.shadeTop + look.shadeBottom) * 0.5
        let level: Float = dim * Self.readableDim(shown * dim * shade)
        // "Pulse with the music", as the desktop: zoomed in a little more as the music gets
        // louder (its `beat_threshold` 0 and `reactive` 1, the defaults).
        var scale: Float = look.scale
        if pulse, animate {
            // Smoothed over ~70 ms so a beat swells instead of jumping a whole frame.
            let target: Float = min(PulseMeter.shared.level(), 0.5)
            let a: Float = 1 - Float(exp(-min(dt, 0.2) / 0.07))
            pulseShown += (target - pulseShown) * a
            scale += pulseShown * look.pulse
        } else {
            pulseShown = 0
        }
        var p = Params(
            blend: eased, time: clock, intensity: look.intensity, scale: scale, saturation: look.saturation,
            dim: level, contrast: look.contrast, dither: 0.006,
            resX: Float(view.drawableSize.width), resY: Float(view.drawableSize.height),
            shadeTop: look.shadeTop, shadeBottom: look.shadeBottom, texel: 1 / Float(Self.side)
        )
        guard let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(textures[cur], index: 0)
        enc.setFragmentTexture(textures[cur ^ 1], index: 1)
        enc.setFragmentBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.present(drawable)
        if PerfOverlay.enabled {
            lastDraws[ObjectIdentifier(view)] = now
            lastSize = view.drawableSize
            cb.addCompletedHandler { [weak self] done in
                let ms = (done.gpuEndTime - done.gpuStartTime) * 1000
                guard let self, ms > 0 else { return }
                self.gpuLock.lock()
                self.gpuMs = ms
                self.gpuLock.unlock()
            }
        }
        cb.commit()
        // Drawing on demand (music paused) while a new cover fades in: draw again shortly,
        // until the fade is done.
        if view.enableSetNeedsDisplay, t < 1 {
            Task { @MainActor [weak view] in
                try? await Task.sleep(nanoseconds: 50_000_000)
                view?.setNeedsDisplay()
            }
        }
    }

    private static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 pos [[position]]; float2 uv; };

    struct Params {
        float blend; float time; float intensity; float scale; float saturation;
        float dim; float contrast; float dither; float resX; float resY;
        float shadeTop; float shadeBottom; float texel;
    };

    vertex VOut bd_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }

    float3 mod289_3(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
    float2 mod289_2(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
    float3 permute3(float3 x) { return mod289_3(((x * 34.0) + 1.0) * x); }

    float snoise(float2 v) {
        const float4 C = float4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
        float2 i = floor(v + dot(v, C.yy));
        float2 x0 = v - i + dot(i, C.xx);
        float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
        float4 x12 = x0.xyxy + C.xxzz;
        x12.xy -= i1;
        i = mod289_2(i);
        float3 p = permute3(permute3(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));
        float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
        m = m * m;
        m = m * m;
        float3 x = 2.0 * fract(p * C.www) - 1.0;
        float3 h = abs(x) - 0.5;
        float3 ox = floor(x + 0.5);
        float3 a0 = x - ox;
        m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
        float3 g;
        g.x = a0.x * x0.x + h.x * x0.y;
        g.yz = a0.yz * x12.xz + h.yz * x12.yw;
        return 130.0 * dot(m, g);
    }

    float hash3(float3 p) {
        p = fract(p * 0.1031);
        p += dot(p, p.zyx + 31.32);
        return fract((p.x + p.y) * p.z);
    }

    // Four taps around p, d apart: smooths the steps linear filtering leaves when a 64 px
    // texture is stretched across the screen.
    float3 soft4(texture2d<float> t, sampler s, float2 p, float d) {
        float3 c = t.sample(s, p + float2(d, d)).rgb;
        c += t.sample(s, p + float2(-d, d)).rgb;
        c += t.sample(s, p + float2(d, -d)).rgb;
        c += t.sample(s, p + float2(-d, -d)).rgb;
        return c * 0.25;
    }

    fragment float4 bd_fragment(VOut in [[stage_in]],
                                texture2d<float> ta [[texture(0)]],
                                texture2d<float> tb [[texture(1)]],
                                constant Params &u [[buffer(0)]]) {
        constexpr sampler smp(coord::normalized, address::clamp_to_edge, filter::linear);
        // Zoom in so warped edges never show the clamp.
        float2 uv = (in.uv - 0.5) / u.scale + 0.5;
        float2 w = clamp(uv, 0.0, 1.0);
        if (u.intensity != 0.0) {
            float t = u.time * 0.05;
            float centerWeight = 1.0 - smoothstep(0.0, 0.7, length(uv - 0.5));
            float n1 = snoise(uv * 0.35 + float2(t, t * 0.7));
            float n2 = snoise(uv * 0.35 + float2(-t * 0.8, t * 0.5) + float2(50.0, 50.0));
            float n3 = snoise(uv * 0.9 + float2(t * 1.2, -t) + float2(100.0, 0.0));
            float n4 = snoise(uv * 0.9 + float2(-t, t * 1.1) + float2(0.0, 100.0));
            float2 warp = float2(n1 * 0.65 + n3 * 0.35, n2 * 0.65 + n4 * 0.35) * centerWeight;
            w = clamp(uv + warp * u.intensity, 0.0, 1.0);
        }
        float d = u.texel * 1.5;
        float3 color = soft4(ta, smp, w, d);
        if (u.blend < 1.0) {
            color = mix(soft4(tb, smp, w, d), color, u.blend);
        }
        float2 c = in.uv - 0.5;
        color *= 1.0 - dot(c, c) * 0.3;
        float gray = dot(color, float3(0.299, 0.587, 0.114));
        color = mix(float3(gray), color, u.saturation);
        color = (color - 0.5) * u.contrast + 0.5;
        color *= u.dim;
        color += (hash3(float3(floor(in.uv * float2(u.resX, u.resY)), floor(u.time * 30.0))) - 0.5) * u.dither;
        // Darker toward the bottom, where the text and the bars are.
        float shade = mix(u.shadeTop, u.shadeBottom, in.uv.y);
        color *= 1.0 - shade;
        return float4(color, 1.0);
    }
    """#
}

/// An MTKView that draws at half a pixel per point, whatever the screen's scale (MTKView
/// otherwise follows the screen: 3x, nine times the pixels of 1x). The picture is a soft blur,
/// so the layer scaling it up loses nothing.
final class BackdropMTKView: MTKView {
    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: max(1, (bounds.width * 0.5).rounded()), height: max(1, (bounds.height * 0.5).rounded()))
        if drawableSize != size {
            drawableSize = size
            if enableSetNeedsDisplay { setNeedsDisplay() }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, enableSetNeedsDisplay { setNeedsDisplay() }
    }
}

/// One MTKView drawing the backdrop. It sleeps unless its screen is showing; while the picture
/// is still (music paused, or Reduce Motion) it draws only when needed (a new cover, a
/// resize, shown again).
struct BackdropView: UIViewRepresentable {
    let dim: Float
    let active: Bool
    /// The warp flows (music playing, and motion allowed).
    let animate: Bool
    /// Frames a second while it flows.
    let fps: Int
    /// It swells with the music while it flows.
    let pulse: Bool
    let look: BackdropLook

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let v = BackdropMTKView(frame: .zero, device: BackdropEngine.shared.device)
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.isOpaque = true
        v.autoResizeDrawable = false
        v.delegate = context.coordinator
        v.isPaused = true
        v.enableSetNeedsDisplay = false
        BackdropEngine.shared.register(v)
        update(context.coordinator)
        Self.apply(v, active: active, animate: animate, fps: fps)
        return v
    }

    func updateUIView(_ v: MTKView, context: Context) {
        let c = context.coordinator
        // A still picture graded differently needs drawing again.
        let regrade = c.look != look || c.dim != dim
        update(c)
        Self.apply(v, active: active, animate: animate, fps: fps)
        if regrade, v.enableSetNeedsDisplay { v.setNeedsDisplay() }
    }

    private func update(_ c: Coordinator) {
        c.dim = dim
        c.animate = animate
        c.pulse = pulse
        c.look = look
    }

    /// Touches the view only where something changed: SwiftUI calls this on every update.
    private static func apply(_ v: MTKView, active: Bool, animate: Bool, fps: Int) {
        if animate {
            if v.enableSetNeedsDisplay { v.enableSetNeedsDisplay = false }
            if v.preferredFramesPerSecond != fps { v.preferredFramesPerSecond = fps }
            if v.isPaused != !active { v.isPaused = !active }
        } else {
            if !v.isPaused { v.isPaused = true }
            if v.enableSetNeedsDisplay != active {
                v.enableSetNeedsDisplay = active
                if active { v.setNeedsDisplay() }
            }
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var dim: Float = 0.5
        var animate = false
        var pulse = false
        var look = BackdropLook.page
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) { BackdropEngine.shared.draw(in: view, dim: dim, animate: animate, pulse: pulse, look: look) }
    }
}

/// The backdrop of a screen: the animated cover, or a gradient in the cover's colour where
/// that isn't available or is switched off.
struct AmbientTint: View {
    var tab: AppTab?
    /// How bright the cover shows (the desktop's pages: 0.5), before bright covers are
    /// darkened further and, on the pages, the shade toward the bottom.
    var dim: Float = 0.5
    /// Now Playing's own backdrop: the screens under its sheet pause while it's up.
    var onTop = false

    @EnvironmentObject private var theme: Theme
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var player: PlayerService
    @Environment(\.screenTab) private var screenTab
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("coverBackground") private var coverBackground = true
    /// Settings › Now Playing › Pulse with the music (the desktop's `reactive_bg`, on by default).
    @AppStorage("backdropPulse") private var backdropPulse = true
    @State private var visible = true
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    init(tab: AppTab? = nil, dim: Float = 0.5, onTop: Bool = false) {
        self.tab = tab
        self.dim = dim
        self.onTop = onTop
    }

    private var active: Bool {
        guard visible, scenePhase == .active else { return false }
        if onTop { return true }
        // A pushed page belongs to the tab it was opened in: hidden with it.
        let owner = tab ?? screenTab
        return !player.showNowPlaying && (owner == nil || ui.tab == owner)
    }

    /// With Reduce Motion the colours stay still (a new cover still fades in).
    private var animate: Bool { player.isPlaying && !reduceMotion }

    /// Swelling with the music: while it flows, and not in Low Power Mode (at its lower frame
    /// rate the swell would only judder).
    private var pulse: Bool { backdropPulse && animate && !lowPower }

    var body: some View {
        Group {
            if coverBackground, scheme == .dark, BackdropEngine.shared.ready {
                BackdropView(dim: dim, active: active, animate: animate, fps: lowPower ? 10 : (pulse ? 30 : 20), pulse: pulse, look: onTop ? .nowPlaying : .page)
            } else {
                LinearGradient(
                    colors: [theme.ambient.opacity(scheme == .dark ? 0.95 : 0.3), Color(.systemBackground)],
                    startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.7)
                )
            }
        }
        .ignoresSafeArea()
        .onAppear { visible = true }
        .onDisappear { visible = false }
        // Low Power Mode: the colours flow at half the frame rate.
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSProcessInfoPowerStateDidChange)) { _ in
            DispatchQueue.main.async { lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }
}

/// The tab a screen is shown in, set on each tab's layer, so a page pushed in a hidden tab
/// knows it is hidden.
private struct ScreenTabKey: EnvironmentKey {
    static let defaultValue: AppTab? = nil
}

extension EnvironmentValues {
    var screenTab: AppTab? {
        get { self[ScreenTabKey.self] }
        set { self[ScreenTabKey.self] = newValue }
    }
}

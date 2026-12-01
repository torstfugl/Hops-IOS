import MetalKit
import SwiftUI
import UIKit

/// The desktop's animated cover background (a port of Kawarp, see src/shader.rs): the cover
/// as a 64×64 texture, domain-warped by two octaves of simplex noise, zoomed, vignetted,
/// saturated and dithered, with covers cross-fading. One engine draws it for every
/// screen that shows it. If Metal or the shader isn't available, `ready` is false and the
/// screens fall back to a plain tint.
final class BackdropEngine {
    static let shared = BackdropEngine()

    let device = MTLCreateSystemDefaultDevice()
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var textures: [MTLTexture] = []
    private var cur = 0
    private var blendStart = CACurrentMediaTime() - 10
    private var clock: Float = 0
    private var lastTick = CACurrentMediaTime()
    private static let side = 64
    /// The views showing the backdrop, to redraw the still ones when the cover changes.
    private let views = NSHashTable<MTKView>.weakObjects()

    /// For the performance overlay: when each view last drew, its size, and the GPU time of a
    /// frame (written from Metal's completion thread, hence the lock).
    private var lastDraws: [ObjectIdentifier: CFTimeInterval] = [:]
    private var lastSize = CGSize.zero
    private let gpuLock = NSLock()
    private var gpuMs: Double = 0

    var ready: Bool { pipeline != nil && textures.count == 2 }

    private struct Params {
        var blend: Float, time: Float, intensity: Float, scale: Float, saturation: Float
        var dim: Float, contrast: Float, dither: Float, resX: Float, resY: Float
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
            let dark = Self.pixels(from: nil)
            for t in textures { upload(dark, to: t) }
        }
    }

    func register(_ view: MTKView) { views.add(view) }

    /// A new cover: it fades in over the old one. Views drawing on demand (music paused) are
    /// asked to redraw; `draw` keeps them redrawing until the fade is done.
    @MainActor func setCover(_ image: UIImage?) {
        guard ready else { return }
        let next = cur ^ 1
        upload(Self.pixels(from: image), to: textures[next])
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

    /// RGBA bytes of the cover at 64×64, or a dark fill for no cover.
    private static func pixels(from image: UIImage?) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = image?.cgImage else {
            for i in stride(from: 0, to: data.count, by: 4) { data[i] = 30; data[i + 1] = 30; data[i + 2] = 34; data[i + 3] = 255 }
            return data
        }
        data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return data
    }

    func draw(in view: MTKView, dim: Float, playing: Bool) {
        guard ready, let pipeline, let queue,
              let drawable = view.currentDrawable, let pass = view.currentRenderPassDescriptor else { return }
        let now = CACurrentMediaTime()
        let dt = now - lastTick
        lastTick = now
        if playing { clock += Float(min(dt, 0.1)) }

        let t = Float(min(1, max(0, (now - blendStart) / 1.4)))
        let eased = t * t * (3 - 2 * t)
        var p = Params(
            blend: eased, time: clock, intensity: 1.0, scale: 1.2, saturation: 1.5,
            dim: dim, contrast: 1.0, dither: 0.006,
            resX: Float(view.drawableSize.width), resY: Float(view.drawableSize.height)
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
        float3 color = mix(tb.sample(smp, w).rgb, ta.sample(smp, w).rgb, u.blend);
        float2 c = in.uv - 0.5;
        color *= 1.0 - dot(c, c) * 0.3;
        float gray = dot(color, float3(0.299, 0.587, 0.114));
        color = mix(float3(gray), color, u.saturation);
        color = (color - 0.5) * u.contrast + 0.5;
        color *= u.dim;
        color += (hash3(float3(floor(in.uv * float2(u.resX, u.resY)), floor(u.time * 30.0))) - 0.5) * u.dither;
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

/// One MTKView drawing the backdrop. It sleeps unless its screen is showing; while music is
/// paused the picture is still, so it draws only when needed (a new cover, a resize, shown again).
struct BackdropView: UIViewRepresentable {
    let dim: Float
    let active: Bool
    let playing: Bool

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
        context.coordinator.dim = dim
        context.coordinator.playing = playing
        Self.apply(v, active: active, playing: playing)
        return v
    }

    func updateUIView(_ v: MTKView, context: Context) {
        context.coordinator.dim = dim
        context.coordinator.playing = playing
        Self.apply(v, active: active, playing: playing)
    }

    /// Touches the view only where something changed: SwiftUI calls this on every update.
    private static func apply(_ v: MTKView, active: Bool, playing: Bool) {
        if playing {
            if v.enableSetNeedsDisplay { v.enableSetNeedsDisplay = false }
            if v.preferredFramesPerSecond != 20 { v.preferredFramesPerSecond = 20 }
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
        var dim: Float = 0.45
        var playing = false
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) { BackdropEngine.shared.draw(in: view, dim: dim, playing: playing) }
    }
}

/// The backdrop of a screen: the animated cover, or a gradient in the cover's colour where
/// that isn't available or is switched off.
struct AmbientTint: View {
    var tab: AppTab?
    var dim: Float = 0.42
    /// Now Playing's own backdrop: the screens under its sheet pause while it's up.
    var onTop = false

    @EnvironmentObject private var theme: Theme
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var player: PlayerService
    @Environment(\.screenTab) private var screenTab
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @AppStorage("coverBackground") private var coverBackground = true
    @State private var visible = true

    init(tab: AppTab? = nil, dim: Float = 0.42, onTop: Bool = false) {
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

    var body: some View {
        Group {
            if coverBackground, scheme == .dark, BackdropEngine.shared.ready {
                BackdropView(dim: dim, active: active, playing: player.isPlaying)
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

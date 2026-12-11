import AppKit
import Metal
import MetalKit
import GlirCore

extension Prefs {
    static var particleSettings: ParticleSettings {
        get {
            guard let s = UserDefaults.standard.string(forKey: "particleVisualizerSettings"),
                  let v = try? JSONDecoder().decode(ParticleSettings.self, from: Data(s.utf8)) else { return ParticleSettings() }
            return v.clamped
        }
        set { UserDefaults.standard.set(String(decoding: (try? JSONEncoder().encode(newValue)) ?? Data(), as: UTF8.self), forKey: "particleVisualizerSettings") }
    }
}

/// Uniforms shared by both shaders. Every field is 16-byte aligned so the Swift and Metal layouts match.
private struct ParticleUniforms {
    var viewProj: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    /// x time, y brightness, z pixels per world unit at distance 1, w nebula strength
    var params: SIMD4<Float>
    var neb0: SIMD4<Float>
    var neb1: SIMD4<Float>
    var neb2: SIMD4<Float>
}

/// The shaders are compiled at run time from source, so SwiftPM needs no Metal build step.
private let particleShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms { float4x4 viewProj; float4 params; float4 neb0; float4 neb1; float4 neb2; };
struct PVert { float4 posSize; float4 color; };
struct POut { float4 position [[position]]; float size [[point_size]]; float4 color; };

vertex POut particleVertex(const device PVert *v [[buffer(0)]], constant Uniforms &u [[buffer(1)]], uint vid [[vertex_id]]) {
    POut o;
    float4 p = u.viewProj * float4(v[vid].posSize.xyz, 1.0);
    o.position = p;
    float w = max(p.w, 0.05);
    o.size = clamp(v[vid].posSize.w * u.params.z / w, 1.0, 256.0);
    o.color = float4(v[vid].color.rgb * u.params.y, 1.0);
    return o;
}

fragment float4 particleFragment(POut in [[stage_in]], float2 pc [[point_coord]]) {
    float d = length(pc - 0.5) * 2.0;
    float a = exp(-d * d * 4.0) * (1.0 - smoothstep(0.85, 1.0, d));
    return float4(in.color.rgb * a, 0.0);
}

struct NOut { float4 position [[position]]; float2 uv; };

vertex NOut nebulaVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    NOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = p;
    return o;
}

static float hash21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
static float noise2(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), u.x), mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), u.x), u.y);
}
static float fbm(float2 p) {
    float s = 0.0, a = 0.5;
    for (int i = 0; i < 5; i++) { s += a * noise2(p); p *= 2.03; a *= 0.5; }
    return s;
}

fragment float4 nebulaFragment(NOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    float t = u.params.x * 0.03;
    float2 p = in.uv * 3.0;
    float n1 = fbm(p + float2(t, -t * 0.7));
    float n2 = fbm(p * 1.7 - float2(t * 0.5, t) + n1);
    float3 c = mix(u.neb0.rgb, u.neb1.rgb, n1);
    c = mix(c, u.neb2.rgb, smoothstep(0.4, 0.9, n2));
    float a = smoothstep(0.3, 0.85, n2) * u.params.w;
    return float4(c * a, 0.0);
}
"""

/// The particle visualizer, drawn with Metal: glowing cores throwing out rays of light over an optional nebula.
@MainActor
final class ParticleRenderer: NSObject, VisualizerRenderer, MTKViewDelegate {
    let kind = VisualizerKind.particles
    private let mtkView: MTKView
    var view: NSView { mtkView }
    var showMessage: ((String) -> Void)?
    var framesPerSecond: Double { 60 }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let particlePipeline: MTLRenderPipelineState
    private let nebulaPipeline: MTLRenderPipelineState
    private let field: ParticleField
    private var lastFrame: Date?

    /// Nil when Metal isn't available (the window then falls back to the classic visualizer).
    static func make() -> ParticleRenderer? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source: particleShaderSource, options: nil)
            func pipeline(_ v: String, _ f: String) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = lib.makeFunction(name: v)
                d.fragmentFunction = lib.makeFunction(name: f)
                let a = d.colorAttachments[0]!
                a.pixelFormat = .bgra8Unorm
                a.isBlendingEnabled = true
                a.rgbBlendOperation = .add
                a.alphaBlendOperation = .add
                a.sourceRGBBlendFactor = .one
                a.destinationRGBBlendFactor = .one
                a.sourceAlphaBlendFactor = .one
                a.destinationAlphaBlendFactor = .one
                return try device.makeRenderPipelineState(descriptor: d)
            }
            return ParticleRenderer(device: device, queue: queue,
                                    particlePipeline: try pipeline("particleVertex", "particleFragment"),
                                    nebulaPipeline: try pipeline("nebulaVertex", "nebulaFragment"))
        } catch {
            NSLog("Glir visualizer: Metal setup failed: \(error)")
            return nil
        }
    }

    private init(device: MTLDevice, queue: MTLCommandQueue, particlePipeline: MTLRenderPipelineState, nebulaPipeline: MTLRenderPipelineState) {
        self.device = device
        self.queue = queue
        self.particlePipeline = particlePipeline
        self.nebulaPipeline = nebulaPipeline
        let v = MTKView(frame: .zero, device: device)
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0.005, green: 0.005, blue: 0.015, alpha: 1)
        v.isPaused = true
        v.enableSetNeedsDisplay = false
        mtkView = v
        field = ParticleField(settings: Prefs.particleSettings)
        super.init()
        mtkView.delegate = self
    }

    private var settings: ParticleSettings {
        get { field.settings }
        set { field.settings = newValue; Prefs.particleSettings = field.settings }
    }

    func frame(samples: [Float], sampleRate: Double) {
        let now = Date()
        let dt = Float(lastFrame.map { min(0.1, now.timeIntervalSince($0)) } ?? 1 / framesPerSecond)
        lastFrame = now
        let bands = SpectrumAnalyzer.bands(samples: samples, sampleRate: sampleRate, count: 32)
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        field.step(bands: bands, level: min(1, peak * 1.4), dt: dt)
        mtkView.draw()
    }

    func trackChanged(_ track: Track?) {
        guard track != nil, settings.autoCycle else { return }
        var s = settings
        var g = SystemRandomNumberGenerator()
        var m = s.mode
        while m == s.mode && ParticleField.modes.count > 1 { m = Int.random(in: 0..<ParticleField.modes.count, using: &g) }
        s.mode = m
        settings = s
    }

    func key(_ chars: String, shift: Bool) -> Bool {
        var s = settings
        switch chars {
        case "m":
            s.mode += 1; settings = s
            showMessage?("Mode \(settings.mode + 1) of \(ParticleField.modes.count): \(field.mode.name)")
        case "p":
            s.palette += 1; settings = s
            showMessage?("Palette: \(field.palette.name)")
        case "c":
            s.autoCycle.toggle(); settings = s
            showMessage?(s.autoCycle ? "Auto-cycle on: a new mode for each song" : "Auto-cycle off")
        case "f":
            field.frozen.toggle()
            showMessage?(field.frozen ? "Frozen" : "Unfrozen")
        case "l":
            field.cameraLocked.toggle()
            showMessage?(field.cameraLocked ? "Camera locked" : "Camera unlocked")
        case "n":
            s.nebula.toggle(); settings = s
            showMessage?(s.nebula ? "Nebula on" : "Nebula off")
        case "a", "s":
            s.density += chars == "a" ? 1 : -1; settings = s
            showMessage?("Particles: \(field.maxParticles)")
        case "+", "=", "-":
            s.brightness += chars == "-" ? -1 : 1; settings = s
            showMessage?("Brightness \(settings.brightness) of 5")
        default:
            return false
        }
        return true
    }

    // MARK: MTKViewDelegate

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { render(in: view) }
    }

    private func render(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        let size = view.drawableSize
        let aspect = Float(size.width / max(1, size.height))
        let m = field.viewProjection(aspect: aspect)
        let pal = field.palette
        func col(_ i: Int) -> SIMD4<Float> { SIMD4(pal.nebulaColor(i), 1) }
        let nebula: Float = settings.nebula ? 0.35 + 0.9 * min(1, field.nebulaLevel * 2.5) : 0
        var u = ParticleUniforms(
            viewProj: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                       SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])),
            params: SIMD4(field.time, field.brightnessScale, Float(size.height) * 0.5 * 1.732, nebula),
            neb0: col(0), neb1: col(1), neb2: col(2))
        if nebula > 0 {
            enc.setRenderPipelineState(nebulaPipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<ParticleUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        var verts = field.vertices()
        if !verts.isEmpty, let buf = device.makeBuffer(bytes: &verts, length: MemoryLayout<ParticleVertex>.stride * verts.count) {
            enc.setRenderPipelineState(particlePipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<ParticleUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: verts.count)
        }
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}

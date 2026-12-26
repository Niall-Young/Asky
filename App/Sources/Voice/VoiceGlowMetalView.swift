import AppKit
import Metal
import SwiftUI

/// No timer or display link is retained when a voice surface leaves the view tree.
struct VoiceFrame<Content: View>: View {
    let controller: VoiceInputController
    @ViewBuilder let content: (VoiceEnvelopeSample, TimeInterval) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var visible = false

    var body: some View {
        TimelineView(.animation(minimumInterval: reduced ? 1.0 / 15.0 : 1.0 / 60.0,
                                paused: !visible || controller.phase != .recording)) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            content(controller.liveEnvelope, seconds)
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/// Integrate speed instead of multiplying wall time by instantaneous volume.
/// A loud syllable accelerates the moving light without jumping its phase.
@MainActor
final class VoiceGlowClock {
    private var last: TimeInterval?
    private var phase: Float = 0

    func advance(to time: TimeInterval, sample: VoiceEnvelopeSample) -> Float {
        let elapsed = Float(min(0.1, max(0, time - (last ?? time))))
        last = time
        phase += elapsed * (0.34 + 1.7 * sample.rms + 0.55 * sample.bands[3])
        return phase
    }
}

struct VoiceGlowSurface: View {
    @State private var clock = VoiceGlowClock()
    enum Mode { case screenBottom, inWindow }
    let controller: VoiceInputController
    let mode: Mode
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VoiceFrame(controller: controller) { sample, time in
            let color = BrandTheme.shared.color.color(for: scheme)
            let phase = reduced ? 0 : clock.advance(to: time, sample: sample)
            if !reduced, let pipeline = VoiceGlowMetalPipeline.shared.state {
                VoiceMetalSurface(pipeline: pipeline, uniforms: VoiceGlowUniforms(
                    time: phase, sample: sample, mode: mode, color: color
                ))
            } else {
                VoiceGlowFallback(sample: sample, color: color, phase: phase)
            }
        }
        .allowsHitTesting(false)
    }
}

struct VoiceGlowFallback: View {
    let sample: VoiceEnvelopeSample
    let color: Color

    var phase: Float = 0

    var body: some View {
        Canvas { context, size in
            func plume(_ x: Double, _ width: Double, _ height: Double, _ opacity: Double, _ tint: Color) {
                var layer = context
                layer.translateBy(x: x * size.width, y: size.height)
                layer.scaleBy(x: width * size.width, y: height * size.height)
                let gradient = Gradient(stops: [
                    .init(color: tint.opacity(opacity), location: 0),
                    .init(color: tint.opacity(opacity * 0.52), location: 0.36),
                    .init(color: tint.opacity(opacity * 0.09), location: 0.7),
                    .init(color: tint.opacity(0), location: 1)
                ])
                layer.fill(Path(CGRect(x: -1, y: -1, width: 2, height: 1)),
                           with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 1))
            }
            let volume = Double(sample.rms)
            plume(0.5, 0.5, 0.17 + 0.48 * volume, 0.38 + volume * 0.39, color)
            for i in 0..<5 {
                let energy = 0.48 * volume + 0.52 * Double(sample.bands[i])
                let progress = (Double(phase) * 0.34 + Double(i) * 0.37).truncatingRemainder(dividingBy: 1)
                let lift = 4 * progress * (1 - progress)
                plume(0.28 + 0.11 * Double(i), 0.16, 0.1 + energy * (0.58 + lift * 0.31),
                      0.08 + energy * 0.5, i.isMultiple(of: 2) ? color : .cyan)
            }
            plume(0.5, 0.39, 0.055 + 0.07 * volume, 0.28 + 0.34 * volume, .white)
        }
    }
}

struct VoiceGlowUniforms {
    var time: Float
    var rms: Float
    var high: Float
    var inWindow: Float
    var bands: SIMD4<Float>
    var brand: SIMD4<Float>

    init(time: Float, sample: VoiceEnvelopeSample, mode: VoiceGlowSurface.Mode, color: Color) {
        self.time = time
        rms = sample.rms
        high = sample.bands[4]
        inWindow = mode == .inWindow ? 1 : 0
        bands = sample.bands.lowHalf
        let rgb = color.resolve(in: EnvironmentValues())
        brand = SIMD4(rgb.red, rgb.green, rgb.blue, 1)
    }
}

@MainActor @Observable
final class VoiceGlowMetalPipeline {
    static let shared = VoiceGlowMetalPipeline()
    private(set) var state: MTLRenderPipelineState?
    let queue: MTLCommandQueue?

    private init() {
        let device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        guard let device, queue != nil else { return }
        device.makeLibrary(source: Self.source, options: nil) { library, _ in
            guard let library else { return }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "voiceVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "voiceFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            device.makeRenderPipelineState(descriptor: descriptor) { state, _ in
                Task { @MainActor in VoiceGlowMetalPipeline.shared.state = state }
            }
        }
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct VoiceUniforms {
        float time, rms, high, inWindow;
        float4 bands, brand;
    };
    struct Vertex { float4 pos [[position]]; float2 uv; };
    vertex Vertex voiceVertex(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        return {float4(p * 2.0 - 1.0, 0, 1), p};
    }
    float bell(float x) { return exp(-x*x); }
    float drift(float phase, float seed) {
        float2 p = (floor(phase) + float2(0,1)) * 0.1031 + seed;
        p = fract(p);
        p *= p + 33.33;
        p = fract(p * (p + p));
        return mix(p.x,p.y,smoothstep(0.0,1.0,fract(phase)));
    }
    fragment half4 voiceFragment(Vertex in [[stage_in]], constant VoiceUniforms& u [[buffer(0)]]) {
        float x = in.uv.x * 2.0 - 1.0, y = in.uv.y;
        float v = u.rms;
        float edge = (1.0 - smoothstep(0.69, 1.0, abs(x))) * (1.0 - smoothstep(0.72, 1.0, y));
        float core = bell(x * 1.9) * bell(y / (0.060 + 0.067*v));
        float base = bell(x * 1.55) * bell(y / (0.115 + 0.18*v));
        float light = base * (0.45 + 0.48*v) + core * 0.65;
        float3 tint = mix(u.brand.rgb, float3(0.45,0.60,1.0), 0.27);
        float3 radiance = tint * light;
        float bands[5] = {u.bands.x, u.bands.y, u.bands.z, u.bands.w, u.high};
        // Advect broad, overlapping shafts of light upwards. Every shaft is
        // rooted at the bottom edge, with no line or moving contour at its tip.
        for (int i=0; i<9; ++i) {
            float seed = float(i)*0.173 + 0.21;
            float energy = 0.42*v + 0.58*mix(bands[i/2], bands[(i+1)/2], 0.5);
            float flow = drift(u.time * (0.68 + seed*0.38) - y*2.1, seed);
            float center = (float(i)-4.0)*0.127;
            float spread = ((i%2 == 0) ? 0.094 : 0.045) + 0.072*y;
            float rise = 0.077 + energy * (0.34 + 0.35*flow);
            float shaft = bell((x-center)/spread) * bell(y/rise) * bell(center*1.48);
            float strength = shaft * (0.085 + energy*(0.62 + 0.53*flow));
            float3 hue = mix(float3(0.87,0.39,1.0), float3(0.11,0.88,1.0),
                             smoothstep(-0.54,0.54,center));
            float3 shaftColor = mix(tint, hue, 0.74);
            radiance += mix(shaftColor, float3(1), 0.19 * flow * energy) * strength;
            light += strength;
        }
        float3 hue = radiance / max(light, 0.0001);
        hue = mix(hue, float3(1), saturate(0.54*core + 0.12*base + 0.055*light));
        float alpha = (1.0 - exp(-light * 1.38)) * edge * (1.0 - 0.26*u.inWindow);
        return half4(half3(hue * alpha), half(alpha));
    }
    """

    func encode(_ uniforms: VoiceGlowUniforms, to texture: MTLTexture,
                using pipeline: MTLRenderPipelineState) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue?.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(pipeline)
        var current = uniforms
        encoder.setFragmentBytes(&current, length: MemoryLayout<VoiceGlowUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return buffer
    }
}

private struct VoiceMetalSurface: NSViewRepresentable {
    let pipeline: MTLRenderPipelineState
    let uniforms: VoiceGlowUniforms

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = CAMetalLayer()
        layer.device = pipeline.device
        layer.isOpaque = false
        layer.pixelFormat = .bgra8Unorm
        view.wantsLayer = true
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let window = view.window, window.isVisible, window.occlusionState.contains(.visible),
              view.bounds.width > 1, view.bounds.height > 1, let layer = view.layer as? CAMetalLayer else { return }
        let pixels = view.convertToBacking(view.bounds).size
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        guard let drawable = layer.nextDrawable(),
              let buffer = VoiceGlowMetalPipeline.shared.encode(uniforms, to: drawable.texture, using: pipeline)
        else { return }
        buffer.present(drawable)
        buffer.commit()
    }
}

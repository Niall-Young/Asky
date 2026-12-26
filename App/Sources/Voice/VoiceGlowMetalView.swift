import AppKit
import Metal
import SwiftUI

/// No timer or display link is retained when a voice surface leaves the view tree.
struct VoiceFrame<Content: View>: View {
    let controller: VoiceInputController
    @ViewBuilder let content: (VoiceEnvelopeSample, Float) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var visible = false

    var body: some View {
        TimelineView(.animation(minimumInterval: reduced ? 1.0 / 15.0 : 1.0 / 60.0,
                                paused: !visible || controller.phase != .recording)) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4096)
            content(controller.liveEnvelope, Float(seconds))
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

struct VoiceGlowSurface: View {
    enum Mode { case screenBottom, inWindow }
    let controller: VoiceInputController
    let mode: Mode
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VoiceFrame(controller: controller) { sample, time in
            let color = BrandTheme.shared.color.color(for: scheme)
            if !reduced, let pipeline = VoiceGlowMetalPipeline.shared.state {
                VoiceMetalSurface(pipeline: pipeline, uniforms: VoiceGlowUniforms(
                    time: time, sample: sample, mode: mode, color: color
                ))
            } else {
                VoiceGlowFallback(sample: sample, color: color)
            }
        }
        .allowsHitTesting(false)
    }
}

struct VoiceGlowFallback: View {
    let sample: VoiceEnvelopeSample
    let color: Color

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width, y: size.height)
            let center = CGPoint(x: 0.5, y: 1)
            context.scaleBy(x: 1, y: 1.8)
            let stops: [Color] = [color, color.opacity(0.4), color.opacity(0)]
            context.fill(Path(CGRect(origin: .zero, size: CGSize(width: 1, height: 1))),
                         with: .radialGradient(Gradient(colors: stops),
                                               center: CGPoint(x: center.x, y: center.y / 1.8),
                                               startRadius: 0, endRadius: 0.49))
        }
        .opacity(0.25 + Double(sample.rms) * 0.7)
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
    float noise(float v) {
        float2 i = floor(v) + float2(0,1);
        float2 r = fract(sin(i*73.57)*1307.71);
        return mix(r.x,r.y,smoothstep(0.0,1.0,fract(v))) - 0.5;
    }
    fragment half4 voiceFragment(Vertex in [[stage_in]], constant VoiceUniforms& u [[buffer(0)]]) {
        float x = in.uv.x * 2.0 - 1.0, y = in.uv.y;
        float t = u.time, v = u.rms;
        float focus = bell(x * (1.65 - 0.35*u.inWindow)) * (1.0 - smoothstep(0.68,1.0,abs(x)));
        float energy = 0.06 + 0.017*sin(2.5*t) + 0.48*v + 0.17*u.bands.x;
        float left = bell((x+0.36)*4.0)*u.bands.y;
        float right = bell((x-0.36)*4.0)*u.bands.w;
        float envelope = focus * (energy + 0.28*(left+right));
        float haze = focus * exp(-y/(0.085 + envelope*0.34));
        float rim = focus * exp(-y*72.0);
        float light = haze*(0.38 + v*0.6) + rim*0.85;
        float shimmer = u.high*(noise(44*x-8*t)+0.4*noise(92*x+11*t));
        for (int i=0; i<3; ++i) {
            float phase = i*2.094 + t*(1.8+0.52*i);
            float wave = 0.36 + 0.21*sin(x*8.0 + phase) + 0.1*cos(15*x - phase*1.26);
            wave += 0.12*noise(x*9.0+t*2.0+i) + 0.06*shimmer;
            float distance = y - envelope * wave;
            light += focus * (0.11 + 0.48*v) * (bell(distance/0.014)*0.7 + bell(distance/0.085));
        }
        float3 cyan = float3(0.22,0.90,1.0);
        float3 violet = float3(0.80,0.36,1.0);
        float3 fringe = mix(cyan,violet,0.5+0.5*sin(6*x+0.9*t));
        float3 hue = mix(u.brand.rgb, fringe, 0.46 + 0.13*sin(4*x-t));
        hue = mix(hue,float3(1),saturate(0.34*rim+0.16*light+0.15*u.bands.z));
        float alpha = saturate(light) * (1.0-smoothstep(0.68,1.0,y)) * (1.0-0.23*u.inWindow);
        return half4(half3(hue*alpha),half(alpha));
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

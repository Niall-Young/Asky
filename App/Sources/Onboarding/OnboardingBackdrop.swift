#if DEBUG
import MetalKit
import SwiftUI

/// The same surface spans the full window throughout the tour. Only the
/// welcome page runs a clock. The other steps redraw on a page or theme change.
struct OnboardingBackdrop: View, Animatable {
    nonisolated var position: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var renderer: OnboardingMetal?

    nonisolated var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        SolidWindowPalette.onboardingCanvas(scheme)
            .overlay {
                if let renderer {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || position >= 1)) { frame in
                        let elapsed = reduceMotion || position >= 1 ? 0 : frame.date.timeIntervalSince(start)
                        OnboardingMetalView(renderer: renderer, parameters: SIMD4(
                            Float(elapsed), scheme == .dark ? 1 : 0, Float(max(0, 1 - position)), Float(position)
                        ))
                    }
                }
            }
            .task { renderer = await OnboardingMetal.shared.value }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct OnboardingMetalView: NSViewRepresentable {
    let renderer: OnboardingMetal
    let parameters: SIMD4<Float>

    func makeNSView(context: Context) -> Surface {
        let view = Surface(frame: .zero, device: renderer.pipeline.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm
        view.renderer = renderer
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        guard view.parameters != parameters else { return }
        view.parameters = parameters
        view.needsDisplay = true
    }

    final class Surface: MTKView {
        var renderer: OnboardingMetal?
        var parameters = SIMD4<Float>.zero

        override func hitTest(_ point: CGPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  let command = renderer?.encode(pass: pass, parameters: parameters) else { return }
            command.present(drawable)
            command.commit()
        }
    }
}

/// As with the agent identity cards, compile MSL at runtime so the optional
/// offline Metal toolchain is not required for a local build.
struct OnboardingMetal: Sendable {
    static let shared = Task.detached(priority: .userInitiated) { try? OnboardingMetal() }

    let pipeline: MTLRenderPipelineState
    private let queue: MTLCommandQueue

    init?() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertexMain")
        descriptor.fragmentFunction = library.makeFunction(name: "fragmentMain")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        self.queue = queue
    }

    func encode(pass: MTLRenderPassDescriptor, parameters: SIMD4<Float>) -> MTLCommandBuffer? {
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = parameters
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return command
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Raster {
        float4 position [[position]];
        float2 uv;
    };

    vertex Raster vertexMain(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        return {float4(p * float2(2,-2) + float2(-1,1), 0, 1), p};
    }

    float bell(float d, float width) {
        float x = d / width;
        return exp2(-x*x);
    }

    // Reflect a pearl edge over the coloured face rather than subtracting
    // complementary colours from white. All stops stay in the blue-violet arc.
    float3 silk(float3 under, float3 tint, float d, float width, float strength, float dark) {
        float u = d / width;
        float face = smoothstep(-0.045, 0.04, u) * bell(u - 0.15, 0.62);
        float sheen = 0.68*bell(u, 0.022) + 0.19*bell(u - 0.09, 0.062) + 0.29*bell(u - 0.55, 0.20);
        float3 pearl = mix(float3(1.), mix(tint, float3(0.75,0.96,1.), 0.56), dark);
        float3 sheet = mix(under, tint, strength*(0.18*bell(u,1.2) + 0.78*face));
        return mix(sheet, pearl, saturate(sheen * strength));
    }

    fragment half4 fragmentMain(Raster in [[stage_in]], constant float4 &params [[buffer(0)]]) {
        float t = params.x * 0.38;
        float dark = params.y, hero = params.z;
        float x = in.uv.x - 0.5, y = in.uv.y;
        float3 base = mix(mix(float3(249,250,255), float3(244,246,253), y), float3(11,13,20), dark)/255.;
        float3 ice = mix(float3(0.37,0.81,1.), float3(0.13,0.73,0.96), dark);
        float3 blue = mix(float3(0.41,0.57,1.), float3(0.15,0.34,0.94), dark);
        float3 iris = mix(float3(0.67,0.50,1.), float3(0.52,0.30,0.98), dark);
        float3 spectrum = mix(mix(ice,blue,smoothstep(-0.43,0.03,x)),iris,smoothstep(-0.08,0.4,x));

        // A slow twist opens two opposing fans around the mark. Keep the
        // lower edge of the light above the title, even at maximum travel.
        float v = y - 0.34;
        float a = v - 0.117*sin(7.6*x + 0.73*sin(t) + 0.34*cos(9.*x+t)) + 0.16*x + 0.042*cos(t+6.*x);
        float b = -v + 0.118*sin(6.*x + 2.3 + 0.65*cos(t) + 0.34*sin(8.*x-t)) - 0.06*x + 0.04*sin(8.*x-t);
        float fan = 0.126 + 0.085*cos(7.*x + t);
        float3 ribbon = mix(base, spectrum, 0.17*bell(v,0.19));
        ribbon = silk(ribbon, spectrum, a, fan, 0.68, dark);
        ribbon = silk(ribbon, mix(blue,ice,0.35+0.32*sin(6.*x+t)), b, 0.18, 0.47, dark);
        ribbon = silk(ribbon, mix(iris,spectrum,0.67), a+0.62*fan, 0.09, 0.33, dark);
        float envelope = (1.-smoothstep(0.10,0.25,abs(v))) * (0.52 + 0.48*smoothstep(0.02,0.38,abs(x)));
        ribbon = mix(base,ribbon,envelope*mix(0.79,0.70,dark));

        // Later steps are static. The wide, softer reflection passes through
        // the card centres, with a lower crest under the login-item switch.
        float phase = params.w * 1.15;
        float h = y - 0.50 - 0.12*bell(params.w-1.,0.5) - 0.102*sin(6.5*x+phase) + 0.08*x;
        float k = y - 0.52 + 0.14*sin(5.*x - phase) - 0.08*x;
        float3 quiet = mix(base, spectrum, (0.26*bell(h,0.19)+0.14*bell(k,0.12)) * mix(1.,0.55,dark));
        quiet = silk(quiet, spectrum, h, 0.19, 0.12, dark);
        float extent = (1.-smoothstep(0.27,0.61,abs(x))) * smoothstep(0.21,0.44,y);
        quiet = mix(base,quiet,extent*(1.-smoothstep(0.68,0.94,y)));
        float grain = fract(52.982 * fract(dot(in.position.xy,float2(0.06711056,0.00583715)))) - 0.5;
        return half4(half3(saturate(mix(quiet, ribbon, hero) + grain*0.009)),1);
    }
    """
}
#endif

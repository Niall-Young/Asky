#if DEBUG
import MetalKit
import SwiftUI

/// The same surface spans the full window throughout the tour. The
/// timeline drives the on-demand MTKView even while the page is stationary.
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
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { frame in
                        let elapsed = reduceMotion ? 0 : frame.date.timeIntervalSince(start)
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

    // Reflect a broad softbox across a curved sheet. The bright lip borders
    // a shadow on the white canvas and catches the light on the dark canvas.
    float fold(float under, float d, float slope, float width, float strength, float dark) {
        float u = d / width;
        float fresnel = 0.72 + 0.28 * bell(slope, 0.74);
        float face = smoothstep(-0.045, 0.045, u) * bell(u - 0.05, 0.77);
        float rim = bell(u, 0.016) + 0.28 * bell(u, 0.073);
        float ridge = bell(u - 0.12, 0.055) + 0.68 * bell(u - 0.56, 0.24);
        float caustic = bell(u + 0.18, 0.22) * fresnel;
        float body = 0.22 * bell(u, 1.38) + 0.85 * face;
        float light = body + 0.47 * caustic - 0.48 * ridge - rim;
        float night = 0.53 * body + 0.32 * caustic + 0.26 * ridge + 0.60 * rim;
        float cover = strength * bell(u, 0.94);
        return saturate(under * (1. - cover) + strength * fresnel * mix(light, night, dark));
    }

    fragment half4 fragmentMain(Raster in [[stage_in]], constant float4 &params [[buffer(0)]]) {
        float t = params.x * 0.34, dark = params.y, hero = params.z;
        float phase = params.w * 1.16;
        float x = in.uv.x - 0.5, y = in.uv.y;
        // The shortcut page has a lower card. Keep one continuous clock and
        // interpolate only the centre and shape of the sheet during a slide.
        float shortcut = bell(params.w - 1., 0.43);
        float centre = mix(0.503 + 0.174 * shortcut, 0.33, hero);
        float2 p = float2(1.385 * x, y - centre);
        float2 q = p;
        q.x += 0.09 * sin(5.2*p.y + 2.1*p.x + t) + 0.065 * sin(3.1*p.x - 6.*p.y - 1.3*t);
        q.y += 0.064 * sin(4.4*q.x + 1.2*t + 1.3*p.y + phase) + 0.050 * cos(7.*p.y - 2.6*p.x + t);
        float tilt = sin(0.72*t + 4.*q.x + phase);
        float d = q.y - 0.079*cos(6.2*q.x - t + 0.7 + phase) + 0.12*q.x;
        // Sweep the leading fold through both sides of the card, even
        // where the login row leaves only 54 pt of glass to illuminate.
        float spread = mix(0.105, 0.033, shortcut);
        d = mix(p.y + spread * sin(6.3 * (d - p.y)), d, hero);
        float e = 0.137*sin(3.8*q.x + 0.77*t + 0.8 - phase) - q.y - 0.16*q.x;
        float sheen = fold(0., d + 0.10 + 0.092*sin(3.1*p.x-t), sin(5.*p.x+t), 0.10, 0.76, dark);
        sheen = fold(sheen, e, cos(5.*q.x - 0.6*t), 0.14, 0.95, dark);
        sheen = fold(sheen, d, tilt, 0.123 + 0.063*tilt, 1., dark);

        float sides = 1. - smoothstep(mix(0.434, 0.31, hero), 0.487, abs(x));
        float title = 1. - smoothstep(0.10, 0.26, abs(p.y));
        float cards = smoothstep(0.24, 0.41, y) * (1. - smoothstep(0.73, 0.93, y));
        float mask = sides * mix(cards, title, hero);
        float base = mix(255., 14., dark);
        float range = mix(mix(-46., -68., hero), mix(66., 120., hero), dark);
        float grain = fract(52.982 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
        float L = (base + mask * (range * sheen + grain)) / 255.;
        return half4(half3(L), 1);
    }
    """
}
#endif

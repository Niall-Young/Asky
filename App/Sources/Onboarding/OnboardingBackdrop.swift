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

private struct OnboardingMetalView: NSViewRepresentable {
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

    // A stripe of reflected light through a curved sheet. The narrow rim
    // disperses more than the broad reflection on the face.
    float3 fold(float d, float slope, float phase) {
        float k = 0.5 + 0.5*sin(phase + 2.5*slope + 3.*d);
        float3 tint = mix(float3(0.84,0.75,0.98), float3(1,0.48,0.17), k);
        float face = bell(d - 0.01, 0.098) * smoothstep(-0.001, 0.002, d);
        float rim = bell(d, 0.0015)*1.7 + 0.38*bell(d, 0.008);
        float ridge = bell(d-0.011,0.003) + 0.44*bell(d-0.059,0.03);
        float caustic = bell(d + 0.012,0.02) * bell(slope,0.55);
        float fresnel = 0.4 + 0.6 * bell(slope,0.82);
        float3 reflection = (face * (1.0 + 0.085*sin(380.*d+phase*3.)) + ridge) * mix(float3(0.92),tint,0.78)
                          + rim*tint + caustic*tint;
        return reflection * fresnel;
    }

    fragment half4 fragmentMain(Raster in [[stage_in]], constant float4 &params [[buffer(0)]]) {
        float t = params.x * 0.48 + 0.35;
        float dark = params.y;
        float hero = params.z;
        float2 uv = in.uv;
        float2 p = (uv - float2(0.5,mix(0.49,0.32,hero))) * float2(1.385,1);
        float x = p.x, y = p.y;
        float2 q = p;
        q.x += 0.11*sin(5.2*y + 2.1*x + t) + 0.075*sin(3.1*x - 6.0*y - 1.3*t);
        q.y += 0.095*sin(q.x*4.4 + 1.2*t + 1.3*y) + 0.095*cos(7.0*y - 2.6*x + t);
        float tilt = sin(t*0.72 + 4.0*q.x);
        float d = q.y - 0.08*cos(q.x*6.2 - t + 0.7) + q.x*0.18;
        float e = 0.15*sin(3.8*q.x + t*0.77 + 0.8) - q.y - 0.14*q.x;
        float3 sheen = fold(d, tilt, t*0.56 + 0.85);
        sheen += 0.72 * fold(e, cos(5.*q.x-0.6*t), 1.42-t*0.45);
        sheen += 0.48 * fold(d + 0.083 + 0.082*sin(3.1*x-t),sin(5.*x+t),t-0.67);
        float3 metal = 1.-exp(-sheen * 1.4);
        float center = smoothstep(0.04,0.43,abs(x));
        float mask = (1.-smoothstep(0.085,0.32,abs(y))) * (0.15 + 0.85 * center) * smoothstep(0.02,0.19,uv.y);
        float3 base = mix(float3(0.963,0.959,0.954),float3(0.057,0.057,0.057),dark);
        float3 body = mix(1.-metal.bgr*float3(0.46,0.52,0.58), metal, dark);
        // Keep a soft, stable reflection beneath translucent controls. Blending
        // the two fields avoids winding the animation clock back during a slide.
        float side = smoothstep(0.03,0.66,abs(x));
        float h = p.y + 0.14*sin(4.6*x + params.w*1.2) + x*0.08;
        float3 light = mix(float3(1.0,0.57,0.29),float3(0.81,0.74,0.93),smoothstep(-0.4,0.4,x));
        float3 glint = (0.21*bell(h,0.14) + 0.12*bell(h+0.12,0.077)) * light;
        float3 quiet = base + mix(glint - 0.235*bell(h+0.025,0.18), glint, dark) * (0.34+0.66*side);
        float3 color = mix(quiet, mix(base, body, mask), hero);
        float grain = fract(52.982 * fract(dot(in.position.xy,float2(0.06711056,0.00583715)))) - 0.5;
        return half4(half3(saturate(color + grain*(0.022+mask*0.076*hero))),1);
    }
    """
}
#endif

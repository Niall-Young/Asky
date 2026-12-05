import AppKit
import Metal
import SwiftUI

/// Native Metal GPU surface for the Soul, Memory & Topic identity cards.
/// Compiles the MSL fragment shader via `MTLDevice.makeLibrary(source:)` at runtime so
/// builds never require Xcode's optional offline MetalToolchain component, and renders
/// on demand (0 idle frames at rest; silky 60/120fps fluid aurora + luminous halo on hover).
struct AgentCardMetalSurface: NSViewRepresentable {
    let time: Float
    let hoverIntensity: Float
    let pointer: CGPoint
    let variant: Float

    func makeNSView(context: Context) -> AgentCardMetalNSView {
        AgentCardMetalNSView()
    }

    func updateNSView(_ nsView: AgentCardMetalNSView, context: Context) {
        nsView.update(
            time: time,
            hoverIntensity: hoverIntensity,
            pointer: pointer,
            variant: variant
        )
    }
}

private struct AgentCardUniforms: Equatable {
    var size: SIMD2<Float>
    var pointer: SIMD2<Float>
    var time: Float
    var hoverIntensity: Float
    var variant: Float
    var padding: Float = 0
}

@MainActor
final class AgentCardMetalPipeline {
    static let shared = AgentCardMetalPipeline()
    static let didBecomeReadyNotification = Notification.Name("AskyAgentCardMetalPipelineReady")

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    private(set) var pipelineState: MTLRenderPipelineState?
    private var startedCompilation = false

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            self.device = nil
            self.commandQueue = nil
            self.pipelineState = nil
            return
        }
        self.device = device
        self.commandQueue = queue
        startAsyncCompilation()
    }

    static func warmUp() {
        _ = shared
    }

    private func startAsyncCompilation() {
        guard !startedCompilation, let device else { return }
        startedCompilation = true
        let source = Self.shaderSource
        device.makeLibrary(source: source, options: nil) { library, _ in
            guard let library,
                  let vertexFn = library.makeFunction(name: "agentCardVertex"),
                  let fragmentFn = library.makeFunction(name: "agentCardFragment") else {
                return
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFn
            descriptor.fragmentFunction = fragmentFn
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            device.makeRenderPipelineState(descriptor: descriptor) { state, _ in
                guard let state else { return }
                Task { @MainActor in
                    let shared = AgentCardMetalPipeline.shared
                    shared.pipelineState = state
                    NotificationCenter.default.post(name: Self.didBecomeReadyNotification, object: nil)
                }
            }
        }
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 size;
        float2 pointer;
        float time;
        float hoverIntensity;
        float variant;
        float padding;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut agentCardVertex(uint vertexID [[vertex_id]]) {
        const float2 positions[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        VertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        // Flip Y so uv.y == 0 is top edge, matching SwiftUI coordinates.
        out.uv = float2((positions[vertexID].x + 1.0) * 0.5, 1.0 - (positions[vertexID].y + 1.0) * 0.5);
        return out;
    }

    inline float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    inline float valueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

        float a = hash21(i);
        float b = hash21(i + float2(1.0, 0.0));
        float c = hash21(i + float2(0.0, 1.0));
        float d = hash21(i + float2(1.0, 1.0));

        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    inline float fbm(float2 p) {
        const float2x2 rot = float2x2(0.80, -0.60, 0.60, 0.80);
        float value = 0.0;
        float amp = 0.52;
        for (int i = 0; i < 3; i++) {
            value += amp * valueNoise(p);
            p = rot * p * 2.02 + float2(17.1, 31.7);
            amp *= 0.5;
        }
        return value;
    }

    fragment half4 agentCardFragment(VertexOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float2 safeSize = max(u.size, float2(1.0));
        float2 uv = in.uv;
        float aspect = safeSize.x / safeSize.y;
        float2 p = (uv - 0.5) * float2(aspect, 1.0);

        int variantIndex = int(round(u.variant));

        // 1. Rest state: deep, quiet velvet-satin card with NO floating glow blobs.
        float3 deepBase;
        float3 midBase;
        float3 edgeTone;
        if (variantIndex == 2) {
            // Royal amethyst / velvet purple for Topic Memory
            deepBase = float3(0.215, 0.092, 0.385);
            midBase  = float3(0.355, 0.165, 0.595);
            edgeTone = float3(0.148, 0.060, 0.282);
        } else if (variantIndex == 1) {
            // Cobalt / sapphire blue for Memory
            deepBase = float3(0.088, 0.158, 0.410);
            midBase  = float3(0.158, 0.264, 0.610);
            edgeTone = float3(0.064, 0.114, 0.308);
        } else {
            // Crimson / ruby red for Persona
            deepBase = float3(0.320, 0.054, 0.104);
            midBase  = float3(0.490, 0.090, 0.160);
            edgeTone = float3(0.228, 0.034, 0.072);
        }

        float diag = smoothstep(0.0, 1.0, uv.x * 0.52 + (1.0 - uv.y) * 0.48);
        float3 col = mix(deepBase, midBase, diag);

        float vignette = smoothstep(0.36, 1.16, length((uv - float2(0.38, 0.32)) * float2(1.05, 1.15)));
        col = mix(col, edgeTone, vignette * 0.42);

        // 2. Hover state: domain-warped fluid aurora + luminous internal halo + pointer sheen.
        float h = clamp(u.hoverIntensity, 0.0, 1.0);
        if (h > 0.001) {
            float t = u.time * 0.52;

            float2 q = float2(
                fbm(p * 1.55 + float2(t * 0.36, -t * 0.24)),
                fbm(p * 1.55 + float2(-t * 0.29 + 3.4, t * 0.31 + 1.8))
            );
            float2 r = float2(
                fbm(p * 2.05 + 1.35 * q + float2(t * 0.21, t * 0.33)),
                fbm(p * 2.05 + 1.35 * q + float2(-t * 0.25 + 5.2, -t * 0.18 + 2.6))
            );
            float flow = fbm(p * 1.85 + 1.25 * r);
            float counterFlow = fbm(p * 2.25 - 1.10 * q + float2(-t * 0.26, t * 0.21));

            float ribbon1 = smoothstep(0.28, 0.84, flow);
            float ribbon2 = smoothstep(0.38, 0.88, counterFlow);

            float2 driftCenter = float2(0.26 * sin(t * 0.72), 0.14 * cos(t * 0.58));
            float auraBloom = exp(-dot(p - driftCenter, p - driftCenter) * 2.1);

            float2 ptrP = (clamp(u.pointer, 0.0, 1.0) - 0.5) * float2(aspect, 1.0);
            float dPtr = length(p - ptrP);
            float pointerHalo = exp(-dPtr * dPtr * 2.7);

            float3 auroraPrimary;
            float3 auroraCrest;
            float3 haloTint;
            if (variantIndex == 2) {
                auroraPrimary = float3(0.64, 0.32, 1.00);
                auroraCrest   = float3(0.86, 0.60, 1.00);
                haloTint      = float3(0.92, 0.78, 1.00);
            } else if (variantIndex == 1) {
                auroraPrimary = float3(0.26, 0.56, 1.00);
                auroraCrest   = float3(0.58, 0.85, 1.00);
                haloTint      = float3(0.76, 0.90, 1.00);
            } else {
                auroraPrimary = float3(0.96, 0.22, 0.34);
                auroraCrest   = float3(1.00, 0.58, 0.45);
                haloTint      = float3(1.00, 0.76, 0.64);
            }

            float3 glow = auroraPrimary * (ribbon1 * 0.52 + auraBloom * 0.26)
                        + auroraCrest   * (ribbon2 * ribbon1 * 0.48)
                        + haloTint      * (pointerHalo * (0.30 + 0.22 * ribbon1));

            // Delicate luminous inner rim halo that wakes up on hover.
            float edgeDist = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
            float rimGlow = exp(-edgeDist * 16.0) * (0.14 + 0.48 * pointerHalo + 0.26 * ribbon1);
            glow += haloTint * rimGlow * 0.44;

            // Soft filmic blend keeps highlights silky and luminous without clipping.
            col = col + glow * h * (1.0 - col * 0.34);
        }

        // 3. Ultra-fine photographic micro-grain eliminates banding and adds tactile depth.
        float grain = hash21(floor(in.position.xy) + float2(0.37, 0.71)) - 0.5;
        col += grain * (0.020 + 0.012 * h);

        return half4(half3(clamp(col, 0.0, 1.0)), half(1.0));
    }
    """
}

@MainActor
final class AgentCardMetalNSView: NSView {
    private let metalLayer = CAMetalLayer()
    private var uniforms = AgentCardUniforms(
        size: SIMD2<Float>(280, 176),
        pointer: SIMD2<Float>(0.72, 0.56),
        time: 0,
        hoverIntensity: 0,
        variant: 0
    )
    private var lastDrawableSize: CGSize = .zero
    private var lastRenderedUniforms: AgentCardUniforms?
    private var lastRenderedDrawableSize: CGSize = .zero
    private var hasRenderedWithPipeline = false
    nonisolated(unsafe) private var readyObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        metalLayer.device = AgentCardMetalPipeline.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.allowsNextDrawableTimeout = false
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        layer = metalLayer
        if AgentCardMetalPipeline.shared.pipelineState == nil {
            readyObserver = NotificationCenter.default.addObserver(
                forName: AgentCardMetalPipeline.didBecomeReadyNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.renderIfReady(force: true)
                    if let observer = self?.readyObserver {
                        NotificationCenter.default.removeObserver(observer)
                        self?.readyObserver = nil
                    }
                }
            }
        }
    }

    deinit {
        if let readyObserver {
            NotificationCenter.default.removeObserver(readyObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        if let scale = window?.backingScaleFactor {
            metalLayer.contentsScale = scale
        }
        renderIfReady(force: !hasRenderedWithPipeline)
    }

    override func layout() {
        super.layout()
        renderIfReady(force: false)
    }

    func update(time: Float, hoverIntensity: Float, pointer: CGPoint, variant: Float) {
        uniforms.time = time
        uniforms.hoverIntensity = hoverIntensity
        uniforms.pointer = SIMD2<Float>(Float(pointer.x), Float(pointer.y))
        uniforms.variant = variant
        renderIfReady(force: false)
    }

    private func renderIfReady(force: Bool) {
        let boundsSize = bounds.size
        guard boundsSize.width > 1, boundsSize.height > 1 else { return }
        let scale = window?.backingScaleFactor ?? metalLayer.contentsScale
        metalLayer.contentsScale = scale
        let pixelSize = CGSize(width: round(boundsSize.width * scale), height: round(boundsSize.height * scale))
        uniforms.size = SIMD2<Float>(Float(boundsSize.width), Float(boundsSize.height))

        if !force,
           hasRenderedWithPipeline,
           lastRenderedDrawableSize == pixelSize,
           lastRenderedUniforms == uniforms {
            return
        }

        if lastDrawableSize != pixelSize {
            metalLayer.drawableSize = pixelSize
            lastDrawableSize = pixelSize
        }

        guard let pipeline = AgentCardMetalPipeline.shared.pipelineState,
              let queue = AgentCardMetalPipeline.shared.commandQueue,
              let drawable = metalLayer.nextDrawable(),
              let commandBuffer = queue.makeCommandBuffer() else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        var current = uniforms
        encoder.setFragmentBytes(&current, length: MemoryLayout<AgentCardUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()

        lastRenderedUniforms = current
        lastRenderedDrawableSize = pixelSize
        hasRenderedWithPipeline = true
    }
}

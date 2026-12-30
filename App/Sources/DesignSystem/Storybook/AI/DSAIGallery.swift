#if DEBUG
import SwiftUI

struct DSAIGallery: View {
    let appearance: DSStorybook.Appearance
    let metrics: Bool
    @State private var state = DSAIPreviewState(.window)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            HStack(spacing: DSSpacing.sm) {
                DSSegmentedControl(selection: Binding(get: { state.scene }, set: { state = DSAIPreviewState($0) }),
                                   options: DSAIScene.allCases.map { ($0, $0.rawValue) })
                Spacer()
                if state.scene == .cards || state.scene == .window {
                    DSButton(title: state.scene == .cards ? (state.alternate ? "审批与结果" : "文件与表单")
                             : (state.alternate ? "欢迎" : "对话")) { state = DSAIPreviewState(state.scene, alternate: !state.alternate) }
                }
                DSButton(title: state.playing ? "暂停" : state.streaming ? "继续" : "回放") {
                    state.toggleReplay()
                }
                DSButton(title: "单步") {
                    state.playing = false
                    if !state.streaming { state.progress = 0 }
                    state.advance()
                }
                DSButton(title: "重置") { state = DSAIPreviewState(state.scene) }
            }
            .padding(.horizontal, DSSpacing.xl).frame(height: DSAISizing.sceneBar)
            GeometryReader { proxy in
                let width = max(proxy.size.width, DSAISizing.pane * (appearance == .split ? 2 : 1))
                AskyScrollView {
                    AskyScrollView(.horizontal) {
                        DSAIPanes(state: state, appearance: appearance, metrics: metrics)
                            .frame(width: width, height: max(proxy.size.height, DSAISizing.height + DSSpacing.xxl * 2))
                    }
                    .frame(height: max(proxy.size.height, DSAISizing.height + DSSpacing.xxl * 2))
                }
            }
        }
        .task(id: state.playing) { [state] in
            while state.playing && !Task.isCancelled {
                do { try await Task.sleep(for: DSAIMotion.replayStep) } catch { return }
                if reduceMotion { state.finishReplay(); return }
                state.advance()
            }
        }
    }
}

struct DSAIPanes: View {
    let state: DSAIPreviewState
    var appearance = DSStorybook.Appearance.split
    var metrics = false
    @Environment(\.dsGlassOverride) private var glass

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            if appearance != .dark { pane(.light) }
            if appearance != .light { pane(.dark) }
        }
    }

    private func pane(_ scheme: ColorScheme) -> some View {
        DSAINativePane(state: state, scheme: scheme, glass: glass, metrics: metrics)
            .id(ObjectIdentifier(state))
            .frame(width: DSAISizing.width, height: DSAISizing.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DSColor.Background.grouped)
            .environment(\.colorScheme, scheme)
    }
}

/// AppKit text, materials and SwiftUI colors must all resolve against the
/// same appearance. Keep the hosting view alive across replay frames.
private struct DSAINativePane: NSViewRepresentable {
    let state: DSAIPreviewState
    let scheme: ColorScheme
    let glass: Bool?
    let metrics: Bool

    private var root: some View {
        AgentView(model: scheme == .dark ? state.dark : state.light)
            .environment(\.colorScheme, scheme)
            .environment(\.dsGlassOverride, glass)
            .environment(\.dsShowMetrics, metrics)
    }

    func makeNSView(context: Context) -> NSView {
        let host = NSHostingView(rootView: AnyView(root))
        let surface = AgentWindowController.makeSurface(host, size: NSSize(width: DSAISizing.width, height: DSAISizing.height))
        surface.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        return surface
    }

    func updateNSView(_ surface: NSView, context: Context) {
        let host = (surface as? FrostedSurfaceContainerView)?.hostedContent as? NSHostingView<AnyView>
        host?.rootView = AnyView(root)
    }
}
#endif

import AppKit
import SwiftUI
import ToolService

/// Formats concise user-visible Room restore summaries and presents a non-activating floating HUD toast.
@MainActor
final class WindowRoomHUD {
    static let shared = WindowRoomHUD()

    private let panel = SurfacePanel()
    private var dismissTask: Task<Void, Never>?

    private init() {
        panel.ignoresMouseEvents = true
    }

    static func summaryMessage(for report: WindowRoomRestoreReport) -> String {
        if report.results.isEmpty {
            return String(format: NSLocalizedString("场景「%@」暂无窗口条目", comment: ""), report.roomName)
        }

        var parts: [String] = []
        if report.placedCount > 0 {
            parts.append(String(format: NSLocalizedString("已归位 %d 个窗口", comment: ""), report.placedCount))
        }
        if report.launchedCount > 0 {
            parts.append(String(format: NSLocalizedString("启动 %d 个应用", comment: ""), report.launchedCount))
        }
        if report.primaryFallbackCount > 0 {
            parts.append(String(format: NSLocalizedString("%d 个回退主屏", comment: ""), report.primaryFallbackCount))
        }
        if report.degradedCount > 0 {
            parts.append(String(format: NSLocalizedString("%d 个仅移动位置", comment: ""), report.degradedCount))
        }
        if report.skippedFullScreenCount > 0 {
            parts.append(String(format: NSLocalizedString("跳过 %d 个全屏", comment: ""), report.skippedFullScreenCount))
        }
        if report.skippedNotRunningCount > 0 {
            parts.append(String(format: NSLocalizedString("跳过 %d 个未运行", comment: ""), report.skippedNotRunningCount))
        }
        if report.skippedUnavailableCount > 0 {
            parts.append(String(format: NSLocalizedString("%d 个未就绪", comment: ""), report.skippedUnavailableCount))
        }
        if report.hiddenOtherAppCount > 0 {
            parts.append(String(format: NSLocalizedString("隐藏 %d 个其他应用", comment: ""), report.hiddenOtherAppCount))
        }

        let detail = parts.isEmpty
            ? NSLocalizedString("没有可调整的窗口", comment: "")
            : parts.joined(separator: "，")
        return String(format: NSLocalizedString("已恢复「%@」：%@", comment: ""), report.roomName, detail)
    }

    func show(_ message: String, kind: StatusToastKind = .success, duration: Duration = .seconds(3.2)) {
        dismissTask?.cancel()
        dismissTask = nil

        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            panel.remove()
            return
        }

        let view = ClipboardStatusToast(message: trimmed, kind: kind, lineLimit: 2)
        let size = SurfacePanel.fittingSize(of: view, maxWidth: 460)
        panel.setSurface(view, size: size, cornerRadius: ClipboardStatusToast.cornerRadius, glass: false)

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if let screen {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.minY + 48
            )
            panel.setFrameOrigin(origin)
        }
        panel.orderFrontRegardless()

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.panel.remove()
            self?.dismissTask = nil
        }
    }

    func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        panel.remove()
    }
}

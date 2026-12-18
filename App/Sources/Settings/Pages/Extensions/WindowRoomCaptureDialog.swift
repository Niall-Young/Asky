import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Modal dialog that snapshots currently visible desktop windows and saves selected ones as a new Room.
struct WindowRoomCaptureDialog: View {
    @Bindable var app: AppModel
    let onSave: (WindowRoom) -> Void
    let close: () -> Void

    @State private var name = ""
    @State private var candidates: [WindowRoomCapturedWindow] = []
    @State private var selectedIDs: Set<String> = []
    @State private var autoLaunchMissingApps = true
    @State private var hideOtherWindows = false
    @State private var needsAccessibility = false
    @State private var captureError: String?
    @Environment(\.colorScheme) private var scheme

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !needsAccessibility && !trimmedName.isEmpty && !selectedIDs.isEmpty
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString("从当前窗口新建场景", comment: ""),
            width: 560,
            primaryTitle: NSLocalizedString("保存场景", comment: ""),
            primaryDisabled: !canSave,
            primaryAction: saveRoom,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if needsAccessibility {
                    SettingsDialogCard {
                        SettingsCardRow {
                            HStack(spacing: SettingsMetrics.rowSpacing) {
                                Text(NSLocalizedString("需要辅助功能权限", comment: ""))
                                Spacer(minLength: 12)
                                SettingsButton(NSLocalizedString("去授权", comment: ""), isProminent: true) {
                                    PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                                }
                            }
                        }
                    }
                } else {
                    SettingsDialogCard {
                        SettingsCardRow {
                            SettingsTextField(
                                NSLocalizedString("场景名称", comment: ""),
                                text: $name,
                                prompt: Text(NSLocalizedString("例如：Coding、写作", comment: ""))
                            )
                        }
                        SettingsCardDivider()
                        SettingsCardRow {
                            Toggle(NSLocalizedString("恢复时自动启动未运行的应用", comment: ""), isOn: $autoLaunchMissingApps)
                        }
                        SettingsCardDivider()
                        SettingsCardRow {
                            Toggle(NSLocalizedString("隐藏场景外的其他应用窗口", comment: ""), isOn: $hideOtherWindows)
                        }
                    }

                    HStack {
                        Text(String(format: NSLocalizedString("选择要纳入场景的窗口（已选 %d / %d）", comment: ""), selectedIDs.count, candidates.count))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer(minLength: 8)
                        SettingsButton(NSLocalizedString("刷新窗口列表", comment: "")) {
                            reloadCandidates()
                        }
                    }

                    SettingsDialogCard {
                        if candidates.isEmpty {
                            SettingsCardRow {
                                Text(captureError ?? NSLocalizedString("暂无可见窗口", comment: ""))
                                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                            }
                        } else {
                            SettingsScrollView {
                                VStack(spacing: 0) {
                                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                                        if index > 0 {
                                            SettingsCardDivider()
                                        }
                                        captureCandidateRow(candidate)
                                    }
                                }
                            }
                            .frame(maxHeight: 240)
                        }
                    }
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
        .onAppear {
            if name.isEmpty {
                name = defaultRoomName()
            }
            reloadCandidates()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if needsAccessibility {
                reloadCandidates()
            }
        }
    }

    private func captureCandidateRow(_ candidate: WindowRoomCapturedWindow) -> some View {
        Toggle(isOn: Binding(
            get: { selectedIDs.contains(candidate.id) },
            set: { checked in
                if checked { selectedIDs.insert(candidate.id) }
                else { selectedIDs.remove(candidate.id) }
            }
        )) {
            HStack(spacing: 10) {
                WindowRoomAppIcon(bundleID: candidate.bundleIdentifier, path: candidate.applicationPath)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(candidate.applicationName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !candidate.windowTitle.isEmpty, candidate.windowTitle != candidate.applicationName {
                            Text(candidate.windowTitle)
                                .font(.system(size: 12.5))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if candidate.isFullScreen {
                            SettingsStatusBadge(title: NSLocalizedString("全屏", comment: ""), tone: .warning)
                        }
                    }
                    Text("\(candidate.displayName) · \(candidate.normalizedRect.percentSummary)")
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
        }
        .toggleStyle(SettingsCheckboxStyle(showsLabel: true))
        .settingsCardRow()
    }

    private func defaultRoomName() -> String {
        let index = app.preferences.windowRooms.count + 1
        return String(format: NSLocalizedString("场景 %d", comment: ""), index)
    }

    private func reloadCandidates() {
        do {
            let captured = try ToolService.captureWindowRoomCandidates()
            needsAccessibility = false
            captureError = nil
            candidates = captured
            selectedIDs = Set(captured.filter { !$0.isFullScreen }.map(\.id))
        } catch WindowSearchError.accessibility {
            needsAccessibility = true
            candidates = []
            selectedIDs = []
        } catch {
            needsAccessibility = false
            candidates = []
            selectedIDs = []
            captureError = NSLocalizedString("无法读取当前桌面窗口，请稍后重试", comment: "")
        }
    }

    private func saveRoom() {
        let picked = candidates.filter { selectedIDs.contains($0.id) }
        guard !trimmedName.isEmpty, !picked.isEmpty else { return }
        let items = WindowRoomEngine.buildItems(from: picked)
        let room = WindowRoom(
            name: trimmedName,
            iconSymbol: WindowRoom.defaultIconSymbol,
            items: items,
            autoLaunchMissingApps: autoLaunchMissingApps,
            hideOtherWindows: hideOtherWindows
        )
        onSave(room)
    }
}

import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

@MainActor @Observable
final class WindowRoomCaptureForm {
    let direct: Bool
    private let capture: @MainActor () async throws -> [WindowRoomCapturedWindow]
    var name: String
    var candidates: [WindowRoomCapturedWindow] = []
    var selectedIDs: Set<String> = []
    var autoLaunchMissingApps = true
    var hideOtherWindows = false
    var needsAccessibility = false
    var captureError: String?

    init(app: AppModel, direct: Bool = true,
         capture: @escaping @MainActor () async throws -> [WindowRoomCapturedWindow] = { try await ToolService.captureWindowRoomCandidates() }) {
        self.capture = capture
        self.direct = direct
        name = String(format: NSLocalizedString("场景 %d", comment: ""), app.preferences.windowRooms.count + 1)
    }

    var canSave: Bool {
        !needsAccessibility && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !selectedIDs.isEmpty
    }

    @ObservationIgnored private var reload: Task<Void, Never>?

    func reloadCandidates() {
        guard reload == nil else { return }
        reload = Task { [weak self, capture] in
            let result: Result<[WindowRoomCapturedWindow], Error>
            do { result = .success(try await capture()) }
            catch { result = .failure(error) }
            self?.apply(result)
        }
    }

    private func apply(_ result: Result<[WindowRoomCapturedWindow], Error>) {
        reload = nil
        do {
            let captured = try result.get()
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

    func submit(_ model: LauncherModel) {
        guard case .capture(let current) = model.activeForm, current === self,
              model.app.preferences.windowManagementEnabled, canSave else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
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
        model.app.preferences.upsertWindowRoom(room)
        model.closeForm()
        if !direct { model.update() }
    }
}

struct WindowRoomCaptureView: View {
    let model: LauncherModel
    @Bindable var form: WindowRoomCaptureForm
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: String?

    var body: some View {
        LauncherFormLayout(canSubmit: form.canSave, error: form.captureError,
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            LauncherSingleColumn {
                if form.needsAccessibility {
                    LauncherField(L10n.text("需要辅助功能权限")) {
                        SettingsButton(L10n.text("去授权"), isProminent: true) {
                            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        LauncherField(L10n.text("场景名称")) {
                            LauncherFieldInput(title: L10n.text("场景名称"), prompt: L10n.text("例如：Coding、写作"),
                                               text: $form.name, focus: $focus, index: "name")
                        }
                        LauncherField {
                            VStack(alignment: .leading, spacing: 0) {
                                Toggle(L10n.text("恢复时自动启动未运行的应用"), isOn: $form.autoLaunchMissingApps)
                                Toggle(L10n.text("隐藏场景外的其他应用窗口"), isOn: $form.hideOtherWindows)
                            }
                        }
                    }
                    Divider().padding(.horizontal, 16)
                    HStack {
                        Text(String(format: L10n.text("选择要纳入场景的窗口（已选 %d / %d）"),
                                    form.selectedIDs.count, form.candidates.count))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer(minLength: 8)
                        SettingsButton(L10n.text("刷新窗口列表")) { form.reloadCandidates() }
                    }
                    .padding(.horizontal, 16)
                    if form.candidates.isEmpty && form.captureError == nil {
                        Text(L10n.text("暂无可见窗口")).foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    VStack(spacing: 12) {
                        ForEach(form.candidates) { candidate in
                            captureCandidateRow(candidate)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .onAppear {
            form.reloadCandidates()
            focus = "name"
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if form.needsAccessibility { form.reloadCandidates() }
        }
    }

    private func captureCandidateRow(_ candidate: WindowRoomCapturedWindow) -> some View {
        Toggle(isOn: Binding(
            get: { form.selectedIDs.contains(candidate.id) },
            set: { checked in
                if checked { form.selectedIDs.insert(candidate.id) }
                else { form.selectedIDs.remove(candidate.id) }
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
                    HStack(spacing: 10) {
                        Text(candidate.displayName).foregroundStyle(ThemeColor.kTextSubtlest)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(candidate.normalizedRect.percentSummary).foregroundStyle(ThemeColor.kText)
                            .monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
        }
    }
}

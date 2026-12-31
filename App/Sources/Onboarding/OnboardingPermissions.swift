import SwiftUI
import ToolService

struct OnboardingPermissions: View {
    let toast: SettingsToastModel
    let onRequest: ((SystemPermission) -> PermissionState)?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            OnboardingTitle(title: L10n.text("设置系统权限", table: .onboarding),
                            detail: L10n.text("按需授权，Asky 是一款开源本地留存数据产品，承诺绝不会让你的数据上传云端被开发者获取，你也可以稍后在设置中开启", table: .onboarding))
            VStack(spacing: 0) {
                OnboardingPermissionRow(permission: .accessibility, toast: toast, onRequest: onRequest)
                OnboardingPermissionRow(permission: .fullDiskAccess, toast: toast, onRequest: onRequest)
            }
            .padding(.horizontal, 21)
            .padding(.vertical, 1)
            .onboardingCard()
        }
    }
}

private struct OnboardingPermissionRow: View {
    let permission: SystemPermission
    let toast: SettingsToastModel
    let onRequest: ((SystemPermission) -> PermissionState)?
    @Environment(\.colorScheme) private var scheme
    @State private var model = PermissionSettingsModel()

    var body: some View {
        let accessibility = permission == .accessibility
        HStack(spacing: 12) {
            Image(accessibility ? "OnboardingAccessibility" : "OnboardingFullDiskAccess")
                .resizable().saturation(0).frame(width: 24, height: 24)
                .accessibilityHidden(true)
            DSLabel(permission.title).dsTextStyle(.dialogTitle)
            Spacer(minLength: 12)
            if let state = model.states[permission] {
                let granted = state == .authorized
                let title = granted ? L10n.text("已授权") : L10n.text("去授权")
                OnboardingStatusAction(title: title, positive: granted) { request(!granted) }
                    .accessibilityLabel(permission.title + ", " + title)
                    .accessibilityIdentifier(accessibility ? "onboarding-accessibility" : "onboarding-full-disk")
            } else {
                SettingsActivityIndicator()
            }
        }
        .frame(height: 68)
        .onPermissionRefresh(poll: permission != .fullDiskAccess) {
            if onRequest != nil {
                if model.states[permission] == nil { model.states[permission] = .denied }
            } else {
                await model.refresh([permission])
            }
        }
    }

    /// Only the system can change a grant. Wait for the next permission refresh.
    private func request(_ enable: Bool) {
        if let onRequest {
            model.states[permission] = onRequest(permission)
        } else if enable && permission == .accessibility {
            PermissionAuthorizationWindow.shared.show(permission, colorScheme: scheme)
        } else {
            do { try SystemPermissions.openSettings(permission) }
            catch { toast.showError(error.localizedDescription) }
        }
    }
}

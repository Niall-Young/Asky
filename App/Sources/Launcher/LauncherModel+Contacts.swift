import Adapters
import AppKit
import Carbon.HIToolbox
import Contracts
import ToolService

enum ContactsCommand: String, CaseIterable {
    case search = "contacts"
    case create = "contacts-create"
    case manage = "contacts-manage"

    var entry: (String, String, String) {
        switch self {
        case .search: (rawValue, "搜索联系人", "contact")
        case .create: (rawValue, "新建联系人", "newcontact")
        case .manage: (rawValue, "管理联系人", "contacts")
        }
    }

    @MainActor static func openAddressBook() -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AddressBook") else { return false }
        return NSWorkspace.shared.open(url)
    }
}

struct ContactsLauncherDomain: LauncherDomainHandler {
    static let permissionKind = "contacts-permission"

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard result.source == .contact else { return nil }
        let shortcut = model.actionPreferences.shortcut(.execute).label
        if result.target.kind == Self.permissionKind {
            return LauncherAction(title: "前往系统权限", icon: "gearshape",
                                  actionIcon: .application(bundleID: "com.apple.systempreferences"),
                                  shortcut: shortcut, kind: .result(.open))
        }
        return LauncherAction(title: "在通讯录中打开", icon: "arrow.up.right",
                              actionIcon: .application(bundleID: "com.apple.AddressBook"),
                              shortcut: shortcut, kind: .result(.open))
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        guard result.source == .contact else { return nil }
        guard let details = result.contact else { return [] }
        func uniqueHandles(_ values: [String]) -> [String] {
            var seen = Set<String>()
            return values.compactMap { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && seen.insert(trimmed).inserted ? trimmed : nil
            }
        }
        let phones = uniqueHandles(details.phones)
        let emails = uniqueHandles(details.emails)
        var actions: [LauncherAction] = []
        func copy(_ title: String, _ value: String) {
            actions.append(LauncherAction(title: title, titleArgument: value, icon: "copy",
                                          shortcut: nil, kind: .result(.copy(value)), group: .copy))
        }
        func open(_ title: String, _ destination: ContactDestination, _ value: String, _ bundle: String) {
            guard let url = destination.url(for: value) else { return }
            actions.append(LauncherAction(title: title, titleArgument: value, icon: "arrow.up.right",
                                          actionIcon: .application(bundleID: bundle), shortcut: nil,
                                          kind: .result(.openURL(url))))
        }
        for phone in phones { copy("复制电话 %@", phone) }
        for email in emails { copy("复制邮箱 %@", email) }
        for email in emails { open("发送邮件给 %@", .email, email, "com.apple.mail") }
        for phone in phones { open("拨打 %@", .call, phone, "com.apple.FaceTime") }
        for handle in phones + emails {
            open("发送信息给 %@", .message, handle, "com.apple.MobileSMS")
            open("FaceTime %@", .faceTime, handle, "com.apple.FaceTime")
        }
        return actions
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard result.source == .contact else { return false }
        if result.target.kind == Self.permissionKind {
            model.onHide()
            do { try SystemPermissions.openSettings(.contacts) }
            catch { model.app.openSettings(.permissions) }
            return true
        }
        guard model.contactsPermission() == .authorized, model.app.isSearchCommandEnabled("contacts") else {
            model.update()
            return true
        }
        switch action {
        case .copy(let value):
            let copied = model.resultCopier(value, transient: true)
            if copied { model.onHide() }
            model.showToast(copied ? L10n.text("已复制") : L10n.text("复制失败", table: .plugins),
                            kind: copied ? .success : .error)
        case .open, .openURL:
            let url: URL?
            if case .openURL(let target) = action { url = target }
            else { url = ContactDestination.card.url(for: result.target.identifier) }
            if let url, model.urlOpener(url) { model.onHide() }
            else { model.showToast(L10n.text("无法打开链接"), kind: .error) }
        default:
            break
        }
        return true
    }
}

extension LauncherModel {
    static let createContactShortcut = LauncherActionShortcut(code: UInt32(kVK_ANSI_N), modifiers: UInt32(cmdKey), label: "⌘ N")

    var createContactAction: LauncherAction? {
        guard filter == .contacts || selectedActionResult?.source == .contact,
              app.isSearchCommandEnabled(ContactsCommand.create.rawValue) else { return nil }
        return LauncherAction(title: ContactsCommand.create.entry.1, icon: "add-circle-dash",
                              actionIcon: .command(.contactsCreate), shortcut: Self.createContactShortcut.label,
                              kind: .createContact, table: .localizable)
    }

    func createContact(direct: Bool) {
        guard activeForm == nil, app.isSearchCommandEnabled(ContactsCommand.create.rawValue) else { return }
        closeActionsMenu()
        activeForm = .contact(ContactForm(direct: direct))
    }

    func manageContacts() {
        guard app.isSearchCommandEnabled(ContactsCommand.manage.rawValue) else { return }
        onHide()
        app.openSettings(.tab(.contacts))
    }

    var requestingContactsAccess: Bool {
        if case .contact(let form) = activeForm, form.isSaving { return true }
        return contactsPermissionTask != nil
    }

    func cancelContactsPermission() {
        contactsPermissionTask?.cancel()
        contactsPermissionTask = nil
    }

    /// Only an explicit category entry can request access. Keep the latest input
    /// while the prompt is open, even if the user types or a provider refreshes.
    func prepareContactsSearch() -> Bool {
        let permission = contactsPermission()
        if permission == .authorized { return true }
        batches = []
        direct = []
        isSearching = permission == .notDetermined
        remainingSearchProviders = 0
        if isSearching {
            if contactsPermissionTask == nil {
                contactsPermissionTask = Task { @MainActor [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    let decision = await self.requestContactsPermission()
                    guard !Task.isCancelled, self.filter == .contacts else { return }
                    self.contactsPermissionTask = nil
                    if decision == .authorized { self.update() }
                    else { self.showContactsPermission() }
                }
            }
            publish()
        } else {
            showContactsPermission()
        }
        return false
    }

    private func showContactsPermission() {
        isSearching = false
        direct = [SearchResult(
            source: .contact,
            target: TargetRef(kind: ContactsLauncherDomain.permissionKind, identifier: "contacts"),
            title: L10n.text("需要通讯录权限以搜索联系人", table: .launcher),
            subtitle: L10n.text("按回车前往系统权限设置", table: .launcher),
            actions: [.open]
        )]
        publish()
    }
}

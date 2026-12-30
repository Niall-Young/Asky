import Adapters
import AppKit
import Carbon.HIToolbox
import Contacts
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

extension SearchResult.ContactDetails {
    func otherFields(title: String) -> [Field] {
        var fields = additionalFields
        if !organization.isEmpty, organization != title {
            fields.append(Field(organization, label: L10n.text("公司")))
        }
        if !nickname.isEmpty, nickname != title {
            fields.append(Field(nickname, label: L10n.text("昵称")))
        }
        return fields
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
        guard result.contact != nil else { return [] }
        return Self.contactActions(for: result, create: model.createContactAction,
                                   supportsFaceTimeAudio: model.supportsFaceTimeAudio)
    }

    static func contactActions(for result: SearchResult, create: LauncherAction?,
                               supportsFaceTimeAudio: Bool) -> [LauncherAction] {
        guard let details = result.contact else { return [] }
        let id = result.target.identifier
        var actions = [
            LauncherAction(title: "编辑联系人", icon: "edit-3", shortcut: LauncherModel.editContactShortcut.label,
                           kind: .editContact(id))
        ]
        if let create { actions.append(create) }
        actions.append(LauncherAction(title: "复制姓名", icon: "copy", shortcut: nil,
                                      kind: .result(.copy(result.title)), group: .copy))
        func copy(_ title: String, _ field: SearchResult.ContactDetails.Field, includeLabel: Bool = false) {
            let label = field.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
            let argument = includeLabel && !label.isEmpty ? L10n.format("%@：%@", label, field.value) : field.value
            actions.append(LauncherAction(title: title, titleArgument: argument, icon: "copy",
                                          shortcut: nil, kind: .result(.copy(field.value)), group: .copy,
                                          searchKeywords: [label]))
        }
        func open(_ title: String, _ destination: ContactDestination, _ value: String) {
            guard let url = destination.url(for: value) else { return }
            actions.append(LauncherAction(title: title, titleArgument: value, icon: "arrow.up.right",
                                          actionIcon: .defaultAppForURL(url), shortcut: nil,
                                          kind: .result(.openURL(url))))
        }
        for field in details.phoneFields { copy("复制电话 %@", field) }
        for field in details.emailFields { copy("复制邮箱 %@", field) }
        for field in details.otherFields(title: result.title) { copy("复制 %@", field, includeLabel: true) }

        for phone in details.phones { open("拨打 %@", .call, phone) }
        for email in details.emails { open("发送邮件给 %@", .email, email) }
        for handle in details.phones + details.emails {
            open("发送信息给 %@", .message, handle)
            if supportsFaceTimeAudio { open("FaceTime 音频 %@", .faceTimeAudio, handle) }
            open("FaceTime %@", .faceTime, handle)
        }
        actions.append(LauncherAction(title: "删除联系人", icon: "trash", shortcut: LauncherModel.deleteContactShortcut.label,
                                      kind: .deleteContact(id)))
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
            let copied = model.transientCopier(value)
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

    static let editContactShortcut = LauncherActionShortcut(code: UInt32(kVK_ANSI_E), modifiers: UInt32(cmdKey), label: "⌘ E")
    static let deleteContactShortcut = LauncherActionShortcut(code: UInt32(kVK_ANSI_X), modifiers: UInt32(controlKey), label: "⌃ X")

    var canAccessContacts: Bool {
        app.isSearchCommandEnabled(ContactsCommand.search.rawValue) && contactsPermission() == .authorized
    }

    /// An exact link must survive duplicate names and the category result limit.
    func showLinkedContact(_ result: SearchResult) {
        guard filter == .contacts, result.contact != nil, canAccessContacts else { return }
        searchTask?.cancel()
        coordinator.cancel()
        isSearching = false
        remainingSearchProviders = 0
        batches = []
        direct = [result]
        selection = 0
        publish()
    }

    func editContact(_ result: SearchResult) {
        guard activeForm == nil, result.contact != nil, selectedActionResult == result, canAccessContacts else { return }
        closeActionsMenu()
        let revision = inputRevision
        Task { @MainActor in
            do {
                let edit = try await loadContactEdit(app.native.contacts, result.target.identifier)
                guard isCurrentAction(revision), activeForm == nil, selectedActionResult == result,
                      canAccessContacts, edit.id == result.target.identifier else { return }
                activeForm = .contact(ContactForm(direct: false, edit: edit))
            } catch {
                if isCurrentAction(revision) { showToast(L10n.text("无法编辑联系人", table: .launcher), kind: .error) }
            }
        }
    }

    func deleteContact(_ result: SearchResult) {
        guard !isConfirmingAction, activeForm == nil, result.contact != nil,
              selectedActionResult == result, canAccessContacts else { return }
        closeActionsMenu()
        isConfirmingAction = true
        let revision = inputRevision
        Task { @MainActor in
            defer { isConfirmingAction = false }
            guard isCurrentAction(revision), await confirmContactDeletion(result.title),
                  isCurrentAction(revision), selectedActionResult == result, activeForm == nil, canAccessContacts else { return }
            do {
                try await removeContact(app.native.contacts, result.target.identifier, result.title)
                guard isCurrentAction(revision) else { return }
                update()
                showToast(L10n.text("已删除联系人", table: .launcher), kind: .success)
            } catch {
                if isCurrentAction(revision) { showToast(L10n.text("无法删除联系人", table: .launcher), kind: .error) }
            }
        }
    }

    var createContactAction: LauncherAction? {
        guard filter == .contacts || selectedActionResult?.source == .contact,
              app.isSearchCommandEnabled(ContactsCommand.create.rawValue) else { return nil }
        return LauncherAction(title: ContactsCommand.create.entry.1, icon: "add-circle-dash",
                              actionIcon: .command(.contactsCreate), shortcut: Self.createContactShortcut.label,
                              kind: .createContact, table: .localizable)
    }

    func createContact(direct: Bool = false) {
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

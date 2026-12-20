import Adapters
import SwiftUI
import Theme
import ToolService

@MainActor @Observable
final class ContactForm {
    let direct: Bool
    var input = ContactsBridge.NewContact()
    private(set) var isSaving = false
    private(set) var needsAccess = false
    private(set) var error: String?

    init(direct: Bool) {
        self.direct = direct
    }

    var canSave: Bool { input.isValid && !isSaving }

    func submit(_ model: LauncherModel) {
        guard canSave, isCurrent(model) else { return }
        isSaving = true
        error = nil
        needsAccess = false
        Task { @MainActor in
            defer { isSaving = false }
            var permission = model.contactsPermission()
            if permission == .notDetermined { permission = await model.requestContactsPermission() }
            guard isCurrent(model) else { return }
            guard permission == .authorized else {
                needsAccess = true
                error = L10n.text("需要通讯录权限才能添加联系人")
                return
            }
            do {
                try await model.saveContact(model.app.native.contacts, input)
                guard isCurrent(model) else { return }
                model.closeForm()
                if !direct { model.update() }
                model.showToast(L10n.text("已添加联系人"), kind: .success)
            } catch {
                needsAccess = model.contactsPermission() != .authorized
                self.error = needsAccess ? L10n.text("需要通讯录权限才能添加联系人") : L10n.text("无法添加联系人")
            }
        }
    }

    private func isCurrent(_ model: LauncherModel) -> Bool {
        guard case .contact(let current) = model.activeForm else { return false }
        return current === self && model.app.preferences.contactsEnabled
    }
}

struct ContactEditor: View {
    typealias Entry = ContactsBridge.NewContact.Entry
    let model: LauncherModel
    @Bindable var form: ContactForm
    @FocusState private var focus: Field?
    private enum Field: Hashable { case family, given, nickname, company, job, entry(UUID) }

    var body: some View {
        LauncherFormLayout(icon: .contactsCreate, title: L10n.text("新建联系人"), singleColumn: true,
                           canSubmit: form.canSave, error: form.error, cancel: model.closeForm,
                           submit: { form.submit(model) }) {
            LauncherSingleColumn {
                if form.needsAccess {
                    LauncherField {
                        SettingsButton(L10n.text("打开系统设置")) {
                            do { try SystemPermissions.openSettings(.contacts) }
                            catch { model.showToast(L10n.text("无法打开系统设置"), kind: .error) }
                        }
                    }
                }
                LauncherField(L10n.text("姓名")) {
                    HStack {
                        input(L10n.text("姓"), $form.input.familyName, .family)
                        input(L10n.text("名"), $form.input.givenName, .given)
                    }
                }
                LauncherField(L10n.text("昵称")) {
                    input(L10n.text("昵称"), $form.input.nickname, .nickname)
                }
                LauncherField(L10n.text("公司")) {
                    HStack {
                        input(L10n.text("公司"), $form.input.organizationName, .company)
                        input(L10n.text("职位"), $form.input.jobTitle, .job)
                    }
                }
                entries($form.input.phones, phone: true)
                entries($form.input.emails, phone: false)
            }
            .disabled(form.isSaving)
        }
        .onAppear { focus = .family }
    }

    private func input(_ title: String, _ text: Binding<String>, _ field: Field) -> some View {
        LauncherFieldInput(title: title, prompt: title, text: text, focus: $focus, index: field)
    }

    private func entries(_ rows: Binding<[Entry]>, phone: Bool) -> some View {
        let title = phone ? L10n.text("电话") : L10n.text("邮箱")
        return LauncherField(title) {
            VStack(spacing: 8) {
                ForEach(rows) { $row in
                    HStack(spacing: 6) {
                        Picker(title, selection: $row.label) {
                            if phone { Text(L10n.text("手机")).tag(Entry.Label.mobile) }
                            Text(phone ? L10n.text("住宅") : L10n.text("个人")).tag(Entry.Label.home)
                            Text(L10n.text("工作")).tag(Entry.Label.work)
                            Text(L10n.text("其他")).tag(Entry.Label.other)
                        }
                        .labelsHidden().frame(width: 98)
                        input(title, $row.value, .entry(row.id))
                        if rows.wrappedValue.count > 1 {
                            Button {
                                let id = row.id
                                rows.wrappedValue.removeAll { $0.id == id }
                            } label: {
                                Image(mingCute: "delete-3", size: 16)
                            }
                            .accessibilityLabel(L10n.text("删除"))
                        }
                        if row.id == rows.wrappedValue.last?.id {
                            Button {
                                let next = Entry(phone ? .mobile : .home)
                                rows.wrappedValue.append(next)
                                focus = .entry(next.id)
                            } label: {
                                Image(mingCute: "plus", size: 16)
                            }
                            .accessibilityLabel(L10n.text("添加"))
                        }
                    }
                    .buttonStyle(.pressless)
                }
            }
        }
    }
}

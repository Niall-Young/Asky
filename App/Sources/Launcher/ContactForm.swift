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
    private enum Field: Hashable { case family, given, nickname, company, job, label(UUID), entry(UUID) }

    var body: some View {
        LauncherFormLayout(icon: .contactsCreate, title: L10n.text("新建联系人"),
                           cancelTitle: "退出", submitTitle: "完成",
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
        let options: [(Entry.Label, String)] = phone
            ? [(.mobile, L10n.text("手机")), (.home, L10n.text("住宅")),
               (.work, L10n.text("工作")), (.other, L10n.text("其他"))]
            : [(.home, L10n.text("个人")), (.work, L10n.text("工作")), (.other, L10n.text("其他"))]

        return VStack(spacing: 8) {
            ForEach(rows) { $row in
                let id = row.id
                LauncherField(id == rows.wrappedValue.first?.id ? title : "") {
                    HStack(spacing: 8) {
                        SettingsChoice(selection: $row.label, options: options, triggerLabel: AnyView(
                            HStack(spacing: 4) {
                                Text(options.first { $0.0 == row.label }?.1 ?? "")
                                    .font(.system(size: 14)).lineLimit(1)
                                Spacer(minLength: 0)
                                Image(mingCute: "chevron.down", size: 14).foregroundStyle(ThemeColor.kIconSubtle)
                            }
                            .modifier(LauncherInputSurface(focused: focus == .label(id)))
                        ))
                        .frame(width: 108)
                        .focused($focus, equals: .label(id))
                        .accessibilityLabel(title)
                        input(title, $row.value, .entry(id))
                    }
                    .overlay(alignment: .trailing) {
                        entryActions(rows, id: id, phone: phone)
                            .alignmentGuide(.trailing) { _ in -8 }
                    }
                }
            }
        }
    }

    // Keep Add in the same place so a second click can't delete a previous entry.
    private func entryActions(_ rows: Binding<[Entry]>, id: UUID, phone: Bool) -> some View {
        HStack(spacing: 4) {
            ZStack {
                if id == rows.wrappedValue.first?.id {
                    SettingsRowActions(items: [
                        .action(L10n.text("添加"), icon: "plus") {
                            let next = Entry(phone ? .mobile : .home)
                            rows.wrappedValue.append(next)
                            focus = .entry(next.id)
                        }
                    ])
                }
            }
            .frame(width: SettingsMetrics.rowActionSize)
            if rows.wrappedValue.count > 1 {
                SettingsRowActions(items: [
                    .action(L10n.text("删除"), icon: "trash", destructive: true) {
                        rows.wrappedValue.removeAll { $0.id == id }
                    }
                ])
            }
        }
    }
}

import Adapters
import Contacts
import SwiftUI
import Theme
import ToolService

@MainActor @Observable
final class ContactForm {
    let direct: Bool
    let edit: ContactsBridge.Edit?
    var input: ContactsBridge.NewContact
    private(set) var isSaving = false
    private(set) var needsAccess = false
    private(set) var error: String?

    init(direct: Bool, edit: ContactsBridge.Edit? = nil) {
        self.direct = direct
        self.edit = edit
        input = edit?.original ?? ContactsBridge.NewContact()
    }

    var canSave: Bool {
        guard !isSaving else { return false }
        if let edit, !edit.original.isValid {
            return input.isValid || (input.phones + input.emails).contains { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return input.isValid
    }

    private var permissionError: String {
        edit == nil ? L10n.text("需要通讯录权限才能添加联系人") : L10n.text("无法编辑联系人", table: .launcher)
    }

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
                error = permissionError
                return
            }
            do {
                if let edit {
                    try await model.saveContactEdit(model.app.native.contacts, edit, input)
                } else {
                    try await model.saveContact(model.app.native.contacts, input)
                }
                guard isCurrent(model) else { return }
                model.closeForm()
                if !direct { model.update() }
                model.showToast(edit == nil ? L10n.text("已添加联系人") : L10n.text("已更新联系人", table: .launcher), kind: .success)
            } catch {
                needsAccess = model.contactsPermission() != .authorized
                self.error = needsAccess ? permissionError
                    : (edit == nil ? L10n.text("无法添加联系人") : L10n.text("无法编辑联系人", table: .launcher))
            }
        }
    }

    private func isCurrent(_ model: LauncherModel) -> Bool {
        guard case .contact(let current) = model.activeForm else { return false }
        return current === self && model.app.preferences.contactsEnabled &&
            (edit == nil || model.app.isSearchCommandEnabled(ContactsCommand.search.rawValue))
    }
}

struct ContactEditor: View {
    typealias Entry = ContactsBridge.NewContact.Entry
    let model: LauncherModel
    @Bindable var form: ContactForm
    @FocusState private var focus: Field?
    private enum Field: Hashable { case family, given, nickname, company, job, label(UUID), entry(UUID) }

    var body: some View {
        LauncherFormLayout(icon: form.edit == nil ? .contactsCreate : .contacts,
                           title: form.edit == nil ? L10n.text("新建联系人") : L10n.text("编辑联系人", table: .launcher),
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
        var options: [(Entry.Label, String)] = phone
            ? [(.mobile, L10n.text("手机")), (.home, L10n.text("住宅")),
               (.work, L10n.text("工作")), (.other, L10n.text("其他"))]
            : [(.home, L10n.text("个人")), (.work, L10n.text("工作")), (.other, L10n.text("其他"))]

        for item in rows.wrappedValue where !options.contains(where: { $0.0 == item.label }) {
            if case .custom(let raw) = item.label {
                options.append((item.label, raw.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? title))
            }
        }
        return VStack(spacing: 12) {
            LauncherField(title) {
                Button {
                    let next = Entry(phone ? .mobile : .home)
                    rows.wrappedValue.append(next)
                    focus = .entry(next.id)
                } label: {
                    Text(phone ? L10n.text("添加电话号码") : L10n.text("添加邮箱"))
                }
                .buttonStyle(ContactAddButtonStyle())
            }
            ForEach(rows) { $row in
                let id = row.id
                LauncherField {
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
                        SettingsIconButton(systemImage: "trash") {
                            rows.wrappedValue.removeAll { $0.id == id }
                        }
                        .accessibilityLabel(L10n.text("删除"))
                        .help(L10n.text("删除"))
                        .alignmentGuide(.trailing) { _ in -8 }
                    }
                }
            }
        }
    }
}

private struct ContactAddButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.settingsInputCornerRadius) private var cornerRadius

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.system(size: 14))
            .foregroundStyle(ThemeColor.kText)
            .lineLimit(1)
            .settingsInputSurface(scheme: scheme, focused: false, horizontalPadding: 16)
            .environment(\.settingsInputFill, ThemeColor.kBackgroundNeutral.color(for: scheme))
            .contentShape(shape)
            .glassHoverFeedback(in: shape)
    }
}

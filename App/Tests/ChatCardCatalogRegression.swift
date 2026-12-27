import AppKit
import Contracts
import PDFKit
import SwiftUI
import Theme
import ToolService

/// Render actual controls in unordered windows. Labels and section headings live only in this target.
@main @MainActor
enum ChatCardCatalogRegression {
    struct Sample {
        let name: String
        let view: AnyView

        let resultKind: ToolResultCard.Kind?
        let fieldKinds: [ChatForm.Field.Kind]

        @MainActor init(_ name: String, _ view: some View, form: ChatForm? = nil) {
            self.name = name
            self.view = AnyView(view)
            resultKind = (view as? ToolResultCardView)?.card.kind
            fieldKinds = form?.fields.map(\.type) ?? []
        }
    }

    struct Section {
        let title: String
        let samples: [Sample]

        init(_ title: String, _ samples: [Sample]) {
            precondition(samples.count == 4)
            self.title = title
            self.samples = samples
        }
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let icon = Bundle.main.url(forResource: "AskyNative", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        else { fatalError("Missing reminder artwork") }
        NSApp.applicationIconImage = icon
        verifyChanges()
        await verifyArtwork()
        let files = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: files) }
        let folder = URL(filePath: ProcessInfo.processInfo.environment["ASKY_CARD_CATALOG"] ?? "build")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let media = try await mediaSections(files)
        let resultSections = results
        let receipts = resultSections.flatMap(\.samples)
        var focus: [CGImage] = []
        var formStrips: [CGImage] = []
        for scheme in [ColorScheme.light, .dark] {
            let sections = approvals + resultSections + media + forms(scheme) + richContent(scheme)
            let samples = sections.flatMap(\.samples)
            precondition(Set(samples.compactMap(\.resultKind)) == Set(ToolResultCard.Kind.allCases),
                         "Every tool result kind must render in the catalog")
            precondition(Set(samples.flatMap(\.fieldKinds)) == Set(ChatForm.Field.Kind.allCases),
                         "Every form field kind must render in the catalog")
            var strips: [CGImage] = []
            for (index, section) in sections.enumerated() {
                let image = try await render(section, number: index + 1, scheme: scheme)
                strips.append(image)
            }
            let path = folder.appending(path: scheme == .dark ? "ai-card-catalog-dark.png" : "ai-card-catalog-light.png")
            try write(strips, to: path)

            if scheme == .light {
                var specs: [CGImage] = []
                for section in systemSheet(samples) {
                    let strip = try await render(section, number: specs.count + 1, scheme: scheme)
                    specs.append(strip)
                }
                try write(specs, to: folder.appending(path: "ai-card-system-spec-sheet.png"))
            }
            let mode = scheme == .light ? "浅色" : "深色"
            let formNames = ["单选 · 选择即提交", "多选和文本 · 可提交", "日期、时间与时长", "已答 · 只读回显"]
            let formRow = Section(mode + "  /  交互表单", formNames.map { name in
                guard let sample = samples.first(where: { $0.name == name }) else { fatalError(name) }
                return sample
            })
            let strip = try await render(formRow, number: formStrips.count + 1, scheme: scheme)
            precondition(strip.width == 3328, "Expected a 2x form capture")
            formStrips.append(strip)
            for (title, labels) in [
                ("记忆、文本片段与改动对比", ["记忆 · 双按钮", "文本片段 · 双按钮", "计算与换算", "逐行增删"]),
                ("剪贴板与系统能力", ["剪贴板 · 写入", "快速链接", "窗口管理", "系统动作"])
            ] {
                let samples = labels.map { name in
                    guard let sample = receipts.first(where: { $0.name == name }) else { fatalError(name) }
                    return sample
                }
                let row = Section(mode + "  /  " + title, samples)
                let image = try await render(row, number: focus.count + 1, scheme: scheme)
                focus.append(image)
            }
        }
        try write(formStrips, to: folder.appending(path: "ai-card-form-padding-fixed.png"))
        try write(focus, to: folder.appending(path: "ai-card-logos-diff-fixed.png"))
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
    }

    static func systemSheet(_ samples: [Sample]) -> [Section] {
        let sources: [(String, [(DataSourceID, String)])] = [
            ("系统应用", [(.calendar,"日历"), (.reminders,"提醒事项"), (.notes,"备忘录"),
                        (.contacts,"通讯录"), (.messages,"信息"), (.maps,"地图")]),
            ("浏览与自动化", [(.chrome,"浏览器"), (.shortcuts,"快捷指令"), (.terminal,"终端"),
                            (.web,"网页搜索"), (.plugins,"外部工具")]),
            ("个人工具", [(.memory,"记忆"), (.snippets,"文本片段"), (.clipboard,"剪贴板历史"),
                        (.quicklinks,"快速链接"), (.notepad,"记事本")]),
            ("Asky 与系统", [(.windowManagement,"窗口管理"), (.systemActions,"系统动作"),
                           (.askySettings,"计算与换算"), (.conversations,"对话"), (.launcher,"启动台")])
        ]
        precondition(Set(sources.flatMap { $0.1.map(\.0) }) == Set(DataSourceID.allCases))
        let logos = sources.map { name, entries in
            Sample(name, VStack(spacing: 8) {
                ForEach(entries.indices, id: \.self) { i in
                    ChatCardShell(identifier: entries[i].0.rawValue) {
                        ChatCardHeader(title: .plain(entries[i].1), icon: .dataSource(entries[i].0))
                    }
                }
            })
        }
        func header(_ label: String, _ title: ChatCardTitle, _ icon: ChatCardIcon?,
                    _ trailing: ChatCardHeaderTrailing) -> Sample {
            Sample(label, ChatCardShell(identifier: label) {
                ChatCardHeader(title: title, icon: icon, trailing: trailing)
            })
        }
        let copy = ChatCardHeaderIconAction.copy(text: "项目进度", accessibilityLabel: "复制")
        let expand = ChatCardHeaderIconAction.expand(action: {}, accessibilityLabel: "预览")
        func row(_ title: String, _ names: [String]) -> Section {
            Section(title, names.map { name in
                guard let sample = samples.first(where: { $0.name == name }) else { fatalError(name) }
                return sample
            })
        }
        return [
            Section("顶栏   /   21 个来源与中性工具底托", logos),
            Section("顶栏   /   纯图标动作与状态", [
                header("单图标 · 复制", .plain("更新记忆"), .dataSource(.memory), .iconActions([copy])),
                header("双图标 · 放大与复制", .plain("项目进度"), .dataSource(.notepad), .iconActions([expand, copy])),
                header("三图标 · 放大、访达与删除", .plain("项目附件"), .dataSource(.launcher),
                       .iconActions([expand, .revealInFinder(action: {}, accessibilityLabel: "访达中显示"),
                                     .action(symbol: "delete-3", accessibilityLabel: "删除", action: {})])),
                header("状态徽章 · 通用工具", .plain("同步项目"), .fallbackSymbol, .badge("已完成"))
            ]),
            Section("顶栏   /   简洁标题与文件名", [
                header("动态标题 · 去除标点", .plain("¿修改日程？！"), .dataSource(.calendar), .none),
                header("剩余数量", .plain("创建备忘录"), .dataSource(.notes), .remainingCount(2)),
                header("文件大小", .fileName("项目纪要.md"), nil, .metadata("28 KB")),
                header("中段省略 · 保留扩展名", .fileName("产品设计评审纪要与用户体验调研报告最终归档版本.pdf"), nil, .metadata("3.8 MB"))
            ]),
            row("底部操作   /   无按钮留白 16 pt、单个中性按钮、横排与纵排双按钮", ["窗口管理", "计算与换算", "Markdown", "记忆 · 双按钮"]),
            row("底部操作   /   确认决策，首项高对比", ["缺少必填值 · 禁用", "多选和文本 · 可提交", "记忆 · 删除确认", "备忘录 · 文件夹和内容"]),
            row("正文 A   /   开放内容", ["地点 · 地址列表", "路线 · 分段与耗时", "创建或修改 · 定时日程", "日程 · 字段和时间前后对比"]),
            row("正文 B   /   渐隐预览", ["Markdown", "源代码", "表格", "社交帖子 · 作者与认证"]),
            row("正文 C   /   媒体舞台", ["封面大图", "PDF 首页", "图片", "单图 · 下载和来源"]),
            row("正文 D   /   结构化数据", ["终端 · 命令与工作目录", "逐行增删", "行内文字对比", "表格 · 预览和复制"]),
            row("正文 E   /   交互与回显", ["单选 · 选择即提交", "日期、时间与时长", "日期范围与时间范围", "已答 · 只读回显"])
        ]
    }

    static func write(_ strips: [CGImage], to path: URL) throws {
        let width = strips[0].width
        let height = strips.reduce(0) { $0 + $1.height }
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var y = height
        for strip in strips {
            precondition(strip.width == width)
            y -= strip.height
            context.draw(strip, in: CGRect(x: 0, y: y, width: width, height: strip.height))
        }
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        try bitmap.representation(using: .png, properties: [:])!.write(to: path, options: .atomic)
        print("PASS", strips.count * 4, "samples", width, height, path.path)
    }

    static func render(_ section: Section, number: Int, scheme: ColorScheme) async throws -> CGImage {
        let row = VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Text(String(format: "%02d", number)).monospacedDigit().foregroundStyle(.secondary)
                Text(section.title)
                Rectangle().fill(.secondary.opacity(0.18)).frame(height: 1)
            }
            .font(.system(size: 20, weight: .semibold))
            HStack(alignment: .top, spacing: 24) {
                ForEach(section.samples.indices, id: \.self) { i in
                    let sample = section.samples[i]
                    VStack(alignment: .leading, spacing: 12) {
                        Text(sample.name).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                        sample.view.frame(width: 380, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(width: 1592, alignment: .leading)
        .padding(.horizontal, 36).padding(.vertical, 24)
        .background(SolidWindowPalette.windowBackground(scheme))
        .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: row)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.contentView = nil }
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(110))
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
        }
        precondition(!window.isVisible && !NSApp.isActive)
        precondition(host.bounds.width == 1664 && host.bounds.height > 145, section.title)
        // Keep exports at 2x even if the unordered window lands on a 1x display.
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2),
                                      pixelsHigh: Int(host.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.cgImage!
    }

    static func expectedSources(for kind: ToolResultCard.Kind) -> Set<DataSourceID> {
        switch kind {
        case .calendarEvent, .calendarSchedule: [.calendar]
        case .reminder, .reminderList: [.reminders]
        case .note: [.notes]
        case .messagesDraft: [.messages]
        case .mapRoutes, .mapPlaces: [.maps]
        case .shortcut: [.shortcuts]
        case .memory: [.memory]
        case .snippet: [.snippets]
        case .bookmark: [.chrome]
        case .calculation: [.askySettings]
        case .clipboardItem: [.clipboard]
        case .systemCapability: [.systemActions, .windowManagement, .quicklinks]
        }
    }

    static func verifyArtwork() async {
        let tools: [DataSourceID: String] = [
            .calendar: "calendar_create_event", .reminders: "reminders_create", .notes: "notes_create",
            .contacts: "contacts_search", .chrome: "chrome_activate_tab", .shortcuts: "shortcuts_run",
            .messages: "messages_prepare_draft", .terminal: "skill_run", .memory: "memory_correct",
            .clipboard: "clipboard_copy", .maps: "maps_search_places", .plugins: "mcp_project__create",
            .web: "web_search", .snippets: "snippets_create", .quicklinks: "quicklinks_delete",
            .windowManagement: "window_tile", .systemActions: "system_actions_confirm_run",
            .askySettings: "calculator_evaluate", .notepad: "notepad_create",
            .conversations: "asky_open_chat", .launcher: "asky_open"
        ]
        precondition(Set(tools.keys) == Set(DataSourceID.allCases))
        for source in DataSourceID.allCases {
            precondition(ConfirmationCenter.dataSource(for: tools[source]!) == source, source.rawValue)
            if let id = ToolService.dataSourceApplicationBundleID(source) {
                let image = await ToolService.loadLauncherPresentation(for: .application(bundleID: id))?.icon
                precondition(image != nil || (source == .chrome && NSImage(named: "Browser-chrome") != nil), id)
            } else if source != .plugins {
                guard let name = DataSourceIcon.commandIcon(for: source)?.assetName,
                      let image = NSImage(named: name), !image.isTemplate else {
                    fatalError("Missing original artwork for \(source)")
                }
            }
            verifyPixels(.dataSource(source), fallback: source == .plugins)
        }
        verifyPixels(.fallbackSymbol, fallback: true)
    }

    static func verifyPixels(_ icon: ChatCardIcon, fallback: Bool) {
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: icon.frame(width: 24, height: 24).environment(\.colorScheme, scheme))
            renderer.scale = 2
            let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
            precondition(image.pixelsWide == 48 && image.pixelsHigh == 48)
            var visible = 0
            var shades = Set<Int>()
            for y in 0..<48 {
                for x in 0..<48 {
                    let color = image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    if color.alphaComponent > 0.4 {
                        visible += 1
                        shades.insert(Int(color.brightnessComponent * 255))
                        if fallback { precondition((10..<38).contains(x) && (10..<38).contains(y)) }
                    }
                }
            }
            precondition(visible > 20 && (fallback || shades.count > 3), "Blank header icon: \(icon)")
            if fallback { precondition(image.colorAt(x: 6, y: 24)!.alphaComponent > 0) }
        }
    }

    static func verifyChanges() {
        let diff = ChatCardLineDiff(before: "A\nB\nC\nD", after: "A\nX\nC\nD\nE")
        precondition(diff.lines.map(\.kind) == [.context, .removed, .added, .context, .context, .added])
        precondition(diff.additions == 2 && diff.removals == 1)
        for (a, b) in [("", "x"), ("x", ""), ("a\na\nb", "a\nb\na"), ("a\n", "a"), ("原\n文", "原\n文"),
                       (String(repeating: "a\n", count: 1300), "b\n")] {
            let lines = ChatCardLineDiff(before: a, after: b).lines
            precondition(lines.filter { $0.kind != .added }.map(\.text).joined(separator: "\n") == a)
            precondition(lines.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n") == b)
        }
        for scheme in [ColorScheme.light, .dark] {
            for (before, after, expected) in [("a\nb", "x\ny\nz", "+3 / -2"), ("", "a", "+1"), ("a", "", "-1"), ("a", "a", "")] {
                let diff = ChatCardLineDiff(before: before, after: after)
                let summary = ChatCardChangeBadge.summary(diff, scheme: scheme)
                precondition(String(summary.characters) == expected)
                for run in summary.runs {
                    let text = String(summary[run.range].characters)
                    let color = text == " / " ? ThemeColor.kTextSubtlest : text.hasPrefix("+") ? .kTextPositive : .kTextNegative
                    precondition(run.foregroundColor == color.color(for: scheme), text)
                }
            }
        }
        let model = ApprovalCardPresentation.build(for: update, title: "修改日程？", remaining: 0)
        precondition(model.rows.count == 3)
        guard case .diff(_, .timeDate, .timeDate) = model.rows[1].kind else { fatalError("Missing aligned times") }
    }

    static let update = ConfirmationRequest(requestID: "edit", tool: "calendar_update_event", target: "日程「周会」",
        changes: ["标题：周会 → 产品设计评审", "开始：2026-12-28T01:00:00Z → 2026-12-29T06:30:00Z",
                  "地点：会议室 A → 会议室 B"], argumentsDigest: "edit", origin: .agent(sessionID: "catalog"))

    static var approvals: [Section] {
        func card(_ name: String, _ tool: String, _ target: String, _ changes: [String], external: Bool = false,
                  title: String? = nil, note: String? = nil, remaining: Int = 0) -> Sample {
            precondition(ConfirmationCenter.dataSource(for: tool) != nil, "Unmapped approval: \(tool)")
            let request = ConfirmationRequest(requestID: name, tool: tool, target: target, changes: changes, note: note,
                argumentsDigest: "fixture", origin: external ? .mcp(instanceID: "fixture") : .agent(sessionID: "catalog"),
                title: title)
            return Sample(name, ChatApprovalCardView(request: request, remaining: remaining) { _ in })
        }
        return [
            Section("权限审批  /  创建与写入", [
                card("备忘录 · 文件夹和内容", "notes_create", "文件夹「项目」", ["新建「评审纪要」", "下周验证新方案"], remaining: 2),
                card("日程 · 时间、日期与地点", "calendar_create_event", "日历「工作」",
                     ["新建「原型讨论」", "2026-12-28T06:00:00Z – 2026-12-28T07:00:00Z", "地点：会议室 A"]),
                card("提醒 · 列表和到期时间", "reminders_create", "提醒列表「项目」", ["新建提醒「发送会议邀请」", "到期：2026-12-28T01:00:00Z"]),
                card("信息草稿 · 收件人", "messages_prepare_draft", "Messages：小林", ["草稿：会议材料已整理好"])
            ]),
            Section("权限审批  /  修改与删除", [
                Sample("日程 · 字段和时间前后对比", ChatApprovalCardView(request: update) { _ in }),
                card("记忆 · 新值与原值", "memory_correct", "记忆「每周一上午提醒」", ["改为：每周三下午提醒"]),
                card("重复日程 · 仅删除本次", "calendar_delete_event", "日程「小组例会」",
                     ["删除 2026-12-28T06:00:00Z 的这次日程"], note: "此次只删除重复日程中的这一次"),
                card("记忆 · 删除确认", "memory_forget", "记忆「偏好晚间通知」", ["删除这一行"])
            ]),
            Section("权限审批  /  命令与外部请求", [
                card("终端 · 命令与工作目录", "skill_run", "swift test --filter CalendarTests", ["工作目录：~/Projects/Calendar"], title: "运行命令？"),
                card("MCP · 外部请求与参数", "mcp_project", "项目管理", ["名称：日程优化", "负责人：小林", "优先级：高"], external: true, title: "创建任务？"),
                card("快捷指令 · 输入", "shortcuts_run", "快捷指令「整理周报」", ["输入：本周评审纪要"]),
                card("浏览器 · 标签与页面地址", "chrome_activate_tab", "", ["切换到「Asky 文档」", "https://asky.work/docs"])
            ]),
            Section("权限审批  /  追加与通用操作", [
                card("备忘录 · 追加", "notes_append", "备忘录「评审纪要」（项目）", ["追加：本周五前完成复核"]),
                card("记忆 · 保存", "memory_save", "工作偏好", ["内容：优先使用简体中文"]),
                card("系统操作 · 单次确认", "system_actions_confirm_run", "锁定屏幕", []),
                card("快速链接 · 删除", "quicklinks_delete", "设计看板", ["链接：https://example.com/design"])
            ])
        ]
    }

    static var results: [Section] {
        typealias Row = ToolResultCard.DetailRow
        typealias Action = ToolResultCard.Action
        let memory = Action(kind: .openMemoryFile, label: "查看记忆")
        let notes = Action(kind: .openNotes, label: "打开备忘录")
        let calendar = Action(kind: .openCalendar, label: "查看日历")
        let reminders = Action(kind: .openReminders, label: "查看提醒事项")
        let maps = Action(kind: .openMaps, label: "打开地图")
        let lines = ToolResultDiffContent(before: "项目偏好\n每周一上午提醒\n例会使用会议室 A\n记录评审结论",
                                          after: "项目偏好\n每周三下午提醒\n例会使用会议室 B\n记录评审结论\n同步设计稿")
        let inline = ToolResultDiffContent(before: "原型版本 1.0，周一发布", after: "原型版本 1.1，周三发布")
        func card(_ name: String, _ kind: ToolResultCard.Kind, _ source: DataSourceID, _ category: String,
                  _ headline: String, _ text: String = "", subtitle: String? = nil, metadata: [String] = [],
                  rows: [Row] = [], action: Action? = nil, diff: ToolResultDiffContent? = nil) -> Sample {
            let item = ToolResultCard(id: name, kind: kind, source: source, categoryTitle: category, headline: headline,
                                      title: text, subtitle: subtitle, metadata: metadata, rows: rows, action: action)
            precondition(ChatCardTitle.normalizePlain(category) == category && !category.isEmpty)
            precondition(Self.expectedSources(for: kind).contains(item.source), "Incorrect source for \(name)")
            return Sample(name, ToolResultCardView(card: item, diffContent: diff))
        }
        func expanded(_ title: String, _ diff: ToolResultDiffContent) -> Sample {
            Sample(title, ChatCardDiffView(title: title, diffContent: diff)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: ChatCardTokens.outerCornerRadius)))
        }
        let entries = ["偏好中文回复", "会议前十分钟提醒", "默认使用工作日历", "周五整理本周纪要",
                       "项目文件按日期归档", "周三下午评审", "导出为 PDF"].map { Row(title: $0) }
        return [
            Section("改动对比  /  入口与展开内容", [
                card("记忆 · 双按钮", .memory, .memory, "更新记忆", "记忆已更新", "每周三下午提醒", action: memory, diff: lines),
                expanded("逐行增删", lines),
                card("文本片段 · 双按钮", .snippet, .snippets, "文本片段", "发布通知", inline.after,
                     action: .init(kind: .copyText, label: "复制内容"), diff: inline),
                expanded("行内文字对比", inline)
            ]),
            Section("记忆  /  单条、批量与折叠", [
                card("新增 · 单条", .memory, .memory, "记忆", "已记住", "偏好中文回复", action: memory),
                card("新增 · 超过五条", .memory, .memory, "记忆", "已记住 7 条", rows: entries, action: memory),
                card("更新 · 合并条目", .memory, .memory, "更新记忆", "已更新 3 条记忆", rows: Array(entries.suffix(3)), action: memory),
                card("移除 · 合并条目", .memory, .memory, "记忆", "已移除 2 条记忆", rows: Array(entries.prefix(2)), action: memory)
            ]),
            Section("日历与提醒  /  时间结构", [
                card("创建或修改 · 定时日程", .calendarEvent, .calendar, "工作日历", "14:00 – 15:30", "产品设计评审",
                     subtitle: "12月28日 周一", metadata: ["会议室 A"], action: calendar),
                card("全天日程", .calendarEvent, .calendar, "日历", "12月29日 周二", "项目发布日", subtitle: "全天", action: calendar),
                card("日程列表 · 跨日期", .calendarSchedule, .calendar, "日历日程", "",
                     rows: [.init(title: "设计评审", subtitle: "会议室 A", badge: "14:00 – 15:30", dateLabel: "12月28日 周一"),
                            .init(title: "项目发布", badge: "全天", dateLabel: "12月29日 周二")], action: calendar),
                card("提醒列表 · 有无到期时间", .reminderList, .reminders, "提醒事项", "",
                     rows: [.init(title: "发出邀请", trailing: "09:30", dateLabel: "12月28日 周一"),
                            .init(title: "整理纪要", badge: "项目")], action: reminders)
            ]),
            Section("个人事务  /  摘要与追加", [
                card("单条提醒", .reminder, .reminders, "提醒事项", "09:00", "发出邀请", subtitle: "12月28日 周一", action: reminders),
                card("备忘录 · 新建", .note, .notes, "备忘录", "评审纪要", "本周先完成新原型", action: notes),
                card("备忘录 · 追加与对比", .note, .notes, "已追加备忘录", "评审纪要", "周五前复核", action: notes,
                     diff: .init(before: "完成新原型", after: "完成新原型\n周五前复核")),
                card("信息草稿", .messagesDraft, .messages, "信息草稿", "小林", "评审时间改到周三下午",
                     action: .init(kind: .openMessagesDraft, label: "在信息中打开"))
            ]),
            Section("地图、快捷指令与计算", [
                card("路线 · 分段与耗时", .mapRoutes, .maps, "路线", "图书馆 → 科技馆",
                     rows: [.init(title: "驾车", subtitle: "8 公里 · 途经江南大道", trailing: "18 分钟"),
                            .init(title: "步行", subtitle: "5 公里", trailing: "62 分钟")], action: maps),
                card("地点 · 地址列表", .mapPlaces, .maps, "地图", "", rows: [.init(title: "市图书馆", subtitle: "江南大道 12 号"),
                      .init(title: "科技馆", subtitle: "滨江路 8 号")], action: maps),
                card("快捷指令", .shortcut, .shortcuts, "快捷指令", "整理周报", "已完成", action: .init(kind: .openShortcuts, label: "打开快捷指令")),
                card("计算与换算", .calculation, .askySettings, "计算与换算", "1,280", "160 × 8", action: .init(kind: .copyText, label: "复制结果"))
            ]),
            Section("检索与剪贴板  /  单条与列表", [
                card("文本片段 · 检索", .snippet, .snippets, "文本片段", "",
                     rows: [.init(title: "评审邀请"), .init(title: "发布通知")]),
                card("书签 · 检索", .bookmark, .chrome, "书签与网页", "",
                     rows: [.init(title: "Asky 使用指南"), .init(title: "快捷指令参考")], action: .init(kind: .openURL, label: "在浏览器中打开")),
                card("网页 · 打开", .bookmark, .chrome, "浏览器", "Asky", "https://asky.work",
                     action: .init(kind: .openURL, label: "在浏览器中打开")),
                card("剪贴板 · 搜索", .clipboardItem, .clipboard, "剪贴板历史", "备忘录", "本周项目计划",
                     action: .init(kind: .copyText, label: "复制内容"))
            ]),
            Section("系统能力  /  操作回执", [
                card("剪贴板 · 写入", .clipboardItem, .clipboard, "剪贴板历史", "已复制到剪贴板", "本周项目计划", action: .init(kind: .copyText, label: "复制内容")),
                card("快速链接", .systemCapability, .quicklinks, "快速链接", "项目看板", "https://example.com/design",
                     action: .init(kind: .openURL, label: "在浏览器中打开")),
                card("窗口管理", .systemCapability, .windowManagement, "窗口管理", "左半屏", "日历"),
                card("系统动作", .systemCapability, .systemActions, "系统动作", "深色模式", "已开启")
            ])
        ]
    }

    static func mediaSections(_ directory: URL) async throws -> [Section] {
        let launcher = try Data(contentsOf: URL(filePath: "docs/assets/launcher.png"))
        let photo = try Data(contentsOf: URL(filePath: "App/Assets.xcassets/ShareCardBackdropLight.imageset/backdrop-light.jpg"))
        let second = try Data(contentsOf: URL(filePath: "App/Assets.xcassets/ShareCardBackdropDark.imageset/backdrop-dark.jpg"))
        let doc = PDFDocument()
        doc.insert(PDFPage(image: NSImage(data: launcher)!)!, at: 0)
        let rtf = NSAttributedString(string: "本周评审纪要\n\n完成时间选择器与输入交互验收。\n周五同步最新设计稿。")
        let rich = try rtf.data(from: NSRange(location: 0, length: rtf.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        func file(_ label: String, _ name: String, _ data: Data?) async throws -> Sample {
            let url = directory.appending(path: name)
            if let data {
                try data.write(to: url)
                let preview = await GeneratedFilePreviewCache.shared.loadPreview(for: url, fileExtension: url.pathExtension)
                precondition(preview.hasVisualStage, name)
            }
            let card = GeneratedFileCard(id: label, fileName: name, path: url.path, byteSize: data?.count ?? 0)
            return Sample(label, ChatGeneratedFileCard(card: card, onPreview: {}, onSave: {}, onCopy: {},
                                                       onOpenExternal: {}, onRevealInFinder: {}))
        }
        let text = "# 产品设计评审\n\n## 本周进展\n- 完成搜索面板的键盘导航\n- 调整深色模式的对比度\n- 整理下一轮测试清单"
        let code = "import SwiftUI\n\nstruct Welcome: View {\n    var body: some View {\n        Text(\"Hello\")\n    }\n}"
        let csv = "项目,负责人,进度\n日历,林,已完成\n搜索,张,评审中\n预览,李,开发中"
        let documents = try await Section("生成文件  /  文档与代码", [
            file("Markdown", "评审纪要.md", Data(text.utf8)), file("源代码", "Welcome.swift", Data(code.utf8)),
            file("表格", "项目进度.csv", Data(csv.utf8)), file("富文本", "本周进展.rtf", rich)
        ])
        let html = "<html><meta charset=utf-8><body style='font:26px system-ui;padding:35px;background:#dae6ff;color:#143064'><h1>Asky</h1>产品设计评审 · 12 月 28 日</body></html>"
        let visuals = try await Section("生成文件  /  视觉预览与降级", [
            file("图片", "背景.jpg", photo), file("PDF 首页", "启动台.pdf", doc.dataRepresentation()),
            file("HTML", "评审邀请.html", Data(html.utf8)), file("文件已移除 · 中段省略", String(repeating: "项目设计评审", count: 5) + ".md", nil)
        ])
        let empty = directory.appending(path: "空文档.txt")
        try Data().write(to: empty)
        let emptyCard = GeneratedFileCard(id: "empty", fileName: empty.lastPathComponent, path: empty.path, byteSize: 0)
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='600' height='240'><rect width='600' height='240' fill='#283C5F'/><circle cx='300' cy='120' r='74' fill='#ACCDFA'/></svg>"
        let special = try await Section("生成文件  /  其他预览结构", [
            file("纯文本", "会议记录.txt", Data("原型评审\n开始时间 14:30\n地点 会议室 A".utf8)),
            file("矢量图片", "图形.svg", Data(svg.utf8)),
            Sample("视频缩略图 · 预览槽", ChatCardFilePreview(preview: .video(NSImage(data: second)!)).frame(width: 328)),
            Sample("存在但无预览内容", ChatGeneratedFileCard(card: emptyCard, onPreview: {}, onSave: {}, onCopy: {},
                                                       onOpenExternal: {}, onRevealInFinder: {}))
        ])
        let base = URL(string: "https://asky.work/")!
        let cover = base.appending(path: "launcher.png")
        ChatLinkCard.storeCoverBitmap(NSImage(data: launcher)!, for: cover)
        let post = ChatLinkService.PostPreview(platform: .weibo, authorName: "设计团队", authorHandle: "studio",
                                              isVerified: true, text: "本周的交互原型已经完成，下一步是键盘操作与深色模式测试。我们会继续核对表格预览、文件分享和提醒事项的操作细节，并在周五汇总大家的反馈，安排下周的可用性测试。", prefersOverCoverImage: true)
        func link(_ name: String, _ path: String, _ title: String, image: URL? = nil, post: ChatLinkService.PostPreview? = nil,
                  description: String? = nil) -> Sample {
            let url = base.appending(path: path)
            ChatLinkService.shared.seed(url: url, title: title, siteName: "Asky", publishedAt: "2026-12-26",
                                        description: description, image: image, markCompleted: true, post: post)
            return Sample(name, ChatLinkCard(url: url, allowsCopy: true, messageID: name))
        }
        let links = Section("链接  /  四种展示模式", [
            link("封面大图", "launcher", "Asky 快速搜索与 AI 助手", image: cover),
            link("无封面 · 紧凑", "guide", "快捷键使用指南"),
            link("摘要 · 站点元信息", "article", "如何组织项目文件", description: "按日期、主题和版本整理项目文件，保留最近一次评审后的所有决策和交付内容。"),
            link("社交帖子 · 作者与认证", "post", "设计进展", post: post)
        ])
        let urls = ["guide", "article"].map { base.appending(path: $0) }
        let photos = [ChatGalleryImage(url: base.appending(path: "light.jpg"), label: "晨光", sourceURL: urls[0]),
                      ChatGalleryImage(url: base.appending(path: "dark.jpg"), label: "夜色", sourceURL: urls[1])]
        try await ChatImageService.shared.seedImageData(photo, for: photos[0].url)
        try await ChatImageService.shared.seedImageData(second, for: photos[1].url)
        let metadata = Dictionary(uniqueKeysWithValues: urls.map { ($0, ChatLinkService.shared.cachedPreview(for: $0)!) })
        let sources = ChatSourcePreview(sources: urls, metadata: metadata, onOpen: { _ in })
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: ChatSourcePreview.cornerRadius))
        let citation = "快捷键支持自定义。[1](https://asky.work/guide) [2](https://asky.work/article)"
        return [documents, visuals, special, links, Section("来源与图片  /  引用、浮层和画廊", [
            Sample("正文 · 多来源胶囊", ChatMarkdownView(text: citation).environment(\.chatMarkdownInBubble, true)),
            Sample("来源列表 · 展开内容", sources),
            Sample("单图 · 下载和来源", ChatImageGallery(images: [photos[0]])),
            Sample("多图 · 横向浏览", ChatImageGallery(images: photos))
        ])]
    }

    static func forms(_ scheme: ColorScheme) -> [Section] {
        typealias Field = ChatForm.Field
        func field(_ kind: Field.Kind, _ label: String, _ options: [String]? = nil, custom: Bool = false) -> Field {
            Field(id: label, type: kind, label: label, required: true, options: options,
                  allowCustom: custom, components: nil, defaultValue: nil)
        }
        func form(_ label: String, _ fields: [Field], _ values: [[String]], active: Bool = true, complete: Bool = true) -> Sample {
            let answers = Dictionary(uniqueKeysWithValues: zip(fields, values).map { ($0.id, $1) })
            let form = ChatForm(title: nil, fields: fields, isComplete: complete)
            if complete && fields.count == values.count { precondition(form.accepts(answers), label) }
            return Sample(label, ChatFormView(form: form, values: .constant(answers), active: active, hasProse: false, submit: {})
                .chatCardReply(.init(.solo, structured: true), scheme: scheme), form: form)
        }
        let radio = field(.radio, "安排在哪一天？", ["周一", "周三", "周五"], custom: true)
        let multi = field(.multi, "需要准备哪些材料？", ["原型", "评审纪要", "数据报表"])
        let text = field(.text, "会议地点")
        return [Section("澄清与表单  /  选择、输入与提交", [
            form("单选 · 选择即提交", [radio], []),
            form("自由补充 · 展开输入", [radio], [["下周二"]]),
            form("多选和文本 · 可提交", [multi, text], [["原型", "评审纪要"], ["会议室 A"]]),
            form("已答 · 只读回显", [multi, text], [["原型"], ["会议室 B"]], active: false)
        ]), Section("表单  /  时间与边界状态", [
            form("日期、时间与时长", [field(.date, "日期"), field(.time, "开始时间"), field(.duration, "持续时长")],
                 [["2026-12-28"], ["14:30"], ["25:00"]]),
            form("日期范围与时间范围", [field(.dateRange, "项目周期"), field(.timeRange, "工作时间")],
                 [["2026-12-28 – 2026-12-31"], ["09:00 – 18:00"]]),
            form("日期时间与跨日区间", [field(.datetime, "提醒时间"), field(.datetimeRange, "活动时间")],
                 [["2026-12-28 14:00"], ["2026-12-28 14:30 – 2026-12-29 09:30"]]),
            form("缺少必填值 · 禁用", [text], [])
        ]), Section("表单与结构槽  /  降级和复用", [
            form("未生成完整 · 回退", [text], [], active: false, complete: false),
            form("未作答 · 只读时间", [field(.datetime, "提醒时间")], [], active: false),
            Sample("长路径 · 键值与修改徽章", ChatCardShell(identifier: "catalog-property") {
                ChatCardHeader(title: .plain("项目文件"), trailing: .badge("修改"))
            } content: {
                ChatCardProperty(label: "路径", text: "~/Projects/Design/" + String(repeating: "评审资料/", count: 12) + "设计评审.pdf", isFileName: true)
            }),
            Sample("空正文 · 仅标题", ChatCardShell(identifier: "catalog-header") {
                ChatCardHeader(title: .plain("已完成"), trailing: .badge("已同步"))
            })
        ])]
    }

    static func richContent(_ scheme: ColorScheme) -> [Section] {
        func markdown(_ name: String, _ text: String) -> Sample {
            Sample(name, ChatMarkdownView(text: text).environment(\.chatMarkdownInBubble, true)
                .chatCardReply(.init(.solo, structured: ChatCardReplySurface.hasRichBlock(text)), scheme: scheme))
        }
        let ticks = String(repeating: "`", count: 3)
        let code = (1...12).map { "let day\($0) = \($0 * 15)" }.joined(separator: "\n")
        let table = "| 阶段 | 负责人 | 日期 |\n| --- | --- | ---: |\n| 原型 | 小林 | 12/28 |\n| 评审 | 小张 | 12/29 |\n| 交付 | 小李 | 12/31 |"
        let graph = "flowchart LR\nA[原型] --> B[评审]\nB --> C[交付]"
        let banner = ReminderBannerItem(source: "日历", timeLabel: "现在", title: "产品设计评审",
                                        body: "14:00 – 15:30\n会议室 A", actions: [.init(title: "稍后提醒"), .init(title: "查看日程", prominent: true)])
        let png = ChatShareCardRenderer.renderPNG(text: "## 评审纪要\n\n原型已完成，下周三评审。\n\n- 验证键盘导航\n- 复核浅色与深色模式",
                                                appearance: scheme == .dark ? .dark : .light)!
        return [Section("富内容  /  原生渲染与操作栏", [
            markdown("表格 · 预览和复制", table),
            markdown("长代码 · 预览和复制", "\(ticks)swift\n\(code)\n\(ticks)"),
            markdown("Mermaid · 图表和源码切换", "\(ticks)mermaid\n\(graph)\n\(ticks)"),
            markdown("短代码 · 嵌入正文", "读取项目的测试结果\n\n\(ticks)sh\nswift test\n\(ticks)")
        ]), Section("对话状态  /  轻量提示", [
            Sample("SOUL.md · 人设更新", ChatStatusBubble(text: "已更新助理人设", isError: false, grouping: .solo)),
            Sample("处理中 · 等待说明", ChatTypingBubble(status: .init(text: "正在整理评审资料", kind: .working), animated: false)),
            Sample("响应异常 · 等待提示", ChatTypingBubble(status: .init(text: "响应时间较长", kind: .suspectedStall), animated: false)),
            Sample("错误反馈", ChatStatusBubble(text: "连接已中断", isError: true, grouping: .solo))
        ]), Section("扩展场景  /  消息、提醒和分享", [
            markdown("普通回复 · 引用与列表", "## 评审纪要\n\n> 本周确认交付范围\n\n1. 整理草稿\n2. 更新日程"),
            Sample("相邻气泡 · 连续圆角", VStack(alignment: .leading, spacing: 4) {
                ChatStatusBubble(text: "已更新助理人设", isError: false, grouping: .init(connectsAbove: false, connectsBelow: true))
                ChatStatusBubble(text: "已停止", isError: false, grouping: .init(connectsAbove: true, connectsBelow: false))
            }),
            Sample("独立提醒 · 卡片内容", ReminderBannerCard(item: banner, contentVisible: true, isDismissing: false,
                    foldedHeight: nil, onDismiss: {}, onHeight: { _ in }).frame(width: ReminderBannerCenter.width)
                    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: ChatCardTokens.reminderRadius))),
            Sample("分享 · 导出图", Image(nsImage: NSImage(data: png)!).resizable().scaledToFit().frame(width: 350))
        ])]
    }
}

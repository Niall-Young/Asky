import AppKit
import Contracts
import LocalStore
import SwiftUI
import Theme

@main @MainActor
enum CalendarStreamRegression {
    static func main() async throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        let model = AgentModel(app: app)
        let store = ConversationStore(app.store)
        let cid = try store.create(title: "Calendar")
        await model.open(cid)
        let event: JSONValue = ["title": "预备团集训", "calendar": "排练", "location": "四楼展厅",
                                "start": "2027-01-03T08:30:00+08:00", "end": "2027-01-03T11:30:00+08:00"]
        func call(_ tool: String, _ id: String, _ turn: String) -> ActionRequest {
            let req = ActionRequest(requestID: id, tool: tool, arguments: [:], taskID: turn,
                                    origin: .agent(sessionID: cid), intent: .explicitRequest)
            model.handle(.toolCall(taskID: turn, req), conversationID: cid)
            return req
        }
        func group(_ id: String) -> ChatResponseGroup {
            ChatResponseGroup(id: id, items: model.items.filter { $0.responseID == id }, isRunning: model.isRunning)
        }
        model.beginResponse(taskID: "first")
        _ = call("calendar_search_events", "read", "first")
        model.handle(.toolResult(taskID: "first", ExecutionResult(requestID: "read", status: .completed, output: .array([event]))), conversationID: cid)
        precondition(group("first").content.isEmpty)
        for (i, name) in ["calendar_create_event", "calendar_update_event"].enumerated() {
            let id = "item-\(i)"
            _ = call(name, id, "first")
            precondition(group("first").content.count == i)
            model.handle(.toolResult(taskID: "first", ExecutionResult(requestID: id, status: .completed, readback: event)), conversationID: cid)
            let active = group("first")
            precondition(active.content.count == i + 1 && active.showsThinkingIndicator)
            precondition(active.content.allSatisfy(\.isLiveCalendarResult))
            precondition(!TranscriptReplyTransition.hasReplyContent(in: active))
        }
        model.handle(.message(taskID: "first", "已保存"), conversationID: cid)
        model.handle(.taskState(taskID: "first", .completed), conversationID: cid)
        model.finishTask(conversationID: cid)
        let ids = group("first").content.map(\.id)
        precondition(ids.count == 4 && ids.prefix(2) == ["item-0", "item-1"] && ids.last == "read")
        precondition(group("first").content[2].kind == .assistant)
        await model.open(cid)
        precondition(group("first").content.map(\.id) == ids)
        model.beginResponse(taskID: "stop")
        let action = call("calendar_create_event", "unknown", "stop")
        model.handle(.toolResult(taskID: "stop", ExecutionResult(requestID: action.requestID, status: .pendingVerification)), conversationID: cid)
        model.handle(.taskState(taskID: "stop", .pendingVerification), conversationID: cid)
        model.finishTask(conversationID: cid)
        let warning = NSLocalizedString("部分日程未能确认，请先查看日历，避免重复添加", comment: "")
        precondition(group("stop").content.map(\.text) == [warning])
        await model.open(try store.create(title: "Other"))
        model.reconcileInterruptedTool(action, result: ExecutionResult(requestID: action.requestID, status: .completed, readback: event), conversationID: cid)
        precondition(model.items.isEmpty)
        await model.open(cid)
        let stopped = group("stop")
        precondition(stopped.content.count == 2 && stopped.content[0].isLiveCalendarResult)
        let stop = NSLocalizedString("已停止", comment: "")
        precondition(stopped.content[1].text == stop)
        model.beginResponse(taskID: "verified")
        _ = call("calendar_create_event", "saved", "verified")
        model.handle(.toolResult(taskID: "verified", ExecutionResult(requestID: "saved", status: .completed, readback: event)), conversationID: cid)
        _ = call("calendar_search_events", "lookup", "verified")
        model.handle(.toolResult(taskID: "verified", ExecutionResult(requestID: "lookup", status: .cancelled)), conversationID: cid)
        model.handle(.taskState(taskID: "verified", .cancelled), conversationID: cid)
        model.finishTask(conversationID: cid)
        let verified = group("verified")
        precondition(!verified.showsThinkingIndicator && verified.content.count == 2)
        precondition(verified.content[0].id == "saved" && verified.content[1].text == stop)
        model.beginResponse(taskID: "failed")
        _ = call("calendar_update_event", "rejected", "failed")
        model.handle(.toolResult(taskID: "failed", ExecutionResult(requestID: "rejected", status: .rejected)), conversationID: cid)
        precondition(group("failed").content.isEmpty)
        model.handle(.error(taskID: "failed", "网络请求超时"), conversationID: cid)
        model.handle(.taskState(taskID: "failed", .failed), conversationID: cid)
        model.finishTask(conversationID: cid)
        precondition(group("failed").content.map(\.kind) == [.error])
        let layout = ChatTranscriptBubbleLayout.resolve([stopped])[0]
        precondition(layout.itemGroupings[1].connectsAbove && layout.itemGroupings[0].connectsBelow)
        precondition(AgentLayout.message.size == 14 && AgentLayout.message.lineHeight == 22)
        for scheme in [ColorScheme.light, .dark] {
            let view = VStack(alignment: .leading, spacing: 4) {
                ChatStatusBubble(text: stop, isError: false, grouping: .solo)
                ChatStatusBubble(text: warning, isError: false, grouping: layout.itemGroupings[0])
                ChatStatusBubble(text: NSLocalizedString("AI 服务意外中断，未能完成回复，请重试", comment: ""),
                                 isError: true, grouping: layout.itemGroupings[1])
            }
            .padding(16).frame(width: 300).background(scheme == .dark ? Color.black : Color.white)
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage, image.width == 600, image.height >= 280 else {
                preconditionFailure("Expected a complete offscreen render")
            }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            try data.write(to: URL(filePath: "build/calendar-status-\(scheme).png"))
        }
        await app.shutdown()
        precondition(!application.isActive && !application.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("Calendar streaming, cancellation, late readback, history and light/dark status bubbles passed")
    }
}

import Contracts
import Foundation
import LocalStore
import ToolService

struct ScriptCommandTool: ToolAdapter {
    let config: AskyBuiltinToolsConfig
    let operation: ScriptTool
    private var store: ScriptCommandStore { ScriptCommandStore(config.store) }

    var executionTimeout: Duration? { operation == .run ? .seconds(35) : nil }

    var definition: ToolDefinition {
        if operation == .run {
            return ToolDefinition(name: operation.rawValue, summary: CoreLocalization.text("运行快捷脚本"),
                                  inputSchema: Args.schema(["id": Args.stringProp, "argument": Args.stringProp], required: ["id"]),
                                  source: .launcher, effect: .write, writeKind: .handoff,
                                  confirmation: .always, externallyExposable: false)
        }
        if operation == .list {
            return ToolDefinition(name: operation.rawValue, summary: CoreLocalization.text("查询本机快捷脚本"),
                                  inputSchema: Args.schema([:], required: []), source: .launcher,
                                  effect: .read, confirmation: .never, externallyExposable: false)
        }
        let updating = operation == .update
        var properties: [String: JSONValue] = [
            "title": Args.stringProp, "script": Args.stringProp,
            "interpreter": ["type": "string", "enum": .array(ScriptCommand.Interpreter.allCases.map { .string($0.rawValue) })],
            "outputMode": ["type": "string", "enum": .array(ScriptCommand.OutputMode.allCases.map { .string($0.rawValue) })],
            "argumentPlaceholder": Args.stringProp, "workingDirectory": Args.stringProp
        ]
        if updating { properties["id"] = Args.stringProp }
        return ToolDefinition(name: operation.rawValue,
                              summary: updating ? CoreLocalization.text("更新快捷脚本，确认后保存但不执行") : CoreLocalization.text("创建快捷脚本，确认后保存但不执行"),
                              inputSchema: Args.schema(properties, required: updating ? ["id"] : ["title", "script"]),
                              source: .launcher, effect: .write, writeKind: updating ? .modify : .create,
                              confirmation: .always, externallyExposable: false)
    }

    private func draft(_ args: JSONValue) throws -> ScriptCommand {
        var item = ScriptCommand()
        if operation == .update {
            guard let id = UUID(uuidString: try Args.requiredString(args, "id")),
                  let existing = try store.command(id: id) else {
                throw ToolError(.invalidArguments, CoreLocalization.text("快捷脚本或参数无效"))
            }
            item = existing
        }
        if operation == .create || args["title"] != nil { item.title = try Args.requiredString(args, "title") }
        if let script = args["script"]?.stringValue { item.script = script }
        guard let interpreter = ScriptCommand.Interpreter(rawValue: args["interpreter"]?.stringValue ?? item.interpreter.rawValue),
              let mode = ScriptCommand.OutputMode(rawValue: args["outputMode"]?.stringValue ?? item.outputMode.rawValue)
        else { throw ToolError(.invalidArguments, CoreLocalization.text("快捷脚本或参数无效")) }
        item.interpreter = interpreter
        item.outputMode = mode
        if let value = args["argumentPlaceholder"]?.stringValue { item.argumentPlaceholder = value }
        if let value = args["workingDirectory"]?.stringValue { item.workingDirectory = value }
        item.updatedAt = Date()
        guard item.isValid else { throw ToolError(.invalidArguments, CoreLocalization.text("快捷脚本或参数无效")) }
        return item
    }

    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        if operation == .run { return try runRequest(arguments).preview }
        return confirmation(try draft(arguments))
    }

    private func runRequest(_ args: JSONValue) throws -> (item: ScriptCommand, argument: String?, preview: ConfirmationPreview) {
        let argument = args["argument"]?.stringValue
        guard let id = UUID(uuidString: try Args.requiredString(args, "id")),
              let item = try store.command(id: id), item.isEnabled,
              item.requiresArgument == (argument?.isEmpty == false) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("快捷脚本或参数无效"))
        }
        var changes = [item.effectiveInterpreter]
        if let path = item.workingDirectory { changes.append(path) }
        let preview = ConfirmationPreview(target: item.title, changes: changes, note: argument,
                                          title: CoreLocalization.text("运行快捷脚本"), details: item.script)
        return (item, argument, preview)
    }

    private func confirmation(_ item: ScriptCommand) -> ConfirmationPreview {
        var changes = [item.effectiveInterpreter]
        if let path = item.workingDirectory, !path.isEmpty { changes.append(path) }
        return ConfirmationPreview(target: item.title, changes: changes,
                                   title: operation == .create ? CoreLocalization.text("新建快捷脚本") : CoreLocalization.text("编辑快捷脚本"),
                                   details: item.script)
    }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        if operation == .list {
            let rows: [JSONValue] = try store.all().map { item in
                ["id": .string(item.id.uuidString), "title": .string(item.title), "script": .string(item.script),
                 "interpreter": .string(item.interpreter.rawValue), "outputMode": .string(item.outputMode.rawValue),
                 "workingDirectory": .string(item.workingDirectory ?? ""), "argumentPlaceholder": .string(item.argumentPlaceholder ?? ""),
                 "isEnabled": .bool(item.isEnabled)]
            }
            return AdapterOutput(output: ["scripts": .array(rows)])
        }
        if operation == .run {
            let request = try runRequest(arguments)
            guard ScriptTool.approvedPreview == request.preview else {
                throw ToolError(.conflict, CoreLocalization.text("脚本已更改，请重新确认"))
            }
            let run = await ScriptCommandRunner.runRecorded(request.item, argument: request.argument, in: config.store)
            _ = try run.result.get()
            var response: [String: JSONValue] = ["exitCode": .number(Double(run.record.exitCode)), "output": .string(run.record.output)]
            if let error = run.persistenceError { response["historyError"] = .string(error) }
            return AdapterOutput(output: .object(response))
        }
        let saved = try config.store.db.transaction {
            let item = try draft(arguments)
            guard ScriptTool.approvedPreview == confirmation(item) else {
                throw ToolError(.conflict, CoreLocalization.text("脚本已更改，请重新确认"))
            }
            try store.upsert(item)
            return item
        }
        config.onScriptsChanged?()
        return AdapterOutput(output: ["id": .string(saved.id.uuidString), "title": .string(saved.title)],
                             targets: [TargetRef(kind: "script", identifier: saved.id.uuidString)])
    }
}

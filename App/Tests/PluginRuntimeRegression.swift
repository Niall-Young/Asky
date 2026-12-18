import Foundation

@main
struct PluginRuntimeRegression {
    static func connection() -> NSXPCConnection {
        let connection = NSXPCConnection(serviceName: "app.kulahere.KulaHere.PluginRuntime")
        connection.remoteObjectInterface = NSXPCInterface(with: PluginRuntimeProtocol.self)
        connection.resume()
        return connection
    }

    static func envelope(_ client: NSXPCConnection, _ source: Data?, _ event: [String: Any]) throws -> [String: String] {
        let semaphore = DispatchSemaphore(value: 0)
        var response: Data?
        let proxy = client.remoteObjectProxyWithErrorHandler { error in print("Runtime:", error); semaphore.signal() } as! PluginRuntimeProtocol
        proxy.render(source, event: try JSONSerialization.data(withJSONObject: event)) {
            response = $0
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 16) == .success else { throw CocoaError(.xpcConnectionInterrupted) }
        guard let response else { throw CocoaError(.xpcConnectionInterrupted) }
        return try JSONDecoder().decode([String: String].self, from: response)
    }

    static func request(_ client: NSXPCConnection, _ source: Data?, _ event: [String: Any]) throws -> [String: Any]? {
        let result = try envelope(client, source, event)
        guard result["status"] == "ok", let page = result["page"] else {
            print(result)
            throw CocoaError(.executableLoad)
        }
        return try JSONSerialization.jsonObject(with: Data(page.utf8)) as? [String: Any]
    }

    static func main() {
        do { try run() } catch { print("Plugin runtime failed", error); exit(1) }
    }
    static func run() throws {
        let program = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let initial: [String: Any] = ["type":"search", "query":"", "selection":0, "settings":[:], "state":[:]]
        let client = connection()
        let start = Date()
        guard let list = try request(client, program, initial), list["type"] as? String == "list",
              let actions = list["actions"] as? [[String: Any]], let create = actions.first?["value"] else {
            throw CocoaError(.executableLoad)
        }
        print("Cold render (ms)", Date().timeIntervalSince(start) * 1000)
        func action(_ value: Any, _ values: [String: String]) throws -> [String: Any]? {
            try request(client, nil, initial.merging(["type":"action", "value":value, "values":values]) { _, new in new })
        }
        guard let form = try action(create, [:]), form["type"] as? String == "form",
              let fields = form["actions"] as? [[String: Any]], let save = fields.first?["value"],
              let saved = try action(save, ["name":"Example", "url":"https://example.org", "category":"Test"]),
              let rows = saved["items"] as? [[String: Any]], rows.first?["title"] as? String == "Example" else {
            throw CocoaError(.coderReadCorrupt)
        }
        let errors = connection()
        let script = Data(#"let first = true; function askyRender(){ if(first){first=false; throw Error('once')} return '{"type":"detail"}' }"#.utf8)
        guard try envelope(errors, nil, initial)["status"] == "notLoaded",
              try envelope(errors, Data(count: 2_097_153), initial)["status"] == "tooLarge",
              try envelope(errors, script, initial)["message"]?.contains("once") == true,
              try request(errors, nil, initial)?["type"] as? String == "detail" else {
            throw CocoaError(.executableLoad)
        }
        errors.invalidate()
        print("Saved entry and recovered from JS exception. Running watchdog")
        let loop = connection()
        guard try envelope(loop, Data("function askyRender(){while(true){}}".utf8), initial)["message"] == "Execution timed out",
              let same = try request(client, nil, initial)?["items"] as? [[String: Any]],
              same.first?["title"] as? String == "Example" else {
            throw CocoaError(.executableLoad)
        }
        loop.invalidate()
        client.invalidate()
        print("Reconnecting")
        let recovered = connection()
        guard try request(recovered, program, initial)?["type"] as? String == "list" else { throw CocoaError(.executableLoad) }
        recovered.invalidate()
        print("XPC list, form, storage, watchdog and recovery passed")
    }
}

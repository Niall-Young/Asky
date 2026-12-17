import Foundation

@main
struct PluginRuntimeRegression {
    static func connection() -> NSXPCConnection {
        let connection = NSXPCConnection(serviceName: "app.kulahere.KulaHere.PluginRuntime")
        connection.remoteObjectInterface = NSXPCInterface(with: PluginRuntimeProtocol.self)
        connection.resume()
        return connection
    }

    static func request(_ client: NSXPCConnection, _ source: Data?, _ event: [String: Any]) throws -> [String: Any]? {
        let semaphore = DispatchSemaphore(value: 0)
        var response: Data?
        let proxy = client.remoteObjectProxyWithErrorHandler { error in print("Runtime:", error); semaphore.signal() } as! PluginRuntimeProtocol
        proxy.render(source, event: try JSONSerialization.data(withJSONObject: event)) {
            response = $0
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 16) == .success else { throw CocoaError(.xpcConnectionInterrupted) }
        guard let response else { return nil }
        return try JSONSerialization.jsonObject(with: response) as? [String: Any]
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
        client.invalidate()
        print("Saved entry. Running watchdog")
        let loop = connection()
        guard try request(loop, Data("function askyRender(){while(true){}}".utf8), initial) == nil else {
            throw CocoaError(.executableLoad)
        }
        loop.invalidate()
        print("Reconnecting")
        let recovered = connection()
        guard try request(recovered, program, initial)?["type"] as? String == "list" else { throw CocoaError(.executableLoad) }
        recovered.invalidate()
        print("XPC list, form, storage, watchdog and recovery passed")
    }
}

import Foundation
import JavaScriptCore

// No host objects, file paths, environment variables or JSExport bridges enter JS.
final class Runtime: NSObject, PluginRuntimeProtocol {
    private let context = JSContext()!
    private let queue = DispatchQueue(label: "asky.plugin.javascript")

    func render(_ source: Data?, event: Data, reply: @escaping (Data?) -> Void) {
        queue.async { [self] in
            // An infinite loop cannot service a cancellation message on this queue.
            let timeout = DispatchWorkItem { _exit(70) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2, execute: timeout)
            defer { timeout.cancel() }
            if let source {
                guard source.count <= 2_097_152, let code = String(data: source, encoding: .utf8) else { reply(nil); return }
                context.evaluateScript(code)
            }
            guard context.exception == nil, event.count <= 1_048_576,
                  let input = String(data: event, encoding: .utf8),
                  let render = context.objectForKeyedSubscript("askyRender"),
                  let value = render.call(withArguments: [input]), context.exception == nil,
                  value.isString, let output = value.toString()?.data(using: .utf8),
                  output.count <= 1_048_576 else { reply(nil); return }
            reply(output)
        }
    }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: PluginRuntimeProtocol.self)
        connection.exportedObject = Runtime()
        connection.resume()
        return true
    }
}

let delegate = Delegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()

import Foundation
import JavaScriptCore

// No host objects, file paths, environment variables or JSExport bridges enter JS.
final class Runtime: NSObject, PluginRuntimeProtocol {
    private let context = JSContext()!
    private let queue = DispatchQueue(label: "asky.plugin.javascript")

    // JavaScriptCore exports these C functions on macOS without Swift declarations.
    // Fail closed if unavailable. Each connection has its own JSContextGroup.
    private typealias Timeout = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetLimit = @convention(c) (JSContextGroupRef, Double, Timeout?, UnsafeMutableRawPointer?) -> Void
    private typealias ClearLimit = @convention(c) (JSContextGroupRef) -> Void
    private static let setLimit = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit")
        .map { unsafeBitCast($0, to: SetLimit.self) }
    private static let clearLimit = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupClearExecutionTimeLimit")
        .map { unsafeBitCast($0, to: ClearLimit.self) }

    func render(_ source: Data?, event: Data, reply: @escaping (Data?) -> Void) {
        queue.async { [self] in
            func respond(_ status: String, _ message: String = "", page: String = "") {
                reply(try? JSONSerialization.data(withJSONObject: ["status": status, "message": message, "page": page]))
            }
            context.exception = nil
            guard event.count <= 1_048_576, (source?.count ?? 0) <= 2_097_152 else { return respond("tooLarge") }
            guard let group = JSContextGetGroup(context.jsGlobalContextRef),
                  let setLimit = Self.setLimit, let clearLimit = Self.clearLimit else {
                return respond("jsError", "Execution limit unavailable")
            }
            let expired = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
            expired.initialize(to: false)
            setLimit(group, 2, { _, flag in
                flag?.assumingMemoryBound(to: Bool.self).pointee = true
                return true
            }, expired)
            defer {
                clearLimit(group)
                expired.deinitialize(count: 1)
                expired.deallocate()
            }
            func failure() {
                if expired.pointee { return respond("jsError", "Execution timed out") }
                let message = context.exception?.toString() ?? "Invalid JavaScript result"
                respond("jsError", String(message.prefix(512)))
            }
            if let source {
                guard let code = String(data: source, encoding: .utf8) else { return respond("jsError", "Invalid UTF-8") }
                context.evaluateScript(code)
                guard !expired.pointee, context.exception == nil else { return failure() }
            }
            guard let render = context.objectForKeyedSubscript("askyRender"), !render.isUndefined else {
                return respond("notLoaded")
            }
            guard let input = String(data: event, encoding: .utf8),
                  let value = render.call(withArguments: [input]), !expired.pointee, context.exception == nil,
                  value.isString, let output = value.toString() else { return failure() }
            guard output.utf8.count <= 1_048_576 else { return respond("tooLarge") }
            respond("ok", page: output)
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

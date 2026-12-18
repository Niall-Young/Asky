import Foundation
import ToolService

/// Install through the real v3 loader without network access or user data.
@MainActor
func installCommandPlugin(_ plugin: SystemPlugin, in app: AppModel, enable: Bool = true) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let manifest = """
    {"id":"\(plugin.id)","name":"fixture","version":"1.0.0","entry":"rules.json","apiVersion":3,"tools":[]}
    """
    let rules: String
    switch plugin {
    case .chrome:
        rules = #"{"commands":{"bookmark":{"keyword":"bm","aliases":["bookmark","书签"]},"tabs":{"keyword":"st","aliases":["tab","tabs","标签页"]}}}"#
    case .colorPicker:
        rules = #"{"commands":{"colorPicker":{"keyword":"co","aliases":["eyedropper","取色"]}}}"#
    case .windows:
        let actions = Dictionary(uniqueKeysWithValues: WindowTilingCommandID.allCases.map { ($0.rawValue, [$0.rawValue]) })
        let data = try JSONSerialization.data(withJSONObject: ["actions": actions, "discovery": ["split"], "menu": ["left-half"]])
        rules = String(decoding: data, as: UTF8.self)
    default:
        preconditionFailure("Expected a standalone command plugin")
    }
    try manifest.write(to: directory.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
    try rules.write(to: directory.appending(path: "rules.json"), atomically: true, encoding: .utf8)
    try await app.tools.plugins.install(localDirectory: directory.path)
    if enable { await app.tools.plugins.setEnabled(plugin.id, true) }
    for _ in 0..<100 {
        if app.systemPlugins.installed(plugin), app.systemPlugins.active(plugin) == enable { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw CocoaError(.fileReadUnknown)
}

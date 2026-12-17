import Foundation

@objc(AskyPluginRuntimeProtocol)
protocol PluginRuntimeProtocol {
    func render(_ source: Data?, event: Data, reply: @escaping (Data?) -> Void)
}

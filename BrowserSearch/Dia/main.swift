import Foundation

// One native messaging process per connected Dia profile, idle until Asky
// submits a request. No listener, polling, or browser profile access.
guard CommandLine.arguments.dropFirst().first == "chrome-extension://cneechjkheckmikpgbdafmopopkcfeim/" else { exit(1) }
let root = BrowserMailbox.dia
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let fd = open(root.path, O_RDONLY)
guard fd >= 0, flock(fd, LOCK_SH) == 0 else { exit(1) }
let events = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
var sent = Set<String>()
@MainActor func sendPending() {
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { exit(0) }
    sent.formIntersection(entries)
    for token in entries where UUID(uuidString: token) != nil && !sent.contains(token) {
        let ready = root.appending(path: token).appending(path: "ready")
        guard let data = try? Data(contentsOf: ready), data.count <= 65536 else { continue }
        sent.insert(token)
        var size = UInt32(data.count).littleEndian
        FileHandle.standardOutput.write(Data(bytes: &size, count: 4) + data)
    }
}
events.setEventHandler { sendPending() }
events.resume()
sendPending()
DispatchQueue.global().async {
    let input = FileHandle.standardInput
    while true {
        let header = input.readData(ofLength: 4)
        guard header.count == 4 else { exit(0) }
        let size = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
        guard size > 0, size <= 1_048_576 else { exit(1) }
        let data = input.readData(ofLength: size)
        guard data.count == size, let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { exit(1) }
        try? BrowserMailbox.reply(message, in: root)
    }
}
dispatchMain()

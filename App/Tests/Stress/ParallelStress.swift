import AppKit
import Contracts

extension StressRun {
    // Producers run independently. Route events through one model on its real main-actor consumer.
    func parallel(_ app: AppModel, chunks: Int, measure: Bool) async throws {
        let model = AgentModel(app: app)
        let lanes = (0..<3).map { model.beginResponse(taskID: "lane-\($0)") }
        defer {
            for lane in lanes {
                lane.replyStream.reset()
                model.releaseLane(lane, completedReplyID: nil)
            }
        }
        guard !model.hasAvailableParallelSlot else { throw StressFailure("Foreground slot limit changed") }
        let probe = measure ? StressProbe(ping: true) : nil
        let start = Tick.now
        let stream = AsyncStream<(Int, Int)> { sink in
            let group = DispatchGroup()
            for lane in 0..<3 {
                DispatchQueue.global(qos: .userInitiated).async(group: group) { @Sendable in
                    for i in 0..<chunks { sink.yield((lane, i)) }
                }
            }
            group.notify(queue: .global()) { @Sendable in sink.finish() }
        }
        var expected = Array(repeating: "", count: 3)
        var counts = Array(repeating: 0, count: 3)
        var times = [Double]()
        for await (index, i) in stream {
            guard counts[index] == i else { throw StressFailure("Dropped chunk") }
            counts[index] += 1
            let part = "lane \(index) · chunk \(i)\n"
            expected[index] += part
            let lane = lanes[index]
            let before = Tick.now
            model.handle(.textDelta(taskID: lane.taskID, part), conversationID: lane.conversationID)
            times.append(elapsed(before))
        }
        guard counts.allSatisfy({ $0 == chunks }), lanes.map(\.streaming) == expected else {
            throw StressFailure("Cross-lane output")
        }
        if let probe {
            rows.append(try await probe.finish("chunk", times, [
                "wallOpsPerSec": 1000 * Double(times.count) / elapsed(start), "lanes": 3]))
        }
    }
}

@testable import AgentHost
import Contracts
import Testing
import ToolService

@Suite(.serialized)
struct BatchDDiscoveryTests {
    @Test func sessionScopedRefreshUsesOnlyAuthorizedSearchResults() {
        var discovery = DesktopDiscovery()
        let all = ["asky_search", "asky_browser", "asky_contacts"].map {
            ToolDefinition(name: $0, summary: "", source: .launcher, effect: .read, confirmation: .never, externallyExposable: false)
        }
        var first = discovery.project(all, session: "a")
        #expect(first.map(\.name) == ["asky_search"])
        let result: JSONValue = ["output": ["results": [
            ["kind": "capability", "tool": "asky_browser"], ["kind": "app", "tool": "asky_contacts"]
        ]]]
        #expect(discovery.append(result, session: "a", available: all, into: &first))
        #expect(!discovery.append(result, session: "a", available: all, into: &first))
        #expect(first.map(\.name) == ["asky_search", "asky_browser"])
        #expect(discovery.project(all, session: "a") == first)
        #expect(discovery.project(all, session: "b") == [all[0]])
        #expect(discovery.project([all[0]], session: "a") == [all[0]])
    }
}

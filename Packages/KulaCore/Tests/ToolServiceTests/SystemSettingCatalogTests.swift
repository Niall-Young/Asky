import Foundation
import Testing
@testable import ToolService

@Suite struct SystemSettingCatalogTests {
    @Test func everySettingIDHasCatalogEntryAndValidPreferenceURL() {
        #expect(SystemSettingCatalog.all.count == SystemSettingID.allCases.count)
        let uniqueIDs = Set(SystemSettingCatalog.all.map(\.id))
        #expect(uniqueIDs.count == SystemSettingID.allCases.count)

        for id in SystemSettingID.allCases {
            let pane = SystemSettingCatalog.pane(for: id)
            #expect(!pane.titleKey.isEmpty)
            #expect(!pane.englishTitle.isEmpty)
            #expect(!pane.iconSymbol.isEmpty)
            #expect(!pane.preferenceURLs.isEmpty)
            for url in pane.preferenceURLs {
                #expect(url.scheme == "x-apple.systempreferences")
            }
        }
    }

    @Test func matchesChineseEnglishPinyinCustomAliasesAndDisabledFilter() {
        let matcher = SystemSettingMatcher()

        let customAliasHits = matcher.match(
            query: "tp",
            customAliases: [.trackpad: "tp"]
        )
        #expect(customAliasHits.first?.pane.id == .trackpad)
        #expect(customAliasHits.first?.isExactAlias == true)

        let englishHits = matcher.match(query: "Touch ID")
        #expect(englishHits.contains { $0.pane.id == .touchIDPassword })

        let menuBarHits = matcher.match(query: "控制中心")
        #expect(menuBarHits.contains { $0.pane.id == .controlCenter })

        let pinyinHits = matcher.match(query: "ckb")
        #expect(pinyinHits.contains { $0.pane.id == .trackpad })

        let disabledHits = matcher.match(
            query: "tp",
            disabledIDs: [.trackpad],
            customAliases: [.trackpad: "tp"]
        )
        #expect(!disabledHits.contains { $0.pane.id == .trackpad })

        let discoveryHits = matcher.match(query: "系统设置")
        #expect(discoveryHits.count == SystemSettingID.allCases.count)
    }

    @Test @MainActor func openSystemSettingTriesFallbackURLOnFailure() {
        var attempted: [String] = []
        let ok = ToolService.openSystemSetting(.vpn) { url in
            attempted.append(url.absoluteString)
            return attempted.count == 2
        }
        #expect(ok == true)
        #expect(attempted.count == 2)
    }
}

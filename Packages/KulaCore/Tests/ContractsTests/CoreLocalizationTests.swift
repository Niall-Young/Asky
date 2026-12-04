import Foundation
import Testing
import Contracts

@Suite struct CoreLocalizationTests {
    @Test func sharedBundleContainsAllBundledLanguagesWithoutAnAppBundle() {
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "en") == "Full calendar access has not been granted")
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "zh-Hans") == "未获得日历完全访问权限")
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "zh-Hant") == "未取得行事曆完整存取權限")
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "ja") == "カレンダーへのフルアクセス許可がありません")
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "ko") == "캘린더 전체 접근 권한이 부여되지 않았습니다")
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "es") == "No se ha concedido acceso completo a Calendario")
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "fr") == "L’accès complet à Calendrier n’a pas été accordé")
        #expect(CoreLocalization.text("未获得日历完全访问权限", language: "pt") == "O acesso total ao Calendário não foi concedido")
        #expect(CoreLocalization.text("尚未在设置中选择允许访问的 Notes 文件夹", language: "en") == "No authorized Notes folders have been selected in Settings")
        #expect(CoreLocalization.text("插件未安装", language: "en") == "The plugin is not installed")
        #expect(CoreLocalization.text("插件未安装", language: "zh-TW") == "外掛未安裝")
        #expect(CoreLocalization.text("插件未安装", language: "ja-JP") == "プラグインがインストールされていません")
        #expect(CoreLocalization.text("插件未安装", language: "ko-KR") == "플러그인이 설치되지 않았습니다")
        #expect(CoreLocalization.text("插件未安装", language: "es-419") == "El plugin no está instalado")
        #expect(CoreLocalization.text("插件未安装", language: "fr-CA") == "L’extension n’est pas installée")
        #expect(CoreLocalization.text("插件未安装", language: "pt-BR") == "O plugin não está instalado")
        #expect(CoreLocalization.normalizedLanguage("zh-Hant-TW") == "zh-Hant")
        #expect(CoreLocalization.normalizedLanguage("zh-HK") == "zh-Hant")
        #expect(CoreLocalization.normalizedLanguage("fr-CA") == "fr")
        #expect(CoreLocalization.normalizedLanguage("pt-BR") == "pt")
    }

    @Test func messageFormattingPreservesNamesPathsAndErrorCodes() {
        let name = "项目：A → B"
        let template = CoreLocalization.text("文件夹「%@」未授权", language: "en")
        #expect(String(format: template, name) == "Folder “项目：A → B” is not authorized")
        let path = "/Users/demo/文档/计划.md"
        let file = CoreLocalization.text("插件文件不存在或路径无效：%@", language: "en")
        #expect(String(format: file, path).hasSuffix(path))
        #expect(ToolError(.permissionDenied, String(format: template, name)).code.rawValue == "permissionDenied")
    }

    @Test func chineseStringsNeverEndWithChineseFullStop() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ContractsTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // KulaCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let resourceDirs = [
            repoRoot.appendingPathComponent("Packages/KulaCore/Sources/Contracts/Resources"),
            repoRoot.appendingPathComponent("App/Resources"),
        ]
        var checkedFiles = 0
        var violations: [String] = []
        for dir in resourceDirs {
            for locale in ["zh-Hans.lproj", "zh-Hant.lproj"] {
                let localeDir = dir.appendingPathComponent(locale)
                guard FileManager.default.fileExists(atPath: localeDir.path) else { continue }
                let files = try FileManager.default.contentsOfDirectory(at: localeDir, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "strings" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for file in files {
                    checkedFiles += 1
                    guard let dict = NSDictionary(contentsOf: file) as? [String: String] else {
                        Issue.record("Failed to parse \(file.path)")
                        continue
                    }
                    for (key, value) in dict {
                        if value.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("。") {
                            violations.append("\(locale)/\(file.lastPathComponent): \(key) = \(value)")
                        }
                    }
                }
            }
        }
        #expect(checkedFiles >= 12)
        #expect(violations.isEmpty, "Chinese system copy must not end with '。':\n\(violations.joined(separator: "\n"))")
    }
}

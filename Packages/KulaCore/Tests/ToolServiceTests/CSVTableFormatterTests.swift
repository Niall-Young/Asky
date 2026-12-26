import Foundation
import Testing
import ToolService

struct CSVTableFormatterTests {
    @Test func escapesCellsAndPadsRecords() {
        let csv = CSVTableFormatter.serialize(headers: ["日期", "天气"], rows: [
            ["a,b", "say \"hi\"", " 多云 "], ["a\r\nb\nc\rd"], [], ["", "晴"]
        ])
        #expect(csv == "日期,天气,\r\n\"a,b\",\"say \"\"hi\"\"\",\" 多云 \"\r\n\"a\nb\nc\nd\",,\r\n,,\r\n,晴,")
    }

    @Test func supportsMissingHeadersAndEmptyTables() {
        #expect(CSVTableFormatter.serialize(headers: [], rows: [[], ["a", "b"]]) == ",\r\na,b")
        #expect(CSVTableFormatter.serialize(headers: [], rows: [[]]) == "")
        #expect(CSVTableFormatter.serialize(headers: ["列"], rows: []) == "列")
    }

    @Test func exportsChineseAsUTF8WithByteOrderMark() {
        let data = CSVTableFormatter.exportData(headers: ["天气"], rows: [["晴转多云"]])
        #expect(data.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: data.dropFirst(3), as: UTF8.self) == "天气\r\n晴转多云")
    }
}

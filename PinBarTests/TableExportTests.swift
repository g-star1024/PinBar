import XCTest
@testable import PinBar

final class TableExportTests: XCTestCase {
    private let table = AIBrowserTable(headers: ["名称", "Price"],
                                       rows: [["A,B", "12"], ["换行\n\"引号\"", "34"], ["<script>&", "56"]])

    func testCSVIsEscapedAndBOMProtected() throws {
        let data = try TableExporter.csv(tables: [table])
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(text.contains("\"A,B\""))
        XCTAssertTrue(text.contains("\"\"引号\"\""))
        XCTAssertTrue(text.contains("名称"))
    }

    func testXLSXIsValidZIPWithWorkbookAndRows() throws {
        let data = try TableExporter.xlsx(tables: [table, table])
        XCTAssertEqual(Array(data.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        let text = String(decoding: data, as: UTF8.self)
        // ZIP members are stored uncompressed by this minimal writer.
        XCTAssertTrue(text.contains("xl/workbook.xml"))
        XCTAssertTrue(text.contains("xl/worksheets/sheet1.xml"))
        XCTAssertTrue(text.contains("xl/worksheets/sheet2.xml"))
        XCTAssertTrue(text.contains("&lt;script&gt;&amp;"))
        XCTAssertTrue(text.contains("名称"))
        XCTAssertTrue(text.contains("r=\"D4\"") == false)
    }

    func testEmptyTablesFail() {
        XCTAssertThrowsError(try TableExporter.csv(tables: []))
        XCTAssertThrowsError(try TableExporter.xlsx(tables: [AIBrowserTable(headers: [], rows: [])]))
    }
}

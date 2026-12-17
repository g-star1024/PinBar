import XCTest
@testable import PinBar

final class BrowserPasswordCSVImporterTests: XCTestCase {
    func testChromeCSVHandlesBOMQuotesCommasAndEmbeddedNewlines() throws {
        let csv = "\u{FEFF}" + #"""
        name,url,username,password,note
        "Example, ""Quoted""",https://example.com/login?next=/private,alice,"p,""a""ss","line1
        line2"
        """#

        let file = try BrowserPasswordCSVImporter.parse(Data(csv.utf8))

        XCTAssertEqual(file.invalidRows, 0)
        XCTAssertEqual(file.entries.count, 1)
        let entry = try XCTUnwrap(file.entries.first)
        XCTAssertEqual(entry.title, "Example, \"Quoted\"")
        XCTAssertEqual(entry.website, "https://example.com")
        XCTAssertEqual(entry.username, "alice")
        XCTAssertEqual(entry.password, "p,\"a\"ss")
        XCTAssertEqual(entry.notes, "line1\nline2")
    }

    func testEdgeAndFirefoxExportHeadersAreMapped() throws {
        let edge = "name,url,username,password,note\r\nEdge Site,https://edge.test/,bob,edge-secret,\r\n"
        let edgeFile = try BrowserPasswordCSVImporter.parse(Data(edge.utf8))
        XCTAssertEqual(edgeFile.entries.first?.title, "Edge Site")
        XCTAssertEqual(edgeFile.entries.first?.username, "bob")
        XCTAssertEqual(edgeFile.entries.first?.password, "edge-secret")

        let firefox = """
        url,username,password,httpRealm,formActionOrigin,guid,timeCreated
        https://firefox.test/login,carol,firefox-secret,,,{guid},123
        """
        let firefoxFile = try BrowserPasswordCSVImporter.parse(Data(firefox.utf8))
        XCTAssertEqual(firefoxFile.invalidRows, 0)
        XCTAssertEqual(firefoxFile.entries.first?.website, "https://firefox.test")
        XCTAssertEqual(firefoxFile.entries.first?.username, "carol")
        XCTAssertEqual(firefoxFile.entries.first?.password, "firefox-secret")
        XCTAssertTrue(firefoxFile.entries.first?.notes.isEmpty == true)
    }

    func testInvalidURLsEmptyPasswordsAndShortRowsAreCountedWithoutAbortingValidRows() throws {
        let csv = """
        name,url,username,password
        Valid,https://valid.test,alice,secret
        FTP,ftp://example.test,bob,ftp-secret
        NoHost,not a URL,bob,url-secret
        EmptyPassword,https://empty.test,bob,
        ShortRow,https://short.test,bob
        """

        let file = try BrowserPasswordCSVImporter.parse(Data(csv.utf8))

        XCTAssertEqual(file.entries.count, 1)
        XCTAssertEqual(file.entries.first?.website, "https://valid.test")
        XCTAssertEqual(file.invalidRows, 4)
    }

    func testMissingColumnsMalformedQuotesAndNonUTF8AreRejected() throws {
        XCTAssertThrowsError(try BrowserPasswordCSVImporter.parse(Data("name,username\nx,alice".utf8))) { error in
            XCTAssertEqual(error as? BrowserPasswordImportError, .missingColumns)
        }
        let malformed = "url,username,password\nhttps://x.test,alice,\"unterminated"
        XCTAssertThrowsError(try BrowserPasswordCSVImporter.parse(Data(malformed.utf8))) { error in
            XCTAssertEqual(error as? BrowserPasswordImportError, .malformedCSV(row: 2))
        }
        XCTAssertThrowsError(try BrowserPasswordCSVImporter.parse(Data([0xFF, 0xFE]))) { error in
            XCTAssertEqual(error as? BrowserPasswordImportError, .invalidEncoding)
        }
    }
}

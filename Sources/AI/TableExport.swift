import AppKit
import UniformTypeIdentifiers

enum TableExportError: LocalizedError {
    case noRows
    case cannotCreateWorkbook

    var errorDescription: String? {
        switch self {
        case .noRows: return L("ai.table_export.empty")
        case .cannotCreateWorkbook: return L("ai.table_export.failed")
        }
    }
}

/// Native, model-independent table export. XLSX uses a minimal Office Open XML
/// workbook so raw cell values are not transformed by an LLM.
enum TableExporter {
    static func csv(tables: [AIBrowserTable]) throws -> Data {
        var lines: [String] = []
        for table in tables where !table.rows.isEmpty {
            if !table.headers.isEmpty { lines.append(table.headers.map(csvCell).joined(separator: ",")) }
            lines.append(contentsOf: table.rows.map { row in
                var values = row
                if values.count < table.headers.count {
                    values.append(contentsOf: repeatElement("", count: table.headers.count - values.count))
                }
                return values.map(csvCell).joined(separator: ",")
            })
            lines.append("")
        }
        guard !lines.isEmpty else { throw TableExportError.noRows }
        return Data(("\u{FEFF}" + lines.joined(separator: "\n")).utf8)
    }

    static func xlsx(tables: [AIBrowserTable]) throws -> Data {
        let valid = tables.filter { !$0.rows.isEmpty }
        guard !valid.isEmpty else { throw TableExportError.noRows }
        var sheets: [(name: String, xml: String)] = []
        for (index, table) in valid.enumerated() {
            var rows = table.rows
            if !table.headers.isEmpty { rows.insert(table.headers, at: 0) }
            let rowXML = rows.enumerated().map { rowIndex, row in
                let cells = row.enumerated().map { columnIndex, value -> String in
                    let reference = "\(columnName(columnIndex))\(rowIndex + 1)"
                    let escaped = xmlEscape(value)
                    return "<c r=\"\(reference)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escaped)</t></is></c>"
                }.joined()
                return "<row r=\"\(rowIndex + 1)\">\(cells)</row>"
            }.joined()
            let xml = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\(rowXML)</sheetData></worksheet>
            """
            sheets.append((String(format: L("ai.table_export.sheet"), index + 1), xml))
        }
        return try makeWorkbook(sheets: sheets)
    }

    @MainActor
    static func presentSavePanel(tables: [AIBrowserTable], window: NSWindow?,
                                 completion: @escaping (Result<URL, Error>) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.commaSeparatedText, UTType.spreadsheet]
        panel.nameFieldStringValue = "PinBar-\(dateStamp()).xlsx"
        panel.canCreateDirectories = true
        panel.accessoryView = TableExportAccessoryView()
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = url.pathExtension.lowercased() == "csv"
                    ? try csv(tables: tables) : try xlsx(tables: tables)
                try data.write(to: url, options: .atomic)
                completion(.success(url))
            } catch {
                completion(.failure(error))
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }

    private static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter.string(from: Date())
    }

    private static func csvCell(_ value: String) -> String {
        let cleaned = value.replacingOccurrences(of: "\r", with: " ")
        return "\"\(cleaned.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func xmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func columnName(_ index: Int) -> String {
        var value = index + 1
        var name = ""
        while value > 0 {
            value -= 1
            name = String(UnicodeScalar(65 + value % 26)!) + name
            value /= 26
        }
        return name
    }

    private static func makeWorkbook(sheets: [(name: String, xml: String)]) throws -> Data {
        // Stored (uncompressed) ZIP keeps the writer dependency-free. Excel,
        // Numbers and LibreOffice accept a standards-compliant stored archive.
        var entries: [(name: String, data: Data)] = []
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\(sheets.indices.map { "<Override PartName=\"/xl/worksheets/sheet\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined())</Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(sheets.indices.map { "<sheet name=\"\(xmlEscape(sheets[$0].name))\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined())</sheets></workbook>
        """
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(sheets.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }.joined())</Relationships>
        """
        entries.append(("[Content_Types].xml", Data(contentTypes.utf8)))
        entries.append(("_rels/.rels", Data(rootRels.utf8)))
        entries.append(("xl/workbook.xml", Data(workbook.utf8)))
        entries.append(("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)))
        for (index, sheet) in sheets.enumerated() {
            entries.append(("xl/worksheets/sheet\(index + 1).xml", Data(sheet.xml.utf8)))
        }
        return storedZIP(entries: entries)
    }

    private static func storedZIP(entries: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()
        for (name, data) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32(data)
            let offset = UInt32(output.count)
            var local = Data()
            local.appendLE(UInt32(0x04034b50)); local.appendLE(UInt16(20)); local.appendLE(UInt16(0x0800))
            local.appendLE(UInt16(0)); local.appendLE(UInt16(0)); local.appendLE(UInt16(0))
            local.appendLE(crc); local.appendLE(UInt32(data.count)); local.appendLE(UInt32(data.count))
            local.appendLE(UInt16(nameData.count)); local.appendLE(UInt16(0))
            output.append(local); output.append(nameData); output.append(data)

            var record = Data()
            record.appendLE(UInt32(0x02014b50)); record.appendLE(UInt16(20)); record.appendLE(UInt16(20))
            record.appendLE(UInt16(0x0800)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0))
            record.appendLE(UInt16(0)); record.appendLE(crc)
            record.appendLE(UInt32(data.count)); record.appendLE(UInt32(data.count))
            record.appendLE(UInt16(nameData.count)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0))
            record.appendLE(UInt16(0)); record.appendLE(UInt16(0)); record.appendLE(UInt32(0))
            record.appendLE(offset)
            central.append(record); central.append(nameData)
        }
        let centralOffset = UInt32(output.count)
        output.append(central)
        var end = Data()
        end.appendLE(UInt32(0x06054b50)); end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count)); end.appendLE(UInt16(entries.count))
        end.appendLE(UInt32(central.count)); end.appendLE(centralOffset); end.appendLE(UInt16(0))
        output.append(end)
        return output
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xEDB88320 : 0)
            }
        }
        return ~crc
    }
}

private extension Data {
    var utf8Data: Data { self }
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

private final class TableExportAccessoryView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        let label = NSTextField(labelWithString: L("ai.table_export.native_note"))
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.frame = bounds
        label.autoresizingMask = [.width, .height]
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

import Foundation

struct BrowserPasswordCSVFile: Equatable {
    var entries: [PasswordEntry]
    var invalidRows: Int
}

enum BrowserPasswordImportError: Error, Equatable, LocalizedError {
    case invalidEncoding
    case missingColumns
    case malformedCSV(row: Int)

    var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return LT("Passwords", "error.csv_encoding")
        case .missingColumns:
            return LT("Passwords", "error.csv_columns")
        case .malformedCSV(let row):
            return LT("Passwords", "error.csv_malformed", row)
        }
    }
}

/// Chrome、Edge、Firefox 官方密码导出均为 UTF-8 CSV。这里只解析用户主动选择
/// 的导出文件，不读取浏览器 Profile，也不解密浏览器自有数据库。
enum BrowserPasswordCSVImporter {
    static func parse(_ data: Data, now: Date = Date()) throws -> BrowserPasswordCSVFile {
        guard let text = String(data: data, encoding: .utf8) else {
            throw BrowserPasswordImportError.invalidEncoding
        }
        let rows = try csvRows(text)
        guard let headerRowIndex = rows.firstIndex(where: { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }) else {
            throw BrowserPasswordImportError.missingColumns
        }

        let header = rows[headerRowIndex].map(normalizedHeader)
        func column(_ aliases: Set<String>) -> Int? {
            header.firstIndex { aliases.contains($0) }
        }
        guard let urlIndex = column(["url", "website", "originurl", "loginuri", "网址", "网站"]),
              let passwordIndex = column(["password", "pwd", "pass", "passwordvalue", "密码"]) else {
            throw BrowserPasswordImportError.missingColumns
        }
        let usernameIndex = column(["username", "user", "login", "email", "usernamevalue",
                                    "账号", "用户名", "帐户"])
        let titleIndex = column(["name", "title", "网站名称", "名称"])
        let notesIndex = column(["note", "notes", "comment", "remarks", "备注"])

        var entries: [PasswordEntry] = []
        var invalidRows = 0
        for row in rows.dropFirst(headerRowIndex + 1) {
            guard row.contains(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) else { continue }

            let rawPassword = value(at: passwordIndex, in: row)
            let rawWebsite = value(at: urlIndex, in: row)
            guard !rawPassword.isEmpty,
                  let website = normalizedWebsite(rawWebsite) else {
                invalidRows += 1
                continue
            }

            let rawTitle = titleIndex.map { value(at: $0, in: row) } ?? ""
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let username = usernameIndex.map { value(at: $0, in: row) } ?? ""
            let notes = notesIndex.map { value(at: $0, in: row) } ?? ""
            entries.append(PasswordEntry(
                title: title.isEmpty ? website : title,
                username: username,
                password: rawPassword,
                website: website,
                notes: notes,
                createdAt: now,
                updatedAt: now
            ))
        }
        return BrowserPasswordCSVFile(entries: entries, invalidRows: invalidRows)
    }

    private static func value(at index: Int, in row: [String]) -> String {
        row.indices.contains(index) ? row[index] : ""
    }

    private static func normalizedHeader(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .lowercased()
            .replacingOccurrences(of: "[\\s_-]", with: "", options: .regularExpression)
    }

    private static func normalizedWebsite(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 不根据无 scheme 的字符串猜测协议，避免把非网页记录升级成网站凭据。
        guard trimmed.contains("://"),
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else { return nil }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.string
    }

    private static func csvRows(_ text: String) throws -> [[String]] {
        var rows: [[String]] = []
        var fields: [String] = []
        var field = ""
        var inQuotes = false
        var atFieldStart = true
        var rowHasContent = false
        var index = text.startIndex

        func advance(_ current: String.Index, by offset: Int = 1) -> String.Index {
            text.index(current, offsetBy: offset)
        }

        while index < text.endIndex {
            let character = text[index]
            if inQuotes {
                if character == "\"" {
                    let next = advance(index)
                    if next < text.endIndex && text[next] == "\"" {
                        field.append("\"")
                        index = advance(next)
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(character)
                }
                index = advance(index)
                continue
            }

            if character == "\"" && atFieldStart {
                inQuotes = true
                atFieldStart = false
                rowHasContent = true
                index = advance(index)
            } else if character == "," {
                fields.append(field)
                field = ""
                atFieldStart = true
                rowHasContent = true
                index = advance(index)
            } else if character == "\n" || character == "\r" || character == "\r\n" {
                // Swift 将 CRLF 视为单个 Character，不能只比较单独的 "\r"。
                fields.append(field)
                rows.append(fields)
                fields = []
                field = ""
                atFieldStart = true
                rowHasContent = false
                index = advance(index)
            } else {
                field.append(character)
                atFieldStart = false
                rowHasContent = true
                index = advance(index)
            }
        }

        guard !inQuotes else {
            throw BrowserPasswordImportError.malformedCSV(row: rows.count + 1)
        }
        if rowHasContent || !fields.isEmpty || !field.isEmpty {
            fields.append(field)
            rows.append(fields)
        }
        return rows
    }
}

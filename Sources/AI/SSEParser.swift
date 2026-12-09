import Foundation

/// 按 SSE 规范分帧。保留未结束的行和未完成的 UTF-8 字节，直到后续 chunk 到达。
struct SSEParser {
    private var buffer = Data()
    private var dataLines: [String] = []
    private var finished = false

    init() {}

    mutating func append(_ data: Data) -> [String] {
        guard !finished, !data.isEmpty else { return [] }
        buffer.append(data)
        return drain(final: false)
    }

    mutating func finish() -> [String] {
        guard !finished else { return [] }
        finished = true
        var events = drain(final: true)
        if !dataLines.isEmpty {
            events.append(dispatchEvent())
        }
        return events
    }

    private mutating func drain(final: Bool) -> [String] {
        var events: [String] = []

        while !buffer.isEmpty {
            var lineEnd: Int?
            var separatorLength = 1

            for index in buffer.indices {
                let byte = buffer[index]
                guard byte == 13 || byte == 10 else { continue }
                if byte == 13, index == buffer.index(before: buffer.endIndex), !final {
                    // 可能是 CRLF 被拆开，等下一个 chunk 再决定分隔符长度。
                    return events
                }
                lineEnd = index
                if byte == 13,
                   index < buffer.index(before: buffer.endIndex),
                   buffer[buffer.index(after: index)] == 10 {
                    separatorLength = 2
                }
                break
            }

            guard let end = lineEnd else { break }
            let lineData = buffer.subdata(in: buffer.startIndex..<end)
            buffer.removeSubrange(buffer.startIndex..<(end + separatorLength))
            process(lineData: lineData, events: &events)
        }

        if final, !buffer.isEmpty {
            let lineData = buffer
            buffer.removeAll(keepingCapacity: true)
            process(lineData: lineData, events: &events)
        }
        return events
    }

    private mutating func process(lineData: Data, events: inout [String]) {
        let line = String(decoding: lineData, as: UTF8.self)
        if line.isEmpty {
            if !dataLines.isEmpty {
                events.append(dispatchEvent())
            }
            return
        }
        if line.hasPrefix(":") { return }

        let field: Substring
        let value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[line.startIndex..<colon]
            let afterColon = line.index(after: colon)
            var valueStart = afterColon
            if afterColon < line.endIndex, line[afterColon] == " " {
                valueStart = line.index(after: afterColon)
            }
            value = line[valueStart..<line.endIndex]
        } else {
            field = line[...]
            value = ""
        }

        if field == "data" {
            dataLines.append(String(value))
        }
    }

    private mutating func dispatchEvent() -> String {
        let event = dataLines.joined(separator: "\n")
        dataLines.removeAll(keepingCapacity: true)
        return event
    }
}

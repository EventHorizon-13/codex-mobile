import Foundation

public enum ConversationMarkdown {
    public enum Block: Equatable, Sendable {
        case paragraph(String), heading(Int, String), code(String, String)
        case quote(String), table([[String]])
    }

    public static func blocks(_ source: String) -> [Block] {
        let rows = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var pending: [String] = []
        func flush() {
            if !pending.isEmpty {
                blocks.append(.paragraph(pending.joined(separator: "\n")))
                pending.removeAll(keepingCapacity: true)
            }
        }

        var index = 0
        while index < rows.count {
            let line = rows[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let start = fence(trimmed) {
                flush()
                var code: [String] = []
                index += 1
                while index < rows.count {
                    let candidate = rows[index].trimmingCharacters(in: .whitespaces)
                    if let end = fence(candidate), end.marker == start.marker,
                       end.count >= start.count, end.language.isEmpty { break }
                    code.append(rows[index])
                    index += 1
                }
                blocks.append(.code(start.language, code.joined(separator: "\n")))
            } else if trimmed.isEmpty {
                flush()
            } else if let title = heading(trimmed) {
                flush()
                blocks.append(.heading(title.level, title.text))
            } else if trimmed.hasPrefix("> ") {
                flush()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
            } else if index + 1 < rows.count, line.contains("|"),
                      let separator = cells(rows[index + 1]), !separator.isEmpty,
                      separator.allSatisfy(isDivider), let header = cells(line), header.count == separator.count {
                flush()
                var table = [header]
                index += 2
                while index < rows.count, let row = cells(rows[index]), row.count == header.count {
                    table.append(row)
                    index += 1
                }
                blocks.append(.table(table))
                continue
            } else {
                pending.append(line)
            }
            index += 1
        }
        flush()
        return blocks
    }

    private static func fence(_ line: String) -> (marker: Character, count: Int, language: String)? {
        guard let marker = line.first, marker == "`" || marker == "~" else { return nil }
        let count = line.prefix(while: { $0 == marker }).count
        guard count >= 3 else { return nil }
        return (marker, count, line.dropFirst(count).trimmingCharacters(in: .whitespaces))
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return (hashes, String(line.dropFirst(hashes + 1)))
    }

    private static func cells(_ line: String) -> [String]? {
        var contents = line.trimmingCharacters(in: .whitespaces)
        guard contents.contains("|") else { return nil }
        if contents.hasPrefix("|") { contents.removeFirst() }
        if contents.hasSuffix("|") { contents.removeLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        for character in contents {
            if character == "|", !escaped {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
            escaped = character == "\\" && !escaped
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func isDivider(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        return value.count >= 3 && value.allSatisfy { $0 == "-" }
    }
}

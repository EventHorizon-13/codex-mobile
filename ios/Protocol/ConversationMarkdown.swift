import Foundation

public enum ConversationMarkdown {
    public enum Block: Equatable, Sendable {
        case paragraph(String), heading(Int, String), code(String, String)
        case quote(String), table([[String]])
        case orderedList([String]), bulletList([String])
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
            } else if let math = displayMath(rows, at: index) {
                flush()
                blocks.append(.code("latex", math.source))
                index = math.end
            } else if trimmed.isEmpty {
                flush()
            } else if let title = heading(trimmed) {
                flush()
                blocks.append(.heading(title.level, title.text))
            } else if trimmed.hasPrefix("> ") {
                flush()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
            } else if let item = listItem(trimmed) {
                flush()
                var items = [item.text]
                index += 1
                while index < rows.count {
                    let raw = rows[index]
                    let candidate = raw.trimmingCharacters(in: .whitespaces)
                    if candidate.isEmpty { break }
                    if let next = listItem(candidate), next.ordered == item.ordered {
                        items.append(next.text)
                        index += 1
                    } else if raw.first == " " || raw.first == "\t" {
                        items[items.count - 1] += "\n" + candidate
                        index += 1
                    } else {
                        break
                    }
                }
                blocks.append(item.ordered ? .orderedList(items) : .bulletList(items))
                continue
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


    /// Recognize only closed display delimiters; incomplete streaming text stays visible.
    private static func displayMath(_ rows: [String], at index: Int) -> (source: String, end: Int)? {
        let line = rows[index].trimmingCharacters(in: .whitespaces)
        let open: String
        let close: String
        if line.hasPrefix("$$") { open = "$$"; close = "$$" }
        else if line.hasPrefix("\\[") { open = "\\["; close = "\\]" }
        else { return nil }
        let rest = String(line.dropFirst(open.count))
        if rest.hasSuffix(close), rest.count > close.count {
            return (String(rest.dropLast(close.count)), index)
        }
        // A complete closing delimiter must end the block.
        var content = [rest]
        var next = index + 1
        while next < rows.count {
            let candidate = rows[next].trimmingCharacters(in: .whitespaces)
            if candidate.hasSuffix(close) {
                content.append(String(candidate.dropLast(close.count)))
                return (content.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), next)
            }
            content.append(rows[next])
            next += 1
        }
        return nil
    }

    public static func inlineMath(_ source: String) -> [String] {
        // Skip inline code and single currency amounts. Require an actual closing delimiter.
        let pattern = #"(?<!\\)\\\(([^\n]+?)\\\)|(?<![\\$])\$(?![\s$])([^$\n]+?)(?<![\s\\])\$(?![$\w])"#
        guard source.utf8.count <= 131_072,
              let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var output: [String] = []
        let pieces = source.split(separator: Character("\u{0060}"), omittingEmptySubsequences: false)
        for (index, piece) in pieces.enumerated() where index.isMultiple(of: 2) {
            let text = String(piece)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let group = match.range(at: 1).location == NSNotFound ? 2 : 1
                guard let range = Range(match.range(at: group), in: text) else { continue }
                let math = String(text[range])
                // Bare numbers are much more commonly prices than equations.
                if group == 2, math.range(of: #"^\d[\d,.]*$"#, options: .regularExpression) != nil { continue }
                output.append(math)
                if output.count == 32 { return output }
            }
        }
        return output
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

    private static func listItem(_ line: String) -> (ordered: Bool, text: String)? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            let text = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : (false, text)
        }
        let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let marker = rest.first, marker == "." || marker == ")",
              rest.dropFirst().first == " " else { return nil }
        let text = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (true, text)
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

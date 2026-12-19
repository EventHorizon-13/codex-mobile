import Foundation

/// A bounded, lossless lexical presentation layer. It never executes source text.
public enum SourcePresentation {
    public enum Kind: String, Sendable { case plain, keyword, string, number, comment, type }
    public struct Token: Equatable, Sendable {
        public let text: String
        public let kind: Kind
        public init(_ text: String, _ kind: Kind) { self.text = text; self.kind = kind }
    }

    private static let words = Set("let var const func function fn struct class enum protocol extension impl trait interface type import use from package public private internal protected static final async await throws throw try catch except return if else elif match switch case default for while loop break continue guard defer in new self Self super nil null None true false True False mut pub mod crate yield def lambda with as is not and or export require include virtual override int float double char bool void unsigned signed".split(separator: " ").map(String.init))

    public static func tokens(_ source: String, language: String) -> [Token] {
        let lang = language.lowercased()
        let supported = ["swift", "rust", "rs", "python", "py", "javascript", "js", "typescript", "ts", "json", "c", "cpp", "c++", "csharp", "cs", "java", "kotlin", "go", "bash", "sh", "shell", "zsh", "ruby", "rb"]
        guard supported.contains(lang), source.utf8.count <= 131_072 else { return [Token(source, .plain)] }
        let hashComments = ["python", "py", "bash", "sh", "shell", "zsh", "ruby", "rb"].contains(lang)
        let comment = hashComments ? #"#[^\n]*"# : lang == "json" ? "(?!)" : #"//[^\n]*|/\*[\s\S]*?(?:\*/|$)"#
        let pattern = "(?<comment>" + comment + ")" + #"|(?<string>"(?:\\.|[^"\\])*"?|'(?:\\.|[^'\\])*'?)|(?<number>\b(?:0[xX][0-9a-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b)|(?<word>\b[A-Za-z_][A-Za-z_0-9]*\b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [Token(source, .plain)] }
        var result: [Token] = []
        var end = source.startIndex
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range, in: source) else { continue }
            if end < range.lowerBound { result.append(Token(String(source[end..<range.lowerBound]), .plain)) }
            let text = String(source[range])
            let kind: Kind
            if match.range(withName: "comment").location != NSNotFound { kind = .comment }
            else if match.range(withName: "string").location != NSNotFound { kind = .string }
            else if match.range(withName: "number").location != NSNotFound { kind = .number }
            else if words.contains(text) { kind = .keyword }
            else if let first = text.first, first.isUppercase { kind = .type }
            else { kind = .plain }
            result.append(Token(text, kind))
            end = range.upperBound
        }
        if end < source.endIndex { result.append(Token(String(source[end...]), .plain)) }
        return result
    }
}

/// SGR colors from terminal output. Unsupported control sequences are stripped,
/// never executed or interpreted as terminal commands.
public enum TerminalPresentation {
    public struct Span: Equatable, Sendable {
        public var text: String
        public var foreground: Int?
        public var bold: Bool
        public init(_ text: String, foreground: Int? = nil, bold: Bool = false) {
            self.text = text; self.foreground = foreground; self.bold = bold
        }
    }
    public static func spans(_ source: String) -> [Span] {
        // Strip OSC/DCS strings (including hyperlinks), CSI and remaining C0 controls.
        let pattern = #"\x1B(?:\][^\x07\x1B]*(?:\x07|\x1B\\|$)|[PX^_][^\x1B]*(?:\x1B\\|$)|\[[0-?]*[ -/]*[@-~]|\[[0-?]*[ -/]*$|[ -/]*[@-Z\\-_])|[\x00-\x08\x0B-\x0D\x0E-\x1F\x7F]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [Span(source)] }
        var result: [Span] = []
        var end = source.startIndex
        var color: Int?
        var bold = false
        func append(_ text: String) {
            guard !text.isEmpty else { return }
            result.append(Span(text, foreground: color, bold: bold))
        }
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range, in: source) else { continue }
            append(String(source[end..<range.lowerBound]))
            let control = source[range]
            if control.hasPrefix("\u{1B}["), control.hasSuffix("m") {
                let values = control.dropFirst(2).dropLast().split(separator: ";", omittingEmptySubsequences: false).map { $0.isEmpty ? 0 : Int($0) ?? -1 }
                var index = 0
                let codes = values.isEmpty ? [0] : values
                while index < codes.count {
                    let code = codes[index]
                    switch code {
                    case 0: color = nil; bold = false
                    case 1: bold = true
                    case 22: bold = false
                    case 30...37: color = code - 30
                    case 90...97: color = code - 90 + 8
                    case 39: color = nil
                    case 38, 48, 58:
                        // Consume extended-color parameters so RGB components are not misread as styles.
                        if index + 1 < codes.count {
                            if codes[index + 1] == 5 { index += 2 }
                            else if codes[index + 1] == 2 { index += 4 }
                            else { index += 1 }
                        }
                    default: break
                    }
                    index += 1
                }
            }
            end = range.upperBound
        }
        append(String(source[end...]))
        return result
    }
}

public enum SplitDiff {
    public enum Row: Equatable, Sendable {
        case metadata(String)
        case lines(old: String?, new: String?, changed: Bool)
    }

    /// Pair only contiguous removals/additions within a hunk. Headers and binary
    /// metadata remain visible and are never mistaken for changed source lines.
    public static func rows(_ patch: String) -> [Row] {
        var result: [Row] = []
        var removed: [String] = []
        var added: [String] = []
        var inHunk = false
        func flush() {
            for index in 0..<max(removed.count, added.count) {
                result.append(.lines(old: index < removed.count ? removed[index] : nil,
                                     new: index < added.count ? added[index] : nil, changed: true))
            }
            removed.removeAll(keepingCapacity: true)
            added.removeAll(keepingCapacity: true)
        }
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                flush(); inHunk = false; result.append(.metadata(String(line)))
            } else if line.hasPrefix("@@ ") {
                flush(); inHunk = true; result.append(.metadata(String(line)))
            } else if line.hasPrefix("@@@") {
                flush(); inHunk = false; result.append(.metadata(String(line)))
            } else if inHunk && line.hasPrefix("-") {
                if !added.isEmpty { flush() }
                removed.append(String(line.dropFirst()))
            } else if inHunk && line.hasPrefix("+") {
                added.append(String(line.dropFirst()))
            } else if inHunk && line.hasPrefix(" ") {
                flush()
                let content = String(line.dropFirst())
                result.append(.lines(old: content, new: content, changed: false))
            } else {
                flush(); result.append(.metadata(String(line)))
            }
        }
        flush()
        return result
    }
}

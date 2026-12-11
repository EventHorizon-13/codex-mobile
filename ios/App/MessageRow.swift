import CodexProtocol
import SwiftUI

struct MessageRow: View {
    let item: TranscriptItem
    var isStreaming = false
    @State private var wrapCode = true
    @Environment(\.colorScheme) private var scheme
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }

    var body: some View {
        switch item.kind {
        case "userMessage":
            Text(item.text)
                .font(.body)
                .foregroundStyle(palette.userText)
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 15).padding(.vertical, 11)
                .background(palette.userBubble, in: RoundedRectangle(cornerRadius: 22))
                .padding(.leading, 34)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("You: \(item.text)")
        case "agentMessage":
            VStack(alignment: .leading, spacing: 8) {
                richText(item.text)
                if !item.text.isEmpty, !isStreaming {
                    HStack(spacing: 1) {
                        Button { UIPasteboard.general.string = item.text } label: {
                            Image(systemName: "doc.on.doc").frame(width: 37, height: 38)
                        }
                        .accessibilityLabel("Copy Response")
                        ShareLink(item: item.text) {
                            Image(systemName: "square.and.arrow.up").frame(width: 37, height: 38)
                        }
                        .accessibilityLabel("Share Response")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .padding(.leading, -7)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case "plan":
            disclosure("Plan", icon: "list.bullet.clipboard")
        case "reasoning":
            if !item.text.isEmpty { disclosure("Reasoning Summary", icon: "text.alignleft") }
        case "commandExecution":
            disclosure("Command", icon: "terminal")
        case "fileChange":
            disclosure("File Changes", icon: "doc.badge.ellipsis")
        case "mcpToolCall":
            disclosure("MCP Tool", icon: "puzzlepiece.extension")
        default:
            if !item.text.isEmpty { disclosure(item.kind, icon: "ellipsis.circle") }
        }
    }

    private func disclosure(_ title: String, icon: String) -> some View {
        DisclosureGroup {
            if !item.text.isEmpty { Text(item.text).font(.callout).textSelection(.enabled) }
            if !item.details.isEmpty {
                if item.kind == "fileChange" {
                    DiffPresentationView(patch: item.details).padding(.top, 6)
                } else {
                    TerminalLogView(text: item.details)
                        .padding(.top, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } label: {
            Label(title, systemImage: icon).font(.subheadline.weight(.medium))
        }
        .padding(.leading, 12)
        .padding(.vertical, 5)
        .foregroundStyle(.secondary)
        .overlay(alignment: .leading) {
            Capsule().fill(palette.hairline).frame(width: 2)
        }
    }

    private func richText(_ message: String) -> some View {
        let blocks = ConversationMarkdown.blocks(message)
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .paragraph(let text):
                    prose(text)
                case .heading(let level, let text):
                    prose(text).font(level == 1 ? .title2.weight(.semibold) : .headline)
                        .accessibilityAddTraits(.isHeader)
                case .quote(let text):
                    prose(text).foregroundStyle(.secondary).padding(.leading, 10)
                case .code(let language, let text):
                    code(text, language: language)
                case .table(let rows):
                    table(rows)
                }
            }
        }
    }

    private func table(_ rows: [[String]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 0) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { column in
                            prose(rows[row][column])
                                .font(row == 0 ? .subheadline.weight(.semibold) : .subheadline)
                                .padding(.vertical, 8)
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
            }
            .padding(.horizontal, 10)
        }
        .background(palette.field, in: RoundedRectangle(cornerRadius: 12))
    }

    private func prose(_ text: String) -> some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        return Text(styled)
            .lineSpacing(3.5)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                ["https", "http", "mailto"].contains(url.scheme ?? "") ? .systemAction : .discarded
            })
    }

    private func code(_ text: String, language: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(language.isEmpty ? "Code" : language)
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { wrapCode.toggle() } label: {
                    Image(systemName: wrapCode ? "text.alignleft" : "arrow.left.and.right")
                        .frame(width: 39, height: 42)
                }
                .accessibilityLabel(wrapCode ? "Disable Line Wrapping" : "Wrap Lines")
                Button { UIPasteboard.general.string = text } label: {
                    Image(systemName: "doc.on.doc").frame(width: 39, height: 42)
                }
                .accessibilityLabel("Copy Code")
            }
            Rectangle().fill(palette.hairline).frame(height: 1)
            if wrapCode {
                HighlightedSourceView(text: text, language: language)
            } else {
                ScrollView(.horizontal) {
                    HighlightedSourceView(text: text, language: language)
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.field, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(palette.hairline, lineWidth: 1) }
    }
}


struct UnifiedDiffView: View {
    let patch: String
    @State private var limit = 100

    var body: some View {
        let lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.prefix(limit).enumerated()), id: \.offset) { line in
                Text(String(line.element))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(background(for: line.element))
            }
            if lines.count > limit {
                Button("Show More Changes") { limit += 100 }
                    .padding(8)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Unified Diff")
    }

    private func background(for line: Substring) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") {
            return Color(uiColor: .tertiarySystemFill)
        }
        if line.hasPrefix("+") { return .green.opacity(0.16) }
        if line.hasPrefix("-") { return .red.opacity(0.16) }
        return .clear
    }
}


/// The original source stays available for copying. Highlighting runs off the UI thread.
struct HighlightedSourceView: View {
    let text: String
    let language: String
    @State private var highlighted: AttributedString?
    @State private var renderedText = ""
    @State private var renderedLanguage = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(renderedText == text && renderedLanguage == language ? (highlighted ?? AttributedString(text)) : AttributedString(text))
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .task(id: RenderKey(text: text, language: language, dark: scheme == .dark)) {
                let input = text
                let lang = language
                let tokens = await Task.detached(priority: .userInitiated) {
                    SourcePresentation.tokens(input, language: lang)
                }.value
                guard !Task.isCancelled else { return }
                var output = AttributedString()
                for token in tokens {
                    var value = AttributedString(token.text)
                    switch token.kind {
                    case .plain: break
                    case .keyword: value.foregroundColor = scheme == .dark ? .pink : .purple
                    case .string: value.foregroundColor = scheme == .dark ? .mint : Color(red: 0.08, green: 0.38, blue: 0.23)
                    case .number: value.foregroundColor = scheme == .dark ? .cyan : .blue
                    case .comment: value.foregroundColor = .secondary
                    }
                    output += value
                }
                highlighted = output
                renderedText = input
                renderedLanguage = lang
            }
    }

    private struct RenderKey: Equatable {
        let text: String
        let language: String
        let dark: Bool
    }
}

private struct TerminalLogView: View {
    let text: String
    @State private var lineLimit = 200
    @State private var styled = AttributedString()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(styled).font(.footnote.monospaced()).textSelection(.enabled)
            HStack {
                if text.split(separator: "\n", maxSplits: lineLimit, omittingEmptySubsequences: false).count > lineLimit {
                    Button("Show More Output") { lineLimit += 200 }
                }
                Spacer()
                Button("Copy Output") { UIPasteboard.general.string = text }
            }.font(.caption)
        }
        .task(id: LogKey(text: text, limit: lineLimit, dark: scheme == .dark)) {
            let input = text
            let limit = lineLimit
            let spans = await Task.detached(priority: .utility) {
                let prefix = input.split(separator: "\n", maxSplits: limit, omittingEmptySubsequences: false).prefix(limit).joined(separator: "\n")
                return TerminalPresentation.spans(String(prefix.prefix(131_072)))
            }.value
            guard !Task.isCancelled else { return }
            var output = AttributedString()
            for span in spans {
                var value = AttributedString(span.text)
                if let index = span.foreground { value.foregroundColor = terminalColor(index) }
                if span.bold { value.font = .footnote.monospaced().bold() }
                output += value
            }
            styled = output
        }
    }

    private struct LogKey: Equatable {
        let text: String
        let limit: Int
        let dark: Bool
    }

    private func terminalColor(_ index: Int) -> Color {
        let colors: [Color] = [.primary, .red, .green, .orange, .blue, .purple, .teal, .primary]
        return colors[index % colors.count]
    }
}

struct DiffPresentationView: View {
    let patch: String
    @State private var split = false
    @State private var limit = 100
    @State private var rows: [SplitDiff.Row] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Diff Layout", selection: $split) {
                Text("Unified").tag(false)
                Text("Split").tag(true)
            }.pickerStyle(.segmented)
            if split {
                HStack {
                    Text("Before").frame(maxWidth: .infinity)
                    Text("After").frame(maxWidth: .infinity)
                }.font(.caption.weight(.semibold))
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(rows.prefix(limit).enumerated()), id: \.offset) { entry in
                        switch entry.element {
                        case .metadata(let text):
                            Text(text).font(.caption.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(4).background(Color(uiColor: .tertiarySystemFill))
                        case .lines(let old, let new, let changed):
                            HStack(alignment: .top, spacing: 1) {
                                cell(old, changed: changed, color: .red)
                                cell(new, changed: changed, color: .green)
                            }
                        }
                    }
                    if rows.count > limit { Button("Show More Changes") { limit += 100 } }
                }
            } else { UnifiedDiffView(patch: patch) }
        }
        .task(id: patch) {
            let input = patch
            let parsed = await Task.detached(priority: .utility) { SplitDiff.rows(input) }.value
            guard !Task.isCancelled else { return }
            rows = parsed
        }
    }

    private func cell(_ text: String?, changed: Bool, color: Color) -> some View {
        Text(text ?? "").font(.caption.monospaced()).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
            .background(changed && text != nil ? color.opacity(0.15) : .clear)
    }
}

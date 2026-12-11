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
                    UnifiedDiffView(patch: item.details).padding(.top, 6)
                } else {
                    Text(item.details).font(.footnote.monospaced()).textSelection(.enabled)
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
                Text(text).font(.callout.monospaced()).textSelection(.enabled)
            } else {
                ScrollView(.horizontal) {
                    Text(text).font(.callout.monospaced()).textSelection(.enabled)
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

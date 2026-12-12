import CodexProtocol
import SwiftUI
@preconcurrency import WebKit

struct MessageRow: View {
    let item: TranscriptItem
    let readAloud: (String) -> Void
    var isStreaming = false
    var onFork: (() -> Void)? = nil
    @State private var wrapCode = true
    @AppStorage("compact") private var compact = false
    @State private var copied = false
    @State private var preview: RichPreviewRequest?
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
                .padding(.horizontal, compact ? 13 : 16).padding(.vertical, compact ? 8 : 12)
                .background(palette.userBubble, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                .padding(.leading, compact ? 24 : 40)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("You: \(item.text)")
        case "agentMessage":
            VStack(alignment: .leading, spacing: 3) {
                richText(item.text)
                if !item.text.isEmpty, !isStreaming {
                    HStack(spacing: 1) {
                        Button {
                            UIPasteboard.general.string = item.text
                            copied = true
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .task(id: copied) {
                            guard copied else { return }
                            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                            copied = false
                        }
                        .accessibilityLabel("Copy Response")
                        Button { readAloud(item.text) } label: {
                            Image(systemName: "speaker.wave.2").frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Read Aloud")
                        ShareLink(item: item.text) {
                            Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Share Response")
                        if let onFork {
                            Button(action: onFork) {
                                Image(systemName: "arrow.branch").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Fork After This Turn")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .padding(.leading, -12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sheet(item: $preview) { request in RichPreviewSheet(request: request) }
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
            if !item.text.isEmpty || !item.details.isEmpty { disclosure(item.kind, icon: "ellipsis.circle") }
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
            HStack(spacing: 11) {
                Image(systemName: icon).font(.subheadline.weight(.medium))
                    .frame(width: 24).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(title)).font(.subheadline.weight(.medium))
                    if !item.text.isEmpty {
                        Text(item.text.prefix(180)).font(.caption.monospaced()).lineLimit(1)
                            .truncationMode(.middle).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if isStreaming { ProgressView().controlSize(.small) }
            }
            .frame(minHeight: 44)
        }
        .tint(.secondary)
        .padding(.horizontal, 12).padding(.vertical, compact ? 3 : 8)
        .background(palette.field, in: RoundedRectangle(cornerRadius: ChatStyle.bodyRadius, style: .continuous))
    }

    private func richText(_ message: String) -> some View {
        let blocks = ConversationMarkdown.blocks(message)
        return VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .paragraph(let text):
                    prose(text)
                case .heading(let level, let text):
                    prose(text).font(level == 1 ? .title2.weight(.semibold) : .headline)
                        .accessibilityAddTraits(.isHeader)
                case .quote(let text):
                    prose(text).foregroundStyle(.secondary).padding(.leading, 13)
                        .overlay(alignment: .leading) { Capsule().fill(palette.hairline).frame(width: 3) }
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
        let formulas = ConversationMarkdown.inlineMath(text)
        return VStack(alignment: .leading, spacing: 6) {
            Text(styled)
                .lineSpacing(compact ? 3 : 5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    ["https", "http", "mailto"].contains(url.scheme ?? "") ? .systemAction : .discarded
                })
            if !formulas.isEmpty {
                Button {
                    preview = RichPreviewRequest(kind: .latex, sources: formulas)
                } label: {
                    Label("Preview LaTeX", systemImage: "function")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func code(_ text: String, language: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(language.isEmpty ? String(localized: "Plain text") : language)
                    .font(.footnote.monospaced().weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let kind = RichPreviewRequest.Kind(language: language) {
                    Button {
                        preview = RichPreviewRequest(kind: kind, sources: [text])
                    } label: {
                        Label("Preview", systemImage: "eye")
                            .font(.caption.weight(.medium))
                            .frame(minHeight: 42)
                    }
                    .accessibilityLabel(kind.title)
                }
                Button { wrapCode.toggle() } label: {
                    Image(systemName: wrapCode ? "text.alignleft" : "arrow.left.and.right")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(wrapCode ? "Disable Line Wrapping" : "Wrap Lines")
                Button { UIPasteboard.general.string = text } label: {
                    Image(systemName: "doc.on.doc").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Copy Code")
            }
            Divider().padding(.horizontal, -14)
            if wrapCode {
                HighlightedSourceView(text: text, language: language)
            } else {
                ScrollView(.horizontal) {
                    HighlightedSourceView(text: text, language: language)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.field, in: RoundedRectangle(cornerRadius: ChatStyle.bodyRadius, style: .continuous))
        .buttonStyle(.plain)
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


private struct RichPreviewRequest: Identifiable {
    enum Kind: String {
        case latex, mermaid, html
        init?(language: String) {
            switch language.lowercased() {
            case "latex", "tex", "math": self = .latex
            case "mermaid": self = .mermaid
            case "html", "htm": self = .html
            default: return nil
            }
        }
        var title: LocalizedStringKey {
            switch self {
            case .latex: "Preview LaTeX"
            case .mermaid: "Preview Mermaid"
            case .html: "Preview HTML"
            }
        }
    }
    let id = UUID()
    let kind: Kind
    let sources: [String]
    var fitsLimit: Bool { sources.reduce(0) { $0 + $1.utf8.count } <= 131_072 }
}

private struct RichPreviewSheet: View {
    let request: RichPreviewRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var showSource = false

    var body: some View {
        NavigationStack {
            Group {
                if showSource || !request.fitsLimit {
                    ScrollView {
                        if !request.fitsLimit {
                            Text("Preview exceeds the safe rendering size limit.")
                                .font(.caption).foregroundStyle(.secondary).padding()
                        }
                        Text(request.sources.joined(separator: "\n\n"))
                            .font(.callout.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                } else {
                    OfflinePreview(request: request, dark: scheme == .dark)
                        .id(scheme)
                }
            }
            .navigationTitle(request.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(showSource ? "Preview" : "Source") { showSource.toggle() }
                        .disabled(!request.fitsLimit)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// An isolated, on-demand view. No message handler, native JavaScript bridge,
/// persistent cookies, external navigation or arbitrary filesystem access.
private struct OfflinePreview: UIViewRepresentable {
    let request: RichPreviewRequest
    let dark: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(handler: PreviewResourceHandler(request: request, dark: dark))
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = request.kind != .html
        configuration.setURLSchemeHandler(context.coordinator.handler, forURLScheme: "codex-preview")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .systemBackground
        view.scrollView.backgroundColor = .systemBackground
        view.load(URLRequest(url: URL(string: "codex-preview://local/index.html")!))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let handler: PreviewResourceHandler
        init(handler: PreviewResourceHandler) { self.handler = handler }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url, navigationAction.targetFrame != nil else { return .cancel }
            if url.scheme == "codex-preview", url.host == "local", url.path == "/index.html" { return .allow }
            if handler.kind == .html, url.absoluteString == "about:srcdoc",
               navigationAction.targetFrame?.isMainFrame == false { return .allow }
            return .cancel
        }
    }
}

private final class PreviewResourceHandler: NSObject, WKURLSchemeHandler {
    let kind: RichPreviewRequest.Kind
    private let page: Data

    init(request: RichPreviewRequest, dark: Bool) {
        kind = request.kind
        let foreground = dark ? "#f3f4f6" : "#151515"
        let background = dark ? "#101113" : "#ffffff"
        let style = "body{margin:16px;color:\(foreground);background:\(background);font:17px -apple-system,sans-serif;overflow-wrap:anywhere}pre{white-space:pre-wrap}svg{max-width:100%;height:auto}.formula{overflow-x:auto;margin:20px 0}iframe{width:100%;height:calc(100dvh - 40px);border:0}"
        let head = "<meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'><style>\(style)</style>"
        let document: String
        if request.kind == .html {
            let policy = "default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'; object-src 'none'"
            let inner = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">" + (request.sources.first ?? "")
            let parentPolicy = "default-src 'none'; style-src 'unsafe-inline'; frame-src 'self' about:; base-uri 'none'; form-action 'none'; object-src 'none'"
            document = "<!doctype html><html><head><meta http-equiv=\"Content-Security-Policy\" content=\"\(parentPolicy)\">\(head)</head><body><iframe title=\"HTML preview\" sandbox=\"\" referrerpolicy=\"no-referrer\" srcdoc=\"\(Self.escape(inner))\"></iframe></body></html>"
        } else {
            let policy = "default-src 'none'; script-src codex-preview:; style-src codex-preview: 'unsafe-inline'; font-src codex-preview:; img-src data:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'; object-src 'none'"
            let data = (try? JSONSerialization.data(withJSONObject: ["kind": request.kind.rawValue, "sources": request.sources, "dark": dark])) ?? Data()
            let library = request.kind == .latex
                ? "<link rel=\"stylesheet\" href=\"/katex.min.css\"><script src=\"/katex.min.js\"></script>"
                : "<script src=\"/mermaid.min.js\"></script>"
            document = "<!doctype html><html><head><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">\(head)\(library)</head><body><div id=\"output\" data-payload=\"\(data.base64EncodedString())\">Loading preview…</div><script src=\"/preview.js\"></script></body></html>"
        }
        page = Data(document.utf8)
        super.init()
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.scheme == "codex-preview", url.host == "local" else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let data: Data
        let mime: String
        if url.path == "/index.html" {
            data = page
            mime = "text/html"
        } else {
            let path = url.path
            let staticAssets = ["/katex.min.css", "/katex.min.js", "/mermaid.min.js", "/preview.js"]
            let fontName = (path as NSString).lastPathComponent
            let font = path == "/fonts/\(fontName)" &&
                fontName.range(of: #"^[A-Za-z0-9_-]+\.(woff2?|ttf)$"#, options: .regularExpression) != nil
            guard staticAssets.contains(path) || font,
                  let root = Bundle.main.resourceURL?.appendingPathComponent("PreviewResources", isDirectory: true),
                  let bytes = try? Data(contentsOf: root.appendingPathComponent(String(path.dropFirst())), options: .mappedIfSafe) else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            data = bytes
            switch url.pathExtension {
            case "js": mime = "application/javascript"
            case "css": mime = "text/css"
            case "woff": mime = "font/woff"
            case "woff2": mime = "font/woff2"
            case "ttf": mime = "font/ttf"
            default: mime = "application/octet-stream"
            }
        }
        urlSchemeTask.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count,
                                             textEncodingName: mime.hasPrefix("font/") ? nil : "utf-8"))
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

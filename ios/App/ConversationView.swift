import CodexProtocol
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct DraftAttachment: Identifiable, Sendable {
    let id = UUID()
    let data: Data
    var dataURL: String { "data:image/jpeg;base64," + data.base64EncodedString() }

    static func jpeg(from source: Data) throws -> DraftAttachment {
        guard source.count < 32 * 1024 * 1024,
              let imageSource = CGImageSourceCreateWithData(source as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { throw ImageError.invalid }
        let result = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ImageError.invalid
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(writer), result.length <= 2_000_000 else { throw ImageError.invalid }
        return DraftAttachment(data: result as Data)
    }

    enum ImageError: LocalizedError {
        case invalid
        var errorDescription: String? { "Unable to attach this image. Choose a smaller photo." }
    }
}

struct ConversationView: View {
    @ObservedObject var model: WorkspaceModel
    let openServers: () -> Void
    let openModels: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    @AppStorage("theme") private var theme = "system"
    @AppStorage("compact") private var compact = false
    @FocusState private var composing: Bool
    @State private var photo: PhotosPickerItem?
    @State private var approval: Approval?
    @State private var followTail = true
    @State private var pinnedBottom = true
    @State private var export = false
    @State private var exportFormat = "markdown"

    var body: some View {
        Group {
            if model.state == .offline && model.selected == nil {
                empty(symbol: "point.3.connected.trianglepath.dotted", title: "Connect to Codex",
                      message: model.notification ?? "Choose a server to open your conversations.") {
                    Button("Manage Servers", action: openServers).buttonStyle(.borderedProminent)
                }
            } else {
                Group {
                    if model.items.isEmpty, model.selected == nil, !model.loadingThread, model.state == .ready {
                        emptyConversation
                    } else {
                        transcript
                    }
                }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 8) {
                            if let notice = model.notification { noticeBar(notice) }
                            if !model.approvals.isEmpty { approvalMenu }
                            if model.selected?.readOnly == true {
                                Label("Read-only CLI history", systemImage: "lock")
                                    .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 10)
                            } else {
                                composer
                            }
                        }
                        .frame(maxWidth: 780)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 7)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            (theme == "black" ? Color.black : palette.canvas).ignoresSafeArea()
        }
        .sheet(item: $approval) { request in approvalSheet(request) }
        .task(id: photo) {
            guard let photo else { return }
            do {
                guard let bytes = try await photo.loadTransferable(type: Data.self) else {
                    throw DraftAttachment.ImageError.invalid
                }
                let processed = try await Task.detached(priority: .userInitiated) {
                    try DraftAttachment.jpeg(from: bytes)
                }.value
                if !Task.isCancelled { model.attachment = processed }
            } catch { model.report(error) }
        }
        .fileExporter(isPresented: $export, document: ThreadExport(items: model.items, format: exportFormat),
                      contentType: exportFormat == "json" ? .json : .plainText,
                      defaultFilename: exportFormat == "json" ? "conversation.json" : "conversation.md") { result in
            if case .failure(let error) = result { model.report(error) }
        }
    }

    private var emptyConversation: some View {
        VStack(spacing: 10) {
            Spacer()
            Text("What are we working on?")
                .font(.system(.largeTitle, design: .default).weight(.medium))
                .tracking(-0.95)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Spacer().frame(maxHeight: 44)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 16 : 25) {
                    if model.items.isEmpty {
                        if model.loadingThread || model.state == .connecting || model.state == .reconnecting {
                            ProgressView(model.state == .reconnecting ? "Reconnecting…" : "Loading…")
                                .frame(maxWidth: .infinity, minHeight: 250)
                        } else {
                            empty(symbol: "terminal", title: "What are we working on?",
                                  message: model.workspacePath.isEmpty ? model.server?.name ?? "" : model.workspacePath) {
                                EmptyView()
                            }
                            .frame(minHeight: 240)
                        }
                    }
                    if let cursor = model.nextTurnCursor {
                        Button {
                            let anchor = model.items.first?.id
                            followTail = false
                            Task {
                                await model.moreHistory()
                                if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                            }
                        } label: {
                            Label("Load Earlier Messages", systemImage: "clock.arrow.circlepath")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 13)
                                .frame(minHeight: 41)
                                .background(palette.field, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .disabled(model.loadingThread)
                        .accessibilityIdentifier("history.load-earlier")
                        .id(cursor)
                    }
                    ForEach(model.items) { item in
                        MessageRow(item: item, isStreaming: model.running && model.items.last?.id == item.id)
                    }
                    Color.clear.frame(height: 1).id("transcript-bottom")
                        .onAppear { pinnedBottom = true }
                        .onDisappear { pinnedBottom = false }
                }
                .frame(maxWidth: 750)
                .padding(.horizontal, 19)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.selected?.id) { _ in followTail = true }
            .onChange(of: model.items) { _ in
                if followTail {
                    proxy.scrollTo("transcript-bottom", anchor: .bottom)
                }
            }
            .simultaneousGesture(DragGesture().onChanged { _ in followTail = false })
            .overlay(alignment: .bottom) {
                if !pinnedBottom {
                    Button {
                        followTail = true
                        if reduceMotion { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                        else { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("transcript-bottom", anchor: .bottom) } }
                    } label: {
                        Image(systemName: "arrow.down").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Jump to Latest Message")
                    .buttonStyle(.plain)
                    .modifier(ChatControlSurface(shape: Circle()))
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 7) {
            if model.state == .ready {
                Button(action: openModels) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        Text(model.modelButtonTitle).fontWeight(.semibold).lineLimit(1)
                        if let effort = model.displayedReasoningEffort {
                            Capsule().fill(palette.hairline).frame(width: 1, height: 12)
                            Text(LocalizedStringKey(effort.capitalized)).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .frame(minHeight: 34)
                    .padding(.horizontal, 12)
                    .background(palette.field, in: Capsule())
                    .overlay { Capsule().strokeBorder(palette.hairline, lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose Model")
                .accessibilityValue(model.modelButtonTitle)
                .accessibilityIdentifier("composer.models")
            }
            HStack(alignment: .bottom, spacing: 8) {
                if !expandedComposer {
                    composerActions
                        .buttonStyle(.plain)
                        .modifier(ChatControlSurface(shape: Circle()))
                        .padding(.bottom, 2)
                }
                composerField
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: expandedComposer)
    }

    private var composerField: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let attachment = model.attachment, let image = UIImage(data: attachment.data) {
                HStack(spacing: 9) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 43, height: 43).clipShape(RoundedRectangle(cornerRadius: 9))
                    Text("Image attached").font(.caption)
                    Button {
                        model.attachment = nil
                        photo = nil
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Remove Image")
                }
                .padding(.leading, 13)
                .padding(.top, 8)
            }
            if let skill = model.skillMention?["name"].string {
                HStack(spacing: 6) {
                    Label(skill, systemImage: "sparkles").font(.caption)
                    Button {
                        model.skillMention = nil
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Remove Skill")
                }
                .padding(.leading, 14)
            }
            ZStack(alignment: .bottom) {
                TextField(model.running ? LocalizedStringKey("Guide the active turn") : LocalizedStringKey("Message Codex"),
                          text: $model.draft, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...7)
                    .focused($composing)
                    .padding(.leading, 15)
                    .padding(.trailing, expandedComposer ? 15 : trailingComposerInset)
                    .padding(.top, expandedComposer ? 13 : 9)
                    .padding(.bottom, expandedComposer ? 49 : 9)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .accessibilityIdentifier("composer.message")
                HStack(spacing: 4) {
                    if expandedComposer { composerActions }
                    Spacer(minLength: 10)
                    if model.running { stopButton }
                    if !model.running || hasDraft { sendButton }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, expandedComposer ? 2 : 0)
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(.plain)
        .padding(3)
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: expandedComposer ? 27 : 25).fill(palette.field)
            } else {
                RoundedRectangle(cornerRadius: expandedComposer ? 27 : 25).fill(.thinMaterial)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: expandedComposer ? 27 : 25).fill(palette.field.opacity(0.64))
        }
        .overlay {
            RoundedRectangle(cornerRadius: expandedComposer ? 27 : 25)
                .strokeBorder(palette.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: scheme == .dark ? .black.opacity(0.21) : .black.opacity(0.07),
                radius: 12, x: 0, y: 5)
    }

    private var expandedComposer: Bool { composing || model.draft.contains("\n") }

    private var hasDraft: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            model.attachment != nil || model.skillMention != nil
    }

    private var trailingComposerInset: CGFloat { model.running && hasDraft ? 90 : 49 }

    private var composerActions: some View {
        Menu {
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Attach Photo", systemImage: "photo")
            }
            if !model.items.isEmpty {
                Button {
                    exportFormat = "markdown"
                    export = true
                } label: { Label("Export Loaded Messages as Markdown", systemImage: "square.and.arrow.up") }
                Button {
                    exportFormat = "json"
                    export = true
                } label: { Label("Export Loaded Messages as JSON", systemImage: "doc.text") }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 22, weight: .medium))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Conversation Actions")
    }

    private var stopButton: some View {
        Button { Task { await model.interrupt() } } label: {
            Image(systemName: "stop.fill").font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .foregroundStyle(Color(uiColor: .systemBackground))
                .background(Color.primary, in: Circle())
                .frame(width: 43, height: 44)
        }
        .accessibilityLabel("Interrupt Turn")
        .disabled(model.state != .ready)
    }

    private var sendButton: some View {
        Button { Task { await model.send() } } label: {
            Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold))
                .frame(width: 34, height: 34)
                .foregroundStyle(hasDraft ? Color(uiColor: .systemBackground) : Color.secondary)
                .background(hasDraft ? Color.primary : palette.hairline, in: Circle())
                .frame(width: 43, height: 44)
        }
        .accessibilityLabel(model.running ? "Guide Turn" : "Send Message")
        .accessibilityIdentifier("composer.send")
        .disabled(model.state != .ready || model.busy || model.loadingThread || !hasDraft)
    }

    private var approvalMenu: some View {
        Menu {
            ForEach(model.approvals) { request in
                Button(request.title) { approval = request }
            }
        } label: {
            Label("\(model.approvals.count) Pending Approvals", systemImage: "hand.raised")
                .frame(minHeight: 44)
                .padding(.horizontal, 14)
                .background(.regularMaterial, in: Capsule())
        }
    }

    private func approvalSheet(_ request: Approval) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    LabeledContent("Conversation", value: request.threadID)
                    if !request.details.isEmpty {
                        Text(request.details).font(.body.monospaced()).textSelection(.enabled)
                    }
                    let change = model.affectedChange(for: request)
                    if let change {
                        Text(change.text).font(.body.monospaced()).textSelection(.enabled)
                        if !change.details.isEmpty { UnifiedDiffView(patch: change.details) }
                    } else if !request.hasScope {
                        Text("The scope is unavailable. Open the affected conversation to review the request.")
                    }
                    if request.threadID != model.selected?.id,
                       let thread = model.threads.first(where: { $0.id == request.threadID }) {
                        Button("Open Conversation") {
                            approval = nil
                            Task { await model.open(thread) }
                        }
                    }
                    Button("Approve Once") {
                        approval = nil
                        Task { await model.decide(request, allow: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!request.hasScope && change == nil)
                    Button("Decline", role: .destructive) {
                        approval = nil
                        Task { await model.decide(request, allow: false) }
                    }
                }.padding(20)
            }
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { approval = nil } } }
        }
    }

    private func noticeBar(_ notice: String) -> some View {
        HStack(alignment: .top) {
            Text(notice).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            Button { model.dismissNotice() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Dismiss Notice")
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func empty<Actions: View>(symbol: String, title: LocalizedStringKey, message: String,
                                      @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 34, weight: .medium)).foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            actions()
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}

private struct ThreadExport: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText, .json]
    let data: Data

    init(items: [TranscriptItem], format: String) {
        if format == "json" {
            let content = items.map { ["id": $0.id, "type": $0.kind, "text": $0.text, "details": $0.details] }
            data = (try? JSONSerialization.data(withJSONObject: content, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        } else {
            let text = items.map { "## \($0.kind)\n\n\($0.text)\n\n\($0.details)" }.joined(separator: "\n\n")
            data = Data(text.utf8)
        }
    }

    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

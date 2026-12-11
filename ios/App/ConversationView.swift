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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("theme") private var theme = "system"
    @AppStorage("compact") private var compact = false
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
                transcript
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
                        .padding(.bottom, 8)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme == "black" ? Color.black : Color(uiColor: .systemBackground))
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

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 12 : 22) {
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
                                .frame(minHeight: 44)
                        }
                        .disabled(model.loadingThread)
                        .accessibilityIdentifier("history.load-earlier")
                        .id(cursor)
                    }
                    ForEach(model.items) { item in MessageRow(item: item) }
                    Color.clear.frame(height: 1).id("transcript-bottom")
                        .onAppear { pinnedBottom = true }
                        .onDisappear { pinnedBottom = false }
                }
                .frame(maxWidth: 750)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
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
            .overlay(alignment: .bottomTrailing) {
                if !pinnedBottom {
                    Button {
                        followTail = true
                        if reduceMotion { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                        else { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("transcript-bottom", anchor: .bottom) } }
                    } label: {
                        Image(systemName: "arrow.down").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Jump to Latest Message")
                    .background(.regularMaterial, in: Circle())
                    .padding()
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let attachment = model.attachment, let image = UIImage(data: attachment.data) {
                HStack {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 8))
                    Text("Image attached").font(.caption)
                    Button { model.attachment = nil; photo = nil } label: { Label("Remove", systemImage: "xmark") }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .padding(.leading, 9)
            }
            if let skill = model.skillMention?["name"].string {
                HStack {
                    Label(skill, systemImage: "sparkles").font(.caption)
                    Button { model.skillMention = nil } label: { Label("Remove Skill", systemImage: "xmark") }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .padding(.leading, 12)
            }
            HStack(alignment: .bottom, spacing: 2) {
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
                    Image(systemName: "plus").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversation Actions")
                TextField(model.running ? LocalizedStringKey("Guide the active turn") : LocalizedStringKey("Message Codex"),
                          text: $model.draft, axis: .vertical)
                    .lineLimit(1...7)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("composer.message")
                if model.running {
                    Button { Task { await model.interrupt() } } label: {
                        Image(systemName: "stop.fill").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Interrupt Turn")
                    .disabled(model.state != .ready)
                }
                Button {
                    Task { await model.send() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.body.weight(.semibold))
                        .frame(width: 35, height: 35)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .background(Color.primary, in: Circle())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(model.running ? "Guide Turn" : "Send Message")
                .accessibilityIdentifier("composer.send")
                .disabled(model.state != .ready || model.busy || model.loadingThread ||
                          (model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                           model.attachment == nil && model.skillMention == nil))
            }
            Button(action: openModels) {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    Text(model.modelButtonTitle).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11)
                .frame(minHeight: 38)
            }
            .buttonStyle(.plain)
            .disabled(model.state != .ready)
            .accessibilityLabel("Choose Model")
            .accessibilityValue(model.modelButtonTitle)
            .accessibilityIdentifier("composer.models")
        }
        .padding(5)
        .modifier(ComposerSurface(opaque: reduceTransparency))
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

private struct ComposerSurface: ViewModifier {
    let opaque: Bool

    func body(content: Content) -> some View {
        if opaque {
            content.background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 25))
        } else if #available(iOS 26, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 25))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 25))
        }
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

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
    @StateObject private var dictation = ChatDictation()
    @State private var showsEffort = false
    @State private var showsPermissions = false
    @State private var showsUsage = false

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
        .onChange(of: model.selected?.id) { _ in resetComposerControls() }
        .onDisappear(perform: resetComposerControls)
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
        VStack(spacing: 6) {
            if model.state == .ready, expandedComposer || showsEffort {
                modelSelector
            }
            ZStack(alignment: .bottom) {
                composerField
                if showsEffort {
                    Rectangle().fill(palette.canvas).accessibilityHidden(true)
                    effortTrack
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: expandedComposer)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsEffort)
    }

    private var modelSelector: some View {
        HStack(spacing: 3) {
            if showsEffort {
                Button {
                    showsEffort = false
                } label: {
                    Image(systemName: "chevron.backward").font(.subheadline)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Return to Message")
            }
            Button {
                showsEffort = false
                openModels()
            } label: {
                HStack(spacing: 7) {
                    Text(model.modelButtonTitle).fontWeight(.semibold).lineLimit(1)
                    if let effort = model.displayedReasoningEffort {
                        Text(reasoningLabel(effort)).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(showsEffort ? .headline : .subheadline)
                .frame(minHeight: 44)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Choose Model")
            .accessibilityValue(model.modelButtonTitle)
            .accessibilityIdentifier("composer.models")
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: Capsule())
    }

    private var effortTrack: some View {
        GeometryReader { geometry in
            let efforts = model.supportedReasoningEfforts
            HStack(spacing: 4) {
                ForEach(efforts, id: \.self) { effort in
                    let selected = model.displayedReasoningEffort == effort
                    Button {
                        model.chooseModel(model.preferredModel, effort: effort)
                    } label: {
                        VStack(spacing: 5) {
                            Circle().fill(selected ? palette.accent : Color.secondary.opacity(0.45))
                                .frame(width: selected ? 14 : 8, height: selected ? 14 : 8)
                                .frame(height: 16)
                            Text(reasoningLabel(effort))
                                .font(.caption2.weight(selected ? .semibold : .regular))
                                .lineLimit(1).minimumScaleFactor(0.65)
                        }
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, minHeight: 51)
                        .background(selected ? palette.selection : Color.clear, in: Capsule())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("effort.\(effort)")
                }
            }
            .padding(7)
            .background(palette.field, in: Capsule())
            .overlay { Capsule().strokeBorder(palette.hairline, lineWidth: 1).allowsHitTesting(false) }
            .simultaneousGesture(DragGesture().onChanged { drag in
                guard !efforts.isEmpty, geometry.size.width > 14 else { return }
                let fraction = (drag.location.x - 7) / (geometry.size.width - 14)
                let index = Int(min(max(fraction, 0), 1) * CGFloat(efforts.count))
                let effort = efforts[min(index, efforts.count - 1)]
                if effort != model.displayedReasoningEffort { model.chooseModel(model.preferredModel, effort: effort) }
            })
        }
        .frame(height: 65)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reasoning Effort")
    }

    private func reasoningLabel(_ effort: String) -> LocalizedStringKey {
        switch effort {
        case "none": "None"
        case "minimal": "Minimal"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        default: LocalizedStringKey(effort.capitalized)
        }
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
                TextField(model.running ? LocalizedStringKey("Guide the active turn") : LocalizedStringKey("Send a message"),
                          text: $model.draft, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...7)
                    .multilineTextAlignment(expandedComposer || hasDraft ? .leading : .center)
                    .focused($composing)
                    .padding(.leading, expandedComposer ? 15 : 49)
                    .padding(.trailing, expandedComposer ? 15 : trailingComposerInset)
                    .padding(.top, expandedComposer ? 13 : 9)
                    .padding(.bottom, expandedComposer ? 56 : 9)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .accessibilityIdentifier("composer.message")
                HStack(spacing: 2) {
                    composerActions
                    if expandedComposer { permissionsButton }
                    Spacer(minLength: 4)
                    if expandedComposer {
                        usageButton
                        effortButton
                    }
                    if model.running { stopButton }
                    if hasDraft && !dictation.listening {
                        sendButton
                    } else if !model.running || dictation.listening {
                        microphoneButton
                    }
                }
                .accessibilityHidden(showsEffort)
                .padding(.horizontal, 4)
                .padding(.bottom, expandedComposer ? 2 : 0)
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(.plain)
        .padding(3)
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: expandedComposer ? 26 : 28).fill(palette.field)
            } else {
                RoundedRectangle(cornerRadius: expandedComposer ? 26 : 28)
                    .fill(expandedComposer ? AnyShapeStyle(palette.field) : AnyShapeStyle(.thinMaterial))
            }
        }
        .background {
            RoundedRectangle(cornerRadius: expandedComposer ? 26 : 28).fill(palette.field.opacity(0.64))
        }
        .overlay {
            RoundedRectangle(cornerRadius: expandedComposer ? 26 : 28)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.24 : 0.12), lineWidth: 0.75)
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

    private var permissionsButton: some View {
        Button {
            showsPermissions = true
        } label: {
            Image(systemName: "shield")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(scheme == .dark ? Color.yellow : Color.orange)
                .frame(width: 42, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Execution Permissions")
        .popover(isPresented: $showsPermissions) {
            ExecutionPermissionsView(model: model, close: { showsPermissions = false })
                .presentationDetents([.medium])
        }
    }

    private var usageButton: some View {
        Button {
            showsUsage = true
        } label: {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.65), lineWidth: 1.8)
                if let usage = model.contextFraction {
                    Circle().trim(from: 0, to: usage)
                        .stroke(palette.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 20, height: 20)
            .frame(width: 41, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Context Usage")
        .popover(isPresented: $showsUsage) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Context Usage").font(.headline)
                if let usage = model.contextFraction {
                    Text(usage, format: .percent.precision(.fractionLength(0)))
                    ProgressView(value: usage)
                } else {
                    Text("The server hasn't reported context usage for this conversation.")
                        .foregroundStyle(.secondary)
                }
                Button("Done") { showsUsage = false }
                    .frame(minHeight: 44)
            }
            .padding(24)
            .presentationDetents([.medium])
        }
    }

    private var effortButton: some View {
        Button {
            if model.supportedReasoningEfforts.isEmpty {
                openModels()
            } else {
                showsEffort.toggle()
            }
        } label: {
            Image(systemName: "speedometer").font(.system(size: 20, weight: .medium))
                .frame(width: 41, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Adjust Reasoning Effort")
        .accessibilityIdentifier("composer.effort")
        .disabled(model.state != .ready)
    }

    private var microphoneButton: some View {
        Button {
            if dictation.listening {
                dictation.stop()
            } else {
                composing = true
                let prefix = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    await dictation.start(update: { text in
                        model.draft = prefix.isEmpty ? text : "\(prefix) \(text)"
                    }, failure: { reason in
                        model.report(RPCError(code: -1, message: reason))
                    })
                }
            }
        } label: {
            Image(systemName: dictation.listening ? "mic.fill" : "mic")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(dictation.listening ? Color.red : Color.primary)
                .frame(width: 43, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(dictation.listening ? Text("Stop Dictation") : Text("Dictate Message"))
        .disabled(model.state != .ready)
    }

    private func resetComposerControls() {
        dictation.stop()
        showsEffort = false
        showsPermissions = false
        showsUsage = false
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
        Button {
            composing = false
            followTail = true
            showsEffort = false
            Task { await model.send() }
        } label: {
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

private struct ExecutionPermissionsView: View {
    let model: WorkspaceModel
    let close: () -> Void
    @State private var sandbox: String?
    @State private var approval: String?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Execution Permissions").font(.headline)
                if !loaded {
                    ProgressView()
                } else if sandbox == nil, approval == nil {
                    Text("The server hasn't reported permissions for this workspace.")
                        .foregroundStyle(.secondary)
                } else {
                    if let sandbox { LabeledContent("Sandbox", value: sandbox) }
                    if let approval { LabeledContent("Approval", value: approval) }
                }
                Button("Done", action: close).frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .task {
            if let permissions = try? await model.executionPermissions() {
                sandbox = permissions.sandbox
                approval = permissions.approval
            }
            loaded = true
        }
    }
}

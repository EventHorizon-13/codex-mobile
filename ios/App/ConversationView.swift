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
    let openProjects: () -> Void
    let openSkills: () -> Void
    let readAloud: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatBackground) private var chatBackground
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    @AppStorage("compact") private var compact = false
    @FocusState private var composing: Bool
    @State private var photo: PhotosPickerItem?
    @State private var approval: Approval?
    @State private var followTail = true
    @State private var pinnedBottom = true
    @State private var showsQueue = false
    @State private var showsTemplates = false
    @State private var exportURL: URL?
    @State private var exporting = false
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var dictation = ChatDictation()
    @State private var showsEffort = false
    @Namespace private var effortHighlight
    @State private var showsPermissions = false
    @State private var showsUsage = false

    var body: some View {
        Group {
            if model.state == .offline && model.selected == nil {
                connectionWelcome
            } else {
                Group {
                    if model.items.isEmpty, model.selected == nil, !model.loadingThread, model.state == .ready {
                        emptyConversation
                    } else {
                        transcript
                    }
                }
                    .chatBar(edge: .bottom) {
                        VStack(spacing: 8) {
                            if let notice = model.notification { noticeBar(notice) }
                            if !model.approvals.isEmpty { approvalMenu }
                            if !model.queuedMessages.isEmpty { queueButton }
                            if exporting { ProgressView("Preparing Export…").font(.footnote) }
                            if model.selected?.readOnly == true || model.readOnlyAccount {
                                HStack {
                                    if model.readOnlyAccount {
                                        Label("Read-only account", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                                    } else {
                                        Label("Read-only CLI history", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Menu {
                                        Button("Markdown") { exportHistory(json: false) }
                                        Button("JSON") { exportHistory(json: true) }
                                    } label: { Label("Export Conversation", systemImage: "square.and.arrow.up") }
                                    .disabled(exporting || model.loadingThread || model.state != .ready || model.selected == nil)
                                }
                                .frame(minHeight: 44)
                            } else {
                                composer
                            }
                        }
                        .frame(maxWidth: ChatStyle.readableWidth)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 7)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            (chatBackground ?? palette.canvas).ignoresSafeArea()
        }
        .onChange(of: model.server?.id) { _ in
            showsTemplates = false
            showsQueue = false
            photo = nil
            clearExport()
        }
        .onChange(of: model.selected?.id) { _ in
            resetComposerControls()
            showsQueue = false
            clearExport()
        }
        .onChange(of: composing) { focused in
            if !focused { dictation.stop() }
        }
        .onChange(of: model.state) { state in
            if state != .ready { resetComposerControls(); approval = nil }
        }
        .onDisappear(perform: resetComposerControls)
        .sheet(item: $approval) { request in approvalSheet(request) }
        .task(id: photo) {
            guard let photo else { return }
            let profile = model.server?.id
            let thread = model.selected?.id
            do {
                guard let bytes = try await photo.loadTransferable(type: Data.self) else {
                    throw DraftAttachment.ImageError.invalid
                }
                let processed = try await Task.detached(priority: .userInitiated) {
                    try DraftAttachment.jpeg(from: bytes)
                }.value
                if !Task.isCancelled, profile == model.server?.id, thread == model.selected?.id {
                    model.attachment = processed
                }
            } catch { model.report(error) }
        }
        .sheet(isPresented: $showsQueue) { queueSheet }
        .sheet(isPresented: $showsTemplates) {
            PromptLibrary(account: model.signedInAccount == nil ? nil : model.server?.id) { prompt in
                if !model.draft.isEmpty { model.draft += "\n" }
                model.draft += prompt
                composing = true
            }
        }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { clearExport() } })) {
            if let exportURL {
                VStack(spacing: 18) {
                    WorkspaceBadge(symbol: "doc.text")
                    Text(exportURL.lastPathComponent).font(.headline)
                    ShareLink(item: exportURL) { Label("Save or Share", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.borderedProminent)
                    Button("Done", action: clearExport).frame(minHeight: 44)
                }
                .padding()
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func clearExport() {
        if let url = exportURL, url.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        exportURL = nil
    }

    private var connectionWelcome: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 12)
                    TerminalMark(size: heightClass == .compact ? 54 : 86)
                    Text("Connect to Codex").font(ChatStyle.title).accessibilityAddTraits(.isHeader)
                    if let notice = model.notification {
                        Text(notice).foregroundStyle(.secondary).textSelection(.enabled)
                    } else {
                        Text("Connect your server to open your projects and conversations.")
                            .font(.body).foregroundStyle(.secondary).lineSpacing(3).frame(maxWidth: 290)
                    }
                    Spacer(minLength: 12)
                    Button(action: openServers) {
                        HStack(spacing: 10) {
                            Text("Manage Servers")
                            Image(systemName: "arrow.right").font(.subheadline.weight(.semibold))
                        }
                    }
                    .accessibilityLabel("Manage Servers")
                    .buttonStyle(ActionPill())
                    .frame(maxWidth: 370)
                    Text("Codex Mobile is an independent Codex client.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(22)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
        .multilineTextAlignment(.center)
    }

    private var emptyConversation: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            if heightClass != .compact && !composing {
                TerminalMark(size: 56)
            }
            Text("What are we working on?")
                .font(ChatStyle.title)
                .tracking(-0.5).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if !composing, heightClass != .compact {
                Button(action: openProjects) {
                    HStack(spacing: 7) {
                        Image(systemName: "folder")
                        if model.workspacePath.isEmpty {
                            Text("Projects")
                        } else {
                            Text((model.workspacePath as NSString).lastPathComponent).lineLimit(1)
                        }
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    .frame(minHeight: 44).padding(.horizontal, 14)
                    .background(palette.field, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            if !composing && !hasDraft && heightClass != .compact {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        starter("Explore Project", "folder", "Explain the structure of this project and where to start reading. Do not change files.")
                        starter("Review Changes", "arrow.branch", "Review my uncommitted changes for correctness and risks. Do not change files.")
                        Button { showsTemplates = true } label: { shortcutLabel("My Prompts", "bookmark") }
                    }
                    .padding(.horizontal, ChatStyle.gutter)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: ChatStyle.readableWidth)
    }

    private func starter(_ label: LocalizedStringKey, _ symbol: String, _ prompt: String.LocalizationValue) -> some View {
        Button {
            model.draft = String(localized: prompt)
            composing = true
        } label: { shortcutLabel(label, symbol) }
    }

    private func shortcutLabel(_ label: LocalizedStringKey, _ symbol: String) -> some View {
        Label(label, systemImage: symbol)
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 15).frame(minHeight: 44)
            .overlay { Capsule().stroke(palette.hairline, lineWidth: 1) }
    }

    private func forkAction(for item: TranscriptItem) -> (() -> Void)? {
        guard model.canFork(after: item) else { return nil }
        return { Task { await model.fork(after: item) } }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 16 : 29) {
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
                        MessageRow(item: item, readAloud: readAloud, isStreaming: model.running && model.items.last?.id == item.id,
                                   onFork: forkAction(for: item))
                    }
                    if model.running {
                        HStack(spacing: 9) {
                            ProgressView().controlSize(.small)
                            Text("Working").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Color.clear.frame(height: 1).id("transcript-bottom")
                }
                .frame(maxWidth: ChatStyle.readableWidth)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background {
                    GeometryReader { body in
                        Color.clear.preference(key: TranscriptBottom.self, value: body.frame(in: .named("reader")).maxY)
                    }
                }
            }
            .coordinateSpace(name: "reader")
            .overlayPreferenceValue(TranscriptBottom.self) { bottom in
                GeometryReader { viewport in
                    let nearBottom = bottom <= viewport.size.height + 36
                    Color.clear.onAppear { pinnedBottom = nearBottom }
                        .onChange(of: nearBottom) { value in
                            pinnedBottom = value
                            if value { followTail = true }
                        }
                }
                .allowsHitTesting(false)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.selected?.id) { _ in followTail = true }
            .onChange(of: model.items) { _ in
                if followTail {
                    proxy.scrollTo("transcript-bottom", anchor: .bottom)
                }
            }
            .simultaneousGesture(DragGesture().onChanged { drag in
                if drag.translation.height > 3 { followTail = false }
            }.onEnded { _ in
                if pinnedBottom { followTail = true }
            })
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
        ChatGlassGroup(spacing: 6) {
            VStack(spacing: 2) {
                if model.state == .ready && showsEffort {
                    modelSelector
                    effortTrack
                }
                if !showsEffort { slashSuggestions }
                composerField
            }
            .padding(6)
            .modifier(ChatControlSurface(shape: RoundedRectangle(cornerRadius: ChatStyle.composerRadius, style: .continuous)))
        }
        .animation(reduceMotion ? nil : ChatStyle.transition, value: expandedComposer)
        .animation(reduceMotion ? nil : ChatStyle.transition, value: showsEffort)
    }

    @ViewBuilder
    private var slashSuggestions: some View {
        let query = model.draft.lowercased()
        if query.hasPrefix("/") && !query.contains(" ") && composing {
            let commands = ["/model", "/project", "/skills", "/prompts"].filter {
                $0.hasPrefix(query) && ($0 != "/skills" || model.signedInAccount == nil)
            }
            if !commands.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Local Shortcuts").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(commands, id: \.self) { command in
                                Button(command) {
                                    model.draft = ""
                                    switch command {
                                    case "/model": openModels()
                                    case "/project": openProjects()
                                    case "/skills": openSkills()
                                    default: showsTemplates = true
                                    }
                                }
                                .font(.footnote.monospaced()).frame(minHeight: 44)
                                .padding(.horizontal, 9)
                            }
                        }
                    }
                }
                .padding(.top, 5)
            }
        }
    }

    private var modelSelector: some View {
        HStack(spacing: 4) {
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
                .font(.headline)
                .frame(minHeight: 44)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Choose Model")
            .accessibilityValue(model.modelButtonTitle)
            .accessibilityIdentifier("composer.models")
            Button {
                showsEffort = false
                composing = true
            } label: {
                Image(systemName: "checkmark").font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(palette.selection, in: Circle())
            }
            .accessibilityLabel("Return to Message")
        }
        .buttonStyle(.plain)
    }

    private var effortTrack: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.supportedReasoningEfforts, id: \.self) { effort in
                    let selected = model.displayedReasoningEffort == effort
                    Button {
                        model.chooseModel(model.preferredModel, effort: effort)
                    } label: {
                        Text(reasoningLabel(effort))
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .lineLimit(1).padding(.horizontal, 12).frame(minWidth: 48, minHeight: 44)
                            .background {
                                if selected {
                                    Capsule().fill(palette.selection)
                                        .matchedGeometryEffect(id: "highlight", in: effortHighlight)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("effort.\(effort)")
                }
            }
            .padding(.horizontal, 6)
            .animation(reduceMotion ? nil : ChatStyle.transition, value: model.displayedReasoningEffort)
        }
        .disabled(model.running)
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
            TextField(model.running ? String(localized: "Guide the active turn") : String(localized: "Message Codex"),
                      text: $model.draft, axis: .vertical)
                .font(.body)
                .lineLimit(1...(heightClass == .compact ? 2 : 6))
                .multilineTextAlignment(.leading)
                .focused($composing)
                .padding(.horizontal, 13).padding(.top, 4)
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .accessibilityIdentifier("composer.message")
            if !showsEffort {
                HStack(spacing: 0) {
                    composerActions
                    if expandedComposer { permissionsButton }
                    effortButton
                    Spacer(minLength: 0)
                    if expandedComposer { usageButton }
                    if model.running { stopButton }
                    if hasDraft && !dictation.listening {
                        sendButton
                    } else if !model.running || dictation.listening {
                        microphoneButton
                    }
                }
                .padding(.horizontal, 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var expandedComposer: Bool { composing || hasDraft }

    private var hasDraft: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            model.attachment != nil || model.skillMention != nil
    }

    private func exportHistory(json: Bool) {
        guard !exporting else { return }
        exporting = true
        Task {
            defer { exporting = false }
            exportURL = await model.exportHistory(json: json)
        }
    }

    private var composerActions: some View {
        Menu {
            Button(action: openModels) {
                Label("Choose Model", systemImage: "slider.horizontal.3")
            }
            .disabled(model.state != .ready)
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Attach Photo", systemImage: "photo")
            }
            if model.signedInAccount == nil {
                Button(action: openSkills) { Label("MCP & Skills", systemImage: "puzzlepiece.extension") }
            }
            Button { showsTemplates = true } label: { Label("My Prompts", systemImage: "bookmark") }
                .accessibilityIdentifier("workspace.prompts")
            if model.selected != nil && model.running {
                Button {
                    model.enqueueDraft()
                    composing = false
                } label: { Label("Queue After This Turn", systemImage: "text.badge.plus") }
                .disabled(!hasDraft || model.busy)
                .accessibilityIdentifier("composer.enqueue")
            }
            if !model.items.isEmpty {
                Menu {
                    Button("Markdown") { exportHistory(json: false) }
                    Button("JSON") { exportHistory(json: true) }
                } label: { Label("Export Conversation", systemImage: "square.and.arrow.up") }
                .disabled(exporting || model.loadingThread || model.state != .ready)
                .accessibilityIdentifier("composer.export")
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                .frame(width: 34, height: 34).background(palette.selection, in: Circle())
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
                .foregroundStyle(.secondary)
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
                Circle().stroke(Color.secondary.opacity(0.28), lineWidth: 2.3)
                if let usage = model.contextFraction {
                    Circle().trim(from: 0, to: usage)
                        .stroke(Color.primary, style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 23, height: 23)
            .frame(width: 41, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Context Usage")
        .popover(isPresented: $showsUsage) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Context Window").font(.headline)
                if let usage = model.contextFraction,
                   let used = model.contextUsedTokens, let window = model.contextWindowTokens {
                    HStack(spacing: 5) {
                        Text("Remaining")
                        Text(1 - usage, format: .percent.precision(.fractionLength(0)))
                        Text("(\(used.formatted()) / \(window.formatted()))")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("The server hasn't reported context usage for this conversation.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Done") { showsUsage = false }
                    .font(.caption.weight(.medium))
                    .frame(minHeight: 30)
            }
            .padding(16)
            .frame(maxWidth: 300)
            .modifier(CompactContextPopover())
        }
    }

    private var effortButton: some View {
        Button {
            if model.supportedReasoningEfforts.isEmpty || model.running {
                showsEffort = false
                openModels()
            } else {
                showsEffort.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16, weight: .medium))
                if !typeSize.isAccessibilitySize {
                    Text(model.modelButtonTitle == "Choose Model" ? String(localized: "Choose Model") : model.modelButtonTitle)
                        .font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Adjust Reasoning Effort")
        .accessibilityValue(model.modelButtonTitle)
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

    private var queueButton: some View {
        Button { showsQueue = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "text.badge.plus")
                Text("Queue").font(.footnote.weight(.semibold))
                Text(model.queuedMessages.count.formatted()).font(.footnote.monospacedDigit())
                if model.queuedMessages.contains(where: { $0.uncertain }) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, 14).frame(minHeight: 44)
            .modifier(ChatControlSurface(shape: Capsule()))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("queue.open")
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                if model.queuedMessages.contains(where: { $0.uncertain }) {
                    Section {
                        Label("Delivery unknown. Check the conversation before removing this item. It will not be resent automatically.", systemImage: "exclamationmark.triangle")
                            .font(.callout)
                    }
                }
                ForEach(model.queuedMessages, id: \.id) { queued in
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(queued.uncertain ? "Delivery Unknown" : "Queued")
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            if queued.image != nil {
                                Label("Queued Photo", systemImage: "photo").font(.footnote)
                            }
                            if let name = queued.skill?["name"].string {
                                Label(name, systemImage: "puzzlepiece.extension").font(.footnote)
                            }
                            if !queued.text.isEmpty { Text(queued.text).textSelection(.enabled) }
                        }
                        Spacer()
                        Button(role: .destructive) { model.removeQueuedMessage(queued.id) } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }.accessibilityLabel("Remove")
                    }
                }
                Button("Resume Queue") { model.resumeQueue() }
                    .disabled(model.readOnlyAccount || model.running || model.state != .ready || model.queuedMessages.isEmpty ||
                              model.queuedMessages.contains(where: { $0.uncertain }))
            }
            .navigationTitle("Queue")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsQueue = false } } }
        }
    }

    private var approvalMenu: some View {
        Menu {
            ForEach(model.approvals) { request in
                Button(LocalizedStringKey(request.title)) { approval = request }
            }
        } label: {
            Label("\(model.approvals.count) Pending Approvals", systemImage: "hand.raised")
                .frame(minHeight: 44)
                .padding(.horizontal, 14)
                .modifier(ChatControlSurface(shape: Capsule()))
        }
    }

    private func approvalSheet(_ request: Approval) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        WorkspaceBadge(symbol: request.isFileChange ? "doc.text" : "terminal")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Conversation").font(.caption).foregroundStyle(.secondary)
                            Text(request.threadID).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                    }
                    if !request.details.isEmpty {
                        Text(request.details).font(.callout.monospaced()).textSelection(.enabled)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.field, in: RoundedRectangle(cornerRadius: ChatStyle.bodyRadius))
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
                    .buttonStyle(ActionPill())
                    .disabled((!request.hasScope && change == nil) || !model.approvals.contains(request) || model.state != .ready)
                    Button("Decline", role: .destructive) {
                        approval = nil
                        Task { await model.decide(request, allow: false) }
                    }
                }.padding(20)
            }
            .navigationTitle(LocalizedStringKey(request.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { approval = nil } } }
        }
    }

    private func noticeBar(_ notice: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).padding(.top, 12)
            Text(notice).font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
            Button { model.dismissNotice() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel("Dismiss Notice")
        }
        .padding(.leading, 12)
        .modifier(ChatControlSurface(shape: RoundedRectangle(cornerRadius: ChatStyle.bodyRadius)))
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

private struct TranscriptBottom: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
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
private struct CompactContextPopover: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationCompactAdaptation(.popover)
        } else {
            content.presentationDetents([.medium])
        }
    }
}

/// These are personal, on-device shortcuts. Inserting a prompt never sends it.
private struct PromptLibrary: View {
    let insert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage private var stored: Data

    init(account: UUID?, insert: @escaping (String) -> Void) {
        self.insert = insert
        let key = account.map { "personalPromptLibrary." + $0.uuidString } ?? "personalPromptLibrary"
        self._stored = AppStorage(wrappedValue: Data(), key)
    }
    @State private var editing: Prompt?
    @State private var confirmRemoval: Prompt?

    private struct Prompt: Codable, Identifiable {
        var id = UUID()
        var name = ""
        var text = ""
    }

    private var prompts: [Prompt] {
        (try? JSONDecoder().decode([Prompt].self, from: stored)) ?? []
    }

    private func store(_ updated: [Prompt]) {
        if let encoded = try? JSONEncoder().encode(updated) { stored = encoded }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(prompts) { prompt in
                        Button {
                            insert(prompt.text)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(prompt.name).font(.headline)
                                Text(prompt.text).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Remove", role: .destructive) { confirmRemoval = prompt }
                            Button("Edit") { editing = prompt }
                        }
                        .contextMenu {
                            Button("Edit") { editing = prompt }
                            Button("Remove", role: .destructive) { confirmRemoval = prompt }
                        }
                    }
                    Button { editing = Prompt() } label: { Label("New Prompt", systemImage: "plus") }
                } footer: {
                    Text("Stored on this device. Tap a prompt to insert it without sending.")
                }
            }
            .navigationTitle("My Prompts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { prompt in
                PromptEditor(prompt: prompt) { updated in
                    var values = prompts
                    if let index = values.firstIndex(where: { $0.id == updated.id }) {
                        values[index] = updated
                    } else { values.append(updated) }
                    store(values)
                }
            }
            .alert("Remove Prompt?", isPresented: Binding(
                get: { confirmRemoval != nil }, set: { if !$0 { confirmRemoval = nil } }
            ), presenting: confirmRemoval) { prompt in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { store(prompts.filter { $0.id != prompt.id }) }
            }
        }
    }

    private struct PromptEditor: View {
        @State var prompt: Prompt
        let save: (Prompt) -> Void
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                Form {
                    TextField("Name", text: $prompt.name)
                    TextField("Prompt", text: $prompt.text, axis: .vertical).lineLimit(5...18)
                }
                .navigationTitle("Prompt")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save(prompt); dismiss() }
                            .disabled(prompt.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                      prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

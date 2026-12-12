import CodexProtocol
import SwiftUI

struct ConversationView: View {
    @ObservedObject var model: WorkspaceModel
    let openServers: () -> Void
    let openModels: () -> Void
    let openProjects: () -> Void
    let openSkills: () -> Void
    let openHistory: () -> Void
    let newChat: () -> Void
    let openFiles: (() -> Void)?
    let openSettings: () -> Void
    let readAloud: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatBackground) private var chatBackground
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    @AppStorage("compact") private var compact = false
    @FocusState private var composing: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.layoutDirection) private var direction
    @State private var attachmentSource: WorkspaceAttachmentSource?
    @State private var dictationDraft = ""
    @State private var dictationSession = UUID()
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
    @GestureState private var dragEffort: Int? = nil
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
                        .padding(.horizontal, 18)
                        .padding(.bottom, 6)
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
            resetComposerControls()
            clearExport()
        }
        .onChange(of: model.selected?.id) { _ in
            resetComposerControls()
            showsQueue = false
            clearExport()
        }
        .onChange(of: composing) { focused in
            if !focused { cancelDictation(); showsEffort = false }
        }
        .onChange(of: model.draft) { text in
            // A manual edit wins over any later partial recognition result.
            if dictation.listening && text != dictationDraft { cancelDictation() }
        }
        .onChange(of: scene) { phase in
            if phase == .background { cancelDictation() }
        }
        .onChange(of: model.running) { running in
            if running { showsEffort = false }
        }
        .onChange(of: model.supportedReasoningEfforts) { levels in
            if levels.isEmpty { showsEffort = false }
        }
        .onChange(of: model.state) { state in
            if state != .ready { resetComposerControls(); approval = nil }
        }
        .onDisappear(perform: resetComposerControls)
        .sheet(item: $approval) { request in approvalSheet(request) }
        .workspaceAttachmentPicker(model: model, selection: $attachmentSource)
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
        VStack(spacing: 8) {
            ChatGlassGroup(spacing: 7) {
                VStack(spacing: 0) {
                    if showsEffort {
                        modelSelector
                        effortTrack
                    }
                    // Keep a single real text field mounted so UIKit keeps its keyboard
                    // and insertion point while the reasoning control is on screen.
                    composerField
                        .frame(height: showsEffort ? 0 : nil)
                        .opacity(showsEffort ? 0 : 1)
                        .accessibilityHidden(showsEffort)
                        .allowsHitTesting(!showsEffort)
                }
            }
            if !expandedComposer && heightClass != .compact && widthClass != .regular {
                quickActions
            }
        }
        .animation(reduceMotion ? nil : ChatStyle.transition, value: expandedComposer)
        .animation(reduceMotion ? nil : ChatStyle.transition, value: showsEffort)
    }

    private var quickActions: some View {
        HStack(spacing: 0) {
            quickAction("Projects", "house", action: openProjects)
            quickAction("Conversations", "bubble.left.and.bubble.right", action: openHistory)
            Button(action: newChat) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 20, weight: .medium))
                    .frame(maxWidth: 65, minHeight: 40)
                    .modifier(ChatControlSurface(shape: Capsule()))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("New Conversation")
            if let openFiles {
                quickAction("Files", "folder", action: openFiles)
            } else {
                quickAction("My Prompts", "bookmark") { showsTemplates = true }
            }
            quickAction("Settings", "square.grid.2x2", action: openSettings)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
    }

    private func quickAction(_ label: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(label))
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
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Button {
                showsEffort = false
                openModels()
            } label: {
                HStack(spacing: 6) {
                    Text(model.modelButtonTitle).fontWeight(.medium).lineLimit(1)
                    if let level = effortTitle {
                        Text(reasoningLabel(level)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Image(systemName: "chevron.right").font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.title3)
                .frame(minHeight: 44)
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Choose Model")
            .accessibilityValue(model.modelButtonTitle)
            .accessibilityIdentifier("composer.models")
            Spacer(minLength: 0)
            Button { showsEffort = false; composing = true } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold))
                    .frame(width: 32, height: 32).background(palette.selection, in: Circle())
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Return to Message")
        }
        .buttonStyle(.plain)
    }

    private var effortTitle: String? {
        let levels = model.supportedReasoningEfforts
        guard !levels.isEmpty else { return nil }
        return levels[selectedLevel(levels)]
    }

    private func selectedLevel(_ levels: [String]) -> Int {
        if let dragEffort, levels.indices.contains(dragEffort) { return dragEffort }
        return levels.firstIndex(of: model.displayedReasoningEffort ?? "") ?? 0
    }

    private var effortTrack: some View {
        let levels = model.supportedReasoningEfforts
        let index = selectedLevel(levels)
        return GeometryReader { bounds in
            let step = bounds.size.width / CGFloat(max(levels.count, 1))
            let diameter = max(5, min(44, step))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.accentColor)
                    .frame(width: (CGFloat(index) + 0.5) * step + diameter / 2, height: 46)
                HStack(spacing: 0) {
                    ForEach(Array(levels.enumerated()), id: \.element) { position, level in
                        Button {
                            model.chooseModel(model.preferredModel, effort: level)
                        } label: {
                            Circle()
                                .fill(position <= index ? Color.white.opacity(0.20) : Color.secondary.opacity(0.60))
                                .frame(width: 11, height: 11)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(reasoningLabel(level)))
                        .accessibilityAddTraits(position == index ? .isSelected : [])
                        .accessibilityIdentifier("effort.\(level)")
                    }
                }
                Circle().fill(Color.white)
                    .frame(width: diameter - 4, height: diameter - 4)
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    .offset(x: (direction == .rightToLeft ? -1 : 1) * ((CGFloat(index) + 0.5) * step - diameter / 2 + 2))
                    .allowsHitTesting(false)
            }
            .frame(width: bounds.size.width, height: bounds.size.height, alignment: .leading)
            .contentShape(Capsule())
            .simultaneousGesture(DragGesture(minimumDistance: 4)
                .updating($dragEffort) { drag, selection, _ in
                    selection = effortIndex(at: drag.location.x, width: bounds.size.width, count: levels.count)
                }
                .onEnded { drag in
                    let i = effortIndex(at: drag.location.x, width: bounds.size.width, count: levels.count)
                    if levels.indices.contains(i), levels == model.supportedReasoningEfforts, !model.running {
                        model.chooseModel(model.preferredModel, effort: levels[i])
                    }
                })
        }
        .frame(height: 48)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: index)
        .padding(10)
        .modifier(ChatControlSurface(shape: Capsule(), interactive: false))
        .padding(.horizontal, 9)
        .disabled(model.running)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reasoning Effort")
    }

    private func effortIndex(at x: CGFloat, width: CGFloat, count: Int) -> Int {
        let fraction = min(1, max(0, x / max(1, width)))
        return max(0, min(count - 1, Int((direction == .rightToLeft ? 1 - fraction : fraction) * CGFloat(count))))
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

    private var fieldHint: String {
        if model.running { return String(localized: "Guide the active turn") }
        if let host = model.server?.name, !host.isEmpty { return String(localized: "Work on \(host)") }
        return String(localized: "Message Codex")
    }

    private var composerField: some View {
        VStack(alignment: .leading, spacing: 0) {
            slashSuggestions
            WorkspaceAttachmentPreview(model: model)
            if let skill = model.skillMention?["name"].string {
                HStack(spacing: 6) {
                    Label(skill, systemImage: "sparkles").font(.caption)
                    Button { model.skillMention = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Remove Skill")
                }
                .padding(.leading, 14)
            }
            if dictation.listening {
                dictationStatus
            } else if dictation.needsSettings, model.notification != nil,
                      let url = URL(string: UIApplication.openSettingsURLString) {
                Link(destination: url) { Label("Open System Settings", systemImage: "gearshape") }
                    .padding(.horizontal, 14).frame(minHeight: 44)
            }
            HStack(alignment: .bottom, spacing: 0) {
                composerActions
                TextField(fieldHint, text: $model.draft, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...(heightClass == .compact ? 2 : 6))
                    .multilineTextAlignment(expandedComposer ? .leading : .center)
                    .focused($composing)
                    .padding(.horizontal, 1)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("composer.message")
                if model.running { stopButton }
                if hasDraft && !dictation.listening {
                    sendButton
                } else if !model.running || dictation.listening {
                    microphoneButton
                }
            }
            if expandedComposer {
                HStack(spacing: 1) {
                    if model.signedInAccount == nil { permissionsButton }
                    effortButton
                    Spacer(minLength: 0)
                    usageButton
                    if composing {
                        Button { composing = false } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Hide Keyboard")
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 3)
        .padding(.vertical, expandedComposer ? 3 : 1)
        .modifier(ChatControlSurface(shape: RoundedRectangle(cornerRadius: expandedComposer ? 27 : 23, style: .continuous),
                                     interactive: false))
    }

    private var expandedComposer: Bool { composing || hasDraft || dictation.listening || showsEffort || model.importingAttachment }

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
            WorkspaceAttachmentPickerButtons(selection: $attachmentSource)
            if model.signedInAccount == nil {
                Button(action: openSkills) { Label("MCP & Skills", systemImage: "puzzlepiece.extension") }
            }
            Button { showsTemplates = true } label: { Label("My Prompts", systemImage: "bookmark") }
                .accessibilityIdentifier("workspace.prompts")
            Button(action: openModels) {
                Label("Choose Model", systemImage: "slider.horizontal.3")
            }
            .disabled(model.state != .ready)
            if model.selected != nil && model.running {
                Button {
                    model.enqueueDraft()
                    composing = false
                } label: { Label("Queue After This Turn", systemImage: "text.badge.plus") }
                .disabled(!hasDraft || model.busy || model.importingAttachment || dictation.listening)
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
            Image(systemName: "plus").font(.system(size: 21, weight: .regular))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Conversation Actions")
        .accessibilityIdentifier("composer.actions")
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
                .presentationDetents([.height(390), .large])
                .modifier(FrostedPermissionSheet())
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
                composing = true
                showsEffort.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16, weight: .medium))
                if !typeSize.isAccessibilitySize {
                    Text(model.modelButtonTitle == "Choose Model" ? String(localized: "Choose Model") : model.modelButtonTitle)
                        .font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    if let effort = model.displayedReasoningEffort {
                        Text(reasoningLabel(effort)).font(.footnote).lineLimit(1)
                    }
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

    private var dictationStatus: some View {
        HStack(spacing: 8) {
            if dictation.phase == .recording {
                Image(systemName: "waveform").foregroundStyle(.red)
                Text("Listening")
                if let language = dictation.localeIdentifier {
                    Text(Locale.current.localizedString(forIdentifier: language) ?? language).foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small)
                Text(dictation.phase == .authorizing ? "Requesting permission…" : "Finishing dictation…")
            }
        }
        .font(.footnote.weight(.medium))
        .padding(.leading, 16).padding(.top, 9)
        .accessibilityElement(children: .combine)
    }

    private var microphoneButton: some View {
        Button {
            if dictation.listening {
                if dictation.phase == .authorizing { cancelDictation() }
                else { dictation.stop() }
            } else {
                composing = true
                let id = UUID()
                dictationSession = id
                dictationDraft = model.draft
                let prefix = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    guard id == dictationSession else { return }
                    await dictation.start(update: { text in
                        guard id == dictationSession, model.draft == dictationDraft else { return }
                        let draft = prefix.isEmpty ? text : "\(prefix) \(text)"
                        dictationDraft = draft
                        model.draft = draft
                    }, failure: { reason in
                        if id == dictationSession { model.report(RPCError(code: -1, message: reason)) }
                    })
                }
            }
        } label: {
            Image(systemName: dictation.listening ? "stop.circle.fill" : "mic")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(dictation.listening ? Color.red : Color.primary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(dictation.listening ? Text("Stop Dictation") : Text("Dictate Message"))
        .disabled(model.state != .ready || dictation.phase == .finishing)
    }

    private func cancelDictation() {
        dictationSession = UUID()
        dictation.cancel()
        dictationDraft = ""
    }

    private func resetComposerControls() {
        cancelDictation()
        attachmentSource = nil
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
        .disabled(model.state != .ready || model.busy || model.importingAttachment || model.loadingThread || !hasDraft)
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
                            if let filename = queued.attachmentName {
                                Label(filename, systemImage: "paperclip").font(.footnote).lineLimit(1)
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

private struct FrostedPermissionSheet: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *), opaque {
            content.presentationBackground(Color(uiColor: .systemBackground))
        } else if #available(iOS 26, *) {
            // On iOS 26 the sheet itself provides the glass surface.
            content.presentationDragIndicator(.automatic)
        } else if #available(iOS 16.4, *) {
            content.presentationBackground(.regularMaterial)
        } else {
            content
        }
    }
}

private struct ExecutionPermissionsView: View {
    let model: WorkspaceModel
    let close: () -> Void
    @State private var sandbox: String?
    @State private var approval: String?
    @State private var loaded = false
    @State private var showDetails = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text("How can Codex act?").font(.headline)
                    Button("Learn More") { showDetails = true }.font(.subheadline.weight(.medium))
                }
                if !loaded {
                    ProgressView().padding()
                } else if sandbox == nil, approval == nil {
                    Text("The server hasn't reported permissions for this workspace.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                } else {
                    VStack(spacing: 0) {
                        if let approval {
                            policy("Approval", value: approval, symbol: "hand.raised", caution: approval == "never")
                        }
                        if sandbox != nil && approval != nil { Divider().padding(.leading, 50) }
                        if let sandbox {
                            policy("Sandbox", value: sandbox, symbol: "shield",
                                   caution: ["dangerFullAccess", "danger-full-access"].contains(sandbox))
                        }
                    }
                    .padding(.vertical, 5)
                    .background(ChatPalette(scheme: scheme).selection, in: RoundedRectangle(cornerRadius: 24))
                    Text("Current server policy • Read only")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Done", action: close).frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.vertical, 24)
        }
        .frame(idealWidth: 390, idealHeight: 370)
        .alert("Execution Permissions", isPresented: $showDetails) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The approval policy controls when Codex asks before acting. The sandbox limits access to files and the network. These settings come from the host.")
        }
        .task {
            if let permissions = try? await model.executionPermissions() {
                sandbox = permissions.sandbox
                approval = permissions.approval
            }
            loaded = true
        }
    }

    private func policy(_ title: LocalizedStringKey, value: String, symbol: String, caution: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: caution ? "exclamationmark.shield" : symbol)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.weight(.medium))
                Text(value).font(.subheadline).textSelection(.enabled)
            }
            Spacer()
        }
        .foregroundStyle(caution ? Color.orange : Color.primary)
        .padding(.horizontal, 16).padding(.vertical, 13)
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

import CodexProtocol
import SwiftUI
import UIKit

struct ConversationView: View {
    @ObservedObject var model: WorkspaceModel
    let openDrawer: () -> Void
    let openModels: () -> Void
    let openServers: () -> Void
    let openCarMode: () -> Void
    let openWorkspace: () -> Void
    let openProjects: () -> Void
    let openSkills: () -> Void
    let returnToWeb: () -> Void
    let readAloud: (String) -> Void
    var openImages: () -> Void = {}
    var openMore: () -> Void = {}
    @Environment(\.appTheme) private var theme
    @AppStorage("compact") private var compact = false
    @AppStorage("voiceAutoRead") private var voiceAutoRead = false
    @AppStorage("notifyApprovals") private var notifyApprovals = false
    @FocusState private var composing: Bool
    @Environment(\.scenePhase) private var scene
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
    @StateObject private var dictation = ChatDictation()
    @State private var showsEffort = false
    @State private var showsPermissions = false
    @State private var showsUsage = false
    @State private var lastAutoReadID: String?

    private var showsHome: Bool {
        model.selected == nil && model.items.isEmpty && !model.loadingThread
    }

    private var hasChatChrome: Bool {
        model.state == .ready || model.selected != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if hasChatChrome { topBar }
            Group {
                if showsHome {
                    homeCanvas
                } else {
                    transcript
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.background.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            bottomDock
                .frame(maxWidth: ChatStyle.readableWidth)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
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
            lastAutoReadID = model.items.last(where: { $0.kind == "agentMessage" && !$0.text.isEmpty })?.id
        }
        .onChange(of: composing) { focused in
            if !focused { cancelDictation() }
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
        .onChange(of: model.items) { items in
            guard let last = items.last(where: { $0.kind == "agentMessage" && !$0.text.isEmpty }) else { return }
            if lastAutoReadID == nil {
                lastAutoReadID = last.id
            } else if voiceAutoRead, !model.running, last.id != lastAutoReadID {
                lastAutoReadID = last.id
                readAloud(last.text)
            }
        }
        .onChange(of: model.approvals) { approvals in
            if notifyApprovals, !approvals.isEmpty {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
        .onDisappear(perform: resetComposerControls)
        .sheet(item: $approval) { request in approvalSheet(request) }
        .workspaceAttachmentPicker(model: model, selection: $attachmentSource)
        .sheet(isPresented: $showsQueue) { queueSheet }
        .sheet(isPresented: $showsTemplates) {
            PromptLibrary(account: nil) { prompt in
                if !model.draft.isEmpty { model.draft += "\n" }
                model.draft += prompt
                composing = true
            }
        }
        .sheet(isPresented: $showsEffort) { effortSheet }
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

    private var conversationTitle: String {
        if let title = model.selected?.title, !title.isEmpty { return title }
        return String(localized: "New Conversation")
    }

    private var conversationContext: String {
        let directory = model.selected?.directory ?? model.workspacePath
        let component = (directory as NSString).lastPathComponent
        if !component.isEmpty { return component }
        if let name = model.server?.name, !name.isEmpty { return name }
        return String(localized: "Home")
    }

    private var conversationDateLabel: String? {
        guard let date = model.selected?.updatedAt else { return nil }
        let calendar = Calendar.current
        let day: String
        if calendar.isDateInToday(date) {
            day = String(localized: "Today")
        } else if calendar.isDateInYesterday(date) {
            day = String(localized: "Yesterday")
        } else {
            day = date.formatted(date: .abbreviated, time: .omitted)
        }
        return "\(day) \(date.formatted(date: .omitted, time: .shortened))"
    }

    private enum DelayedRoute {
        case models, projects, workspace, skills, servers, images, more, carMode
    }

    private enum DelayedPresentation {
        case effort, permissions, usage, templates
    }

    private func openAfterMenu(_ route: DelayedRoute) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            switch route {
            case .models: openModels()
            case .projects: openProjects()
            case .workspace: openWorkspace()
            case .skills: openSkills()
            case .servers: openServers()
            case .images: openImages()
            case .more: openMore()
            case .carMode:
                cancelDictation()
                composing = false
                openCarMode()
            }
        }
    }

    private func presentAfterMenu(_ presentation: DelayedPresentation) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard model.state == .ready else { return }
            switch presentation {
            case .effort: showsEffort = true
            case .permissions: showsPermissions = true
            case .usage: showsUsage = true
            case .templates: showsTemplates = true
            }
        }
    }

    private var topBar: some View {
        ChatGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: openDrawer) {
                    TwoLineMenuIcon(color: theme.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .modifier(ChatControlSurface(shape: Circle()))
                .accessibilityLabel("Conversations")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("chat.history")

                Menu {
                    conversationMenuItems
                } label: {
                    VStack(spacing: 0) {
                        Text(conversationTitle)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(conversationContext)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                    .contentShape(Capsule())
                    .modifier(ChatControlSurface(shape: Capsule()))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Conversation Menu")
                .accessibilityIdentifier("chat.conversation-menu")

                Menu {
                    conversationMenuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 21, weight: .heavy))
                        .foregroundStyle(theme.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .modifier(ChatControlSurface(shape: Circle()))
                .accessibilityLabel("Conversation Options")
                .accessibilityIdentifier("chat.options")
            }
        }
        .frame(maxWidth: ChatStyle.readableWidth)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var conversationMenuItems: some View {
        if let reply = model.items.last(where: { $0.kind == "agentMessage" && !$0.text.isEmpty }) {
            Button { readAloud(reply.text) } label: {
                Label("Read Latest Response Aloud", systemImage: "waveform")
            }
        }
        Button { openAfterMenu(.models) } label: {
            Label("Choose Model", systemImage: "slider.horizontal.3")
        }
        Button { openAfterMenu(.projects) } label: {
            Label("Projects", systemImage: "folder")
        }
        if model.webWorkspaceForTools != nil {
            Button { openAfterMenu(.workspace) } label: {
                Label("Files & Changes", systemImage: "folder.badge.gearshape")
            }
        }
        Button { openAfterMenu(.skills) } label: {
            Label("MCP & Skills", systemImage: "puzzlepiece")
        }
        Button { openAfterMenu(.servers) } label: {
            Label("Servers", systemImage: "server.rack")
        }
        Button { openAfterMenu(.images) } label: {
            Label("Images", systemImage: "photo.on.rectangle.angled")
        }
        Button { openAfterMenu(.more) } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        Button { toggleDictation() } label: {
            Label(dictation.listening ? "Stop Dictation" : "Voice Input", systemImage: "waveform")
        }
        .accessibilityIdentifier("top.voice")
        Button { openAfterMenu(.carMode) } label: {
            Label("Car Mode", systemImage: "car")
        }
        .accessibilityIdentifier("top.car")
        if model.contextFraction != nil {
            Button { presentAfterMenu(.usage) } label: {
                Label("Context Usage", systemImage: "gauge")
            }
            .accessibilityIdentifier("composer.context")
        }
        if let thread = model.selected {
            Button { model.togglePin(thread) } label: {
                Label(model.pinned.contains(thread.id) ? "Unpin" : "Pin", systemImage: "pin")
            }
        }
        if !model.items.isEmpty {
            Menu {
                Button("Markdown") { exportHistory(json: false) }
                Button("JSON") { exportHistory(json: true) }
            } label: {
                Label("Export Conversation", systemImage: "square.and.arrow.up")
            }
            .disabled(exporting || model.loadingThread || model.state != .ready)
        }
        Button(action: returnToWeb) {
            Label("Back to Web", systemImage: "safari")
        }
        .accessibilityIdentifier("native.web")
    }

    private var homeCanvas: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8).frame(maxHeight: 96)
            VStack(spacing: 10) {
                Text(greeting)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("How can I help you?")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(theme.textSecondary)

                if model.state == .offline {
                    Button(action: openServers) {
                        Label("Manage Servers", systemImage: "server.rack")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 18)
                            .frame(height: 46)
                            .modifier(ChatControlSurface(shape: Capsule()))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 12)
                    if let notice = model.notification {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("connection.notice")
                    }
                } else if model.state == .connecting || model.state == .reconnecting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(model.state == .reconnecting ? "Reconnecting…" : "Connecting…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(.top, 8)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var greeting: LocalizedStringKey {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private var emptyTranscript: some View {
        VStack(spacing: 8) {
            Text(model.selected?.title ?? String(localized: "New Conversation"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
            Text("Send a message to continue.")
                .font(.system(size: 15))
                .foregroundStyle(theme.textSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 240)
        .padding(.horizontal, 24)
    }

    private var offlineDock: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(theme.textSecondary)
            Text("Connect a server to start")
                .font(.system(size: 16))
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: 0)
            Button(action: returnToWeb) {
                Text("Back to Web")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 50)
        .background(theme.surface, in: Capsule())
        .overlay { Capsule().stroke(theme.hairline, lineWidth: 0.75) }
    }

    private var connectingDock: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(model.state == .reconnecting ? "Reconnecting…" : "Connecting…")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .frame(maxWidth: .infinity)
        .modifier(ChatControlSurface(shape: Capsule()))
    }

    private func forkAction(for item: TranscriptItem) -> (() -> Void)? {
        guard model.canFork(after: item) else { return nil }
        return { Task { await model.fork(after: item) } }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if let date = conversationDateLabel {
                        Text(date)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 8)
                            .padding(.bottom, 20)
                    }
                    LazyVStack(alignment: .leading, spacing: compact ? 16 : 26) {
                        if model.items.isEmpty {
                            if model.loadingThread || model.state == .connecting || model.state == .reconnecting {
                                ProgressView(model.state == .reconnecting ? "Reconnecting…" : "Loading…")
                                    .frame(maxWidth: .infinity, minHeight: 250)
                            } else {
                                emptyTranscript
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
                                    .foregroundStyle(theme.textSecondary)
                                    .padding(.horizontal, 13)
                                    .frame(minHeight: 41)
                                    .background(theme.surface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity)
                            .disabled(model.loadingThread)
                            .accessibilityIdentifier("history.load-earlier")
                            .id(cursor)
                        }
                        ForEach(model.items) { item in
                            MessageRow(item: item, readAloud: readAloud,
                                       isStreaming: model.running && model.items.last?.id == item.id,
                                       onFork: forkAction(for: item))
                        }
                        if model.running {
                            HStack(spacing: 9) {
                                ProgressView().controlSize(.small)
                                Text("Working").font(.footnote.weight(.medium)).foregroundStyle(theme.textSecondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    Color.clear
                        .frame(height: 92)
                        .padding(.top, compact ? 16 : 26)
                        .id("transcript-bottom")
                }
                .frame(maxWidth: ChatStyle.readableWidth)
                .padding(.horizontal, 18)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
                .background {
                    GeometryReader { body in
                        Color.clear.preference(key: TranscriptBottom.self, value: body.frame(in: .named("reader")).maxY)
                    }
                }
            }
            .coordinateSpace(name: "reader")
            .overlay(alignment: .top) {
                LinearGradient(
                    colors: [theme.background.opacity(0.96), theme.background.opacity(0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 8)
                .allowsHitTesting(false)
            }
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
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                guard followTail else { return }
                proxy.scrollTo("transcript-bottom", anchor: .bottom)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    guard followTail else { return }
                    proxy.scrollTo("transcript-bottom", anchor: .bottom)
                }
            }
            .onChange(of: model.selected?.id) { _ in followTail = true }
            .onChange(of: model.items) { _ in
                guard followTail else { return }
                proxy.scrollTo("transcript-bottom", anchor: .bottom)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    guard followTail else { return }
                    proxy.scrollTo("transcript-bottom", anchor: .bottom)
                }
            }
            .simultaneousGesture(DragGesture().onChanged { drag in
                if drag.translation.height > 3 { followTail = false }
            }.onEnded { _ in
                if pinnedBottom { followTail = true }
            })
            .overlay(alignment: .bottom) {
                if !pinnedBottom && !composing {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Button {
                            followTail = true
                            pinnedBottom = true
                            proxy.scrollTo("transcript-bottom", anchor: .bottom)
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(60))
                                guard followTail else { return }
                                proxy.scrollTo("transcript-bottom", anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .modifier(ChatControlSurface(shape: Circle()))
                        .accessibilityLabel("Jump to Latest Message")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("chat.scroll-bottom")
                    }
                    .frame(maxWidth: ChatStyle.readableWidth - 32)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 88)
                }
            }
        }
    }

    private var composer: some View {
        composerField
    }

    @ViewBuilder
    private var slashSuggestions: some View {
        let query = model.draft.lowercased()
        if query.hasPrefix("/") && !query.contains(" ") && composing {
            let commands = ["/model", "/project", "/skills", "/prompts"].filter {
                $0.hasPrefix(query)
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

    private var bottomDock: some View {
        VStack(spacing: 8) {
            if let notice = model.notification { noticeBar(notice) }
            if !model.approvals.isEmpty { approvalMenu }
            if !model.queuedMessages.isEmpty { queueButton }
            if exporting { ProgressView("Preparing Export…").font(.footnote) }
            if model.selected?.readOnly == true {
                readOnlyDock
            } else if model.state == .ready {
                if model.importingAttachment || model.attachment != nil {
                    attachmentDock
                }
                composer
            } else if showsHome {
                if model.state == .connecting || model.state == .reconnecting {
                    connectingDock
                } else {
                    offlineDock
                }
            } else {
                connectingDock
            }
        }
    }

    private var attachmentDock: some View {
        WorkspaceAttachmentPreview(model: model)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(theme.hairline, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
    }

    private var readOnlyDock: some View {
        HStack(spacing: 10) {
            Label("Read-only CLI history", systemImage: "lock")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: 0)
            Menu {
                Button("Markdown") { exportHistory(json: false) }
                Button("JSON") { exportHistory(json: true) }
            } label: {
                Label("Export Conversation", systemImage: "square.and.arrow.up")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.accent)
                    .frame(minHeight: 44)
            }
            .disabled(exporting || model.loadingThread || model.state != .ready || model.selected == nil)
        }
        .frame(minHeight: 44)
    }

    private func openEffortSheet() {
        guard !model.running else { return }
        composing = false
        presentAfterMenu(.effort)
    }

    private var effortSheet: some View {
        let efforts = model.supportedReasoningEfforts
        return NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reasoning Effort")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text(model.modelButtonTitle)
                        .font(.system(size: 14))
                        .foregroundStyle(theme.textSecondary)
                }
                if efforts.isEmpty {
                    Text("The current model does not report reasoning levels.")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.textSecondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(efforts.enumerated()), id: \.offset) { index, effort in
                            let selected = (model.displayedReasoningEffort ?? "default") == effort
                            Button {
                                selectEffort(effort)
                            } label: {
                                HStack(spacing: 12) {
                                    Text(reasoningTitle(effort))
                                        .font(.system(size: 17, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(theme.textPrimary)
                                    Spacer(minLength: 8)
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(theme.accent)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .frame(minHeight: 52)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(model.running)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("effort.\(effort)")
                            if index < efforts.count - 1 { AppCardDivider(leading: 52) }
                        }
                    }
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                Spacer(minLength: 0)
                Button {
                    showsEffort = false
                    composing = true
                } label: {
                    Text("Return to Message")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(ActionPill())
                .accessibilityIdentifier("Return to Message")
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(theme.background.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showsEffort = false }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func selectEffort(_ effort: String) {
        guard effort != "default", !model.running else { return }
        if effort != model.displayedReasoningEffort {
            model.chooseModel(model.preferredModel, effort: effort)
        }
    }

    private func reasoningTitle(_ effort: String) -> String {
        switch effort {
        case "none": String(localized: "None")
        case "minimal": String(localized: "Minimal")
        case "low": String(localized: "Low")
        case "medium": String(localized: "Medium")
        case "high": String(localized: "High")
        case "xhigh": String(localized: "Extra High")
        case "default": String(localized: "Default")
        default: effort.capitalized
        }
    }

    private var composerField: some View {
        VStack(alignment: .leading, spacing: 0) {
            slashSuggestions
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
                ZStack(alignment: .leading) {
                    if model.draft.isEmpty {
                        Text(verbatim: "Message")
                            .font(.system(size: 17))
                            .foregroundStyle(theme.textSecondary)
                            .padding(.vertical, 10)
                            .accessibilityHidden(true)
                    }
                    TextField("", text: $model.draft, axis: .vertical)
                        .font(.system(size: 17))
                        .foregroundStyle(theme.textPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(1...6)
                        .focused($composing)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                        .textInputAutocapitalization(.sentences)
                        .accessibilityLabel("Send a message")
                        .accessibilityIdentifier("composer.message")
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                if !model.running || dictation.listening { microphoneButton }
                sendButton
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .frame(minHeight: ChatStyle.composerMinHeight)
        .modifier(ChatControlSurface(shape: Capsule(), interactive: false))
        .popover(isPresented: $showsPermissions) {
            ExecutionPermissionsView(model: model, close: { showsPermissions = false })
                .presentationDetents([.height(390), .large])
                .modifier(FrostedPermissionSheet())
        }
        .popover(isPresented: $showsUsage) { contextUsagePopover }
    }

    private var contextUsagePopover: some View {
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
            Section {
                WorkspaceAttachmentPickerButtons(selection: $attachmentSource)
                    .disabled(model.state != .ready || model.busy || model.importingAttachment)
            }
            Section {
                Button { openAfterMenu(.models) } label: {
                    Label("Choose Model", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("composer.models")
                .disabled(model.state != .ready)
                Button(action: openEffortSheet) {
                    Label("Reasoning Effort", systemImage: "bolt")
                }
                .accessibilityIdentifier("composer.effort")
                .disabled(model.running || model.state != .ready)
                Button(action: openSkills) { Label("MCP & Skills", systemImage: "puzzlepiece") }
                Button { presentAfterMenu(.templates) } label: { Label("My Prompts", systemImage: "bookmark") }
                    .accessibilityIdentifier("workspace.prompts")
            }
            Section {
                Button { presentAfterMenu(.permissions) } label: {
                    Label("Execution Permissions", systemImage: "shield")
                }
                .accessibilityIdentifier("composer.permissions")
                if model.contextFraction != nil {
                    Button { presentAfterMenu(.usage) } label: {
                        Label("Context Usage", systemImage: "gauge")
                    }
                    .accessibilityIdentifier("composer.context")
                }
            }
            if composing {
                Button { composing = false } label: {
                    Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
                }
            }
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
            Image(systemName: "plus")
                .font(.system(size: 23, weight: .regular))
                .foregroundStyle(theme.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Conversation Actions")
        .accessibilityIdentifier("composer.actions")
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
        Button(action: toggleDictation) {
            Image(systemName: dictation.listening ? "stop.circle.fill" : "mic")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(dictation.listening ? Color.red : theme.textSecondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(dictation.listening ? Text("Stop Dictation") : Text("Dictate Message"))
        .disabled(model.state != .ready || dictation.phase == .finishing)
    }

    private func toggleDictation() {
        if dictation.listening {
            if dictation.phase == .authorizing { cancelDictation() }
            else { dictation.stop() }
            return
        }
        guard dictation.phase != .finishing else { return }
        guard model.state == .ready else {
            openServers()
            return
        }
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

    private var sendButton: some View {
        let canSend = model.state == .ready && !model.busy && !model.importingAttachment && !model.loadingThread && hasDraft
        let stopping = model.running && !hasDraft
        let enabled = stopping || canSend
        let symbol = stopping ? "stop.fill" : "arrow.up"
        let fill: Color
        let ink: Color
        if stopping || canSend {
            fill = theme.scheme == .dark ? Color.white : theme.accent
            ink = theme.scheme == .dark ? Color.black : Color.white
        } else {
            fill = theme.scheme == .dark ? Color(white: 0.45) : Color.black.opacity(0.12)
            ink = theme.scheme == .dark ? Color(white: 0.10) : Color.black.opacity(0.42)
        }
        return Button {
            if stopping {
                Task { await model.interrupt() }
            } else {
                composing = false
                followTail = true
                Task { await model.send() }
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .frame(width: 42, height: 42)
                .foregroundStyle(ink)
                .background(fill, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(stopping ? "Interrupt Turn" : (model.running ? "Guide Turn" : "Send Message"))
        .accessibilityIdentifier("composer.send")
        .disabled(!enabled)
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
                    .disabled(model.running || model.state != .ready || model.queuedMessages.isEmpty ||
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
                            .background(theme.field, in: RoundedRectangle(cornerRadius: ChatStyle.bodyRadius))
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
            Image(systemName: "info.circle").foregroundStyle(theme.textSecondary).padding(.top, 12)
            Text(notice).font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
            Button { model.dismissNotice() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel("Dismiss Notice")
        }
        .padding(.leading, 12)
        .modifier(ChatControlSurface(shape: RoundedRectangle(cornerRadius: ChatStyle.bodyRadius)))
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
            content.presentationDragIndicator(.visible)
        } else if #available(iOS 16.4, *) {
            content.presentationBackground(.thinMaterial).presentationDragIndicator(.visible)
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
                    Text("How can Codex act?").font(.subheadline.weight(.semibold))
                    Button("Learn More") { showDetails = true }
                        .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        .frame(minHeight: 44)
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
                    .background(ChatPalette(scheme: scheme).selection,
                                in: RoundedRectangle(cornerRadius: 26, style: .continuous))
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
                Text(value).font(.subheadline)
                    .foregroundStyle(caution ? Color.orange : Color.secondary)
                    .textSelection(.enabled)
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

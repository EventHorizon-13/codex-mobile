import AVFoundation
import CodexProtocol
import SwiftUI

struct WorkspaceView: View {
    enum Destination: String, Identifiable {
        case servers, projects, models, workspace, changes, extensions, settings
        var id: String { rawValue }
    }

    private enum HistoryFilter: String { case recent, archive, cli, project, hidden }

    @ObservedObject var model: WorkspaceModel
    let returnToWeb: () -> Void
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatBackground) private var chatBackground
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    @AppStorage("lastCodexServer") private var lastServer = ""
    @State private var destination: Destination?
    @State private var sidebarPresented = false
    @GestureState private var drawerTranslation: CGFloat = 0
    @State private var search = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var speaking = false
    @State private var hits: [HistoryHit] = []
    @State private var moreHits = false
    @State private var showingMessages = false
    @State private var filter = HistoryFilter.recent
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var renaming: ThreadSummary?
    @State private var deleting: ThreadSummary?
    @State private var name = ""
    @State private var attemptedRestore = false
    @State private var speaker = AVSpeechSynthesizer()

    private var canOpenWorkspace: Bool {
        model.state == .ready && model.webWorkspaceForTools != nil &&
            (model.usesWebGateway || model.mobileCapabilities["workspace"]?.boolean == true)
    }

    private var archived: Bool { filter == .archive }
    private var rootHistory: Bool { filter == .cli && !model.usesWebGateway }
    private var projectOnly: Bool {
        filter == .project && !model.usesWebGateway && !model.workspacePath.isEmpty
    }

    var body: some View {
        Group {
            if !hasChatChrome {
                conversation
            } else if horizontal == .regular {
                NavigationSplitView(columnVisibility: $columns) {
                    sidebar
                        .toolbar(.hidden, for: .navigationBar)
                } detail: {
                    conversation
                }
            } else {
                phoneWorkspace
            }
        }
        .tint(Color.primary)
        .sheet(item: $destination) { navigate($0) }
        .task {
            guard !attemptedRestore else { return }
            attemptedRestore = true
            if model.server == nil, let remembered = model.servers.first(where: { $0.id.uuidString == lastServer }) {
                model.switchServer(remembered)
            }
        }
        .onChange(of: model.server?.id) { _ in
            hits.removeAll()
            search = ""
            filter = .recent
            searching = false
            deleting = nil
            renaming = nil
        }
        .onChange(of: model.selected?.id) { _ in speaker.stopSpeaking(at: .immediate); speaking = false }
        .task(id: speaking) {
            guard speaking else { return }
            repeat {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            } while speaker.isSpeaking
            speaking = false
        }
        .alert("Delete Conversation Permanently?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { thread in
            Button("Cancel", role: .cancel) {}
            Button("Delete Permanently", role: .destructive) {
                guard model.canDelete(thread) else { return }
                Task { await model.changeThread(thread, method: "thread/delete") }
            }
        } message: { thread in
            Text("This deletes “\(thread.title)” on the server and cannot be undone. Hide it on this device instead to keep the original.")
        }
        .alert("Rename Conversation", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let thread = renaming else { return }
                let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { Task { await model.changeThread(thread, method: "thread/name/set", name: value) } }
            }
        }
    }

    private var hasChatChrome: Bool {
        model.state == .ready || model.selected != nil
    }

    private var phoneWorkspace: some View {
        GeometryReader { geometry in
            let inset: CGFloat = 14
            let width = max(1, min(420, geometry.size.width - 26))
            let traveled = (sidebarPresented ? width : 0) + drawerTranslation
            let progress = min(1, max(0, traveled / width))
            let coveringChat = sidebarPresented || progress > 0
            let opaqueDrawer = reduceTransparency || contrast == .increased
            ZStack(alignment: .leading) {
                conversation
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .accessibilityHidden(sidebarPresented)

                // Only a narrow leading-edge region recognises the opening
                // swipe. Do not wrap the chat's controls in a parent drag
                // recogniser, which can stay attached after closing.
                if !sidebarPresented {
                    Color.clear
                        .frame(width: 26)
                        .contentShape(Rectangle())
                        .gesture(drawerDrag(width: width))
                        .padding(.top, 64)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }

                // Keep the invisible drawer and scrim out of both the
                // hit-test and accessibility trees when fully closed.
                if coveringChat {
                    Group {
                        if opaqueDrawer {
                            palette.canvas
                        } else {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .overlay(palette.canvas.opacity(0.16))
                        }
                    }
                    .opacity(progress)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)

                    // Only the separate invisible dismissal surface intercepts
                    // taps. It never survives the closing animation.
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture { setSidebar(false) }
                        .allowsHitTesting(sidebarPresented)
                        .accessibilityHidden(true)
                        .transition(.identity)

                    // Slide only a short distance to keep the controls
                    // inside the available width throughout the gesture.
                    sidebar
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                        .offset(x: inset - (reduceMotion ? 0 : 12 * (1 - progress)))
                        .opacity(progress)
                        .allowsHitTesting(sidebarPresented)
                        .simultaneousGesture(drawerDrag(width: width))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("chat.drawer")
                        .accessibilityAction(.escape) { setSidebar(false) }
                        .accessibilityHidden(!sidebarPresented)
                        // Remove interactive elements immediately on close;
                        // only the separate material backdrop fades out.
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
        }
    }

    private func drawerDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($drawerTranslation) { drag, translation, _ in
                guard !reduceMotion, sidebarPresented || drag.startLocation.x < 26,
                      abs(drag.translation.width) > abs(drag.translation.height) * 1.3 else { return }
                translation = drag.translation.width
            }
            .onEnded { drag in
                guard sidebarPresented || drag.startLocation.x < 26,
                      abs(drag.translation.width) > abs(drag.translation.height) * 1.3 else { return }
                let projected = drag.predictedEndTranslation.width
                setSidebar(sidebarPresented ? projected > -width * 0.35 : projected > width * 0.35)
            }
    }

    private var conversation: some View {
        ConversationView(model: model, openServers: { destination = .servers },
                         openModels: { destination = .models }, openProjects: { destination = .projects },
                         openSkills: { destination = .extensions },
                         returnToWeb: returnToWeb, readAloud: toggleReadAloud)
            .safeAreaInset(edge: .top, spacing: 0) {
                if hasChatChrome { conversationHeader }
            }
            .environment(\.colorScheme, ChatTheme.contrastingScheme(for: chatBackground) ?? scheme)
            .toolbar(.hidden, for: .navigationBar)
    }

    private var conversationHeader: some View {
        ChatGlassGroup(spacing: 6) {
            HStack(spacing: 11) {
                Button {
                    if horizontal == .regular { columns = columns == .detailOnly ? .all : .detailOnly }
                    else { setSidebar(true) }
                } label: {
                    Image(systemName: horizontal == .regular ? "sidebar.left" : "line.3.horizontal")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .modifier(ChatControlSurface(shape: Circle()))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Conversations")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("chat.history")
                titleMenu
                HStack(spacing: 4) {
                    if let response = model.items.last(where: { $0.kind == "agentMessage" && !$0.text.isEmpty }) {
                        Button { toggleReadAloud(response.text) } label: {
                            Image(systemName: speaking ? "stop.fill" : "waveform")
                                .font(.system(size: 19, weight: .medium))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(speaking ? Text("Stop Reading") : Text("Read Latest Response Aloud"))
                    } else {
                        Button(action: startConversation) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 19, weight: .medium))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("New Conversation")
                    }
                    conversationOptions
                }
                .buttonStyle(.plain)
                .modifier(ChatControlSurface(shape: Capsule()))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 3).padding(.bottom, 8)
        .background {
            // An opaque, quiet navigation plane gives the individual glass
            // control groups a stable substrate. Never draw a setup CTA under it.
            (chatBackground ?? palette.canvas)
                .ignoresSafeArea(edges: .top).allowsHitTesting(false)
        }
    }

    private var titleMenu: some View {
        Menu {
            if let context = conversationContext { Text(context) }
            Button { destination = .models } label: { Label("Choose Model", systemImage: "slider.horizontal.3") }
            Button { destination = .projects } label: { Label("Projects", systemImage: "folder") }
            Button { destination = .servers } label: { Label("Servers", systemImage: "server.rack") }
            Button { destination = .settings } label: { Label("Settings", systemImage: "gearshape") }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.selected?.title ?? "Codex Mobile")
                    .font(.body.weight(.semibold))
                if let context = conversationContext {
                    Text(context).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.conversation-menu")
    }

    private var conversationOptions: some View {
        Menu {
            Button(action: startConversation) {
                Label("New Conversation", systemImage: "square.and.pencil")
            }
            if let thread = model.selected {
                Section {
                    Button { model.togglePin(thread) } label: {
                        Label(model.pinned.contains(thread.id) ? "Unpin" : "Pin", systemImage: "pin")
                    }
                    if !thread.readOnly {
                        Button { name = thread.title; renaming = thread } label: { Label("Rename", systemImage: "pencil") }
                    }
                    Button { UIPasteboard.general.string = thread.id } label: {
                        Label("Copy Conversation ID", systemImage: "square.on.square")
                    }
                    if !thread.readOnly {
                        let restore = archived && model.threads.contains(where: { $0.id == thread.id })
                        Button(role: .destructive) {
                            Task { await model.changeThread(thread, method: restore ? "thread/unarchive" : "thread/archive") }
                        } label: { Label(restore ? "Restore" : "Archive", systemImage: "archivebox") }
                        .disabled(model.running || model.state != .ready)
                    }
                } header: { Text(thread.title).lineLimit(1) }
            }
            Section {
                if canOpenWorkspace {
                    Button { destination = .changes } label: { Label("Changes", systemImage: "arrow.branch") }
                    Button { destination = .workspace } label: { Label("Files", systemImage: "folder") }
                } else {
                    Button { destination = .projects } label: { Label("Projects", systemImage: "folder") }
                }
                Button { destination = .settings } label: { Label("Settings", systemImage: "gearshape") }
            }
            Button(action: returnToWeb) {
                Label("Back to Web", systemImage: "safari")
            }
            .accessibilityIdentifier("native.web")
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 19, weight: .semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Conversation Options")
        .accessibilityIdentifier("chat.options")
    }

    private func startConversation() {
        setSidebar(false)
        if model.server == nil { destination = .servers } else { model.newConversation() }
    }

    private var conversationContext: String? {
        let project = model.selected?.directory ?? model.workspacePath
        let pieces = [model.server?.name, project.isEmpty ? nil : (project as NSString).lastPathComponent]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return pieces.isEmpty ? nil : pieces.joined(separator: " · ")
    }

    private func toggleReadAloud(_ text: String) {
        if speaker.isSpeaking {
            speaker.stopSpeaking(at: .immediate)
            speaking = false
        } else {
            speaker.usesApplicationAudioSession = false
            speaker.speak(AVSpeechUtterance(string: text))
            speaking = true
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if searching { sidebarHeader }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !searching {
                        Button {
                            if horizontal == .regular { columns = .detailOnly }
                            else { setSidebar(false) }
                        } label: { navigationRow("Conversation", icon: "bubble.left") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Close History")
                            .accessibilityIdentifier("history.close")
                        route("Projects", "folder", .projects)
                        route("Models", "square.stack", .models)
                        if canOpenWorkspace { route("Files & Changes", "doc.text", .workspace) }
                        route("MCP & Skills", "puzzlepiece", .extensions)
                        route("Servers", "externaldrive", .servers)
                            .padding(.bottom, 17)
                    }
                    if !search.isEmpty {
                        Picker("Search", selection: $showingMessages) {
                            Text("Conversations").tag(false)
                            Text("On This Device").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("history.local")
                        .padding(.horizontal, 6).padding(.vertical, 10)
                    }
                    if showingMessages && !search.isEmpty {
                        localHistory
                    } else {
                        history
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await refresh() }
            .chatBar(edge: .bottom) {
                if !searching { sidebarFooter }
            }
        }
        .background {
            if horizontal == .regular { palette.sidebar.ignoresSafeArea() }
        }
        .onChange(of: showingMessages) { visible in
            if !visible { model.stopHistorySync() }
        }
        .task(id: HistoryQuery(text: search, server: model.server?.id, filter: filter.rawValue, root: rootHistory,
                               directory: model.workspacePath, connected: model.state == .ready)) {
            hits.removeAll()
            moreHits = false
            if search.isEmpty { showingMessages = false }
            if (filter == .project && !projectOnly) || (filter == .cli && model.usesWebGateway) {
                filter = .recent
                return
            }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            if !search.isEmpty { await loadLocalMatches() }
            guard model.state == .ready else { return }
            await refresh()
        }
    }

    private func loadLocalMatches() async {
        let query = search
        let offset = hits.count
        let server = model.server?.id
        let page = await model.searchHistory(query, offset: offset)
        guard !Task.isCancelled, query == search, offset == hits.count, model.server?.id == server else { return }
        hits.append(contentsOf: page)
        moreHits = page.count == 30
    }

    private var historySyncTitle: LocalizedStringKey {
        model.historySyncPhase == .paused || model.historySyncPhase == .failed ? "Continue Sync" : "Sync Server History"
    }

    private var historySyncPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.usesWebGateway || model.state != .ready {
                Text("Searches messages cached on this device.")
            } else {
                switch model.historySyncPhase {
                case .idle:
                    Text("Sync up to 8 authorized conversations per batch, including CLI and archived history, for local search.")
                case .running:
                    Label("Reading authorized history…", systemImage: "arrow.triangle.2.circlepath")
                case .paused:
                    Text("Progress saved. Continue to index more messages.")
                case .complete:
                    Text("Reached the end of the server list. Search covers retained messages.")
                case .unsupported:
                    Text("This server did not provide complete history pages. Only cached messages are searchable.")
                case .failed:
                    Text("Sync stopped. Retry, or reset progress if the cursor expired.")
                }
                HStack(spacing: 10) {
                    if model.historySyncRunning {
                        ProgressView().controlSize(.small)
                        Button("Stop") { model.stopHistorySync() }
                            .frame(minHeight: 44)
                    } else if model.historySyncPhase != .unsupported {
                        Button {
                            let profile = model.server?.id
                            Task {
                                guard model.server?.id == profile else { return }
                                await model.syncHistoryBatch()
                                guard model.server?.id == profile, showingMessages, !search.isEmpty else { return }
                                hits.removeAll()
                                moreHits = false
                                await loadLocalMatches()
                            }
                        } label: {
                            Label(historySyncTitle, systemImage: "arrow.down.circle")
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("history.sync")
                    }
                    Spacer(minLength: 2)
                    if model.historySyncCount > 0 {
                        Text(model.historySyncCount.formatted()).monospacedDigit()
                            .accessibilityLabel("Conversations synced")
                    }
                    if model.historySyncPhase == .paused || model.historySyncPhase == .failed {
                        Button { model.resetHistorySync() } label: {
                            Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Reset Sync Progress")
                    }
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.top, 4)
    }

    private var localHistory: some View {
        Group {
            historySyncPanel
            if hits.isEmpty {
                Label("No conversations found", systemImage: "magnifyingglass")
                    .font(.callout).foregroundStyle(.secondary).padding(10)
            }
            ForEach(hits.indices, id: \.self) { index in
                let hit = hits[index]
                Button {
                    setSidebar(false)
                    Task { await model.open(hit.thread) }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.thread.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(hit.text).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.state != .ready)
            }
            if moreHits { Button("More Results") { Task { await loadLocalMatches() } }.padding(10) }
        }
    }

    private var sidebarHeader: some View {
        HStack(spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Conversations", text: $search)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 38, height: 44)
                    }
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 46)
            .modifier(ChatControlSurface(shape: Capsule()))
            Button { endSearch() } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
                    .modifier(ChatControlSurface(shape: Circle()))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func endSearch() {
        searchFocused = false
        search = ""
        searching = false
        model.stopHistorySync()
    }

    private var sidebarFooter: some View {
        ChatGlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: startConversation) {
                    Label("New Chat", systemImage: "square.and.pencil")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 48)
                        .modifier(ChatControlSurface(shape: Capsule()))
                }
                .accessibilityLabel("New Conversation")
                .accessibilityIdentifier("history.new")
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Button { searching = true } label: {
                        Image(systemName: "magnifyingglass").frame(width: 44, height: 46).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Search Conversations")
                    .accessibilityIdentifier("history.search")
                    Button { show(.settings) } label: {
                        Image(systemName: "gearshape").frame(width: 44, height: 46).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("settings.open")
                }
                .font(.system(size: 20, weight: .medium))
                .padding(.horizontal, 6)
                .modifier(ChatControlSurface(shape: Capsule()))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
    }

    private var history: some View {
        let rows = filter == .hidden ? model.hiddenThreads.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) } : model.threads
        let pinned = rows.filter { model.pinned.contains($0.id) }
        let regular = rows.filter { !model.pinned.contains($0.id) }
        return LazyVStack(alignment: .leading, spacing: 1) {
            if !pinned.isEmpty {
                Text("Pinned").font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 5)
                ForEach(pinned) { thread in threadRow(thread) }
            }
            HStack {
                Text(historyTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Recent") { filter = .recent }
                    Button("Archived") { filter = .archive }
                    Button("Hidden on This Device") { filter = .hidden }
                    if !model.usesWebGateway {
                        Button("CLI History") { filter = .cli }
                        if !model.workspacePath.isEmpty {
                            Button("Current Project") { filter = .project }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversation List")
            }
            .padding(.leading, 10)
            if filter != .hidden, let directory = projectOnly ? model.workspacePath : nil {
                Label(directory, systemImage: "folder")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 10).padding(.bottom, 4)
            }
            historyStatus(empty: rows.isEmpty)
            ForEach(regular) { thread in threadRow(thread) }
            if filter != .hidden && model.nextThreadCursor != nil && !model.historyListLoading {
                Button("More Conversations") {
                    Task {
                        await model.refreshThreads(query: search, archived: archived, more: true, rootHistory: rootHistory, projectOnly: projectOnly)
                    }
                }.frame(minHeight: 44).padding(.leading, 10)
            }
        }
    }

    @ViewBuilder private func historyStatus(empty: Bool) -> some View {
        if filter != .hidden && (model.historyListLoading || model.state == .connecting || model.state == .reconnecting) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Loading host history…").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(10)
            .accessibilityIdentifier("history.loading")
        } else if filter != .hidden, let error = model.historyListError {
            VStack(alignment: .leading, spacing: 6) {
                Text(error).font(.footnote).foregroundStyle(.secondary)
                Button("Retry") { Task { await refresh() } }.frame(minHeight: 44)
                    .accessibilityIdentifier("history.retry")
            }
            .padding(.horizontal, 10)
        } else if empty {
            Group {
                if model.state != .ready {
                    Text("Connect a server to see conversations")
                } else if filter == .cli && search.isEmpty {
                    Text("No CLI conversations found for this host account.")
                } else if filter == .recent && search.isEmpty && !model.usesWebGateway {
                    Text("No conversations returned for this host account. Check the host’s Codex home and workspace.")
                } else {
                    Text("No conversations found")
                }
            }
            .font(.footnote).foregroundStyle(.secondary).padding(10)
            .accessibilityIdentifier("history.empty")
        }
    }

    private var historyTitle: LocalizedStringKey {
        switch filter {
        case .recent: "Recent"
        case .archive: "Archived"
        case .cli: "CLI History"
        case .project: "Current Project"
        case .hidden: "Hidden on This Device"
        }
    }

    private func threadRow(_ thread: ThreadSummary) -> some View {
        Button {
            if filter == .hidden { model.unhideThread(thread); return }
            setSidebar(false)
            Task { await model.open(thread) }
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(thread.title).font(.body.weight(model.selected?.id == thread.id ? .semibold : .regular))
                        .lineLimit(1)
                    if !thread.directory.isEmpty && (searching || horizontal == .regular) {
                        Text((thread.directory as NSString).lastPathComponent)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 1)
                if thread.source == "cli" {
                    Text(verbatim: "CLI").font(.caption2.monospaced().weight(.medium)).foregroundStyle(.secondary)
                }
                if filter == .hidden {
                    Image(systemName: "eye").font(.footnote).foregroundStyle(.secondary)
                        .accessibilityLabel("Show on This Device")
                } else if thread.readOnly {
                    Image(systemName: "lock").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Read-only CLI history")
                }
                if thread.activity == "active" {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: ChatStyle.control, alignment: .leading)
            .background {
                if model.selected?.id == thread.id {
                    RoundedRectangle(cornerRadius: 15).fill(palette.selection)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("thread.\(thread.id)")
        .contextMenu {
            Button {
                model.togglePin(thread)
            } label: {
                Label(model.pinned.contains(thread.id) ? "Unpin" : "Pin", systemImage: "pin")
            }
            if filter == .hidden {
                Button { model.unhideThread(thread) } label: { Label("Show on This Device", systemImage: "eye") }
            } else {
                Button { model.hideThread(thread) } label: { Label("Hide on This Device", systemImage: "eye.slash") }
            }
            if !thread.readOnly && filter != .hidden {
                Button {
                    setSidebar(false)
                    name = thread.title
                    renaming = thread
                } label: { Label("Rename", systemImage: "pencil") }
                Button {
                    setSidebar(false)
                    Task { await model.changeThread(thread, method: "thread/fork") }
                } label: { Label("Fork", systemImage: "arrow.branch") }
                Button {
                    let method = archived ? "thread/unarchive" : "thread/archive"
                    Task { await model.changeThread(thread, method: method) }
                } label: { Label(archived ? "Restore" : "Archive", systemImage: "archivebox") }
                if model.canDelete(thread) {
                    Button(role: .destructive) {
                        setSidebar(false)
                        deleting = thread
                    } label: { Label("Delete Permanently", systemImage: "trash") }
                }
            }
        }
    }

    private func route(_ title: LocalizedStringKey, _ icon: String, _ page: Destination) -> some View {
        Button { show(page) } label: { navigationRow(title, icon: icon) }.buttonStyle(.plain)
    }

    private func navigationRow(_ title: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon).font(.title3.weight(.medium)).frame(width: 28)
            Text(title).font(.title3.weight(.medium))
            Spacer()
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 53)
        .contentShape(Rectangle())
    }

    private func refresh() async {
        guard filter != .hidden else { return }
        await model.refreshThreads(query: search, archived: archived, rootHistory: rootHistory, projectOnly: projectOnly)
    }

    private func show(_ page: Destination) {
        setSidebar(false)
        destination = page
    }

    private func setSidebar(_ visible: Bool) {
        if visible {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        if !visible && searching && horizontal != .regular { endSearch() }
        withAnimation(reduceMotion ? nil : ChatStyle.transition) { sidebarPresented = visible }
    }

    @ViewBuilder
    private func navigate(_ page: Destination) -> some View {
        switch page {
        case .servers: ServerManagementView(model: model)
        case .projects: ProjectView(model: model)
        case .models:
            ModelsView(model: model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        case .workspace, .changes:
            if let root = model.webWorkspaceForTools {
                WorkspaceToolsView(model: model, root: root, mode: page == .changes ? .changes : .files)
            }
        case .extensions: ExtensionsView(model: model)
        case .settings: SettingsView(model: model)
        }
    }

    private struct HistoryQuery: Hashable {
        let text: String
        let server: UUID?
        let filter: String
        let root: Bool
        let directory: String
        let connected: Bool
    }
}

/// Shown before the first site is selected or when changing sites. The website
/// owns its login, keyboard, navigation and toolbars after this view closes.
struct WebAddressView: View {
    let open: (URL) -> Void
    let native: (URL?) -> Void
    let preferNative: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.verticalSizeClass) private var heightClass
    @FocusState private var focused: Bool
    @State private var address: String
    @State private var showError = false

    init(current: URL?, preferNative: Bool = false, open: @escaping (URL) -> Void, native: @escaping (URL?) -> Void) {
        self.preferNative = preferNative
        self.open = open
        self.native = native
        _address = State(initialValue: current?.absoluteString ?? "")
    }

    private var destination: URL? { WebLaunchOrigin.parse(address) }

    private var site: String? {
        guard let url = destination, let host = url.host else { return nil }
        if let port = url.port, port != 443 { return "\(host):\(port)" }
        return host
    }

    private var background: Color {
        Color(white: scheme == .dark ? 0.032 : 0.977)
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 0) {
                    if heightClass != .compact {
                        TerminalMark(size: focused ? 52 : 76)
                            .shadow(color: .black.opacity(0.12), radius: 15, y: 7)
                            .padding(.bottom, 22)
                    }
                    Text("Codex Mobile")
                        .font(.system(.title, design: .default).weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(preferNative ? "Connect once to open native chat." : "Enter your Codex web address.")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
                    addressControls.padding(.top, 24)
                    if !preferNative {
                        Text("Touch and hold the page with two fingers to change the site or switch modes.")
                            .font(.footnote).foregroundStyle(.secondary)
                            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 300).padding(.top, 15)
                        nativeButton.padding(.top, 8)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(.horizontal, 28).padding(.vertical, 26)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .tint(Color.primary)
        .background(background.ignoresSafeArea())
    }

    private var addressControls: some View {
        ChatGlassGroup(spacing: 6) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "globe").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("https://…", text: $address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.leading)
                        .submitLabel(.go)
                        .focused($focused)
                        .onSubmit {
                            if preferNative { submitNative() } else { submit() }
                        }
                        .onChange(of: address) { _ in showError = false }
                        .privacySensitive()
                        .accessibilityLabel("Codex web address")
                        .accessibilityIdentifier("web.address")
                    if !address.isEmpty {
                        Button { address = ""; focused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Clear Address")
                    }
                }
                .padding(.leading, 14).padding(.trailing, address.isEmpty ? 14 : 2)
                .frame(minHeight: 50)
                .modifier(ChatControlSurface(shape: RoundedRectangle(cornerRadius: 17, style: .continuous),
                                             interactive: false))
                if showError {
                    Text("Use an HTTPS domain without a path, password or token.")
                        .font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if preferNative { nativeButton }
                Button(action: submit) {
                    HStack(spacing: 8) {
                        if !preferNative, let site { Text("Open \(site)").fixedSize(horizontal: false, vertical: true) }
                        else { Text("Open Web App") }
                        if !preferNative { Image(systemName: "arrow.right").font(.subheadline.weight(.semibold)) }
                    }
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .modifier(ChatControlSurface(shape: RoundedRectangle(cornerRadius: 17, style: .continuous),
                                                 tint: preferNative || site == nil ? nil : Color(red: 0.09, green: 0.34, blue: 0.84)))
                    .opacity(address.isEmpty ? 0.52 : 1)
                }
                .buttonStyle(.plain)
                .disabled(address.isEmpty)
                .accessibilityIdentifier("web.open")
            }
        }
    }

    private var nativeButton: some View {
        Button(action: submitNative) {
            if preferNative {
                Label("Connect Native Chat", systemImage: "arrow.right")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .modifier(ChatControlSurface(shape: RoundedRectangle(cornerRadius: 17, style: .continuous),
                                                 tint: Color(red: 0.09, green: 0.34, blue: 0.84)))
            } else {
                Text("Use Native Mode").font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14).frame(minHeight: 44)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("web.native")
    }

    private func submitNative() {
        focused = false
        native(destination)
    }

    private func submit() {
        guard let destination, site != nil else {
            showError = true
            focused = true
            return
        }
        focused = false
        open(destination)
    }
}

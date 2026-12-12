import AVFoundation
import CodexProtocol
import SwiftUI

struct WorkspaceView: View {
    enum Destination: String, Identifiable {
        case servers, projects, models, workspace, extensions, settings
        var id: String { rawValue }
    }

    private enum HistoryFilter: String { case recent, archive, cli, hidden }

    @ObservedObject var model: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatBackground) private var chatBackground
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    @AppStorage("lastCodexServer") private var lastServer = ""
    @State private var destination: Destination?
    @State private var sidebarPresented = false
    @GestureState private var drawerTranslation: CGFloat = 0
    @State private var search = ""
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
    private var rootHistory: Bool { filter == .cli && model.usesWebGateway }

    var body: some View {
        Group {
            if horizontal == .regular {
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
        .sheet(item: $destination) { navigate($0) }
        .task {
            guard !attemptedRestore else { return }
            attemptedRestore = true
            if model.server == nil, let remembered = model.servers.first(where: { $0.id.uuidString == lastServer }) {
                model.switchServer(remembered)
            }
        }
        .onChange(of: model.server?.id) { id in
            lastServer = id?.uuidString ?? ""
            hits.removeAll()
            search = ""
            filter = .recent
            deleting = nil
            renaming = nil
        }
        .onChange(of: model.selected?.id) { _ in speaker.stopSpeaking(at: .immediate) }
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

    private var phoneWorkspace: some View {
        GeometryReader { geometry in
            let width = min(370, geometry.size.width * 0.86)
            let offset = min(width, max(0, (sidebarPresented ? width : 0) + drawerTranslation))
            let progress = offset / max(1, width)
            ZStack(alignment: .leading) {
                palette.sidebar.ignoresSafeArea()
                if sidebarPresented || offset > 0 {
                    sidebar
                        .frame(width: width)
                        .offset(x: offset - width)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("chat.drawer")
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                }
                conversation
                    .accessibilityHidden(sidebarPresented)
                    .allowsHitTesting(!sidebarPresented)
                    .overlay {
                        if sidebarPresented || offset > 0 {
                            Color.black.opacity(0.22 * progress)
                                .ignoresSafeArea()
                                .onTapGesture { setSidebar(false) }
                                .accessibilityHidden(true)
                        }
                    }
                    .shadow(color: .black.opacity(0.12 * progress), radius: 14, x: -3)
                    .offset(x: offset)
            }
            .simultaneousGesture(drawerDrag(width: width))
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
                         openSkills: { destination = .extensions }, readAloud: toggleReadAloud)
            .chatBar(edge: .top) { conversationHeader }
            .environment(\.colorScheme, ChatTheme.contrastingScheme(for: chatBackground) ?? scheme)
            .toolbar(.hidden, for: .navigationBar)
    }

    private var conversationHeader: some View {
        ChatGlassGroup(spacing: 8) { headerControls }
            .padding(.horizontal, 16)
            .padding(.top, 3)
            .padding(.bottom, 8)
            .background(alignment: .top) {
                if #unavailable(iOS 26) {
                    let background = chatBackground ?? palette.canvas
                    LinearGradient(colors: [background, background.opacity(0.85), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
            }
    }

    private var headerControls: some View {
        HStack(spacing: 12) {
            if horizontal != .regular {
                Button { setSidebar(true) } label: {
                    Image(systemName: "sidebar.left").font(.body.weight(.medium)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversations")
                .accessibilityIdentifier("chat.history")
                .buttonStyle(.plain)
                .modifier(ChatControlSurface(shape: Circle()))
            } else {
                Button {
                    columns = columns == .detailOnly ? .all : .detailOnly
                } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 17, weight: .medium)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversations")
                .buttonStyle(.plain)
            }
            Menu {
                if let context = conversationContext {
                    Text(context)
                }
                Button { destination = .models } label: { Label("Choose Model", systemImage: "slider.horizontal.3") }
                Button { destination = .projects } label: { Label("Projects", systemImage: "folder") }
                if canOpenWorkspace {
                    Button { destination = .workspace } label: { Label("Files & Changes", systemImage: "folder.badge.gearshape") }
                }
                Button { destination = .servers } label: { Label("Servers", systemImage: "server.rack") }
                Button { destination = .settings } label: { Label("Settings", systemImage: "gearshape") }
                if let response = model.items.last(where: { $0.kind == "agentMessage" && !$0.text.isEmpty }) {
                    Button { toggleReadAloud(response.text) } label: {
                        Label("Read Latest Response Aloud", systemImage: "waveform")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if let title = model.selected?.title {
                        Text(title)
                    } else {
                        Text("Codex Mobile")
                    }
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(ChatStyle.heading)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.conversation-menu")

            Button { if model.server == nil { destination = .servers } else { model.newConversation() } } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("New Conversation")
            .buttonStyle(.plain)
            .modifier(ChatControlSurface(shape: Circle()))
        }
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
        } else {
            speaker.usesApplicationAudioSession = false
            speaker.speak(AVSpeechUtterance(string: text))
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarHeader
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if search.isEmpty {
                        Button {
                            setSidebar(false)
                            model.newConversation()
                        } label: {
                            navigationRow("New Conversation", icon: "square.and.pencil")
                        }
                        .buttonStyle(.plain)
                        route("Projects", "folder", .projects)
                        if canOpenWorkspace {
                            route("Files & Changes", "folder.badge.gearshape", .workspace)
                        }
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
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await refresh() }
            sidebarFooter
        }
        .background(palette.sidebar.ignoresSafeArea())
        .onChange(of: showingMessages) { visible in
            if !visible { model.stopHistorySync() }
        }
        .task(id: HistoryQuery(text: search, server: model.server?.id, filter: filter.rawValue, root: rootHistory,
                               directory: model.workspacePath, connected: model.state == .ready)) {
            hits.removeAll()
            moreHits = false
            if search.isEmpty { showingMessages = false }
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                TerminalMark(size: 32)
                Text("Codex Mobile").font(.system(.title3, design: .rounded).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if horizontal != .regular {
                    Button { setSidebar(false) } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close History")
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Conversations", text: $search)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 44)
            .modifier(ChatControlSurface(shape: Capsule()))
        }
        .padding(.horizontal, 16)
        .padding(.top, 5)
        .padding(.bottom, 13)
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Button { show(.servers) } label: {
                HStack(spacing: 10) {
                    WorkspaceBadge(symbol: "server.rack")
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = model.server?.name { Text(name).font(.subheadline.weight(.medium)).lineLimit(1) }
                        else { Text("Servers").font(.subheadline.weight(.medium)) }
                        HStack(spacing: 5) {
                            StatusDot(connected: model.state == .ready)
                            Text(model.state == .ready ? "Connected" : "Manage Servers")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            Button { show(.extensions) } label: {
                Image(systemName: "puzzlepiece.extension").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("MCP & Skills")
            Button { show(.settings) } label: {
                Image(systemName: "gearshape").frame(width: 44, height: 44)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("settings.open")
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 8)
        .background(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var history: some View {
        let rows = filter == .hidden ? model.hiddenThreads.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) } : model.threads
        let pinned = rows.filter { model.pinned.contains($0.id) }
        let regular = rows.filter { !model.pinned.contains($0.id) }
        return LazyVStack(alignment: .leading, spacing: 1) {
            if !pinned.isEmpty {
                Label("Pinned", systemImage: "pin.fill").font(.caption.weight(.semibold))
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
                    if model.usesWebGateway { Button("CLI History") { filter = .cli } }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversation List")
            }
            .padding(.leading, 10)
            if rows.isEmpty {
                Text(model.state == .ready ? "No conversations found" : "Connect a server to see conversations")
                    .font(.footnote).foregroundStyle(.secondary).padding(10)
            }
            ForEach(regular) { thread in threadRow(thread) }
            if filter != .hidden && model.nextThreadCursor != nil {
                Button("More Conversations") {
                    Task {
                        await model.refreshThreads(query: search, archived: archived, more: true, rootHistory: rootHistory)
                    }
                }.frame(minHeight: 44).padding(.leading, 10)
            }
        }
    }

    private var historyTitle: LocalizedStringKey {
        switch filter {
        case .recent: "Recent"
        case .archive: "Archived"
        case .cli: "CLI History"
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
                    if !thread.directory.isEmpty {
                        Text((thread.directory as NSString).lastPathComponent)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 1)
                if filter == .hidden {
                    Image(systemName: "eye").font(.footnote).foregroundStyle(.tint)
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
            if !model.readOnlyAccount && !thread.readOnly && filter != .hidden {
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
            Image(systemName: icon).font(.body.weight(.medium)).frame(width: 22)
            Text(title).font(.body.weight(.medium))
            Spacer()
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func refresh() async {
        guard filter != .hidden else { return }
        await model.refreshThreads(query: search, archived: archived, rootHistory: rootHistory)
    }

    private func show(_ page: Destination) {
        setSidebar(false)
        destination = page
    }

    private func setSidebar(_ visible: Bool) {
        if visible {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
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
        case .workspace:
            if let root = model.webWorkspaceForTools { WorkspaceToolsView(model: model, root: root) }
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

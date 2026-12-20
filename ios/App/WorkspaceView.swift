import AVFoundation
import CodexProtocol
import PhotosUI
import SwiftUI
import UIKit

struct WorkspaceView: View {
    enum Destination: String, Identifiable {
        case servers, projects, models, workspace, changes, extensions, settings, more, images, carMode
        var id: String { rawValue }
    }

    private enum HistoryFilter: String {
        case recent, archive, cli, project, hidden
    }

    @ObservedObject var model: WorkspaceModel
    let returnToWeb: () -> Void
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTheme) private var theme
    @AppStorage("lastCodexServer") private var lastServer = ""
    @AppStorage("historyFilter") private var historyFilterRaw = "recent"
    @State private var destination: Destination?
    @State private var sidebarPresented = false
    @GestureState private var drawerTranslation: CGFloat = 0
    @State private var search = ""
    @State private var searchActive = false
    @State private var showingMessages = false
    @State private var hits: [HistoryHit] = []
    @State private var moreHits = false
    @FocusState private var searchFocused: Bool
    @State private var renaming: ThreadSummary?
    @State private var deleting: ThreadSummary?
    @State private var name = ""
    @State private var attemptedRestore = false
    @State private var speaker = AVSpeechSynthesizer()

    private var canOpenWorkspace: Bool {
        model.state == .ready && model.webWorkspaceForTools != nil &&
            (model.usesWebGateway || model.mobileCapabilities["workspace"]?.boolean == true)
    }

    private var filter: HistoryFilter {
        HistoryFilter(rawValue: historyFilterRaw) ?? .recent
    }

    private var visibleThreads: [ThreadSummary] {
        filter == .hidden
            ? model.hiddenThreads.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
            : model.threads
    }

    private var pinnedThreads: [ThreadSummary] {
        visibleThreads.filter { model.pinned.contains($0.id) }
    }

    private var recentThreads: [ThreadSummary] {
        visibleThreads.filter { !model.pinned.contains($0.id) }
    }

    private var archived: Bool { filter == .archive }
    private var rootHistory: Bool { filter == .cli && !model.usesWebGateway }
    private var projectOnly: Bool {
        filter == .project && !model.usesWebGateway && !model.workspacePath.isEmpty
    }

    var body: some View {
        Group {
            if horizontal == .regular {
                HStack(spacing: 0) {
                    drawer(isPersistent: true)
                        .frame(width: 336)
                    Rectangle()
                        .fill(theme.separator.opacity(0.5))
                        .frame(width: 0.5)
                    conversation
                }
            } else {
                phoneWorkspace
            }
        }
        .background(theme.background.ignoresSafeArea())
        .fullScreenCover(item: $destination) { page in
            navigate(page)
        }
        .alert("Rename Conversation", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let thread = renaming else { return }
                let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    Task { await model.changeThread(thread, method: "thread/name/set", name: value) }
                }
            }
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
            moreHits = false
            search = ""
            searchActive = false
            showingMessages = false
            historyFilterRaw = "recent"
            deleting = nil
            renaming = nil
        }
        .onChange(of: model.selected?.id) { _ in speaker.stopSpeaking(at: .immediate) }
        .onChange(of: showingMessages) { visible in
            if !visible { model.stopHistorySync() }
        }
    }

    private var conversation: some View {
        ConversationView(
            model: model,
            openDrawer: {
                if horizontal == .regular {
                    model.newConversation()
                } else {
                    setSidebar(true)
                }
            },
            openModels: { show(.models) },
            openServers: { show(.servers) },
            openCarMode: { show(.carMode) },
            openWorkspace: { show(canOpenWorkspace ? .workspace : .servers) },
            openProjects: { show(.projects) },
            openSkills: { show(.extensions) },
            returnToWeb: returnToWeb,
            readAloud: speak,
            openImages: { show(.images) },
            openMore: { show(.more) }
        )
    }

    private var phoneWorkspace: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let proposed = width * 0.77
            let drawerWidth = min(max(width - 58, 0),
                                  min(ChatStyle.drawerMaxWidth, max(272, proposed)))
            let base = sidebarPresented ? 0 : -drawerWidth
            let offset = min(0, max(-drawerWidth, base + drawerTranslation))
            let progress = max(0, min(1, (offset + drawerWidth) / max(drawerWidth, 1)))
            let fade = Double(progress)
            ZStack(alignment: .leading) {
                ZStack {
                    Color(white: 0.105).opacity(fade)
                    conversation
                        .colorMultiply(Color(white: 1 - 0.46 * fade))
                        .blendMode(progress > 0.001 ? .screen : .normal)
                }
                .compositingGroup()
                .clipShape(RoundedRectangle(cornerRadius: progress > 0.001 ? ChatStyle.drawerCornerRadius : 0,
                                            style: .continuous))
                .offset(x: drawerWidth * progress)
                .allowsHitTesting(!sidebarPresented)
                .accessibilityHidden(sidebarPresented)

                if sidebarPresented {
                    Button {
                        setSidebar(false)
                    } label: {
                        Color.clear
                            .frame(width: max(0, width - drawerWidth - 12),
                                   height: max(0, geometry.size.height - 24))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: drawerWidth, y: 12)
                    .accessibilityLabel("Close History")
                    .accessibilityIdentifier("history.close")
                    .zIndex(1)
                }

                if !sidebarPresented {
                    Color.clear
                        .frame(width: 26)
                        .contentShape(Rectangle())
                        .gesture(drawerDrag(width: drawerWidth))
                        .padding(.top, 64)
                        .accessibilityHidden(true)
                        .zIndex(3)
                }
                drawer(isPersistent: false)
                    .frame(width: drawerWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(theme.background.ignoresSafeArea())
                    .offset(x: offset)
                    .allowsHitTesting(sidebarPresented)
                    .accessibilityHidden(!sidebarPresented)
                    .simultaneousGesture(drawerDrag(width: drawerWidth))
                    .zIndex(2)
            }
        }
    }

    private func drawerDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($drawerTranslation) { drag, translation, _ in
                guard !reduceMotion else { return }
                let horizontalDrag = abs(drag.translation.width) > abs(drag.translation.height) * 1.2
                let eligible = sidebarPresented || drag.startLocation.x < 26
                guard horizontalDrag, eligible else { return }
                if sidebarPresented && drag.translation.width > 0 { return }
                if !sidebarPresented && drag.translation.width < 0 { return }
                translation = drag.translation.width
            }
            .onEnded { drag in
                let horizontalDrag = abs(drag.translation.width) > abs(drag.translation.height) * 1.2
                guard horizontalDrag else { return }
                if sidebarPresented {
                    setSidebar(!(drag.translation.width < -width * 0.22))
                } else if drag.startLocation.x < 26 {
                    setSidebar(drag.translation.width > width * 0.22)
                }
            }
    }

    private func drawer(isPersistent: Bool) -> some View {
        ZStack(alignment: .bottom) {
            drawerBackground
            VStack(spacing: 0) {
                if searchActive {
                    searchHeader
                    if !search.isEmpty {
                        Picker("Search", selection: $showingMessages) {
                            Text("Conversations").tag(false)
                            Text("On This Device").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("history.local")
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                    }
                } else {
                    drawerHeader
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if searchActive {
                            if !search.isEmpty && showingMessages {
                                localHistory
                                    .padding(.top, 8)
                            } else {
                                searchResults
                                    .padding(.top, 8)
                            }
                        } else {
                            pinnedSection
                            chatSection
                        }
                    }
                    .padding(.top, isPersistent ? 6 : 0)
                    .padding(.bottom, 148)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await performRefresh() }
            }
            if !searchActive {
                bottomFade
                drawerFooter
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.drawer")
        .task(id: historyQuery) {
            hits.removeAll()
            moreHits = false
            if search.isEmpty { showingMessages = false }
            if (filter == .project && !projectOnly) || (filter == .cli && model.usesWebGateway) {
                historyFilterRaw = "recent"
                return
            }
            guard filter != .hidden, model.state == .ready else { return }
            do { try await Task.sleep(for: .milliseconds(searchActive ? 180 : 80)) } catch { return }
            guard !Task.isCancelled else { return }
            if searchActive, !search.isEmpty, showingMessages {
                await loadLocalMatches()
            }
            await performRefresh()
        }
    }

    private var drawerBackground: some View {
        theme.background.ignoresSafeArea()
    }

    private var drawerTitle: String {
        let name = model.server?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "Codex Mobile") : name
    }

    private var drawerHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(drawerTitle)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button {
                searchActive = true
                showingMessages = false
                search = ""
                searchFocused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(ChatControlSurface(shape: Circle()))
            .accessibilityLabel("Search Conversations")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("history.search")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 8)
    }

    @ViewBuilder
    private var pinnedSection: some View {
        if filter != .hidden, !pinnedThreads.isEmpty {
            sectionHeader("Pinned")
            ForEach(pinnedThreads) { thread in
                threadRow(thread)
            }
        }
    }

    private var chatSectionHeader: some View {
        HStack(spacing: 4) {
            Menu {
                Button("Recents") { selectFilter(.recent) }
                Button("Archived") { selectFilter(.archive) }
                Button("Hidden on This Device") { selectFilter(.hidden) }
                if !model.usesWebGateway {
                    Button("CLI History") { selectFilter(.cli) }
                    if !model.workspacePath.isEmpty {
                        Button("Current Project") { selectFilter(.project) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(chatTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                    if filter != .recent {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Filter Conversations")
            .accessibilityIdentifier("history.filter")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, pinnedThreads.isEmpty ? 26 : 10)
        .padding(.bottom, 8)
    }

    private func selectFilter(_ next: HistoryFilter) {
        guard filter != next else { return }
        historyFilterRaw = next.rawValue
        showingMessages = false
        hits.removeAll()
        moreHits = false
        Task { await performRefresh() }
    }

    private var chatSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            chatSectionHeader
            historyStatus(empty: recentThreads.isEmpty)
            ForEach(recentThreads) { thread in
                threadRow(thread)
            }
            if filter != .hidden && model.nextThreadCursor != nil && !model.historyListLoading {
                Button {
                    Task {
                        await model.refreshThreads(
                            query: searchActive ? search : "",
                            archived: !searchActive && archived,
                            more: true,
                            rootHistory: !searchActive && rootHistory,
                            projectOnly: !searchActive && projectOnly
                        )
                    }
                } label: {
                    Text("More Conversations")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.accent)
                        .frame(height: 44)
                        .padding(.horizontal, 20)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var chatTitle: LocalizedStringKey {
        switch filter {
        case .recent: "Recents"
        case .archive: "Archived"
        case .cli: "CLI History"
        case .project: "Current Project"
        case .hidden: "Hidden on This Device"
        }
    }

    @ViewBuilder
    private func historyStatus(empty: Bool) -> some View {
        if filter != .hidden && (model.historyListLoading || model.state == .connecting || model.state == .reconnecting) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Loading host history…")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(minHeight: 44)
            .accessibilityIdentifier("history.loading")
        } else if filter != .hidden, let error = model.historyListError {
            VStack(alignment: .leading, spacing: 6) {
                Text(error).font(.footnote).foregroundStyle(theme.textSecondary)
                Button("Retry") { Task { await performRefresh() } }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(minHeight: 40)
                    .accessibilityIdentifier("history.retry")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        } else if empty {
            Group {
                if model.state != .ready {
                    Text("Connect a server to see conversations")
                } else if filter == .hidden {
                    Text("No hidden conversations on this device")
                } else if filter == .cli && search.isEmpty {
                    Text("No CLI conversations found for this host account.")
                } else if filter == .recent && search.isEmpty && !model.usesWebGateway {
                    Text("No conversations returned for this host account. Check the host’s Codex home and workspace.")
                } else {
                    Text("No conversations found")
                }
            }
            .font(.system(size: 16))
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .accessibilityIdentifier("history.empty")
        }
    }

    private var selectedRowFill: Color {
        theme.scheme == .dark ? Color(white: 0.14) : theme.surface
    }

    private func threadInitial(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "·" }
        return String(first).uppercased()
    }

    private func threadRow(_ thread: ThreadSummary) -> some View {
        let selected = filter != .hidden && model.selected?.id == thread.id
        return Button {
            if filter == .hidden {
                model.unhideThread(thread)
                return
            }
            if searchActive {
                endSearch()
            }
            setSidebar(false)
            Task { await model.open(thread) }
        } label: {
            HStack(spacing: 11) {
                Text(threadInitial(thread.title))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 22, height: 22)
                    .background(
                        LinearGradient(colors: [Color(white: 0.44), Color(white: 0.25)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(Color.white.opacity(0.20), lineWidth: 0.6)
                    }
                    .accessibilityHidden(true)
                Text(thread.title)
                    .font(.system(size: 18, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.textPrimary : theme.textPrimary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if thread.source == "cli" {
                    Text(verbatim: "CLI")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer(minLength: 4)
                if filter == .hidden {
                    Image(systemName: "eye")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityLabel("Show on This Device")
                } else if thread.readOnly {
                    Image(systemName: "lock")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityLabel("Read-only CLI history")
                }
                if thread.activity == "active" {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(theme.accent)
                        .accessibilityLabel("Working")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? selectedRowFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("thread.\(thread.id)")
        .contextMenu {
            if filter != .hidden {
                Button { model.togglePin(thread) } label: {
                    Label(model.pinned.contains(thread.id) ? "Unpin" : "Pin", systemImage: "pin")
                }
                Button { model.hideThread(thread) } label: {
                    Label("Hide on This Device", systemImage: "eye.slash")
                }
            } else {
                Button { model.unhideThread(thread) } label: {
                    Label("Show on This Device", systemImage: "eye")
                }
            }
            if !thread.readOnly && filter != .hidden {
                Button {
                    setSidebar(false)
                    name = thread.title
                    renaming = thread
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button {
                    setSidebar(false)
                    Task { await model.changeThread(thread, method: "thread/fork") }
                } label: {
                    Label("Fork", systemImage: "arrow.branch")
                }
                Button {
                    let method = archived ? "thread/unarchive" : "thread/archive"
                    Task { await model.changeThread(thread, method: method) }
                } label: {
                    Label(archived ? "Restore" : "Archive", systemImage: "archivebox")
                }
                if model.canDelete(thread) {
                    Button(role: .destructive) {
                        setSidebar(false)
                        deleting = thread
                    } label: {
                        Label("Delete Permanently", systemImage: "trash")
                    }
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Button {
                endSearch()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .modifier(ChatControlSurface(shape: Circle()))
            .accessibilityLabel("Back")

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.textSecondary)
                TextField("Search Conversations", text: $search)
                    .font(.system(size: 17))
                    .foregroundStyle(theme.textPrimary)
                    .focused($searchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .modifier(ChatControlSurface(shape: Capsule(), interactive: false))
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var searchResults: some View {
        historyStatus(empty: model.threads.isEmpty)
        ForEach(model.threads) { thread in
            threadRow(thread)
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
                .foregroundStyle(theme.textPrimary)
            }
        }
        .font(.caption)
        .foregroundStyle(theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private var localHistory: some View {
        Group {
            historySyncPanel
            if hits.isEmpty {
                Label("No conversations found", systemImage: "magnifyingglass")
                    .font(.callout)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
            ForEach(hits.indices, id: \.self) { index in
                let hit = hits[index]
                Button {
                    endSearch()
                    setSidebar(false)
                    Task { await model.open(hit.thread) }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.thread.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(hit.text).font(.footnote).foregroundStyle(theme.textSecondary).lineLimit(3)
                    }
                    .foregroundStyle(theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.state != .ready)
            }
            if moreHits {
                Button("More Results") { Task { await loadLocalMatches() } }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(height: 44)
                    .padding(.horizontal, 20)
                    .buttonStyle(.plain)
            }
        }
    }

    private var bottomFade: some View {
        LinearGradient(
            colors: [theme.background.opacity(0), theme.background.opacity(0.88), theme.background],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 126)
        .allowsHitTesting(false)
    }

    private var drawerFooter: some View {
        ChatGlassGroup(spacing: 10) {
            HStack(spacing: 12) {
                Button(action: startConversation) {
                    Label("New Session", systemImage: "square.and.pencil")
                        .font(.system(size: 17, weight: .semibold))
                        .imageScale(.large)
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 18)
                        .frame(height: 50)
                        .contentShape(Capsule())
                        .modifier(ChatControlSurface(shape: Capsule()))
                }
                .accessibilityLabel("New Session")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("history.new")

                Spacer(minLength: 8)

                Button {
                    show(.settings)
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .frame(width: 50, height: 50)
                        .contentShape(Circle())
                }
                .modifier(ChatControlSurface(shape: Circle()))
                .accessibilityLabel("Settings")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("settings.open")
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func setSidebar(_ visible: Bool) {
        if visible {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        if !visible && searchActive && horizontal != .regular { endSearch() }
        if reduceMotion {
            sidebarPresented = visible
        } else {
            withAnimation(.interactiveSpring(response: 0.34, dampingFraction: 0.9)) {
                sidebarPresented = visible
            }
        }
    }

    private func endSearch() {
        searchFocused = false
        search = ""
        searchActive = false
        showingMessages = false
        hits.removeAll()
        moreHits = false
        model.stopHistorySync()
    }

    private func startConversation() {
        setSidebar(false)
        if model.server == nil { destination = .servers } else { model.newConversation() }
    }

    private func show(_ page: Destination) {
        setSidebar(false)
        destination = page
    }

    @ViewBuilder
    private func navigate(_ page: Destination) -> some View {
        switch page {
        case .servers:
            NavigationStack { ServerDetailsView(model: model) }
        case .projects:
            NavigationStack { ProjectView(model: model) }
        case .models:
            NavigationStack { ModelsView(model: model) }
        case .workspace:
            if let root = model.webWorkspaceForTools {
                WorkspaceToolsView(model: model, root: root, mode: .files)
            } else {
                NavigationStack { ServerDetailsView(model: model) }
            }
        case .changes:
            if let root = model.webWorkspaceForTools {
                WorkspaceToolsView(model: model, root: root, mode: .changes)
            } else {
                NavigationStack { ServerDetailsView(model: model) }
            }
        case .extensions:
            NavigationStack { ExtensionsView(model: model) }
        case .settings:
            NavigationStack { SettingsView(model: model) }
        case .more:
            NavigationStack { MoreView(model: model) }
        case .images:
            NavigationStack { ImageComposerView(model: model) }
        case .carMode:
            CarModeView(model: model, readAloud: speak)
        }
    }

    private func speak(_ text: String) {
        if speaker.isSpeaking {
            speaker.stopSpeaking(at: .immediate)
        } else {
            speaker.usesApplicationAudioSession = false
            speaker.speak(AVSpeechUtterance(string: text))
        }
    }

    private struct HistoryQuery: Hashable {
        let text: String
        let filter: String
        let showingMessages: Bool
        let connected: Bool
        let workspace: String
        let serverID: UUID?
        let rootHistory: Bool
        let searchActive: Bool
    }

    private var historyQuery: HistoryQuery {
        HistoryQuery(
            text: searchActive ? search : "",
            filter: filter.rawValue,
            showingMessages: showingMessages,
            connected: model.state == .ready,
            workspace: model.workspacePath,
            serverID: model.server?.id,
            rootHistory: rootHistory,
            searchActive: searchActive
        )
    }

    private func performRefresh() async {
        guard filter != .hidden else { return }
        await model.refreshThreads(
            query: searchActive ? search : "",
            archived: !searchActive && archived,
            rootHistory: !searchActive && rootHistory,
            projectOnly: !searchActive && projectOnly
        )
    }
}

struct ChatControlSurface<Outline: Shape>: ViewModifier {
    let shape: Outline
    var tint: Color? = nil
    var fill: Color? = nil
    var interactive = true
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var glassRim: some View {
        shape.stroke(
            LinearGradient(
                colors: theme.scheme == .dark
                    ? [Color.white.opacity(0.22), Color.white.opacity(0.055), Color.white.opacity(0.10)]
                    : [Color.white.opacity(0.86), Color.black.opacity(0.06)],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: 0.75
        )
        .allowsHitTesting(false)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if opaque || contrast == .increased {
            content.foregroundStyle(tint == nil ? theme.textPrimary : Color.white)
                .background(fill ?? tint ?? theme.surface, in: shape)
                .overlay {
                    shape.stroke(theme.separator, lineWidth: contrast == .increased ? 1.25 : 0.9)
                        .allowsHitTesting(false)
                }
        } else if #available(iOS 26, *) {
            if let tint {
                content.foregroundStyle(.white)
                    .glassEffect(.regular.tint(tint).interactive(), in: shape)
                    .overlay { glassRim }
            } else if interactive {
                content.glassEffect(.regular.interactive(), in: shape)
                    .overlay { glassRim }
            } else {
                content.glassEffect(.regular, in: shape)
                    .overlay { glassRim }
            }
        } else if let tint {
            content.foregroundStyle(.white)
                .background(tint, in: shape)
                .overlay { glassRim }
        } else {
            content.foregroundStyle(theme.textPrimary)
                .background {
                    ZStack {
                        AppGlassBackdrop(dark: theme.scheme == .dark)
                        if let fill {
                            fill
                        } else {
                            theme.scheme == .dark ? Color.black.opacity(0.34) : Color.white.opacity(0.38)
                        }
                    }
                    .clipShape(shape)
                    .allowsHitTesting(false)
                }
                .overlay { glassRim }
        }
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

struct AppPageHeader: View {
    let title: LocalizedStringKey
    var onBack: (() -> Void)? = nil
    var trailingTitle: LocalizedStringKey? = nil
    var trailingSystemImage: String? = nil
    var onTrailing: (() -> Void)? = nil
    @Environment(\.appTheme) private var theme

    init(
        title: LocalizedStringKey,
        onBack: (() -> Void)? = nil,
        trailingTitle: LocalizedStringKey? = nil,
        trailingSystemImage: String? = nil,
        onTrailing: (() -> Void)? = nil
    ) {
        self.title = title
        self.onBack = onBack
        self.trailingTitle = trailingTitle
        self.trailingSystemImage = trailingSystemImage
        self.onTrailing = onTrailing
    }

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
            HStack {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .modifier(ChatControlSurface(shape: Circle()))
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("page.back")
                }
                Spacer(minLength: 0)
                if let trailingTitle, let onTrailing {
                    Button(action: onTrailing) {
                        Text(trailingTitle)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.accent)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                } else if let trailingSystemImage, let onTrailing {
                    Button(action: onTrailing) {
                        Image(systemName: trailingSystemImage)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .modifier(ChatControlSurface(shape: Circle()))
                }
            }
        }
        .frame(height: 50)
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }
}

struct AppSettingsCard<Content: View>: View {
    @Environment(\.appTheme) private var theme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(theme.surface, in: RoundedRectangle(cornerRadius: ChatStyle.cardRadius, style: .continuous))
        .padding(.horizontal, 16)
    }
}

struct AppCardDivider: View {
    var leading: CGFloat = 20
    @Environment(\.appTheme) private var theme

    init(leading: CGFloat = 20) {
        self.leading = leading
    }

    var body: some View {
        Rectangle()
            .fill(theme.hairline)
            .frame(height: 0.75)
            .padding(.leading, leading)
            .padding(.trailing, 15)
    }
}

struct AppSectionTitle: View {
    let title: LocalizedStringKey
    @Environment(\.appTheme) private var theme

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, 32)
            .padding(.top, 18)
            .padding(.bottom, 10)
    }
}

struct AppIconBadge: View {
    let systemName: String
    let colors: [Color]
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
    }
}

struct AppSettingsRow: View {
    let title: LocalizedStringKey
    var value: String? = nil
    var systemImage: String? = nil
    var iconColors: [Color] = []
    var showsChevron: Bool = true
    @Environment(\.appTheme) private var theme

    init(
        title: LocalizedStringKey,
        value: String? = nil,
        systemImage: String? = nil,
        iconColors: [Color] = [],
        showsChevron: Bool = true
    ) {
        self.title = title
        self.value = value
        self.systemImage = systemImage
        self.iconColors = iconColors
        self.showsChevron = showsChevron
    }

    var body: some View {
        HStack(spacing: 12) {
            if let systemImage {
                AppIconBadge(
                    systemName: systemImage,
                    colors: iconColors.isEmpty ? [appColor(0xAAAAAE), appColor(0x86868A)] : iconColors
                )
            }
            Text(title)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.leading, 1)
            }
        }
        .padding(.horizontal, 15)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }
}

struct AppVersionFooter: View {
    @Environment(\.appTheme) private var theme

    var body: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        Text("Version \(version) (\(build))")
            .font(.system(size: 13))
            .foregroundStyle(theme.textTertiary.opacity(0.9))
            .padding(.top, 6)
            .padding(.bottom, 10)
    }
}

struct TwoLineMenuIcon: View {
    var color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Capsule().fill(color).frame(width: 18, height: 2.5)
            Capsule().fill(color).frame(width: 13, height: 2.5)
        }
        .frame(width: 22, height: 18, alignment: .leading)
    }
}

struct DotGlyph: View {
    var color: Color

    var body: some View {
        ZStack {
            Image(systemName: "cloud")
                .font(.system(size: 27, weight: .medium))
                .foregroundStyle(color)
            HStack(spacing: 4.5) {
                Circle().fill(color).frame(width: 3, height: 3)
                Circle().fill(color).frame(width: 3, height: 3)
            }
            .offset(y: 1)
        }
        .frame(width: 30, height: 30)
    }
}

struct CodexCloudIcon: View {
    var color: Color

    var body: some View {
        ZStack {
            Image(systemName: "cloud")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(color)
            HStack(spacing: 1.2) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 6.5, weight: .heavy))
                    .foregroundStyle(color)
                Capsule()
                    .fill(color)
                    .frame(width: 4.5, height: 1.5)
                    .offset(y: 2)
            }
            .offset(y: 1)
        }
        .frame(width: 30, height: 30)
    }
}

struct GridMoreIcon: View {
    var color: Color

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Circle().stroke(color, lineWidth: 1.8).frame(width: 8, height: 8)
                Circle().stroke(color, lineWidth: 1.8).frame(width: 8, height: 8)
            }
            HStack(spacing: 5) {
                Circle().stroke(color, lineWidth: 1.8).frame(width: 8, height: 8)
                Circle().stroke(color, lineWidth: 1.8).frame(width: 8, height: 8)
            }
        }
        .frame(width: 24, height: 24)
    }
}

struct CarGlyph: View {
    var color: Color

    var body: some View {
        VStack(spacing: 1.5) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(color, lineWidth: 1.8)
                .frame(width: 12, height: 7)
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .stroke(color, lineWidth: 1.8)
                    .frame(width: 22, height: 9)
                HStack(spacing: 7) {
                    Circle().stroke(color, lineWidth: 1.8).frame(width: 5, height: 5)
                    Circle().stroke(color, lineWidth: 1.8).frame(width: 5, height: 5)
                }
                .offset(y: 2.2)
            }
        }
        .frame(width: 24, height: 24)
    }
}

struct MoreView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "More", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 14) {
                    AppSettingsCard {
                        NavigationLink { ProjectView(model: model) } label: {
                            AppSettingsRow(
                                title: "Projects",
                                systemImage: "folder.fill",
                                iconColors: [appColor(0x59B7FF), appColor(0x3B86F2)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider()
                        NavigationLink { ServerDetailsView(model: model) } label: {
                            AppSettingsRow(
                                title: "Servers",
                                systemImage: "server.rack",
                                iconColors: [appColor(0x66D9E8), appColor(0x45B8D8)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider()
                        NavigationLink { ModelsView(model: model) } label: {
                            AppSettingsRow(
                                title: "Models",
                                systemImage: "slider.horizontal.3",
                                iconColors: [appColor(0x9298FF), appColor(0x7278F0)]
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    AppSettingsCard {
                        NavigationLink { ExtensionsView(model: model) } label: {
                            AppSettingsRow(
                                title: "MCP & Skills",
                                systemImage: "puzzlepiece.extension.fill",
                                iconColors: [appColor(0xCBA6F7), appColor(0x9B7CF0)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider()
                        NavigationLink { AppearanceView() } label: {
                            AppSettingsRow(
                                title: "Appearance",
                                systemImage: "paintpalette.fill",
                                iconColors: [appColor(0xE05AE8), appColor(0xC04AE5)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider()
                        NavigationLink { SettingsView(model: model) } label: {
                            AppSettingsRow(
                                title: "Settings",
                                systemImage: "gearshape.fill",
                                iconColors: [appColor(0xA6A6AA), appColor(0x7E7E82)]
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    AppVersionFooter()
                }
                .padding(.top, 10)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct ImageComposerView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var photo: PhotosPickerItem?
    @State private var attachment: DraftAttachment?
    @State private var prompt = ""
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Images", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 14) {
                    AppSettingsCard {
                        VStack(spacing: 16) {
                            if let attachment, let image = UIImage(data: attachment.data) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxHeight: 280)
                                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            } else {
                                VStack(spacing: 10) {
                                    Image(systemName: "photo.on.rectangle.angled")
                                        .font(.system(size: 34, weight: .medium))
                                        .foregroundStyle(theme.textSecondary)
                                    Text("Choose an image to attach to a new conversation.")
                                        .font(.system(size: 15))
                                        .foregroundStyle(theme.textSecondary)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity, minHeight: 180)
                                .background(theme.inset, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            PhotosPicker(selection: $photo, matching: .images) {
                                HStack(spacing: 8) {
                                    if loading {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "photo")
                                    }
                                    Text(attachment == nil ? "Choose Image" : "Replace Image")
                                }
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(theme.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            if let error {
                                Text(error)
                                    .font(.footnote)
                                    .foregroundStyle(theme.destructive)
                            }
                        }
                        .padding(16)
                    }

                    AppSettingsCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Optional prompt")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(theme.textSecondary)
                            TextField("Describe what to do with the image", text: $prompt, axis: .vertical)
                                .font(.system(size: 17))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(2...6)
                                .padding(14)
                                .background(theme.inset, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .padding(16)
                    }

                    if model.state == .ready {
                        Button {
                            guard let attachment else {
                                error = String(localized: "Choose an image first.")
                                return
                            }
                            model.newConversation()
                            model.attachment = attachment
                            model.draft = prompt
                            dismiss()
                        } label: {
                            Text("Start New Conversation")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 52)
                                .background(theme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(attachment == nil)
                        .opacity(attachment == nil ? 0.5 : 1)
                        .padding(.horizontal, 16)
                    } else {
                        AppSettingsCard {
                            NavigationLink { ServerDetailsView(model: model) } label: {
                                AppSettingsRow(
                                    title: "Manage Servers",
                                    systemImage: "server.rack",
                                    iconColors: [appColor(0x66D9E8), appColor(0x45B8D8)]
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: photo) {
            guard let photo else { return }
            loading = true
            error = nil
            defer { loading = false }
            do {
                guard let bytes = try await photo.loadTransferable(type: Data.self) else {
                    throw AttachmentIssue.image
                }
                let processed = try await Task.detached(priority: .userInitiated) {
                    try AttachmentReader.photo(bytes)
                }.value
                if !Task.isCancelled { attachment = processed }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct CarModeView: View {
    @ObservedObject var model: WorkspaceModel
    let readAloud: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @StateObject private var dictation = ChatDictation()
    @State private var error: String?

    private var latestReply: String? {
        model.items.last(where: { $0.kind == "agentMessage" && !$0.text.isEmpty })?.text
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Car Mode", onBack: { dismiss() })
            Spacer(minLength: 12)
            VStack(spacing: 12) {
                if let reply = latestReply {
                    Text(reply)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .padding(.horizontal, 28)
                } else {
                    Text(model.state == .ready ? String(localized: "How can I help you?") : String(localized: "Connect a server to start"))
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(theme.destructive)
                }
            }
            Spacer(minLength: 20)
            VStack(spacing: 16) {
                Button(action: toggleDictation) {
                    ZStack {
                        Circle()
                            .fill(dictation.listening ? theme.accent : theme.surface)
                            .frame(width: 116, height: 116)
                            .overlay { Circle().stroke(theme.hairline, lineWidth: 1) }
                        Image(systemName: "waveform")
                            .font(.system(size: 44, weight: .medium))
                            .foregroundStyle(dictation.listening ? Color.white : theme.textPrimary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dictation.listening ? "Stop Dictation" : "Voice Input")

                if let reply = latestReply {
                    Button { readAloud(reply) } label: {
                        Label("Read Latest Reply", systemImage: "speaker.wave.2.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .modifier(ChatControlSurface(shape: Capsule(), fill: theme.surface))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 24)
                }

                Button {
                    dictation.stop()
                    model.newConversation()
                    dismiss()
                } label: {
                    Text("Start New Conversation")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 24)
        }
        .background(theme.background.ignoresSafeArea())
        .onDisappear { dictation.stop() }
    }

    private func toggleDictation() {
        if dictation.listening {
            dictation.stop()
            return
        }
        guard model.state == .ready else {
            error = String(localized: "Connect a server to start")
            return
        }
        let prefix = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await dictation.start(update: { text in
                model.draft = prefix.isEmpty ? text : "\(prefix) \(text)"
            }, failure: { reason in
                error = reason
            })
        }
    }
}

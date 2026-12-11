import CodexProtocol
import SwiftUI

struct WorkspaceView: View {
    enum Destination: String, Identifiable {
        case servers, projects, models, workspace, extensions, settings
        var id: String { rawValue }
    }

    private enum HistoryFilter: String { case recent, archive, cli }

    @ObservedObject var model: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("lastCodexServer") private var lastServer = ""
    @State private var destination: Destination?
    @State private var sidebarPresented = false
    @State private var search = ""
    @State private var filter = HistoryFilter.recent
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var renaming: ThreadSummary?
    @State private var name = ""
    @State private var attemptedRestore = false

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
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        conversation
                            .accessibilityHidden(sidebarPresented)
                        if sidebarPresented {
                            Color.black.opacity(0.28)
                                .ignoresSafeArea()
                                .onTapGesture { setSidebar(false) }
                                .accessibilityHidden(true)
                                .transition(.opacity)
                            sidebar
                                .frame(width: min(350, max(250, geometry.size.width - 48)))
                                .frame(maxHeight: .infinity)
                                .background {
                                    Color(uiColor: .secondarySystemBackground)
                                        .ignoresSafeArea(edges: [.top, .bottom, .leading])
                                }
                                .shadow(color: .black.opacity(0.16), radius: 18, x: 8)
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("chat.drawer")
                                .simultaneousGesture(DragGesture(minimumDistance: 22).onEnded { drag in
                                    if drag.translation.width < -55, abs(drag.translation.height) < abs(drag.translation.width) {
                                        setSidebar(false)
                                    }
                                })
                                .transition(.move(edge: .leading).combined(with: .opacity))
                        }
                    }
                }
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
        .onChange(of: model.server?.id) { lastServer = $0?.uuidString ?? "" }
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

    private var conversation: some View {
        ConversationView(model: model, openServers: { destination = .servers },
                         openModels: { destination = .models })
            .safeAreaInset(edge: .top, spacing: 0) { conversationHeader }
            .toolbar(.hidden, for: .navigationBar)
    }

    private var conversationHeader: some View {
        HStack(spacing: 12) {
            if horizontal != .regular {
                Button { setSidebar(true) } label: {
                    Image(systemName: "sidebar.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversations")
                .accessibilityIdentifier("chat.history")
                .buttonStyle(.plain)
                .modifier(ChatControlSurface(shape: Circle()))
            } else {
                Button {
                    columns = columns == .detailOnly ? .all : .detailOnly
                } label: {
                    Image(systemName: "sidebar.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversations")
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let title = model.selected?.title {
                    Text(title).font(.headline).lineLimit(1)
                } else {
                    Text("Codex Mobile").font(.headline).lineLimit(1)
                }
                if let context = conversationContext {
                    Text(context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            HStack(spacing: 2) {
                Button { model.newConversation() } label: {
                    Image(systemName: "square.and.pencil").frame(width: 42, height: 44)
                }
                .accessibilityLabel("New Conversation")
                Menu {
                    Button { destination = .models } label: { Label("Choose Model", systemImage: "slider.horizontal.3") }
                    Button { destination = .projects } label: { Label("Projects", systemImage: "folder") }
                    if model.webWorkspaceForTools != nil, model.usesWebGateway {
                        Button { destination = .workspace } label: { Label("Files & Changes", systemImage: "folder.badge.gearshape") }
                    }
                    Button { destination = .servers } label: { Label("Servers", systemImage: "server.rack") }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 42, height: 44)
                }
                .accessibilityLabel("Conversation Menu")
            }
            .padding(.horizontal, 2)
            .buttonStyle(.plain)
            .modifier(ChatControlSurface(shape: Capsule()))
        }
        .padding(.horizontal, 15)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .background(alignment: .top) {
            Rectangle().fill(.thinMaterial).ignoresSafeArea(edges: .top)
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 13)
                    }
                }
        }
    }

    private var conversationContext: String? {
        let project = model.selected?.directory ?? model.workspacePath
        let pieces = [model.server?.name, project.isEmpty ? nil : (project as NSString).lastPathComponent]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return pieces.isEmpty ? nil : pieces.joined(separator: " · ")
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarHeader
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Button {
                        setSidebar(false)
                        model.newConversation()
                    } label: {
                        navigationRow("New Conversation", icon: "square.and.pencil")
                    }
                    .buttonStyle(.plain)
                    route("Projects", "folder", .projects)
                    if model.usesWebGateway, model.webWorkspaceForTools != nil {
                        route("Files & Changes", "folder.badge.gearshape", .workspace)
                    }
                    Divider().padding(.vertical, 10)
                    history
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await refresh() }
            sidebarFooter
        }
        .task(id: HistoryQuery(text: search, archived: archived, root: rootHistory,
                               directory: model.workspacePath, connected: model.state == .ready)) {
            guard model.state == .ready else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            await refresh()
        }
    }

    private var sidebarHeader: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(systemName: "terminal").font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .accessibilityHidden(true)
                Text("Codex Mobile").font(.headline)
                Spacer()
                if horizontal != .regular {
                    Button { setSidebar(false) } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.medium)).frame(width: 44, height: 44)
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
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 42)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.top, 5)
        .padding(.bottom, 13)
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Button { show(.servers) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "server.rack").frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = model.server?.name { Text(name).font(.subheadline.weight(.medium)).lineLimit(1) }
                        else { Text("Servers").font(.subheadline.weight(.medium)) }
                        Text(model.state == .ready ? "Connected" : "Manage Servers")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            Menu {
                Button { show(.models) } label: { Label("Models", systemImage: "slider.horizontal.3") }
                Button { show(.extensions) } label: { Label("MCP & Skills", systemImage: "puzzlepiece.extension") }
                Button { show(.settings) } label: { Label("Settings", systemImage: "gearshape") }
            } label: {
                Image(systemName: "gearshape").frame(width: 44, height: 44)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 8)
        .background(alignment: .top) { Divider() }
    }

    private var history: some View {
        let ordered = model.threads.filter { model.pinned.contains($0.id) } +
            model.threads.filter { !model.pinned.contains($0.id) }
        return VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(historyTitle).font(.subheadline.weight(.semibold))
                Spacer()
                Menu {
                    Button("Recent") { filter = .recent }
                    Button("Archived") { filter = .archive }
                    if model.usesWebGateway { Button("CLI History") { filter = .cli } }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Conversation List")
            }
            .padding(.leading, 10)
            if ordered.isEmpty {
                Text(model.state == .ready ? "No conversations found" : "Connect a server to see conversations")
                    .font(.footnote).foregroundStyle(.secondary).padding(10)
            }
            ForEach(ordered) { thread in threadRow(thread) }
            if model.nextThreadCursor != nil {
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
        }
    }

    private func threadRow(_ thread: ThreadSummary) -> some View {
        Button {
            setSidebar(false)
            Task { await model.open(thread) }
        } label: {
            HStack(spacing: 8) {
                if model.pinned.contains(thread.id) {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Pinned")
                }
                Text(thread.title).font(.subheadline).lineLimit(2)
                Spacer(minLength: 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 42, alignment: .leading)
            .background {
                if model.selected?.id == thread.id {
                    RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .tertiarySystemFill))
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
            if !thread.readOnly {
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
            }
        }
    }

    private func route(_ title: LocalizedStringKey, _ icon: String, _ page: Destination) -> some View {
        Button { show(page) } label: { navigationRow(title, icon: icon) }.buttonStyle(.plain)
    }

    private func navigationRow(_ title: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon).frame(width: 22)
            Text(title).font(.subheadline.weight(.medium))
            Spacer()
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func refresh() async {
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
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { sidebarPresented = visible }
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
        case .settings: SettingsView()
        }
    }

    private struct HistoryQuery: Hashable {
        let text: String
        let archived: Bool
        let root: Bool
        let directory: String
        let connected: Bool
    }
}

struct ChatControlSurface<Outline: Shape>: ViewModifier {
    let shape: Outline
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        if opaque {
            content.background(Color(uiColor: .secondarySystemBackground), in: shape)
        } else if #available(iOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorderFallback() }
        }
    }
}

private extension Shape {
    func strokeBorderFallback() -> some View {
        stroke(Color(uiColor: .separator).opacity(0.48), lineWidth: 0.75).allowsHitTesting(false)
    }
}

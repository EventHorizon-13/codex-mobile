import CodexProtocol
import SwiftUI

struct WorkspaceView: View {
    enum Destination: String, Identifiable {
        case servers, projects, models, workspace, extensions, settings
        var id: String { rawValue }
    }

    @ObservedObject var model: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var horizontal
    @State private var destination: Destination?
    @State private var showSidebar = false
    @State private var search = ""
    @State private var viewHistory = HistoryFilter.recent
    private enum HistoryFilter: String { case recent, archive, cli }
    private var archive: Bool { viewHistory == .archive }
    private var rootHistory: Bool { viewHistory == .cli && model.usesWebGateway }
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var nextDestination: Destination?
    @State private var nextRename: ThreadSummary?
    @State private var renaming: ThreadSummary?
    @State private var name = ""
    @AppStorage("lastCodexServer") private var lastServer = ""
    @State private var attemptedRestore = false

    var body: some View {
        Group {
            if horizontal == .regular {
                NavigationSplitView(columnVisibility: $columns) {
                    sidebar
                        .navigationTitle("Codex Mobile")
                } detail: {
                    conversation
                }
            } else {
                NavigationStack { conversation }
                    .sheet(isPresented: $showSidebar, onDismiss: finishSidebarNavigation) {
                        NavigationStack {
                            sidebar.navigationTitle("Conversations")
                                .toolbar { ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { showSidebar = false }
                                } }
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
            .navigationTitle(model.selected?.title ?? "New Conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if horizontal != .regular {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { showSidebar = true } label: { Image(systemName: "sidebar.left") }
                            .accessibilityLabel("Conversations")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { model.newConversation() } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New Conversation")
                }
            }
    }

    private var sidebar: some View {
        List {
            Section {
                route("Servers", "server.rack", .servers)
                route("Projects", "folder", .projects)
                if model.usesWebGateway { route("Files & Changes", "folder.badge.gearshape", .workspace) }
                route("Models", "slider.horizontal.3", .models)
                route("MCP & Skills", "puzzlepiece.extension", .extensions)
                route("Settings", "gearshape", .settings)
            }
            Section {
                if model.threads.isEmpty {
                    Text(model.state == .ready ? "No conversations found" : "Connect a server to see conversations")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.threads.filter { model.pinned.contains($0.id) } +
                        model.threads.filter { !model.pinned.contains($0.id) }) { thread in
                    Button {
                        showSidebar = false
                        Task { await model.open(thread) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                if model.pinned.contains(thread.id) {
                                    Image(systemName: "pin.fill").font(.caption).accessibilityLabel("Pinned")
                                }
                                Text(thread.title).lineLimit(2)
                            }
                            if !thread.directory.isEmpty {
                                Text(thread.directory).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.head)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("thread.\(thread.id)")
                    .listRowBackground(model.selected?.id == thread.id ? Color.accentColor.opacity(0.12) : nil)
                    .contextMenu {
                        Button {
                            model.togglePin(thread)
                        } label: {
                            Label(model.pinned.contains(thread.id) ? "Unpin" : "Pin", systemImage: "pin")
                        }
                        if !thread.readOnly {
                        Button {
                            name = thread.title
                            if showSidebar {
                                nextRename = thread
                                showSidebar = false
                            } else {
                                renaming = thread
                            }
                        } label: { Label("Rename", systemImage: "pencil") }
                        Button {
                            showSidebar = false
                            Task { await model.changeThread(thread, method: "thread/fork") }
                        } label: { Label("Fork", systemImage: "arrow.branch") }
                        Button {
                            let method = archive ? "thread/unarchive" : "thread/archive"
                            Task { await model.changeThread(thread, method: method) }
                        } label: { Label(archive ? "Restore" : "Archive", systemImage: "archivebox") }
                        }
                    }
                }
                if model.nextThreadCursor != nil {
                    Button("More Conversations") {
                        Task { await model.refreshThreads(query: search, archived: archive, more: true, rootHistory: rootHistory) }
                    }
                }
            } header: {
                Picker("Conversation List", selection: $viewHistory) {
                    Text("Recent").tag(HistoryFilter.recent)
                    Text("Archived").tag(HistoryFilter.archive)
                    if model.usesWebGateway { Text("CLI History").tag(HistoryFilter.cli) }
                }
                .pickerStyle(.segmented)
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $search, prompt: "Search Conversations")
        .refreshable { await model.refreshThreads(query: search, archived: archive, rootHistory: rootHistory) }
        .task(id: Query(text: search, archive: archive, root: rootHistory, directory: model.workspacePath,
                        ready: model.state == .ready)) {
            guard model.state == .ready else { return }
            do { try await Task.sleep(for: .milliseconds(230)) }
            catch { return }
            await model.refreshThreads(query: search, archived: archive, rootHistory: rootHistory)
        }
    }

    private func route(_ title: LocalizedStringKey, _ icon: String, _ page: Destination) -> some View {
        Button {
            if showSidebar {
                nextDestination = page
                showSidebar = false
            } else {
                destination = page
            }
        } label: { Label(title, systemImage: icon) }
    }

    private func finishSidebarNavigation() {
        if let nextDestination {
            destination = nextDestination
            self.nextDestination = nil
        }
        if let nextRename {
            renaming = nextRename
            self.nextRename = nil
        }
    }

    @ViewBuilder
    private func navigate(_ page: Destination) -> some View {
        switch page {
        case .servers: ServerManagementView(model: model)
        case .projects: ProjectView(model: model)
        case .models: ModelsView(model: model)
        case .workspace:
            if let root = model.webWorkspaceForTools { WorkspaceToolsView(model: model, root: root) }
        case .extensions: ExtensionsView(model: model)
        case .settings: SettingsView()
        }
    }

    private struct Query: Hashable {
        let text: String
        let archive: Bool
        let root: Bool
        let directory: String
        let ready: Bool
    }
}

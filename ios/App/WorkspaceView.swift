import AVFoundation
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatBackground) private var chatBackground
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    @AppStorage("lastCodexServer") private var lastServer = ""
    @State private var destination: Destination?
    @State private var sidebarPresented = false
    @GestureState private var drawerTranslation: CGFloat = 0
    @State private var search = ""
    @State private var filter = HistoryFilter.recent
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var renaming: ThreadSummary?
    @State private var name = ""
    @State private var attemptedRestore = false
    @State private var speaker = AVSpeechSynthesizer()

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
        .onChange(of: model.server?.id) { lastServer = $0?.uuidString ?? "" }
        .onChange(of: model.selected?.id) { _ in speaker.stopSpeaking(at: .immediate) }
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
                         openModels: { destination = .models }, readAloud: toggleReadAloud)
            .chatBar(edge: .top) { conversationHeader }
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
                    Image(systemName: "line.3.horizontal").font(.body.weight(.medium)).frame(width: 44, height: 44)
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
                if model.webWorkspaceForTools != nil, model.usesWebGateway {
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
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.conversation-menu")

            Button { model.newConversation() } label: {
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
                        if model.usesWebGateway, model.webWorkspaceForTools != nil {
                            route("Files & Changes", "folder.badge.gearshape", .workspace)
                        }
                    }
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                Text("Conversations").font(.title2.bold())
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
        let ordered = model.threads.filter { model.pinned.contains($0.id) } +
            model.threads.filter { !model.pinned.contains($0.id) }
        return VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(historyTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Recent") { filter = .recent }
                    Button("Archived") { filter = .archive }
                    if model.usesWebGateway { Button("CLI History") { filter = .cli } }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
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
                Text(thread.title).font(.body.weight(model.selected?.id == thread.id ? .medium : .regular))
                    .lineLimit(1)
                if thread.activity == "active" {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                }
                Spacer(minLength: 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 42, alignment: .leading)
            .background {
                if model.selected?.id == thread.id {
                    RoundedRectangle(cornerRadius: 15).fill(Color.primary.opacity(0.07))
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
        withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.32, dampingFraction: 0.9)) { sidebarPresented = visible }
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
        let archived: Bool
        let root: Bool
        let directory: String
        let connected: Bool
    }
}

struct ChatPalette {
    let scheme: ColorScheme
    @MainActor var canvas: Color { scheme == .dark ? Color(white: 0.025) : .white }
    @MainActor var sidebar: Color {
        scheme == .dark ? Color(red: 0.065, green: 0.069, blue: 0.079) : Color(red: 0.97, green: 0.972, blue: 0.977)
    }
    @MainActor var field: Color {
        scheme == .dark ? Color(white: 0.13) : Color(red: 0.971, green: 0.974, blue: 0.982)
    }
    @MainActor var accent: Color { Color.accentColor }
    @MainActor var hairline: Color { Color.primary.opacity(scheme == .dark ? 0.12 : 0.085) }
    @MainActor var selection: Color { accent.opacity(scheme == .dark ? 0.16 : 0.08) }
    @MainActor var userBubble: Color {
        scheme == .dark ? Color(red: 0.039, green: 0.17, blue: 0.25) : Color(red: 0.92, green: 0.95, blue: 0.99)
    }
    @MainActor var userText: Color {
        scheme == .dark ? Color(red: 0.71, green: 0.86, blue: 0.96) : Color(red: 0.11, green: 0.23, blue: 0.4)
    }
}

struct ChatControlSurface<Outline: Shape>: ViewModifier {
    let shape: Outline
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        let palette = ChatPalette(scheme: scheme)
        if opaque {
            content.background(palette.field, in: shape)
        } else if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.stroke(palette.hairline, lineWidth: 0.75).allowsHitTesting(false) }
        }
    }
}

struct ChatGlassGroup<Controls: View>: View {
    let spacing: CGFloat
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing, content: controls)
        } else {
            controls()
        }
    }
}

extension View {
    @MainActor @ViewBuilder
    func chatBar<Bar: View>(edge: VerticalEdge, @ViewBuilder content: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0, content: content)
        }
    }
}

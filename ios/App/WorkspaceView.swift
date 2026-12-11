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
    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    @AppStorage("lastCodexServer") private var lastServer = ""
    @State private var destination: Destination?
    @State private var sidebarPresented = false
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
                                .frame(width: min(330, max(244, geometry.size.width - 54)))
                                .frame(maxHeight: .infinity)
                                .background {
                                    palette.sidebar
                                        .ignoresSafeArea(edges: [.top, .bottom, .leading])
                                }
                                .overlay(alignment: .trailing) {
                                    Rectangle().fill(palette.hairline).frame(width: 1)
                                        .ignoresSafeArea(edges: [.top, .bottom]).allowsHitTesting(false)
                                }
                                .shadow(color: .black.opacity(0.24), radius: 22, x: 10)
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

    private var conversation: some View {
        ConversationView(model: model, openServers: { destination = .servers },
                         openModels: { destination = .models })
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
                    LinearGradient(colors: [palette.canvas, palette.canvas.opacity(0.85), .clear],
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
                    Image(systemName: "sidebar.left").font(.system(size: 17, weight: .medium)).frame(width: 44, height: 44)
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
            VStack(alignment: .leading, spacing: 3) {
                if let title = model.selected?.title {
                    Text(title).font(.system(.subheadline, design: .default).weight(.semibold))
                        .lineLimit(1).truncationMode(.tail)
                } else {
                    Text("Codex Mobile").font(.system(.headline, design: .default).weight(.semibold)).lineLimit(1)
                }
                if let context = conversationContext {
                    Text(context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            HStack(spacing: 2) {
                if let response = model.items.last(where: { $0.kind == "agentMessage" && !$0.text.isEmpty }) {
                    Button { toggleReadAloud(response.text) } label: {
                        Image(systemName: "waveform").font(.system(size: 17, weight: .medium))
                            .frame(width: 42, height: 44)
                    }
                    .accessibilityLabel("Read Latest Response Aloud")
                } else {
                    Button { model.newConversation() } label: {
                        Image(systemName: "square.and.pencil").font(.system(size: 17, weight: .medium))
                            .frame(width: 42, height: 44)
                    }
                    .accessibilityLabel("New Conversation")
                }
                Menu {
                    Button { model.newConversation() } label: { Label("New Conversation", systemImage: "square.and.pencil") }
                    Button { destination = .models } label: { Label("Choose Model", systemImage: "slider.horizontal.3") }
                    Button { destination = .projects } label: { Label("Projects", systemImage: "folder") }
                    if model.webWorkspaceForTools != nil, model.usesWebGateway {
                        Button { destination = .workspace } label: { Label("Files & Changes", systemImage: "folder.badge.gearshape") }
                    }
                    Button { destination = .servers } label: { Label("Servers", systemImage: "server.rack") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 37, height: 44)
                }
                .accessibilityLabel("Conversation Menu")
            }
            .padding(.horizontal, 2)
            .buttonStyle(.plain)
            .modifier(ChatControlSurface(shape: Capsule()))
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
                    Button {
                        setSidebar(false)
                        model.newConversation()
                    } label: {
                        navigationRow("New Conversation", icon: "square.and.pencil")
                    }
                    .buttonStyle(.plain)
                    route("Projects", "folder", .projects)
                    route("MCP & Skills", "puzzlepiece.extension", .extensions)
                    if model.usesWebGateway, model.webWorkspaceForTools != nil {
                        route("Files & Changes", "folder.badge.gearshape", .workspace)
                    }
                    Rectangle().fill(palette.hairline).frame(height: 1)
                        .padding(.horizontal, 9).padding(.vertical, 13)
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
                Image(systemName: "terminal")
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.accent)
                    .frame(width: 31, height: 31)
                    .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text("Codex Mobile").font(.system(.headline, design: .default).weight(.semibold))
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
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 42)
            .background(palette.search, in: RoundedRectangle(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(palette.hairline, lineWidth: 1) }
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
                Text(historyTitle).font(.caption.weight(.semibold))
                    .textCase(.uppercase).foregroundStyle(.secondary)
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
                Text(thread.title).font(.subheadline.weight(model.selected?.id == thread.id ? .semibold : .regular))
                    .lineLimit(2)
                Spacer(minLength: 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 42, alignment: .leading)
            .background {
                if model.selected?.id == thread.id {
                    RoundedRectangle(cornerRadius: 12).fill(palette.selection)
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

struct ChatPalette {
    let scheme: ColorScheme
    @MainActor var canvas: Color { scheme == .dark ? Color(red: 0.013, green: 0.016, blue: 0.021) : Color.white }
    @MainActor var sidebar: Color {
        scheme == .dark ? Color(red: 0.065, green: 0.069, blue: 0.079) : Color(red: 0.97, green: 0.972, blue: 0.977)
    }
    @MainActor var search: Color { scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.94) }
    @MainActor var field: Color {
        scheme == .dark ? Color(red: 0.103, green: 0.107, blue: 0.12) : Color(red: 0.971, green: 0.974, blue: 0.982)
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

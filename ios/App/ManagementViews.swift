import CodexProtocol
import SwiftUI
import UniformTypeIdentifiers

struct ServerManagementView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var editing: ServerProfile?
    @State private var showEditor = false
    @State private var remove: ServerProfile?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.secondary) }
                if model.servers.isEmpty {
                    VStack(spacing: 13) {
                        WorkspaceBadge(symbol: "server.rack")
                        Text("Connect to Codex").font(ChatStyle.heading)
                        Text("Connect with a WSS address and a bearer token, or use an existing HTTPS web gateway.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.vertical, 16).frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                ForEach(model.servers) { profile in
                    Button {
                        model.switchServer(profile)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            WorkspaceBadge(symbol: profile.isWebGateway ? "globe" : "server.rack")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name).fontWeight(.medium).foregroundStyle(.primary)
                                Text(profile.address).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 2)
                            if profile.id == model.server?.id {
                                StatusDot(connected: model.state == .ready)
                                Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.tint)
                            }
                        }
                        .padding(.vertical, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(profile.id == model.server?.id ? .isSelected : [])
                    .swipeActions {
                        Button("Remove", role: .destructive) { remove = profile }
                        Button("Edit") { editing = profile; showEditor = true }.tint(.indigo)
                    }
                    .contextMenu {
                        Button("Edit Server") { editing = profile; showEditor = true }
                        Button("Remove Server", role: .destructive) { remove = profile }
                    }
                }
                Section {
                    Button {
                        editing = nil
                        showEditor = true
                    } label: { Label("Add Server", systemImage: "plus.circle.fill").frame(minHeight: 44) }
                }
                if let profile = model.server {
                    Button("Disconnect from \(profile.name)") { model.switchServer(nil) }
                }
            }
            .navigationTitle("Servers")
            .doneToolbar()
            .sheet(isPresented: $showEditor) {
                ServerEditor(editing: editing) { name, address, token in
                    let profile = try model.saveServer(name: name, address: address, token: token, editing: editing)
                    if model.server == nil { model.switchServer(profile) }
                }
            }
            .alert("Remove Server?", isPresented: Binding(
                get: { remove != nil }, set: { if !$0 { remove = nil } }
            )) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    guard let remove else { return }
                    do { try model.removeServer(remove) }
                    catch { self.error = error.localizedDescription }
                }
            } message: {
                Text("This removes the connection and its token from this device.")
            }
        }
    }
}

private struct ServerEditor: View {
    let editing: ServerProfile?
    let onSave: (String, String, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("wss://codex.example.com", text: $address)
                        .accessibilityIdentifier("server.address")
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(address.trimmingCharacters(in: .whitespaces).hasPrefix("https://")
                                ? "Web enrollment token" : "Bearer token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server.token")
                } header: {
                    Text("Connection")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Connect with a WSS address and a bearer token, or use an existing HTTPS web gateway.")
                        if editing != nil {
                            Text("Changing the address or credential creates a separate connection. Leave the token empty to keep it.")
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(editing == nil ? "Add Server" : "Edit Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try onSave(name, address, token); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }.disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               (editing?.address != address && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            .onAppear {
                name = editing?.name ?? ""
                address = editing?.address ?? ""
            }
        }
    }
}

struct ProjectView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var path = ""
    @AppStorage("projectPaths") private var storedPaths = "{}"
    @Environment(\.dismiss) private var dismiss

    private var saved: [String] { paths[serverID] ?? [] }
    private var serverID: String { model.server?.id.uuidString ?? "" }
    private var paths: [String: [String]] {
        (try? JSONDecoder().decode([String: [String]].self, from: Data(storedPaths.utf8))) ?? [:]
    }

    var body: some View {
        NavigationStack {
            Form {
                if serverID.isEmpty {
                    Text("Connect a server to select a project.").foregroundStyle(.secondary)
                } else {
                    Section("Working Directory for New Conversations") {
                        if !model.gatewayWorkspaces.isEmpty {
                            ForEach(model.gatewayWorkspaces, id: \.self) { directory in
                                directoryRow(directory)
                            }
                        }
                        TextField("/path/to/project", text: $path)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Use Directory") {
                            let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
                            let updated = ([value] + saved.filter { $0 != value }).prefix(30)
                            update(Array(updated))
                            model.workspacePath = value
                            dismiss()
                        }
                        .disabled(!path.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"))
                        Button("Use Server Default") { model.workspacePath = ""; dismiss() }
                    }
                    if !saved.isEmpty {
                        Section("Saved Directories") {
                            ForEach(saved, id: \.self) { directory in
                                directoryRow(directory)
                            }
                            .onDelete { offsets in
                                update(saved.enumerated().filter { !offsets.contains($0.offset) }.map { $0.element })
                            }
                        }
                    }
                }
            }
            .navigationTitle("Projects")
            .doneToolbar()
            .onAppear { path = model.workspacePath }
        }
    }

    private func directoryRow(_ directory: String) -> some View {
        Button { model.workspacePath = directory; dismiss() } label: {
            HStack(spacing: 12) {
                WorkspaceBadge(symbol: "folder")
                VStack(alignment: .leading, spacing: 4) {
                    Text((directory as NSString).lastPathComponent).font(.body.weight(.medium)).lineLimit(1)
                    Text(directory).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if directory == model.workspacePath {
                    Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(directory == model.workspacePath ? .isSelected : [])
    }

    private func update(_ values: [String]) {
        var current = paths
        current[serverID] = values
        if let data = try? JSONEncoder().encode(current) { storedPaths = String(decoding: data, as: UTF8.self) }
    }
}

struct ModelsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var models: [JSONValue] = []
    @State private var cursor: String?
    @State private var message: String?
    @State private var loading = false
    @State private var query = ""
    @State private var includeHidden = false

    private var palette: ChatPalette { ChatPalette(scheme: scheme) }
    private var selected: JSONValue? {
        models.first { $0["model"].string == model.preferredModel } ?? model.selectedCatalogModel
    }
    private var levels: [String] {
        selected?["supportedReasoningEfforts"].array.compactMap { $0["reasoningEffort"].string } ?? []
    }
    private var modelIDs: [String] {
        models.compactMap { entry in
            guard let id = entry["model"].string else { return nil }
            let title = entry["displayName"].string ?? id
            return query.isEmpty || id.localizedCaseInsensitiveContains(query) ||
                title.localizedCaseInsensitiveContains(query) || (providerLabel(entry) ?? "").localizedCaseInsensitiveContains(query) ? id : nil
        }.uniqued()
    }

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            search
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    }
                    if model.running {
                        Label("Choose a model after this turn finishes.", systemImage: "clock")
                            .font(.footnote).foregroundStyle(.secondary).padding(12)
                    }
                    if !query.isEmpty && modelIDs.isEmpty && !loading {
                        Label("No matching models", systemImage: "magnifyingglass")
                            .font(.callout).foregroundStyle(.secondary).padding(20)
                    }
                    if query.isEmpty {
                        modelButton("Server Default", value: nil, subtitle: nil)
                        Toggle("Include hidden models", isOn: $includeHidden)
                            .font(.subheadline)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .disabled(loading)
                            .onChange(of: includeHidden) { _ in Task { await load() } }
                    }
                    ForEach(providerGroups, id: \.name) { group in
                        Text(group.name)
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 6)
                        ForEach(group.models, id: \.id) { row in
                            modelButton(row.title, value: row.id, subtitle: row.title == row.id ? nil : row.id)
                        }
                    }
                    if cursor != nil {
                        Button("More Models") { Task { await load(more: true) } }
                            .disabled(loading).font(.subheadline).padding(13)
                    }
                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(models.count) models returned").font(.caption.weight(.medium))
                            Text("The catalog belongs to the connected server. Missing OpenAI models may require a different configured provider or server. Hidden models may not be usable.")
                                .font(.caption)
                            if let server = model.server { Text(server.name).font(.caption) }
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                    }
                }
                .padding(.horizontal, 17)
                .padding(.bottom, 9)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
            if !levels.isEmpty { effortPicker.disabled(model.running) }
        }
        .background(palette.canvas.ignoresSafeArea())
        .task { await load() }
        .presentationBackgroundForModels(palette.canvas)
    }

    private struct ModelChoice: Identifiable {
        let id: String
        let title: String
    }

    private struct ProviderGroup {
        let name: String
        var models: [ModelChoice]
    }

    private var providerGroups: [ProviderGroup] {
        var groups: [ProviderGroup] = []
        let visible = Set(modelIDs)
        var seen = Set<String>()
        for entry in models {
            guard let id = entry["model"].string, visible.contains(id), seen.insert(id).inserted else { continue }
            let provider = providerLabel(entry) ?? model.server?.name ?? String(localized: "Models")
            let name = entry["displayName"].string ?? id
            let choice = ModelChoice(id: id, title: name.components(separatedBy: " · ").last ?? name)
            if let index = groups.firstIndex(where: { $0.name == provider }) {
                groups[index].models.append(choice)
            } else { groups.append(ProviderGroup(name: provider, models: [choice])) }
        }
        return groups
    }

    private func providerLabel(_ entry: JSONValue) -> String? {
        if let provider = entry["provider"].string ?? entry["modelProvider"].string, !provider.isEmpty {
            return provider
        }
        if let name = entry["displayName"].string {
            let parts = name.components(separatedBy: " · ")
            if parts.count > 1 { return parts.first }
        }
        if let id = entry["model"].string, let colon = id.firstIndex(of: ":"), colon != id.startIndex {
            return String(id[..<colon])
        }
        return nil
    }

    private var sheetHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Models").font(.system(.title2, design: .default).weight(.semibold)).tracking(-0.45)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.plain).font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal, 20).padding(.top, 9)
    }

    private var search: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(.secondary)
            TextField("Search Models", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 15).frame(minHeight: 44)
        .modifier(ChatControlSurface(shape: Capsule()))
        .padding(.horizontal, 19).padding(.vertical, 8)
    }

    private func modelButton(_ name: String, value: String?, subtitle: String?) -> some View {
        let checked = model.preferredModel == value
        return Button {
            model.chooseModel(value)
        } label: {
            HStack(spacing: 11) {
                VStack(alignment: .leading, spacing: 3) {
                    if value == nil { Text("Server Default").font(.body.weight(.medium)) }
                    else { Text(name).font(.body.weight(checked ? .semibold : .regular)) }
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if checked {
                    Image(systemName: "checkmark.circle.fill").font(.headline).foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(minHeight: 52)
            .background(checked ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.running || model.state != .ready)
        .accessibilityLabel(value == nil ? Text("Server Default") : Text(name))
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private var effortPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reasoning Effort").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    effortButton(nil)
                    ForEach(levels, id: \.self) { effortButton($0) }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.canvas)
        .overlay(alignment: .top) { Rectangle().fill(palette.hairline).frame(height: 1) }
    }

    private func effortButton(_ value: String?) -> some View {
        let active = model.reasoningEffort == value
        return Button {
            model.chooseModel(model.preferredModel, effort: value)
        } label: {
            Text(value.map { LocalizedStringKey($0.capitalized) } ?? LocalizedStringKey("Default"))
                .font(.subheadline.weight(active ? .semibold : .regular))
                .padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundStyle(active ? palette.canvas : Color.primary)
                .background(active ? Color.primary : palette.field, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func load(more: Bool = false) async {
        guard !loading else { return }
        if !more { models = includeHidden ? model.availableModels : model.availableModels.filter { $0["hidden"].boolean != true }; cursor = nil }
        let serverID = model.server?.id
        loading = true
        defer { loading = false }
        do {
            var params: [String: JSONValue] = ["limit": .number(50), "includeHidden": .bool(includeHidden)]
            let cwd = model.selected?.directory ?? model.workspacePath
            if model.usesWebGateway && !cwd.isEmpty { params["cwd"] = .string(cwd) }
            if more, let cursor { params["cursor"] = .string(cursor) }
            let result = try await model.rpc("model/list", params)
            guard model.server?.id == serverID, !Task.isCancelled else { return }
            let entries = result["data"].array
            let previousCursor = cursor
            models = (more ? models : []) + entries
            model.mergeModelCatalog(entries, serverID: serverID)
            let next = result["nextCursor"].string
            cursor = next == previousCursor ? nil : next
            message = more && next != nil && next == previousCursor ? "The server did not advance the model catalog. Update the gateway to enable pagination." : nil
        } catch { message = error.localizedDescription }
    }
}

private extension View {
    @ViewBuilder
    func presentationBackgroundForModels(_ color: Color) -> some View {
        if #available(iOS 16.4, *) { presentationBackground(color) }
        else { self }
    }
}

struct ExtensionsView: View {
    @ObservedObject var model: WorkspaceModel
    @State private var skills: [JSONValue] = []
    @State private var mcp: [JSONValue] = []
    @State private var skillError: String?
    @State private var mcpError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Skills") {
                    if let skillError { Text(skillError).foregroundStyle(.secondary) }
                    ForEach(Array(skills.enumerated()), id: \.offset) { row in
                        if let name = row.element["name"].string, let path = row.element["path"].string {
                            Button {
                                model.skillMention = .object(["type": .string("skill"), "name": .string(name),
                                                              "path": .string(path)])
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    WorkspaceBadge(symbol: "sparkles")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(name).font(.body.weight(.medium))
                                        if let description = row.element["description"].string {
                                            Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "plus").foregroundStyle(.tint)
                                }
                                .padding(.vertical, 6).contentShape(Rectangle())
                            }
                        }
                    }
                }
                Section("MCP Servers") {
                    if let mcpError { Text(mcpError).foregroundStyle(.secondary) }
                    ForEach(Array(mcp.enumerated()), id: \.offset) { row in
                        if let name = row.element["name"].string {
                            DisclosureGroup(name) {
                                if let status = row.element["authStatus"].string {
                                    LabeledContent("Authentication", value: status)
                                }
                                if case .object(let tools) = row.element["tools"] {
                                    ForEach(tools.keys.sorted(), id: \.self) { tool in
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(tool)
                                            if let description = tools[tool]?["description"].string {
                                                Text(description).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("MCP & Skills")
            .doneToolbar()
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        let directory = model.selected?.directory ?? model.workspacePath
        let params: [String: JSONValue] = directory.isEmpty ? [:] : ["cwds": .array([.string(directory)])]
        do {
            let result = try await model.rpc("skills/list", params)
            skills = result["data"].array.flatMap { $0["skills"].array }.filter { $0["enabled"].boolean != false }
            skillError = skills.isEmpty ? String(localized: "No enabled skills were returned.") : nil
        } catch { skillError = error.localizedDescription }
        do {
            let result = try await model.rpc("mcpServerStatus/list", ["limit": .number(50)])
            mcp = result["data"].array
            mcpError = mcp.isEmpty ? String(localized: "No MCP servers were returned.") : nil
        } catch { mcpError = error.localizedDescription }
    }
}

struct SettingsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.colorScheme) private var scheme
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "blue"
    @AppStorage("chatBackground") private var chatBackground = ""
    @AppStorage("compact") private var compact = false
    @AppStorage("appLock") private var appLock = false
    @State private var importingTheme = false
    @State private var exportingTheme = false
    @State private var themeError: String?
    @State private var clearing = false

    private var allowsManagement: Bool {
        model.state == .ready && !model.usesWebGateway &&
            ["settings", "devices", "chatAdapter"].contains { model.mobileCapabilities[$0]?.boolean == true }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    themePreview
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
                Section("Appearance") {
                    Menu {
                        themeChoice("System", value: "system")
                        themeChoice("Light", value: "light")
                        themeChoice("Dark", value: "dark")
                        themeChoice("Pure Black", value: "black")
                    } label: {
                        HStack {
                            Label("Theme", systemImage: "circle.lefthalf.filled")
                            Spacer()
                            Text(themeLabel).foregroundStyle(.secondary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("settings.theme")
                    Picker("Accent", selection: $accent) {
                        Text("Blue").tag("blue")
                        Text("Purple").tag("purple")
                        Text("Teal").tag("teal")
                        if ChatTheme.color(accent) != nil { Text("Custom").tag(accent) }
                    }
                    ColorPicker("Custom Accent", selection: Binding(
                        get: { ChatTheme.color(accent) ?? (accent == "purple" ? .purple : accent == "teal" ? .teal : .blue) },
                        set: { accent = ChatTheme.hex($0) }
                    ), supportsOpacity: false)
                    ColorPicker("Conversation Background", selection: Binding(
                        get: { ChatTheme.color(chatBackground) ?? ChatPalette(scheme: scheme).canvas },
                        set: { chatBackground = ChatTheme.hex($0) }
                    ), supportsOpacity: false)
                    .disabled(theme == "black")
                    Toggle("Compact Conversations", isOn: $compact)
                    DisclosureGroup("Theme Files") {
                        Button { importingTheme = true } label: { Label("Import Theme", systemImage: "square.and.arrow.down") }
                        Button { exportingTheme = true } label: { Label("Export Theme", systemImage: "square.and.arrow.up") }
                        Button("Reset Appearance") { applyTheme(ChatTheme()) }
                    }
                }
                Section {
                    NavigationLink {
                        BridgeSettingsView(model: model)
                    } label: {
                        Label("Server Management", systemImage: "server.rack")
                    }
                    .disabled(!allowsManagement)
                } footer: {
                    if !allowsManagement { Text("Connect to a compatible Bridge to manage providers and devices.") }
                }
                Section("Privacy") {
                    Toggle(isOn: $appLock) { Label("Require Device Authentication", systemImage: "lock") }
                }
                Section {
                    Stepper(value: $model.cacheLimitMB, in: 32...2048, step: 32) {
                        LabeledContent("Cache Limit", value: "\(model.cacheLimitMB) MB")
                    }
                    .accessibilityIdentifier("settings.cache")
                    Button("Clear Local Cache", role: .destructive) { clearing = true }.disabled(model.server == nil)
                } footer: {
                    Text("Only the current connection’s local cache is cleared. Drafts, queued messages and server history are kept.")
                }
                Section {
                    NavigationLink { AboutView(model: model) } label: { Label("About", systemImage: "info.circle") }
                }
            }
            .navigationTitle("Settings")
            .doneToolbar()
            .confirmationDialog("Clear Local Cache?", isPresented: $clearing, titleVisibility: .visible) {
                Button("Clear Local Cache", role: .destructive) { model.clearCache() }
                Button("Cancel", role: .cancel) {}
            }
            .fileImporter(isPresented: $importingTheme, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let opened = url.startAccessingSecurityScopedResource()
                    defer { if opened { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    applyTheme(try ChatTheme.decode(file.read(upToCount: 16_385) ?? Data()))
                } catch { themeError = error.localizedDescription }
            }
            .fileExporter(isPresented: $exportingTheme,
                          document: ChatTheme(appearance: theme, accent: accent, background: chatBackground, compact: compact),
                          contentType: .json, defaultFilename: "Codex-Mobile-Theme.json") { result in
                if case .failure(let error) = result { themeError = error.localizedDescription }
            }
            .alert("Theme Error", isPresented: Binding(
                get: { themeError != nil }, set: { if !$0 { themeError = nil } }
            )) {
                Button("OK", role: .cancel) { themeError = nil }
            } message: { Text(themeError ?? "") }
        }
    }

    private var themePreview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                TerminalMark(size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Codex Mobile").font(ChatStyle.heading)
                    Text(themeLabel).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up").font(.body.bold()).foregroundStyle(.white)
                    .frame(width: 33, height: 33).background(ChatTheme.tint(accent), in: Circle())
                    .accessibilityHidden(true)
            }
            HStack(spacing: 9) {
                preset("System", theme: ChatTheme())
                preset("Paper", theme: ChatTheme(appearance: "light", accent: "856336", background: "faf6ee"))
                preset("Dusk", theme: ChatTheme(appearance: "dark", accent: "b2a2ff", background: "181725"))
                preset("Pure Black", theme: ChatTheme(appearance: "black", accent: "teal"))
            }
            .accessibilityIdentifier("theme.presets")
        }
        .padding(16)
        .environment(\.colorScheme, theme == "black" ? .dark : ChatTheme.contrastingScheme(for: ChatTheme.color(chatBackground)) ?? scheme)
        .background(theme == "black" ? Color.black : ChatTheme.color(chatBackground) ?? ChatPalette(scheme: scheme).canvas,
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func preset(_ name: LocalizedStringKey, theme value: ChatTheme) -> some View {
        let selected = theme == value.appearance && accent == value.accent && chatBackground == value.background
        return Button {
            let density = compact
            applyTheme(value)
            compact = density
        } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(value.appearance == "black" ? Color.black : ChatTheme.color(value.background) ?? Color(uiColor: .secondarySystemBackground))
                    .frame(height: 38)
                    .overlay {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle.fill")
                            .font(.headline).foregroundStyle(ChatTheme.tint(value.accent))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 12).stroke(selected ? ChatTheme.tint(value.accent) : Color.secondary.opacity(0.3), lineWidth: selected ? 2 : 0.5)
                    }
                Text(name).font(.caption2.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func applyTheme(_ value: ChatTheme) {
        theme = value.appearance
        accent = value.accent
        chatBackground = value.background
        compact = value.compact
    }
    private var themeLabel: LocalizedStringKey {
        switch theme {
        case "dark": "Dark"
        case "light": "Light"
        case "black": "Pure Black"
        default: "System"
        }
    }

    private func themeChoice(_ title: LocalizedStringKey, value: String) -> some View {
        Button {
            theme = value
        } label: {
            if theme == value { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
        .accessibilityIdentifier("theme.\(value)")
    }
}

private struct DoneToolbar: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

private extension View {
    func doneToolbar() -> some View { modifier(DoneToolbar()) }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}


private struct AboutView: View {
    @ObservedObject var model: WorkspaceModel
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    TerminalMark(size: 76)
                    Text("Codex Mobile").font(.title2.weight(.semibold))
                    Text("Your Codex. Anywhere.").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 18)
            }
            Section("Application") {
                LabeledContent("Version", value: version)
                LabeledContent("Build", value: build)
                LabeledContent("Minimum iOS", value: "16.0")
            }
            Section("Connection") {
                LabeledContent("Servers", value: model.server?.name ?? "—")
                LabeledContent("Connection Type", value: model.server == nil ? "—" : model.usesWebGateway ? "Web Gateway" : "App Server")
                LabeledContent("Catalog Models", value: String(model.availableModels.count))
            }
            Section {
                Link("GitHub Repository", destination: URL(string: "https://github.com/EventHorizon-13/codex-mobile")!)
                Text("Codex Mobile is an independent Codex client.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

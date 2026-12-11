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
                ForEach(model.servers) { profile in
                    Button {
                        model.switchServer(profile)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name).fontWeight(.medium)
                                Text(profile.address).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if profile.id == model.server?.id { Image(systemName: "checkmark") }
                        }
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { remove = profile }
                        Button("Edit") { editing = profile; showEditor = true }.tint(.indigo)
                    }
                    .contextMenu {
                        Button("Edit Server") { editing = profile; showEditor = true }
                        Button("Remove Server", role: .destructive) { remove = profile }
                    }
                }
                Button {
                    editing = nil
                    showEditor = true
                } label: { Label("Add Server", systemImage: "plus") }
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
                    TextField("https://codex.example.com", text: $address)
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
                    Text("Use your Codex-Mobile-Web HTTPS address and its enrollment token to open existing conversations.")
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
                    }.disabled(address.isEmpty)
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
                                Button(directory) { model.workspacePath = directory; dismiss() }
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
                                Button(directory) { model.workspacePath = directory; dismiss() }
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
                    if query.isEmpty {
                        modelButton("Server Default", value: nil, subtitle: nil)
                        Toggle("Include hidden models", isOn: $includeHidden)
                            .font(.subheadline)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .disabled(loading)
                            .onChange(of: includeHidden) { _ in Task { await load() } }
                    }
                    ForEach(modelIDs, id: \.self) { id in
                        let row = models.first { $0["model"].string == id }
                        let name = row?["displayName"].string ?? id
                        let parts = name.components(separatedBy: " · ")
                        modelButton(parts.last ?? name, value: id, subtitle: row.flatMap(providerLabel) ?? (parts.count > 1 ? parts.first : nil))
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
            if !levels.isEmpty { effortPicker }
        }
        .background(palette.canvas.ignoresSafeArea())
        .task { await load() }
        .presentationBackgroundForModels(palette.canvas)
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
            TextField("Search Models", text: $query).textInputAutocapitalization(.never)
        }
        .padding(.horizontal, 13).frame(minHeight: 41)
        .background(palette.field, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(palette.hairline, lineWidth: 1) }
        .padding(.horizontal, 19).padding(.vertical, 8)
    }

    private func modelButton(_ name: String, value: String?, subtitle: String?) -> some View {
        let checked = model.preferredModel == value
        return Button {
            model.chooseModel(value)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: value == nil ? "gearshape" : "cpu")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(checked ? palette.accent : .secondary)
                    .frame(width: 32, height: 32)
                    .background(checked ? palette.selection : palette.field, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if value == nil { Text("Server Default").font(.subheadline.weight(.semibold)) }
                    else { Text(name).font(.subheadline.weight(.semibold)) }
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if checked {
                    Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(checked ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                .font(.caption.weight(active ? .semibold : .medium))
                .padding(.horizontal, 13).frame(minHeight: 38)
                .background(active ? palette.selection : palette.field, in: Capsule())
                .overlay { Capsule().strokeBorder(active ? palette.accent.opacity(0.34) : palette.hairline, lineWidth: 1) }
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
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(name)
                                    if let description = row.element["description"].string {
                                        Text(description).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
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
            skillError = skills.isEmpty ? "No enabled skills were returned." : nil
        } catch { skillError = error.localizedDescription }
        do {
            let result = try await model.rpc("mcpServerStatus/list", ["limit": .number(50)])
            mcp = result["data"].array
            mcpError = mcp.isEmpty ? "No MCP servers were returned." : nil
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

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Menu {
                        themeChoice("System", value: "system")
                        themeChoice("Light", value: "light")
                        themeChoice("Dark", value: "dark")
                        themeChoice("Pure Black", value: "black")
                    } label: {
                        HStack {
                            Text("Theme")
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
                    Button("Import Theme") { importingTheme = true }
                    Button("Export Theme") { exportingTheme = true }
                    Button("Reset Appearance") { applyTheme(ChatTheme()) }
                }
                Section("Privacy") { Toggle("Require Device Authentication", isOn: $appLock) }
                Section {
                    NavigationLink { AboutView(model: model) } label: { Label("About", systemImage: "info.circle") }
                }
            }
            .navigationTitle("Settings")
            .doneToolbar()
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
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .frame(width: 68, height: 68)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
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

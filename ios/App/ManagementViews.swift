import CodexProtocol
import SwiftUI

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
    @State private var models: [JSONValue] = []
    @State private var cursor: String?
    @State private var message: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if let message { Text(message).foregroundStyle(.secondary) }
                Section("Model for Upcoming Turns") {
                    modelButton("Server Default", value: nil)
                    ForEach(models.compactMap { entry in entry["model"].string }.uniqued(), id: \.self) { id in
                        let entry = models.first { $0["model"].string == id }
                        modelButton(entry?["displayName"].string ?? id, value: id)
                    }
                    if cursor != nil { Button("More Models") { Task { await load(more: true) } }.disabled(loading) }
                }
                if let selected = models.first(where: { $0["model"].string == model.preferredModel }) {
                    let levels = selected["supportedReasoningEfforts"].array.compactMap { $0["reasoningEffort"].string }
                    if !levels.isEmpty {
                        Picker("Reasoning Effort", selection: Binding(
                            get: { model.reasoningEffort },
                            set: { model.chooseModel(model.preferredModel, effort: $0) }
                        )) {
                            Text("Server Default").tag(Optional<String>.none)
                            ForEach(levels, id: \.self) { level in
                                Text(level.capitalized).tag(Optional(level))
                            }
                        }
                    }
                }
            }
            .navigationTitle("Models")
            .doneToolbar()
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func modelButton(_ name: String, value: String?) -> some View {
        Button {
            model.chooseModel(value)
        } label: {
            HStack {
                Text(name)
                Spacer()
                if model.preferredModel == value { Image(systemName: "checkmark") }
            }
        }
    }

    private func load(more: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            var params: [String: JSONValue] = ["limit": .number(50)]
            let cwd = model.selected?.directory ?? model.workspacePath
            if !cwd.isEmpty { params["cwd"] = .string(cwd) }
            if more, let cursor { params["cursor"] = .string(cursor) }
            let result = try await model.rpc("model/list", params)
            models = (more ? models : []) + result["data"].array
            cursor = result["nextCursor"].string
            message = nil
        } catch { message = error.localizedDescription }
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
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "blue"
    @AppStorage("compact") private var compact = false
    @AppStorage("appLock") private var appLock = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $theme) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                        Text("Pure Black").tag("black")
                    }
                    Picker("Accent", selection: $accent) {
                        Text("Blue").tag("blue")
                        Text("Purple").tag("purple")
                        Text("Teal").tag("teal")
                    }
                    Toggle("Compact Conversations", isOn: $compact)
                }
                Section("Privacy") { Toggle("Require Device Authentication", isOn: $appLock) }
                Section("About") { Text("Codex Mobile is an independent Codex client.") }
            }
            .navigationTitle("Settings")
            .doneToolbar()
        }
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

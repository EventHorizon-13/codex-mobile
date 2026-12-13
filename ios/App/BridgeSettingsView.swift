import CodexProtocol
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum BridgePage: String, Identifiable {
    case providers = "Providers & Models"
    case configuration = "Host Configuration"
    case instructions = "Global Instructions"
    case workspace = "Workspace Configuration"
    case projectInstructions = "Workspace Instructions"
    case mcp = "MCP Servers"
    case skills = "Managed Skills"
    case devices = "Authorized Devices"

    var id: String { rawValue }
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    var symbol: String {
        switch self {
        case .providers: "square.stack.3d.up"
        case .configuration, .workspace: "slider.horizontal.3"
        case .instructions, .projectInstructions: "doc.text"
        case .mcp: "puzzlepiece.extension"
        case .skills: "sparkles"
        case .devices: "desktopcomputer"
        }
    }
    var project: Bool { self == .workspace || self == .projectInstructions }
    var toml: Bool { self != .instructions && self != .projectInstructions }
    var params: [String: JSONValue] {
        ["scope": .string(project ? "project" : "global"),
         "file": .string(toml ? "config.toml" : "AGENTS.md")]
    }
}

struct BridgeSettingsView: View {
    @ObservedObject var model: WorkspaceModel

    private func supported(_ key: String) -> Bool {
        model.mobileCapabilities[key]?.boolean == true
    }

    var body: some View {
        List {
            if let host = model.server, model.state == .ready, !model.usesWebGateway {
                Section {
                    HStack(spacing: 14) {
                        TerminalMark(size: 48)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(host.name).font(.headline)
                            HStack {
                                StatusDot(connected: true)
                                Text(LocalizedStringKey(supported("settings") && !supported("settingsWrite")
                                     ? "Read-only access" : "Manage this host"))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.vertical, 6)
                }
                if supported("chatAdapter") {
                    Section {
                        ForEach(model.mobileCapabilities["chatModels"]?.array.compactMap(\.string) ?? [], id: \.self) { id in
                            Text(verbatim: id).font(.system(.body, design: .monospaced))
                        }
                    } header: {
                        Text("Chat Completions")
                    } footer: {
                        Text("This host uses the Chat Completions adapter. Its model list overrides provider defaults.")
                    }
                }
                if supported("settings") {
                    Section {
                        link(.providers, host)
                        link(.configuration, host)
                        link(.instructions, host)
                    } header: {
                        Text("Global")
                    } footer: {
                        Text("Changes apply to new sessions after Codex reloads its configuration.")
                    }
                    if supported("workspace") {
                        Section("Project") {
                            link(.workspace, host)
                            link(.projectInstructions, host)
                        }
                    }
                    Section("Extensions") {
                        link(.mcp, host)
                        link(.skills, host)
                    }
                }
                if supported("devices") {
                    Section { link(.devices, host) }
                }
            } else {
                Text("The host is no longer connected.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Bridge Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func link(_ page: BridgePage, _ host: ServerProfile) -> some View {
        NavigationLink {
            BridgeDetail(model: model, host: host.id, page: page)
                .id(host.id.uuidString + page.id)
        } label: {
            HStack(spacing: 12) {
                WorkspaceBadge(symbol: page.symbol)
                Text(page.title)
            }.padding(.vertical, 2)
        }
    }
}

private struct BridgeText: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= 131_072,
              let value = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        text = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct BridgePrompt {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let action: LocalizedStringKey
    let destructive: Bool
    let method: String
    let params: [String: JSONValue]
}

private struct BridgeDetail: View {
    @ObservedObject var model: WorkspaceModel
    let host: UUID
    let page: BridgePage

    @State private var snapshot: JSONValue = .null
    @State private var busy = false
    @State private var error: LocalizedStringKey?
    @State private var note: LocalizedStringKey?
    @State private var prompt: BridgePrompt?
    @State private var content = ""
    @State private var name = ""
    @State private var token: String?
    @State private var importing = false
    @State private var exporting = false
    @State private var provider: ProviderDraft?
    @State private var pendingProvider: [String: JSONValue]?
    @State private var defaultProvider = "openai"
    @State private var modelID = ""
    @State private var effort = ""
    @State private var window = ""
    @State private var probedModels: [String: [String]] = [:]
    @State private var liveMCP: [JSONValue] = []
    @State private var showReload = false

    private var connected: Bool { model.server?.id == host && model.state == .ready && !model.usesWebGateway }
    private var writable: Bool { model.mobileCapabilities["settingsWrite"]?.boolean == true }
    private var isAdapter: Bool { model.mobileCapabilities["chatAdapter"]?.boolean == true }
    private var hasChanges: Bool { content != (snapshot["content"].string ?? "") || !name.isEmpty }
    private var overLimit: Bool { content.utf8.count > 131_072 }

    var body: some View {
        List {
            if !connected {
                Text("The host is no longer connected.")
            } else {
                if let error {
                    Label { Text(error) } icon: { Image(systemName: "exclamationmark.circle") }
                        .foregroundStyle(.red)
                } else if let note {
                    Text(note).foregroundStyle(.secondary)
                }
                if snapshot != .null {
                    switch page {
                    case .devices: devices
                    case .skills: skills
                    case .mcp: mcp
                    case .providers: providers
                    default: editor
                    }
                }
                if busy { HStack { Spacer(); ProgressView(); Spacer() } }
            }
        }
        .disabled(busy)
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: connected) {
            if connected && snapshot == .null { await load() }
            if !connected { token = nil; pendingProvider = nil; provider = nil; prompt = nil }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if hasChanges || page == .providers { showReload = true }
                    else { Task { await load() } }
                } label: {
                    Label("Reload from Host", systemImage: "arrow.clockwise")
                }.disabled(!connected || busy)
            }
        }
        .alert("Discard changes?", isPresented: $showReload) {
            Button("Discard", role: .destructive) { Task { await load() } }
            Button("Cancel", role: .cancel) {}
        }
        .alert(prompt?.title ?? "Apply these changes?", isPresented: Binding(
            get: { prompt != nil }, set: { if !$0 { prompt = nil } }
        ), presenting: prompt) { request in
            Button(request.action, role: request.destructive ? .destructive : nil) {
                Task { await submit(request) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in Text(request.message) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let bytes = try file.read(upToCount: 131_073) ?? Data()
                guard bytes.count <= 131_072, let text = String(data: bytes, encoding: .utf8),
                      !text.utf8.contains(0) else { throw CocoaError(.fileReadCorruptFile) }
                content = text
                note = nil
                error = nil
            } catch {
                self.error = "The file must be UTF-8 text under 128 KB."
            }
        }
        .fileExporter(isPresented: $exporting, document: BridgeText(snapshot["content"].string ?? ""),
                      contentType: .plainText, defaultFilename: "config.toml") { result in
            if case .failure = result { error = "The file must be UTF-8 text under 128 KB." }
        }
        .sheet(item: $provider, onDismiss: {
            if let params = pendingProvider, connected { confirmConfig(params) }
            pendingProvider = nil
        }) { draft in
            ProviderEditor(draft: draft, targets: targets) { params in
                pendingProvider = params
                provider = nil
            }
        }
        .sheet(isPresented: Binding(get: { token != nil }, set: { if !$0 { token = nil } })) {
            if let token { DeviceTokenView(token: token) }
        }
    }

    private var textInput: some View {
        TextEditor(text: $content)
            .font(.system(.callout, design: .monospaced))
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .frame(minHeight: 235)
            .disabled(!writable)
            .onChange(of: content) { new in
                if new != snapshot["content"].string { note = nil }
            }
            .accessibilityLabel(page.title)
    }

    @ViewBuilder private var editor: some View {
        if !page.toml && snapshot["redacted"].boolean == true {
            Text("This file contains sensitive information. Edit it on the host.")
        } else {
            Section {
                textInput
                if overLimit { Text("The file must be UTF-8 text under 128 KB.").foregroundStyle(.red) }
            } header: {
                Text(verbatim: page.toml ? "config.toml" : "AGENTS.md")
            } footer: {
                if snapshot["redacted"].boolean == true {
                    Text("Only editable settings are shown. Other fields and credentials stay on the host.")
                } else if snapshot["exists"].boolean == false {
                    Text("File does not exist yet")
                }
            }
            Section {
                if writable {
                    Button("Import Text") { importing = true }
                    if page.toml {
                        Button("Check Syntax") { Task { await check() } }.disabled(overLimit)
                    }
                    Button("Save Configuration") { confirmConfig(["content": .string(content)]) }
                        .disabled(!hasChanges || overLimit)
                }
                if page.toml && snapshot["exists"].boolean == true {
                    Button("Export Settings") { exporting = true }.disabled(hasChanges)
                }
            }
        }
        if writable && snapshot["hasBackup"].boolean == true {
            Button("Restore Backup", role: .destructive) {
                confirm("Restore the previous version?", "The current version will become the next backup.",
                        "Restore", "mobile/config/restore", versioned([:]), destructive: true)
            }
        }
    }

    @ViewBuilder private var devices: some View {
        Section {
            ForEach(snapshot["devices"].array, id: \.self) { device in
                VStack(alignment: .leading, spacing: 6) {
                    Label(device["name"].string ?? "", systemImage: "iphone")
                        .font(.headline)
                    if let date = device["createdAt"].integer {
                        Text(Date(timeIntervalSince1970: TimeInterval(date)), style: .date)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if device["ownerAccess"].boolean == false {
                        Text("Retired credential").font(.caption).foregroundStyle(.secondary)
                    }
                    if device["current"].boolean == true {
                        Text("This device").font(.caption)
                    } else {
                        Button("Revoke Device", role: .destructive) {
                            confirm("Revoke this device?", "The device will lose access. Running tasks may continue on the host.",
                                    "Revoke", "mobile/devices/revoke", ["id": device["id"]], destructive: true)
                        }.buttonStyle(.borderless).font(.subheadline)
                    }
                }.padding(.vertical, 6)
            }
            if snapshot["devices"].array.isEmpty {
                Text("No authorized devices").foregroundStyle(.secondary)
            }
        }
        Section {
            TextField("Device name", text: $name)
            Button("Add Device") {
                confirm("Grant full host access?", "This device can manage settings and other devices as the owner. Only add your own device.",
                        "Add Device", "mobile/devices/create", ["name": .string(name), "ownerAccess": .bool(true)])
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.utf8.count > 96)
        }
    }

    @ViewBuilder private var skills: some View {
        Section {
            ForEach(snapshot["skills"].array, id: \.self) { skill in
                HStack {
                    Label(skill["name"].string ?? "", systemImage: "sparkles")
                    Spacer()
                    if writable {
                        Button("Uninstall", role: .destructive) {
                            confirm("Uninstall this skill?", "Only the original, unchanged SKILL.md installed here can be removed.",
                                    "Uninstall", "mobile/skills/uninstall",
                                    ["name": skill["name"], "revision": skill["revision"]], destructive: true)
                        }.buttonStyle(.borderless)
                    }
                }
            }
            if snapshot["skills"].array.isEmpty {
                Text("No managed skills").foregroundStyle(.secondary)
            }
        }
        if writable {
            Section {
                TextField("Skill name", text: $name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                textInput
                Button("Import Text") { importing = true }
                Button("Install Skill") {
                    confirm("Install this skill?", "Review the source first. These instructions may influence future tool calls. Existing files will not be replaced.",
                            "Install", "mobile/skills/install", ["name": .string(name), "content": .string(content)])
                }.disabled(name.isEmpty || content.isEmpty || overLimit)
            } header: {
                Text("Install Skill")
            } footer: {
                Text("Paste the complete SKILL.md, including name and description. Only single-file skills are supported.")
            }
        }
    }

    @ViewBuilder private var mcp: some View {
        Section {
            ForEach(snapshot["mcp"].array, id: \.self) { server in
                if let key = server["name"].string, let enabled = server["enabled"].boolean {
                    Toggle(key, isOn: Binding(get: { enabled }, set: { next in
                        let args = versioned(["action": .string("mcp"), "name": .string(key), "enabled": .bool(next)])
                        confirm("Change MCP access?",
                                "Enabling a server can run third-party code with your host permissions. Active calls will not be interrupted.",
                                next ? "Enable MCP Server" : "Disable MCP Server", "mobile/config/write", args)
                    })).disabled(!writable)
                }
            }
            if snapshot["mcp"].array.isEmpty {
                Text("No configured servers").foregroundStyle(.secondary)
            }
        } footer: {
            Text("Changes apply to new sessions after Codex reloads its configuration.")
        }
        Section {
            Button("Check running servers") { Task { await checkMCP() } }
            ForEach(liveMCP, id: \.self) { server in
                if let key = server["name"].string {
                    DisclosureGroup(key) {
                        if let status = server["authStatus"].string { LabeledContent("Authentication", value: status) }
                        if let tools = server["tools"].object {
                            ForEach(tools.keys.sorted(), id: \.self) { tool in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: tool).fontWeight(.medium)
                                    if let props = tools[tool]?["inputSchema"]["properties"].object {
                                        ForEach(props.keys.sorted(), id: \.self) { prop in
                                            Text(verbatim: [prop, props[prop]?["type"].string].compactMap { $0 }.joined(separator: " · "))
                                                .font(.system(.caption, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var targets: [String: [String]] {
        (snapshot["targets"].object ?? [:]).mapValues { $0.array.compactMap(\.string) }
    }

    private var ids: [String] {
        let keys = snapshot["providers"].array.compactMap { $0["id"].string }
        return Array(Set(keys + ["openai", snapshot["defaultProvider"].string ?? "openai"])).sorted()
    }

    private var choices: [String] {
        if let ids = probedModels[defaultProvider] { return ids }
        guard !isAdapter else { return [] }
        return Array(Set(model.availableModels.compactMap { entry -> String? in
            guard let route = ModelRoute(entry), route.provider == defaultProvider else { return nil }
            return route.model
        })).sorted()
    }

    @ViewBuilder private var providers: some View {
        Section {
            Picker("Default Provider", selection: Binding(get: { defaultProvider }, set: { next in
                modelID = next == snapshot["defaultProvider"].string ? (snapshot["model"].string ?? "") : ""
                defaultProvider = next
            })) {
                ForEach(ids, id: \.self) { key in
                    Text(verbatim: key == "openai" ? "OpenAI" : key).tag(key)
                }
            }
            TextField("Model ID", text: $modelID).textInputAutocapitalization(.never).autocorrectionDisabled()
            if !choices.isEmpty {
                Menu("Models") {
                    ForEach(choices, id: \.self) { key in
                        Button(key) { modelID = key }
                    }
                }
            }
            Picker("Reasoning effort", selection: $effort) {
                Text("Host default").tag("")
                ForEach(["none", "minimal", "low", "medium", "high", "xhigh"], id: \.self) { value in
                    Text(verbatim: value).tag(value)
                }
            }
            TextField("Context window", text: $window).keyboardType(.numberPad)
            if writable && !isAdapter {
                Button("Use in this conversation") {
                    let route = ModelRoute(model: modelID, provider: defaultProvider)
                    do {
                        try model.providerRoutes.validate(route, threadProvider: model.selected?.modelProvider,
                                                          existing: model.selected != nil)
                        model.chooseRoute(route, effort: effort.isEmpty ? nil : effort)
                        error = nil
                        note = "Changes saved"
                    } catch { self.error = LocalizedStringKey(error.localizedDescription) }
                }
                .disabled(modelID.isEmpty || model.running || model.busy || model.loadingThread)
                Button("Set as Default") {
                    let size: JSONValue = Int64(window).map { .number($0) } ?? .null
                    confirmConfig(["action": .string("default"), "id": .string(defaultProvider),
                                   "model": .string(modelID), "contextWindow": size,
                                   "effort": effort.isEmpty ? .null : .string(effort)])
                }.disabled(modelID.isEmpty || (!window.isEmpty && (Int64(window) ?? 0) <= 0) || model.running)
            }
        } header: {
            Text("Default model")
        } footer: {
            if isAdapter {
                Text("This host uses the Chat Completions adapter. Its model list overrides provider defaults.")
            } else {
                Text("Changes apply to new sessions after Codex reloads its configuration.")
            }
        }.disabled(!writable || isAdapter)

        Section {
            ForEach(snapshot["providers"].array, id: \.self) { entry in
                if let id = entry["id"].string {
                    providerRow(id, entry)
                }
            }
            if writable {
                Button { provider = ProviderDraft() } label: { Label("Add Provider", systemImage: "plus") }
                    .disabled(targets.isEmpty)
            }
        } header: {
            Text("Responses API")
        } footer: {
            if targets.isEmpty {
                Text("No approved endpoints. Ask the host owner to configure CODEX_MOBILE_PROVIDER_TARGETS.")
            } else {
                Text("OpenCode Go is a model API. Use the host adapter for Chat Completions-only services.")
            }
        }
    }

    @ViewBuilder private func providerRow(_ id: String, _ entry: JSONValue) -> some View {
        if entry["editable"].boolean == true {
            DisclosureGroup {
                if let endpoint = entry["baseURL"].string {
                    Text(verbatim: endpoint).font(.footnote).foregroundStyle(.secondary)
                }
                if let env = entry["envKey"].string { LabeledContent("Key reference", value: env) }
                if model.mobileCapabilities["providerModels"]?.boolean == true {
                    Button("Connection Test") {
                        let isPublic = isGoEndpoint(entry["baseURL"].string ?? "")
                        let detail: LocalizedStringKey = isPublic
                            ? "Request the public Go catalog without credentials? This does not validate your subscription."
                            : "Request this provider’s model list with the approved host credentials? This does not verify tool support."
                        confirm("Connection Test", detail,
                                "Connection Test", "mobile/providers/models", ["id": .string(id)])
                    }
                }
                if let models = probedModels[id] {
                    if models.isEmpty { Text("No models returned.").foregroundStyle(.secondary) }
                    ForEach(models, id: \.self) { key in
                        Button(key) {
                            defaultProvider = id
                            modelID = key
                        }.disabled(!writable || isAdapter)
                    }
                }
                if writable {
                    Button("Edit Provider") { provider = ProviderDraft(entry) }
                    Button("Delete Provider", role: .destructive) {
                        confirm("Delete this provider?", "This affects the connected host. A backup is made before replacing an existing file.",
                                "Delete Provider", "mobile/config/write",
                                versioned(["action": .string("deleteProvider"), "id": .string(id)]), destructive: true)
                    }.disabled(snapshot["defaultProvider"].string == id)
                    if snapshot["defaultProvider"].string == id {
                        Text("Choose a different default before deleting the current provider.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: entry["name"].string ?? id).font(.headline)
                    Text(verbatim: id).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            LabeledContent { Text("Read-only access") } label: { Text(verbatim: id) }
        }
    }

    private func versioned(_ params: [String: JSONValue]) -> [String: JSONValue] {
        var result = page.params
        result["revision"] = snapshot["revision"]
        return result.merging(params) { _, next in next }
    }

    private func confirmConfig(_ params: [String: JSONValue]) {
        confirm("Apply these changes?", "This affects the connected host. A backup is made before replacing an existing file.",
                "Apply", "mobile/config/write", versioned(params))
    }

    private func confirm(_ title: LocalizedStringKey, _ message: LocalizedStringKey, _ action: LocalizedStringKey,
                         _ method: String, _ params: [String: JSONValue], destructive: Bool = false) {
        prompt = BridgePrompt(title: title, message: message, action: action, destructive: destructive,
                              method: method, params: params.merging(["confirmed": .bool(true)]) { _, next in next })
    }

    private func perform(_ operation: @MainActor () async throws -> Void) async {
        guard connected, !busy else { return }
        busy = true
        error = nil
        note = nil
        defer { busy = false }
        do { try await operation() }
        catch {
            switch (error as? RPCError)?.message {
            case "revision_conflict": self.error = "The host changed since you opened this page. Reload and review your changes."
            case "sensitive_document": self.error = "This file contains sensitive information. Edit it on the host."
            case "invalid_toml": self.error = "Syntax error"
            case "unsupported_setting": self.error = "Use only settings supported by the editor."
            case "skill_exists", "skill_modified": self.error = "This skill already exists or was modified on the host."
            case "invalid_skill": self.error = "Check the skill name, description and SKILL.md format."
            case "provider_credentials_rejected", "missing_provider_key", "invalid_provider_key":
                self.error = "Check the API key on the host."
            case "provider_rate_limited": self.error = "The provider is rate limiting requests."
            case "provider_unavailable": self.error = "The provider did not return a model list."
            default: self.error = "The host rejected this request. Check access and configuration."
            }
        }
    }

    private func apply(_ data: JSONValue) {
        snapshot = data
        name = ""
        content = data["content"].string ?? ""
        modelID = data["model"].string ?? ""
        defaultProvider = data["defaultProvider"].string ?? "openai"
        effort = data["effort"].string ?? ""
        window = data["contextWindow"].integer.map { String($0) } ?? ""
        probedModels = [:]
        liveMCP = []
    }

    private func read() async throws -> JSONValue {
        guard connected else { throw WorkspaceModel.ConnectionChanged() }
        switch page {
        case .devices: return try await model.rpc("mobile/devices/list")
        case .skills: return try await model.rpc("mobile/skills/list")
        default: return try await model.rpc("mobile/config/read", page.params)
        }
    }

    private func load() async { await perform { apply(try await read()) } }

    private func submit(_ request: BridgePrompt) async {
        await perform {
            if request.params["action"]?.string == "default" && model.running {
                error = "Wait for the current turn to finish."
                return
            }
            let result = try await model.rpc(request.method, request.params)
            guard connected else { return }
            switch request.method {
            case "mobile/providers/models":
                if let id = request.params["id"]?.string {
                    probedModels[id] = result["models"].array.compactMap(\.string)
                    note = "The provider returned its catalog. Tool support is unverified."
                }
            case "mobile/devices/create", "mobile/devices/revoke", "mobile/skills/install", "mobile/skills/uninstall":
                token = result["token"].string
                snapshot = .null
                name = ""
                content = ""
                do { apply(try await read()) }
                catch { self.error = "Changes saved. Reload to see the latest list." }
            default:
                apply(result)
                note = "Changes saved"
            }
        }
    }

    private func check() async {
        await perform {
            var p = page.params
            p["content"] = .string(content)
            let result = try await model.rpc("mobile/config/check", p)
            if result["valid"].boolean == true {
                note = "Syntax is valid"
            } else if let line = result["line"].integer {
                error = "Syntax error on line \(line)"
            } else {
                error = "Syntax error"
            }
        }
    }

    private func checkMCP() async {
        await perform {
            var servers: [JSONValue] = []
            var params: [String: JSONValue] = ["limit": .number(50)]
            for _ in 0..<10 {
                let result = try await model.rpc("mcpServerStatus/list", params)
                servers += result["data"].array
                guard let next = result["nextCursor"].string, !next.isEmpty, connected else { break }
                params["cursor"] = .string(next)
            }
            liveMCP = servers
            if servers.isEmpty { note = "No configured servers" }
        }
    }
}

private func isGoEndpoint(_ url: String) -> Bool {
    let api = "https://opencode.ai/inference/go/openai/v1"
    return url == api || url == api + "/"
}

private struct ProviderDraft: Identifiable {
    struct Header: Identifiable {
        let id = UUID()
        var key: String
        var variable: String
    }
    let id = UUID()
    var key: String
    var name: String
    var url: String
    var env: String
    var headers: [Header]
    let editing: Bool

    init(_ entry: JSONValue = .null) {
        key = entry["id"].string ?? ""
        name = entry["name"].string ?? ""
        url = entry["baseURL"].string ?? ""
        env = entry["envKey"].string ?? ""
        headers = (entry["headers"].object ?? [:]).map { Header(key: $0.key, variable: $0.value.string ?? "") }
        editing = entry != .null
    }
}

private struct ProviderEditor: View {
    @State var draft: ProviderDraft
    let targets: [String: [String]]
    let onSave: ([String: JSONValue]) -> Void
    @Environment(\.dismiss) private var dismiss

    private var variables: [String] { targets[draft.url] ?? [] }
    private var valid: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !draft.key.isEmpty && (draft.key != "opencode-go" || isGoEndpoint(draft.url)) && variables.contains(draft.env) &&
            Set(draft.headers.map { $0.key.lowercased() }).count == draft.headers.count &&
            draft.headers.allSatisfy { !$0.key.isEmpty && variables.contains($0.variable) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !draft.editing {
                        Menu("Template") {
                            Button("OpenAI") { preset("OpenAI", "openai-api", "api.openai.com") }
                            Button("DeepSeek") { preset("DeepSeek", "deepseek", "api.deepseek.com") }
                            Button("OpenCode Go") { preset("OpenCode Go", "opencode-go", "opencode.ai") }
                            Button("Custom") { preset("", "", "") }
                        }
                    }
                    TextField("Provider name", text: $draft.name)
                    TextField("Provider ID", text: $draft.key).disabled(draft.editing)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker("Base URL", selection: Binding(get: { draft.url }, set: { select($0) })) {
                        if draft.url.isEmpty { Text("Allowed Endpoints").tag("") }
                        ForEach(targets.keys.sorted(), id: \.self) { url in Text(verbatim: url).tag(url) }
                    }
                    Picker("API key variable", selection: $draft.env) {
                        if draft.env.isEmpty { Text("Key reference").tag("") }
                        ForEach(variables, id: \.self) { key in Text(verbatim: key).tag(key) }
                    }.disabled(variables.isEmpty)
                } header: {
                    Text("Responses API")
                } footer: {
                    Text("Use a host-approved HTTPS endpoint and an environment variable name, never the API key itself.")
                }
                if draft.key == "opencode-go" && !isGoEndpoint(draft.url) {
                    Text("OpenCode Go requires host approval for https://opencode.ai/inference/go/openai/v1.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Host-approved headers") {
                    ForEach($draft.headers) { $item in
                        VStack(alignment: .leading) {
                            TextField("Header name", text: $item.key)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Picker("Header variable", selection: $item.variable) {
                                ForEach(variables, id: \.self) { key in Text(verbatim: key).tag(key) }
                            }
                        }
                    }.onDelete { draft.headers.remove(atOffsets: $0) }
                    Button {
                        draft.headers.append(.init(key: "", variable: variables.first ?? ""))
                    } label: {
                        Label("Add Header", systemImage: "plus")
                    }.disabled(variables.isEmpty || draft.headers.count >= 16)
                }
            }
            .navigationTitle(LocalizedStringKey(draft.editing ? "Edit Provider" : "Add Provider"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var headers: [String: JSONValue] = [:]
                        for item in draft.headers { headers[item.key] = .string(item.variable) }
                        onSave(["action": .string("provider"), "id": .string(draft.key), "editing": .bool(draft.editing),
                                "name": .string(draft.name), "baseURL": .string(draft.url),
                                "envKey": .string(draft.env), "headers": .object(headers)])
                    }.disabled(!valid)
                }
            }
        }
    }

    private func select(_ url: String) {
        draft.url = url
        draft.env = targets[url]?.first ?? ""
        draft.headers = []
    }

    // A preset labels a host-approved destination. It never creates or guesses
    // an API endpoint, model ID, authentication grant or protocol support.
    private func preset(_ label: String, _ id: String, _ host: String) {
        draft.key = id
        draft.name = label
        select(targets.keys.sorted().first { url in
            if id == "opencode-go" { return isGoEndpoint(url) }
            return URL(string: url)?.host == host
        } ?? "")
    }
}

private struct DeviceTokenView: View {
    let token: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if phase == .active {
                        Text(verbatim: token).font(.system(.callout, design: .monospaced))
                            .privacySensitive().accessibilityHidden(true)
                    }
                    Button {
                        UIPasteboard.general.setItems([[UTType.plainText.identifier: token]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                        copied = true
                    } label: {
                        Label(LocalizedStringKey(copied ? "Device token copied for 60 seconds" : "Copy Token"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.disabled(phase != .active)
                } footer: {
                    Text("This token will not be displayed again. Save it securely before closing.")
                }
            }
            .navigationTitle("One-time Token")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

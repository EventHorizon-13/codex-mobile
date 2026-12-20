import CodexProtocol
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Servers

struct ServerDetailsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var editing: ServerProfile?
    @State private var showEditor = false
    @State private var remove: ServerProfile?
    @State private var error: String?

    private var allowsManagement: Bool {
        model.state == .ready && !model.usesWebGateway &&
            ["settings", "devices", "chatAdapter"].contains { model.mobileCapabilities[$0]?.boolean == true }
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Servers", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 14) {
                    ServerStatusCard(model: model)
                        .padding(.horizontal, 16)

                    if let error {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(theme.destructive)
                            .padding(.horizontal, 24)
                    }

                    AppSettingsCard {
                        if model.servers.isEmpty {
                            Text("No servers yet")
                                .font(.system(size: 16))
                                .foregroundStyle(theme.textSecondary)
                                .frame(maxWidth: .infinity, minHeight: 56)
                        } else {
                            ForEach(Array(model.servers.enumerated()), id: \.offset) { index, profile in
                                serverRow(profile)
                                if index < model.servers.count - 1 { AppCardDivider() }
                            }
                        }
                    }

                    AppSettingsCard {
                        Button {
                            editing = nil
                            showEditor = true
                        } label: {
                            AppSettingsRow(
                                title: "Add Server",
                                systemImage: "plus.circle.fill",
                                iconColors: [appColor(0x58C4F5), appColor(0x3A8FF0)],
                                showsChevron: false
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add Server")
                    }

                    AppSettingsCard {
                        NavigationLink { BridgeSettingsView(model: model) } label: {
                            AppSettingsRow(
                                title: "Server Management",
                                systemImage: "slider.horizontal.3",
                                iconColors: [appColor(0x7AA2F7), appColor(0x4D6FD8)]
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!allowsManagement)
                        .opacity(allowsManagement ? 1 : 0.45)
                        .accessibilityIdentifier("settings.management")
                    }
                    if !allowsManagement {
                        Text("Connect to a compatible Bridge to manage providers and devices.")
                            .font(.caption)
                            .foregroundStyle(theme.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24)
                    }

                    if let profile = model.server {
                        AppSettingsCard {
                            Button {
                                model.switchServer(nil)
                            } label: {
                                Text("Disconnect from \(profile.name)")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(theme.destructive)
                                    .frame(maxWidth: .infinity, minHeight: 50)
                                    .contentShape(Rectangle())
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

    private func serverRow(_ profile: ServerProfile) -> some View {
        HStack(spacing: 12) {
            Button {
                model.switchServer(profile)
                dismiss()
            } label: {
                HStack(spacing: 14) {
                    AppIconBadge(
                        systemName: "server.rack",
                        colors: [appColor(0x66D9E8), appColor(0x45B8D8)]
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        Text(profile.address)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if profile.id == model.server?.id {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(theme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button("Edit Server") {
                    editing = profile
                    showEditor = true
                }
                Button("Remove Server", role: .destructive) {
                    remove = profile
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 30, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Server Actions")
        }
        .padding(.horizontal, 15)
        .frame(minHeight: 66)
    }
}

struct ServerEditor: View {
    let editing: ServerProfile?
    var initialAddress: String = ""
    let onSave: (String, String, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var error: String?

    private var isEnrollment: Bool {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return url.scheme == "https" || allowsSimulatorGateway(url)
    }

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
                    SecureField(isEnrollment ? "Web enrollment token" : "Bearer token", text: $token)
                        // These are app-managed credentials, not account passwords.
                        // An enrollment code should never trigger Save Password.
                        .textContentType(isEnrollment ? .oneTimeCode : nil)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server.token")
                } header: {
                    Text("Connection")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Use your owner token for the Bridge or pair with your existing HTTPS web gateway.")
                        if editing != nil {
                            Text("Changing the address or credential creates a separate connection. Leave the token empty to keep it.")
                        }
                    }
                }
                if let error {
                    Text(error).foregroundStyle(theme.destructive)
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle(editing == nil ? "Add Server" : "Edit Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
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
                address = editing?.address ?? initialAddress
            }
        }
    }
}

struct ServerStatusCard: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LatencySparkline(
                values: model.latencyHistory,
                accent: theme.sparkline,
                connected: model.state == .ready
            )
            .frame(height: 64)
            .background(theme.inset, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(8)

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(model.server?.name ?? String(localized: "No server connected"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Image(systemName: model.state == .offline ? "wifi.slash" : "wifi")
                        .font(.system(size: 13, weight: .semibold))
                    Text(statusLabel)
                        .font(.system(size: 16, weight: .regular))
                }
                .foregroundStyle(theme.textSecondary)
                .fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityValue(model.latencyMs.map { "\($0) ms" } ?? "")
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)

            Text(serverSubtitle)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 18)
                .padding(.top, 5)
                .padding(.bottom, 14)
        }
        .background(theme.surface, in: RoundedRectangle(cornerRadius: ChatStyle.cardRadius, style: .continuous))
    }

    private var statusLabel: String {
        if model.state == .offline { return String(localized: "Not connected") }
        if model.state == .connecting || model.state == .reconnecting { return String(localized: "Unstable") }
        if let last = model.latencyHistory.last, last > 1200 { return String(localized: "Unstable") }
        if model.latencyHistory.count >= 3, let last = model.latencyHistory.last,
           let low = model.latencyHistory.min(), last > max(350, low * 3) {
            return String(localized: "Unstable")
        }
        return String(localized: "Connected")
    }

    private var serverSubtitle: String {
        guard let address = model.server?.address,
              let url = URL(string: address),
              let host = url.host else {
            return String(localized: "Add a server in Server Details")
        }
        let shortHost: String
        if host.count > 36 {
            shortHost = String(host.prefix(15)) + "…" + String(host.suffix(15))
        } else {
            shortHost = host
        }
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(shortHost)\(port) · \(networkLabel(host))"
    }

    private func networkLabel(_ host: String) -> String {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower.hasPrefix("10.")
            || lower.hasPrefix("192.168.") || lower.hasPrefix("172.") || lower.hasSuffix(".local") {
            return String(localized: "Local network")
        }
        return String(localized: "Internet")
    }
}

struct LatencySparkline: View {
    let values: [Int]
    let accent: Color
    var connected: Bool = true

    var body: some View {
        Canvas { context, size in
            let columns = 58
            let rows = 10
            let horizontalInset: CGFloat = 9
            let verticalInset: CGFloat = 8
            let drawableWidth = max(size.width - horizontalInset * 2, 1)
            let drawableHeight = max(size.height - verticalInset * 2, 1)
            let dx = drawableWidth / CGFloat(columns)
            let dy = drawableHeight / CGFloat(rows - 1)
            let x0 = horizontalInset + dx * 0.5
            let y0 = verticalInset

            for row in 0..<rows {
                for column in 0..<columns {
                    let x = x0 + CGFloat(column) * dx
                    let y = y0 + CGFloat(row) * dy
                    let radius: CGFloat = 0.62
                    let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(accent.opacity(0.13)))
                }
            }

            let baselineRow = 7
            let baselineY = y0 + CGFloat(baselineRow) * dy
            let samples: [Double]
            if values.isEmpty {
                samples = Array(repeating: 0, count: columns)
            } else {
                let sorted = values.sorted()
                let median = Double(sorted[sorted.count / 2])
                let peak = Double(values.max() ?? 1)
                let span = max(peak - median, median * 0.35, 1)
                let start = max(0, columns - min(values.count, columns))
                samples = (0..<columns).map { column in
                    guard column >= start else { return 0 }
                    let index = min(values.count - 1, column - start)
                    let delta = max(0, Double(values[index]) - median)
                    return min(1, max(0, (delta / span - 0.18) / 0.82))
                }
            }

            for column in 0..<columns {
                let x = x0 + CGFloat(column) * dx
                let rowAlpha = connected ? (column % 7 == 0 ? 0.34 : 0.82) : 0.32
                let baselineRadius: CGFloat = column % 3 == 0 ? 1.35 : 1.15
                let baselineRect = CGRect(x: x - baselineRadius, y: baselineY - baselineRadius,
                                          width: baselineRadius * 2, height: baselineRadius * 2)
                context.fill(Path(ellipseIn: baselineRect), with: .color(accent.opacity(rowAlpha)))

                let intensity = samples[column]
                guard connected, intensity > 0.01 else { continue }
                let maxSteps = baselineRow - 1
                let steps = max(1, Int((Double(maxSteps) * intensity).rounded()))
                for step in 1...steps {
                    let y = baselineY - CGFloat(step) * dy
                    let radius: CGFloat = step == steps ? 1.85 : 1.12
                    let alpha = 0.30 + 0.58 * (Double(step) / Double(steps))
                    let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(accent.opacity(alpha)))
                }
            }
        }
    }
}

// MARK: - Projects

struct ProjectView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var path = ""
    @AppStorage("projectPaths") private var storedPaths = "{}"

    private var serverID: String { model.server?.id.uuidString ?? "" }
    private var saved: [String] { paths[serverID] ?? [] }
    private var paths: [String: [String]] {
        (try? JSONDecoder().decode([String: [String]].self, from: Data(storedPaths.utf8))) ?? [:]
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Projects", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if serverID.isEmpty {
                        AppSettingsCard {
                            SettingsInfoRow(
                                title: "Connect a server to select a project.",
                                subtitle: "Your working directory is sent with new conversations.",
                                systemImage: "server.rack",
                                iconColors: [appColor(0x66D9E8), appColor(0x45B8D8)]
                            )
                        }
                        .padding(.top, 10)
                    } else {
                        AppSectionTitle("Working Directory")
                        AppSettingsCard {
                            VStack(alignment: .leading, spacing: 12) {
                                TextField("/path/to/project", text: $path)
                                    .font(.system(size: 16, design: .monospaced))
                                    .foregroundStyle(theme.textPrimary)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .padding(14)
                                    .background(theme.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                HStack(spacing: 10) {
                                    Button {
                                        useDirectory()
                                    } label: {
                                        Text("Use Directory")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(theme.accent, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!path.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"))
                                    .opacity(path.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") ? 1 : 0.45)

                                    Button {
                                        model.workspacePath = ""
                                        dismiss()
                                    } label: {
                                        Text("Use Server Default")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(theme.textPrimary)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(theme.field, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                        }

                        if !model.gatewayWorkspaces.isEmpty {
                            AppSectionTitle("Gateway Workspaces")
                            AppSettingsCard {
                                ForEach(Array(model.gatewayWorkspaces.enumerated()), id: \.offset) { index, directory in
                                    Button {
                                        model.workspacePath = directory
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "folder")
                                                .foregroundStyle(theme.textSecondary)
                                            Text(directory)
                                                .font(.system(size: 15, design: .monospaced))
                                                .foregroundStyle(theme.textPrimary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer(minLength: 4)
                                            if model.workspacePath == directory {
                                                Image(systemName: "checkmark")
                                                    .foregroundStyle(theme.accent)
                                            }
                                        }
                                        .padding(.horizontal, 15)
                                        .frame(minHeight: 52)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    if index < model.gatewayWorkspaces.count - 1 { AppCardDivider() }
                                }
                            }
                        }

                        if !saved.isEmpty {
                            AppSectionTitle("Saved Directories")
                            AppSettingsCard {
                                ForEach(Array(saved.enumerated()), id: \.offset) { index, directory in
                                    HStack(spacing: 8) {
                                        Button {
                                            model.workspacePath = directory
                                            dismiss()
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: "clock.arrow.circlepath")
                                                    .foregroundStyle(theme.textSecondary)
                                                Text(directory)
                                                    .font(.system(size: 15, design: .monospaced))
                                                    .foregroundStyle(theme.textPrimary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Spacer(minLength: 4)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        Button {
                                            removeSaved(directory)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(theme.textTertiary)
                                                .frame(width: 32, height: 44)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Remove")
                                    }
                                    .padding(.horizontal, 15)
                                    .frame(minHeight: 52)
                                    if index < saved.count - 1 { AppCardDivider() }
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { path = model.workspacePath }
    }

    private func useDirectory() {
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = ([value] + saved.filter { $0 != value }).prefix(30)
        update(Array(updated))
        model.workspacePath = value
        dismiss()
    }

    private func removeSaved(_ directory: String) {
        update(saved.filter { $0 != directory })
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
                    Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.primary)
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
        if let data = try? JSONEncoder().encode(current) {
            storedPaths = String(decoding: data, as: UTF8.self)
        }
    }
}

// MARK: - Models

struct ModelsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var models: [JSONValue] = []
    @State private var cursor: String?
    @State private var message: String?
    @State private var loading = false
    @State private var query = ""
    @State private var includeHidden = false
    @State private var scope: String?

    private var selected: JSONValue? {
        models.first { ModelRoute($0) == model.selectedRoute } ?? model.selectedCatalogModel
    }

    private var levels: [String] {
        selected?["supportedReasoningEfforts"].array.compactMap { $0["reasoningEffort"].string } ?? []
    }
    private var modelIDs: [ModelRoute] {
        models.compactMap { entry in
            guard let route = ModelRoute(entry) else { return nil }
            let id = route.model
            let title = entry["displayName"].string ?? id
            return query.isEmpty || id.localizedCaseInsensitiveContains(query) ||
                title.localizedCaseInsensitiveContains(query) || (providerLabel(entry) ?? "").localizedCaseInsensitiveContains(query) ? route : nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(
                title: "Models",
                onBack: { dismiss() },
                trailingTitle: "Done",
                onTrailing: { dismiss() }
            )
            searchBar
            if !model.providerRoutes.ids.isEmpty {
                HStack {
                    Text("Provider").foregroundStyle(theme.textSecondary)
                    Spacer()
                    Menu {
                        ForEach(model.providerRoutes.ids, id: \.self) { id in
                            Button(providerTitle(id)) {
                                scope = id
                                Task { await load() }
                            }
                        }
                    } label: {
                        HStack {
                            Text(verbatim: providerTitle(scope ?? model.catalogProvider ?? ""))
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                    }.disabled(loading)
                }
                .font(.system(size: 15, weight: .medium))
                .padding(.horizontal, 24)
                .frame(minHeight: 44)
            }
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24)
                    }
                    if let scope, let thread = model.selected, thread.modelProvider != scope {
                        Text("This conversation belongs to another provider. Start a new conversation to switch.")
                            .font(.footnote).foregroundStyle(.secondary).padding(12)
                    } else if model.providerRoutes.ids.isEmpty {
                        Text("Only the server’s default provider is available on this connection.")
                            .font(.footnote).foregroundStyle(.secondary).padding(12)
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
                        AppSettingsCard {
                            modelButton("Server Default", value: nil, subtitle: nil)
                        }
                        AppSettingsCard {
                            Toggle(isOn: $includeHidden) {
                                Text("Include hidden models")
                                    .font(.system(size: 16))
                                    .foregroundStyle(theme.textPrimary)
                            }
                            .tint(theme.accent)
                            .padding(.horizontal, 15)
                            .frame(minHeight: 52)
                            .disabled(loading)
                            .onChange(of: includeHidden) { _ in Task { await load() } }
                        }
                    }
                    ForEach(providerGroups, id: \.name) { group in
                        Text(group.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 2)
                        AppSettingsCard {
                            ForEach(Array(group.models.enumerated()), id: \.offset) { index, row in
                                modelButton(row.title, value: row.id, subtitle: row.title == row.id.model ? nil : row.id.model)
                                if index < group.models.count - 1 { AppCardDivider(leading: 15) }
                            }
                        }
                    }
                    if cursor != nil {
                        Button {
                            Task { await load(more: true) }
                        } label: {
                            Text("More Models")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .disabled(loading)
                    }
                    if loading {
                        ProgressView().padding(.vertical, 12)
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(models.count) models returned")
                                .font(.system(size: 13, weight: .medium))
                            Text("The catalog belongs to the connected server. Missing OpenAI models may require a different configured provider or server. Hidden models may not be usable.")
                                .font(.system(size: 12))
                            if let server = model.server {
                                Text(server.name).font(.system(size: 12))
                            }
                        }
                        .foregroundStyle(theme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
            if !levels.isEmpty { effortPicker.disabled(model.running) }
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: model.server?.id) {
            await model.refreshProviders()
            guard !Task.isCancelled else { return }
            scope = model.catalogProvider
            await load()
        }
        .presentationBackgroundForModels(theme.background)
    }

    private var searchBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15))
                .foregroundStyle(theme.textSecondary)
            TextField("Search Models", text: $query)
                .font(.system(size: 16))
                .foregroundStyle(theme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 15)
        .frame(height: 44)
        .background(theme.surface, in: Capsule())
        .overlay { Capsule().stroke(theme.hairline, lineWidth: 0.75) }
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }

    private struct ModelChoice: Identifiable {
        let id: ModelRoute
        let title: String
    }

    private struct ProviderGroup {
        let name: String
        var models: [ModelChoice]
    }

    private var providerGroups: [ProviderGroup] {
        var groups: [ProviderGroup] = []
        let visible = Set(modelIDs)
        var seen = Set<ModelRoute>()
        for entry in models {
            guard let route = ModelRoute(entry), visible.contains(route), seen.insert(route).inserted else { continue }
            let id = route.model
            let provider = providerLabel(entry) ?? model.server?.name ?? String(localized: "Models")
            let name = entry["displayName"].string ?? id
            let choice = ModelChoice(id: route, title: name.components(separatedBy: " · ").last ?? name)
            if let index = groups.firstIndex(where: { $0.name == provider }) {
                groups[index].models.append(choice)
            } else { groups.append(ProviderGroup(name: provider, models: [choice])) }
        }
        return groups
    }

    private func providerTitle(_ id: String) -> String {
        switch id {
        case "openai": return "OpenAI"
        case "opencode-go": return "OpenCode Go"
        case "mobile_chat": return "Chat Completions"
        default: return id
        }
    }

    private func providerLabel(_ entry: JSONValue) -> String? {
        ModelRoute(entry)?.provider.map { providerTitle($0) }
    }

    private func modelButton(_ name: String, value: ModelRoute?, subtitle: String?) -> some View {
        let checked = model.selectedRoute == value
        return Button {
            do {
                if value != nil {
                    try model.providerRoutes.validate(value, threadProvider: model.selected?.modelProvider, existing: model.selected != nil)
                }
                model.chooseRoute(value)
                message = nil
            } catch { message = error.localizedDescription }
        } label: {
            HStack(spacing: 11) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(value == nil ? String(localized: "Server Default") : name)
                        .font(.system(size: 17, weight: checked ? .semibold : .regular))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 15)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.running || model.busy || model.loadingThread || model.state != .ready)
        .accessibilityLabel(value == nil ? Text("Server Default") : Text(name))
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private var effortPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reasoning Effort")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    effortButton(nil)
                    ForEach(levels, id: \.self) { effortButton($0) }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.background)
        .overlay(alignment: .top) {
            Rectangle().fill(theme.hairline).frame(height: 0.75)
        }
    }

    private func effortButton(_ value: String?) -> some View {
        let active = model.reasoningEffort == value
        return Button {
            model.chooseModel(model.preferredModel, effort: value)
        } label: {
            Text(value.map { LocalizedStringKey($0.capitalized) } ?? LocalizedStringKey("Default"))
                .font(.system(size: 15, weight: active ? .semibold : .regular))
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .foregroundStyle(active ? Color.white : theme.textPrimary)
                .background(active ? theme.accent : theme.surface, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func load(more: Bool = false) async {
        guard !loading else { return }
        let requested = scope
        if !more {
            models = model.availableModels.filter {
                (requested == nil || ModelRoute($0)?.provider == requested) && (includeHidden || $0["hidden"].boolean != true)
            }
            cursor = nil
        }
        let serverID = model.server?.id
        loading = true
        defer { loading = false }
        do {
            let result = try await model.modelPage(provider: requested, includeHidden: includeHidden,
                                                   cursor: more ? cursor : nil)
            guard model.server?.id == serverID, scope == requested, !Task.isCancelled else { return }
            let entries = result["data"].array
            let previousCursor = cursor
            models = ProviderRoutes.merging(more ? models : [], entries)
            model.mergeModelCatalog(entries, serverID: serverID)
            let next = result["nextCursor"].string
            cursor = next == previousCursor ? nil : next
            message = more && next != nil && next == previousCursor
                ? "The server did not advance the model catalog. Update the gateway to enable pagination."
                : nil
        } catch {
            message = error.localizedDescription
        }
    }
}

private extension View {
    @ViewBuilder
    func presentationBackgroundForModels(_ color: Color) -> some View {
        if #available(iOS 16.4, *) { presentationBackground(color) }
        else { self }
    }
}

// MARK: - Extensions

struct ExtensionsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var skills: [JSONValue] = []
    @State private var mcp: [JSONValue] = []
    @State private var skillError: String?
    @State private var mcpError: String?

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "MCP & Skills", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("Skills")
                    AppSettingsCard {
                        if let skillError {
                            Text(skillError)
                                .font(.system(size: 14))
                                .foregroundStyle(theme.textSecondary)
                                .padding(16)
                        } else if skills.isEmpty {
                            ProgressView().padding(18)
                        } else {
                            ForEach(Array(skills.enumerated()), id: \.offset) { index, row in
                                if let name = row["name"].string, let path = row["path"].string {
                                    Button {
                                        model.skillMention = .object([
                                            "type": .string("skill"),
                                            "name": .string(name),
                                            "path": .string(path)
                                        ])
                                        dismiss()
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(name)
                                                .font(.system(size: 16, weight: .medium))
                                                .foregroundStyle(theme.textPrimary)
                                            if let description = row["description"].string, !description.isEmpty {
                                                Text(description)
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(theme.textSecondary)
                                                    .lineLimit(2)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 15)
                                        .padding(.vertical, 11)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    if index < skills.count - 1 { AppCardDivider(leading: 15) }
                                }
                            }
                        }
                    }

                    AppSectionTitle("MCP Servers")
                    AppSettingsCard {
                        if let mcpError {
                            Text(mcpError)
                                .font(.system(size: 14))
                                .foregroundStyle(theme.textSecondary)
                                .padding(16)
                        } else if mcp.isEmpty {
                            ProgressView().padding(18)
                        } else {
                            ForEach(Array(mcp.enumerated()), id: \.offset) { index, row in
                                if let name = row["name"].string {
                                    DisclosureGroup {
                                        VStack(alignment: .leading, spacing: 10) {
                                            if let status = row["authStatus"].string {
                                                LabeledContent("Authentication", value: status)
                                                    .font(.system(size: 14))
                                                    .foregroundStyle(theme.textSecondary)
                                            }
                                            if case .object(let tools) = row["tools"] {
                                                ForEach(tools.keys.sorted(), id: \.self) { tool in
                                                    VStack(alignment: .leading, spacing: 3) {
                                                        Text(tool)
                                                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                                                            .foregroundStyle(theme.textPrimary)
                                                        if let description = tools[tool]?["description"].string {
                                                            Text(description)
                                                                .font(.system(size: 12))
                                                                .foregroundStyle(theme.textSecondary)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 8)
                                        .padding(.leading, 8)
                                    } label: {
                                        Text(name)
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(theme.textPrimary)
                                    }
                                    .padding(.horizontal, 15)
                                    .padding(.vertical, 13)
                                }
                                if index < mcp.count - 1 { AppCardDivider(leading: 15) }
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .refreshable { await load() }
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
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

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @AppStorage("theme") private var themeMode = "system"
    @AppStorage("voiceAutoRead") private var voiceAutoRead = false
    @AppStorage("notifyApprovals") private var notifyApprovals = false

    private var appearanceValue: String {
        switch themeMode {
        case "light": return String(localized: "Light")
        case "dark", "black": return String(localized: "Dark")
        default: return String(localized: "System")
        }
    }

    private var voiceValue: String {
        voiceAutoRead ? String(localized: "On") : String(localized: "Off")
    }

    private var notificationsValue: String {
        notifyApprovals ? String(localized: "On") : String(localized: "Off")
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Settings", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 12) {
                    ServerStatusCard(model: model)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)

                    AppSettingsCard {
                        NavigationLink { ServerDetailsView(model: model) } label: {
                            AppSettingsRow(
                                title: "Server Details",
                                systemImage: "server.rack",
                                iconColors: [appColor(0x6EE8F3), appColor(0x45BED8)]
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.servers")
                    }

                    AppSettingsCard {
                        NavigationLink { AppearanceView() } label: {
                            AppSettingsRow(
                                title: "Appearance",
                                value: appearanceValue,
                                systemImage: "paintpalette.fill",
                                iconColors: [appColor(0xC85CF4), appColor(0xA84DE6)]
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.theme")
                        AppCardDivider(leading: 59)
                        NavigationLink { SessionsSettingsView(model: model) } label: {
                            AppSettingsRow(
                                title: "Sessions",
                                systemImage: "bubble.left.fill",
                                iconColors: [appColor(0x5CB8FF), appColor(0x3B8DF5)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider(leading: 59)
                        NavigationLink { VoiceSettingsView() } label: {
                            AppSettingsRow(
                                title: "Voice",
                                value: voiceValue,
                                systemImage: "waveform",
                                iconColors: [appColor(0x9A9BFF), appColor(0x6E7BF6)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider(leading: 59)
                        NavigationLink { NotificationsSettingsView() } label: {
                            AppSettingsRow(
                                title: "Notifications",
                                value: notificationsValue,
                                systemImage: "bell.fill",
                                iconColors: [appColor(0xFF8179), appColor(0xF15756)]
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    AppSettingsCard {
                        NavigationLink { ControlsSettingsView() } label: {
                            AppSettingsRow(
                                title: "Controls & Shortcuts",
                                systemImage: "switch.2",
                                iconColors: [appColor(0xB1B1B5), appColor(0x85858A)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider(leading: 59)
                        NavigationLink { AboutView(model: model) } label: {
                            AppSettingsRow(
                                title: "About",
                                systemImage: "info.circle.fill",
                                iconColors: [appColor(0xB6B6BA), appColor(0x8A8A8F)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider(leading: 59)
                        NavigationLink { FeedbackView(model: model) } label: {
                            AppSettingsRow(
                                title: "Send Feedback",
                                systemImage: "text.bubble.fill",
                                iconColors: [appColor(0x7CDC74), appColor(0x4FC64D)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider(leading: 59)
                        NavigationLink { PrivacyPolicyView(model: model) } label: {
                            AppSettingsRow(
                                title: "Privacy Policy",
                                systemImage: "hand.raised.fill",
                                iconColors: [appColor(0x61B4FF), appColor(0x3D8CF4)]
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    AppVersionFooter()
                }
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: - Appearance

struct AppearanceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("theme") private var themeMode = "system"
    @AppStorage("themePreset") private var themePreset = "system"
    @AppStorage("accent") private var accent = "blue"
    @AppStorage("chatBackground") private var chatBackground = ""
    @AppStorage("compact") private var compact = false
    @Namespace private var modeHighlight
    @State private var importingTheme = false
    @State private var exportingTheme = false
    @State private var themeError: String?

    private var currentMode: AppearanceMode {
        switch themeMode {
        case "light": return .light
        case "dark", "black": return .dark
        default: return .system
        }
    }

    private var currentPreset: AppThemePreset {
        AppThemePreset(rawValue: themePreset) ?? .system
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Appearance", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("Mode")
                    AppSettingsCard {
                        modeControl
                            .padding(14)
                    }

                    AppSectionTitle("Theme")
                    AppSettingsCard {
                        NavigationLink { ThemesView() } label: {
                            themeRow
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.theme")
                    }

                    AppSectionTitle("Customization")
                    AppSettingsCard {
                        Toggle(isOn: $compact) {
                            Text("Compact Conversations")
                                .font(.system(size: 17))
                                .foregroundStyle(theme.textPrimary)
                        }
                        .tint(theme.accent)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 52)
                        AppCardDivider()
                        ColorPicker("Custom Accent", selection: accentBinding, supportsOpacity: false)
                            .font(.system(size: 17))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 15)
                            .frame(minHeight: 52)
                            .disabled(themePreset != "system")
                            .opacity(themePreset == "system" ? 1 : 0.5)
                        AppCardDivider()
                        ColorPicker("Conversation Background", selection: backgroundBinding, supportsOpacity: false)
                            .font(.system(size: 17))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 15)
                            .frame(minHeight: 52)
                            .disabled(themePreset != "system")
                            .opacity(themePreset == "system" ? 1 : 0.5)
                    }

                    AppSectionTitle("Theme Files")
                    AppSettingsCard {
                        Button { importingTheme = true } label: {
                            AppSettingsRow(title: "Import Theme", showsChevron: false)
                        }
                        .buttonStyle(.plain)
                        AppCardDivider()
                        Button { exportingTheme = true } label: {
                            AppSettingsRow(title: "Export Theme", showsChevron: false)
                        }
                        .buttonStyle(.plain)
                        AppCardDivider()
                        Button { resetAppearance() } label: {
                            AppSettingsRow(title: "Reset Appearance", showsChevron: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .fileImporter(isPresented: $importingTheme, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let opened = url.startAccessingSecurityScopedResource()
                defer { if opened { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                applyTheme(try ChatTheme.decode(file.read(upToCount: 16_385) ?? Data()))
            } catch {
                themeError = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: $exportingTheme,
            document: ChatTheme(appearance: themeMode, accent: accent, background: chatBackground, compact: compact),
            contentType: .json,
            defaultFilename: "Codex-Mobile-Theme.json"
        ) { result in
            if case .failure(let error) = result { themeError = error.localizedDescription }
        }
        .alert("Theme Error", isPresented: Binding(
            get: { themeError != nil }, set: { if !$0 { themeError = nil } }
        )) {
            Button("OK", role: .cancel) { themeError = nil }
        } message: {
            Text(themeError ?? "")
        }
    }

    private var modeControl: some View {
        HStack(spacing: 0) {
            ForEach(AppearanceMode.allCases) { mode in
                let selected = currentMode == mode
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        themeMode = mode.rawValue
                    }
                } label: {
                    Text(mode.title)
                        .font(.system(size: 16, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? selectedModeText : theme.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(theme.fieldStrong)
                                    .padding(3)
                                    .matchedGeometryEffect(id: "appearanceMode", in: modeHighlight)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("theme.\(mode.rawValue)")
            }
        }
        .padding(.horizontal, 3)
        .background(theme.field, in: Capsule())
    }

    private var selectedModeText: Color {
        theme.scheme == .dark ? .white : theme.textPrimary
    }

    private var themeRow: some View {
        HStack(spacing: 12) {
            Text("Theme")
                .font(.system(size: 17))
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: 8)
            ThemeSwatch(colors: currentPreset.swatches)
            Text(currentPreset.title)
                .font(.system(size: 17))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
        }
        .padding(.horizontal, 15)
        .frame(minHeight: 72)
        .contentShape(Rectangle())
    }

    private var accentBinding: Binding<Color> {
        Binding(
            get: { ChatTheme.color(accent) ?? theme.accent },
            set: { accent = ChatTheme.hex($0) }
        )
    }

    private var backgroundBinding: Binding<Color> {
        Binding(
            get: { ChatTheme.color(chatBackground) ?? theme.background },
            set: { chatBackground = ChatTheme.hex($0) }
        )
    }

    private func applyTheme(_ value: ChatTheme) {
        themeMode = value.appearance == "black" ? "dark" : value.appearance
        themePreset = "system"
        accent = value.accent
        chatBackground = value.background
        compact = value.compact
    }

    private func resetAppearance() {
        themeMode = "system"
        themePreset = "system"
        accent = "blue"
        chatBackground = ""
        compact = false
    }
}

// MARK: - Themes

struct ThemesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @AppStorage("themePreset") private var themePreset = "system"

    private var currentPreset: AppThemePreset {
        AppThemePreset(rawValue: themePreset) ?? .system
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Themes", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ThemePreviewView(preset: currentPreset, scheme: theme.scheme)
                        .padding(.top, 2)
                    AppSettingsCard {
                        ForEach(Array(AppThemePreset.allCases.enumerated()), id: \.offset) { index, preset in
                            themeRow(preset)
                            if index < AppThemePreset.allCases.count - 1 {
                                AppCardDivider(leading: 56)
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func themeRow(_ preset: AppThemePreset) -> some View {
        let selected = currentPreset == preset
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                themePreset = preset.rawValue
            }
        } label: {
            HStack(spacing: 12) {
                ThemeSwatch(colors: preset.swatches)
                Text(preset.title)
                    .font(.system(size: 18, weight: selected ? .medium : .regular))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 8)
                if selected {
                    ZStack {
                        Circle()
                            .fill(theme.accent.opacity(0.25))
                            .frame(width: 24, height: 24)
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(theme.accent)
                    }
                } else {
                    Circle()
                        .stroke(theme.textTertiary.opacity(0.7), lineWidth: 1.5)
                        .frame(width: 24, height: 24)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("themePreset.\(preset.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ThemeSwatch: View {
    let colors: [Color]
    var size: CGFloat = 16

    var body: some View {
        HStack(spacing: -size * 0.42) {
            if colors.count > 0 {
                Circle()
                    .fill(colors[0])
                    .overlay { Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75) }
                    .frame(width: size, height: size)
            }
            if colors.count > 1 {
                Circle().fill(colors[1]).frame(width: size, height: size)
            }
            if colors.count > 2 {
                Circle().fill(colors[2]).frame(width: size, height: size)
            }
        }
        .frame(height: size)
    }
}

struct ThemePreviewView: View {
    let preset: AppThemePreset
    let scheme: ColorScheme

    private enum TokenKind {
        case plain, keyword, type, string
    }

    private var palette: ThemePalette {
        ThemePalette(preset: preset, scheme: scheme)
    }

    var body: some View {
        let palette = self.palette
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Spacer(minLength: 60)
                Text("Help me improve the session screen. Show me what you find and explain the changes.")
                    .font(.system(size: 17))
                    .foregroundStyle(palette.userText)
                    .lineSpacing(4)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(palette.userBubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .padding(.horizontal, 18)

            FlowLayout(spacing: 4, lineSpacing: 5) {
                ForEach(Array(previewWords.enumerated()), id: \.offset) { _, word in
                    if word == "`SessionView.swift`" {
                        Text("SessionView.swift")
                            .font(.system(size: 16, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.inlineCodeText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                palette.inlineCodeBackground,
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                    } else {
                        Text(word)
                            .font(.system(size: 17))
                            .foregroundStyle(palette.textPrimary)
                    }
                }
            }
            .padding(.horizontal, 20)

            Text("The transcript and composer share the available height, so the keyboard is a useful stress test.")
                .font(.system(size: 17))
                .foregroundStyle(palette.textPrimary)
                .lineSpacing(5)
                .padding(.horizontal, 20)

            previewCode(palette)
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private var previewWords: [String] {
        ["I", "found", "the", "layout", "issue", "in", "`SessionView.swift`", "."]
    }

    private func previewCode(_ palette: ThemePalette) -> some View {
        let lines: [[(String, TokenKind)]] = [
            [("struct ", .keyword), ("SessionSummary", .type), (": ", .plain), ("Equatable", .type), (" {", .plain)],
            [("  ", .plain), ("var ", .keyword), ("title", .plain), (": ", .plain), ("String", .type)],
            [("  ", .plain), ("var ", .keyword), ("isRunning", .plain), (": ", .plain), ("Bool", .type)],
            [("  ", .plain), ("var ", .keyword), ("detail", .plain), (" = ", .plain), ("\"A deliberately long line", .string)],
            [("}", .plain)]
        ]
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(attributed(line, palette: palette))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.codeBackground)
        .clipped()
    }

    private func attributed(_ line: [(String, TokenKind)], palette: ThemePalette) -> AttributedString {
        var output = AttributedString()
        for (text, kind) in line {
            var part = AttributedString(text)
            part.font = .system(size: 15, weight: .regular, design: .monospaced)
            switch kind {
            case .plain: part.foregroundColor = palette.codeText
            case .keyword: part.foregroundColor = palette.codeKeyword
            case .type: part.foregroundColor = palette.codeType
            case .string: part.foregroundColor = palette.codeString
            }
            output += part
        }
        return output
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = proposal.width ?? bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Settings Detail Pages

struct SessionsSettingsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @AppStorage("historyFilter") private var historyFilterRaw = "recent"
    @AppStorage("compact") private var compact = false

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Sessions", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("History Source")
                    AppSettingsCard {
                        historyRow("Recent", value: "recent")
                        AppCardDivider()
                        historyRow("Archived", value: "archive")
                        if !model.usesWebGateway {
                            AppCardDivider()
                            historyRow("CLI History", value: "cli")
                        }
                    }

                    AppSectionTitle("Display")
                    AppSettingsCard {
                        Toggle(isOn: $compact) {
                            Text("Compact Conversations")
                                .font(.system(size: 17))
                                .foregroundStyle(theme.textPrimary)
                        }
                        .tint(theme.accent)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 52)
                    }

                    AppSectionTitle("Working Directory")
                    AppSettingsCard {
                        NavigationLink { ProjectView(model: model) } label: {
                            AppSettingsRow(
                                title: "Working Directory",
                                value: workingDirectoryLabel,
                                systemImage: "folder.fill",
                                iconColors: [appColor(0x59B7FF), appColor(0x3B86F2)]
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    AppSectionTitle("History")
                    AppSettingsCard {
                        Button {
                            Task {
                                await model.refreshThreads(
                                    query: "",
                                    archived: historyFilterRaw == "archive",
                                    rootHistory: historyFilterRaw == "cli" && !model.usesWebGateway
                                )
                            }
                        } label: {
                            AppSettingsRow(
                                title: "Refresh History",
                                systemImage: "arrow.clockwise",
                                iconColors: [appColor(0x9298FF), appColor(0x7278F0)],
                                showsChevron: false
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Text("Drafts and pinned conversations are stored locally on this device.")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.horizontal, 24)
                        .padding(.top, 16)
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var workingDirectoryLabel: String {
        model.workspacePath.isEmpty
            ? String(localized: "Server Default")
            : (model.workspacePath as NSString).lastPathComponent
    }

    private func historyRow(_ title: LocalizedStringKey, value: String) -> some View {
        let selected = historyFilterRaw == value
        return Button {
            historyFilterRaw = value
        } label: {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 17, weight: selected ? .medium : .regular))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 15)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct VoiceSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @AppStorage("voiceAutoRead") private var voiceAutoRead = false

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Voice", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("Voice")
                    AppSettingsCard {
                        Toggle(isOn: $voiceAutoRead) {
                            Text("Auto-read replies")
                                .font(.system(size: 17))
                                .foregroundStyle(theme.textPrimary)
                        }
                        .tint(theme.accent)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 52)
                    }
                    Text("When enabled, new Codex replies are spoken with the system voice. You can always use the speaker button under a reply, or the waveform button above the composer for dictation.")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, 24)
                        .padding(.top, 14)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct NotificationsSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @AppStorage("notifyApprovals") private var notifyApprovals = false

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Notifications", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("Alerts")
                    AppSettingsCard {
                        Toggle(isOn: $notifyApprovals) {
                            Text("Approval Alerts")
                                .font(.system(size: 17))
                                .foregroundStyle(theme.textPrimary)
                        }
                        .tint(theme.accent)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 52)
                    }
                    Text("In-app haptic and visual alerts appear when Codex requests approval. Remote push notifications require a server relay and are not configured.")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, 24)
                        .padding(.top, 14)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct ControlsSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Controls & Shortcuts", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("Controls")
                    AppSettingsCard {
                        SettingsInfoRow(
                            title: "New Conversation",
                            subtitle: "Use New Session in the drawer.",
                            systemImage: "square.and.pencil",
                            iconColors: [appColor(0x58C4F5), appColor(0x3A8FF0)]
                        )
                        AppCardDivider()
                        SettingsInfoRow(
                            title: "Search",
                            subtitle: "Open the drawer and tap the magnifying glass.",
                            systemImage: "magnifyingglass",
                            iconColors: [appColor(0x9298FF), appColor(0x7278F0)]
                        )
                        AppCardDivider()
                        SettingsInfoRow(
                            title: "Switch Model",
                            subtitle: "Tap + or ••• to choose a model.",
                            systemImage: "slider.horizontal.3",
                            iconColors: [appColor(0xBD93F9), appColor(0x8E6FE8)]
                        )
                        AppCardDivider()
                        SettingsInfoRow(
                            title: "Reasoning Effort",
                            subtitle: "Open + and choose Reasoning Effort.",
                            systemImage: "bolt.fill",
                            iconColors: [appColor(0xFFC857), appColor(0xF5A623)]
                        )
                        AppCardDivider()
                        SettingsInfoRow(
                            title: "Voice Input",
                            subtitle: "Use the microphone in the composer or choose Voice Input from •••.",
                            systemImage: "waveform",
                            iconColors: [appColor(0x9298FF), appColor(0x7278F0)]
                        )
                        AppCardDivider()
                        SettingsInfoRow(
                            title: "Car Mode",
                            subtitle: "Choose Car Mode from the ••• menu for large voice controls.",
                            systemImage: "car.fill",
                            iconColors: [appColor(0x66D9E8), appColor(0x45B8D8)]
                        )
                    }

                    AppSectionTitle("Gestures")
                    AppSettingsCard {
                        SettingsInfoRow(
                            title: "Open Drawer",
                            subtitle: "Swipe right from the left edge of the screen.",
                            systemImage: "rectangle.leadinghalf.inset.filled",
                            iconColors: [appColor(0xA6A6AA), appColor(0x7E7E82)]
                        )
                        AppCardDivider()
                        SettingsInfoRow(
                            title: "Close Drawer",
                            subtitle: "Swipe left, or choose a destination.",
                            systemImage: "rectangle.trailinghalf.inset.filled",
                            iconColors: [appColor(0xA6A6AA), appColor(0x7E7E82)]
                        )
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct AboutView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "About", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 14) {
                    AppSettingsCard {
                        VStack(spacing: 10) {
                            Image(systemName: "terminal.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 68, height: 68)
                                .background(
                                    LinearGradient(
                                        colors: [theme.accent, theme.accent.opacity(0.72)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                                )
                            Text("Codex Mobile")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Your Codex. Anywhere.")
                                .font(.system(size: 15))
                                .foregroundStyle(theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                    }

                    AppSectionTitle("Application")
                    AppSettingsCard {
                        SettingsValueRow(title: "Version", value: version)
                        AppCardDivider()
                        SettingsValueRow(title: "Build", value: build)
                        AppCardDivider()
                        SettingsValueRow(title: "Minimum iOS", value: "16.0")
                    }

                    AppSectionTitle("Connection")
                    AppSettingsCard {
                        SettingsValueRow(title: "Servers", value: model.server?.name ?? "—")
                        AppCardDivider()
                        SettingsValueRow(
                            title: "Connection Type",
                            value: model.server == nil ? "—" : (model.usesWebGateway ? "Web Gateway" : "App Server")
                        )
                        AppCardDivider()
                        SettingsValueRow(title: "Catalog Models", value: String(model.availableModels.count))
                    }

                    AppSettingsCard {
                        Link(destination: URL(string: "https://github.com/EventHorizon-13/codex-mobile")!) {
                            AppSettingsRow(
                                title: "GitHub Repository",
                                systemImage: "link",
                                iconColors: [appColor(0xA6A6AA), appColor(0x7E7E82)]
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Text("Codex Mobile is an independent Codex client.")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.top, 4)
                        .padding(.bottom, 16)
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

struct FeedbackView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var copied = false

    private var diagnostics: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        let connection = model.server == nil ? "Not connected" : (model.usesWebGateway ? "Web Gateway" : "App Server")
        return "Codex Mobile \(version) (\(build)) · iOS \(UIDevice.current.systemVersion) · \(connection)"
    }

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Send Feedback", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("Links")
                    AppSettingsCard {
                        Link(destination: URL(string: "https://github.com/EventHorizon-13/codex-mobile/issues")!) {
                            AppSettingsRow(
                                title: "Report an Issue",
                                systemImage: "exclamationmark.bubble.fill",
                                iconColors: [appColor(0xFF7878), appColor(0xF05656)]
                            )
                        }
                        .buttonStyle(.plain)
                        AppCardDivider()
                        Link(destination: URL(string: "https://github.com/EventHorizon-13/codex-mobile")!) {
                            AppSettingsRow(
                                title: "Source & Releases",
                                systemImage: "link",
                                iconColors: [appColor(0x5AA8FF), appColor(0x3A8BF4)]
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    AppSectionTitle("Diagnostics")
                    AppSettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(diagnostics)
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundStyle(theme.textSecondary)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = diagnostics
                                copied = true
                            } label: {
                                Text(copied ? "Copied" : "Copy Diagnostics")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(copied ? theme.textSecondary : theme.accent)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(theme.field, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .task(id: copied) {
                                guard copied else { return }
                                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                                copied = false
                            }
                        }
                        .padding(16)
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct PrivacyPolicyView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @AppStorage("appLock") private var appLock = false
    @State private var clearing = false

    var body: some View {
        VStack(spacing: 0) {
            AppPageHeader(title: "Privacy Policy", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AppSectionTitle("Security")
                    AppSettingsCard {
                        Toggle(isOn: $appLock) {
                            Text("Require Device Authentication")
                                .font(.system(size: 17))
                                .foregroundStyle(theme.textPrimary)
                        }
                        .tint(theme.accent)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 52)
                    }

                    AppSectionTitle("Local Data")
                    AppSettingsCard {
                        Stepper(value: $model.cacheLimitMB, in: 32...2048, step: 32) {
                            HStack {
                                Text("Cache Limit")
                                    .font(.system(size: 17))
                                    .foregroundStyle(theme.textPrimary)
                                Spacer(minLength: 8)
                                Text("\(model.cacheLimitMB) MB")
                                    .font(.system(size: 16))
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                        .tint(theme.accent)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 64)
                        .accessibilityIdentifier("settings.cache")
                        AppCardDivider()
                        Button(role: .destructive) {
                            clearing = true
                        } label: {
                            Text("Clear Local Cache")
                                .font(.system(size: 17))
                                .foregroundStyle(model.server == nil ? theme.textTertiary : theme.destructive)
                                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                                .padding(.horizontal, 15)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.server == nil)
                    }
                    Text("Only the current connection’s local cache is cleared. Drafts, queued messages and server history are kept.")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Drafts and pinned conversations are stored only on this device in a local SQLite database. Server credentials are stored in the iOS Keychain.")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.textSecondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                    policySection(
                        "Connections",
                        "Codex Mobile connects only to the servers you configure. It does not include analytics, advertising SDKs, or third-party tracking."
                    )
                    policySection(
                        "Conversation Content",
                        "Messages, attachments, and tool output are sent only to your configured Codex server. Data handling on that server follows its own policies."
                    )
                    policySection(
                        "Deleting Data",
                        "Removing a server deletes its saved credential from Keychain. Deleting the app removes local drafts, pins, and settings from this device."
                    )
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("Clear Local Cache?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear Local Cache", role: .destructive) { model.clearCache() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func policySection(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            AppSectionTitle(title)
            AppSettingsCard {
                Text(text)
                    .font(.system(size: 15))
                    .foregroundStyle(theme.textSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Reusable Rows

struct SettingsInfoRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    var systemImage: String? = nil
    var iconColors: [Color] = []
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if let systemImage {
                AppIconBadge(systemName: systemImage, colors: iconColors)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct SettingsValueRow: View {
    let title: LocalizedStringKey
    let value: String
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 16))
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 16))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 15)
        .frame(minHeight: 52)
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}

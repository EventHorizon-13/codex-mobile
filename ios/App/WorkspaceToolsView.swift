import CodexProtocol
import SwiftUI
import PDFKit
import ImageIO

struct WorkspaceToolsView: View {
    enum Mode: String, CaseIterable { case files, changes }

    @ObservedObject var model: WorkspaceModel
    let root: String
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.files

    var body: some View {
        NavigationStack {
            Group {
                switch mode {
                case .files: DirectoryContents(model: model, root: root, directory: root)
                case .changes: GitChangesView(model: model, root: root)
                }
            }
            .navigationTitle("Workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Workspace", selection: $mode) {
                        Text("Files").tag(Mode.files)
                        Text("Changes").tag(Mode.changes)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct DirectoryContents: View {
    struct Entry: Identifiable {
        let id: String
        let directory: Bool

        init?(_ raw: JSONValue) {
            guard let name = raw["fileName"].string, !name.isEmpty,
                  !name.contains("/"), name != ".", name != ".." else { return nil }
            id = name
            directory = raw["isDirectory"].boolean == true
        }
    }

    @ObservedObject var model: WorkspaceModel
    let root: String
    let directory: String
    @State private var entries: [Entry] = []
    @State private var error: String?
    @State private var loading = true
    @State private var query = ""
    @AppStorage("workspace.showHiddenFiles") private var showHiddenFiles = false

    var body: some View {
        List {
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.secondary) }
            ForEach(entries.filter { (showHiddenFiles || !$0.id.hasPrefix(".")) && (query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)) }) { entry in
                NavigationLink {
                    let next = directory.hasSuffix("/") ? directory + entry.id : directory + "/" + entry.id
                    if entry.directory {
                        DirectoryContents(model: model, root: root, directory: next)
                            .navigationTitle(entry.id)
                    } else {
                        WorkspaceFilePreview(model: model, root: root, path: next, name: entry.id)
                    }
                } label: {
                    Label(entry.id, systemImage: entry.directory ? "folder" : "doc")
                }
            }
        }
        .searchable(text: $query, prompt: "Filter Files")
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Toggle("Hidden Files", isOn: $showHiddenFiles) } }
        .task(id: directory) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let response = try await model.rpc("fs/readDirectory", ["cwd": .string(root), "path": .string(directory)])
            entries = response["entries"].array.compactMap(Entry.init).sorted {
                $0.directory == $1.directory ? $0.id.localizedStandardCompare($1.id) == .orderedAscending : $0.directory
            }
        } catch { self.error = error.localizedDescription }
    }
}

private struct WorkspaceFilePreview: View {
    @ObservedObject var model: WorkspaceModel
    let root: String
    let path: String
    let name: String
    @State private var data: Data?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let error {
                Text(error).foregroundStyle(.secondary).padding()
            } else if let data {
                if name.lowercased().hasSuffix(".pdf"), let document = PDFDocument(data: data) {
                    NativePDFPreview(document: document).frame(height: 600)
                } else if let image = thumbnail(data) {
                    Image(uiImage: image).resizable().scaledToFit().padding()
                } else if !data.contains(0), let text = String(data: data, encoding: .utf8) {
                    HighlightedSourceView(text: text, language: (name as NSString).pathExtension)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                } else {
                    Text("This file has no text or image preview.").foregroundStyle(.secondary).padding()
                }
            } else {
                ProgressView().padding()
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: path) {
            do {
                let response = try await model.rpc("fs/readFile", ["cwd": .string(root), "path": .string(path)])
                guard let encoded = response["dataBase64"].string, let bytes = Data(base64Encoded: encoded) else {
                    throw AppServerConnection.Failure.malformed
                }
                data = bytes
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct GitChangesView: View {
    @ObservedObject var model: WorkspaceModel
    let root: String
    @State private var status = JSONValue.null
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.secondary) }
            if let branch = status["branch"].string { Label(branch, systemImage: "arrow.branch") }
            if status["truncated"].boolean == true { Text("The server limited the change list.").foregroundStyle(.secondary) }
            changes("Staged", key: "staged", side: "staged")
            changes("Unstaged", key: "unstaged", side: "unstaged")
            changes("Conflicts", key: "conflicted", side: "unstaged")
            changes("Untracked", key: "untracked", side: nil)
            if !loading && error == nil && ["staged", "unstaged", "conflicted", "untracked"].allSatisfy({
                status[$0].array.isEmpty
            }) { Text("No changes").foregroundStyle(.secondary) }
        }
        .task(id: root) { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder
    private func changes(_ heading: LocalizedStringKey, key: String, side: String?) -> some View {
        let paths = status[key].array.compactMap { $0["path"].string ?? $0.string }
        if !paths.isEmpty {
            Section(heading) {
                ForEach(Array(paths.enumerated()), id: \.offset) { entry in
                    if let side {
                        NavigationLink(entry.element) {
                            GitDiffPreview(model: model, root: root, path: entry.element, side: side)
                        }
                    } else {
                        Text(entry.element).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do { status = try await model.rpc("git/status", ["cwd": .string(root)]) }
        catch { self.error = error.localizedDescription }
    }
}

private struct GitDiffPreview: View {
    @ObservedObject var model: WorkspaceModel
    let root: String
    let path: String
    let side: String
    @State private var patch: String?
    @State private var error: String?
    @State private var truncated = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let error { Text(error).foregroundStyle(.secondary) }
                else if let patch {
                    if truncated { Text("The server limited this diff.").foregroundStyle(.secondary) }
                    if patch.isEmpty { Text("No changes").foregroundStyle(.secondary) }
                    else { DiffPresentationView(patch: patch) }
                } else { ProgressView() }
            }.padding()
        }
        .navigationTitle(path)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let response = try await model.rpc("git/diff", ["cwd": .string(root), "path": .string(path),
                                                                "side": .string(side)])
                patch = response["patch"].string ?? ""
                truncated = response["truncated"].boolean == true
            } catch { self.error = error.localizedDescription }
        }
    }
}


private func thumbnail(_ data: Data) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true
          ] as CFDictionary) else { return nil }
    return UIImage(cgImage: image)
}

private struct NativePDFPreview: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}

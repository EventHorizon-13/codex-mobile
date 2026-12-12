import AVFoundation
import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceAttachmentSource { case camera, photos, files }

struct WorkspaceAttachmentPickerButtons: View {
    @Binding var selection: WorkspaceAttachmentSource?

    var body: some View {
        Button { selection = .camera } label: { Label("Camera", systemImage: "camera") }
            .accessibilityIdentifier("composer.camera")
        Button { selection = .photos } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            .accessibilityIdentifier("composer.photos")
        Button { selection = .files } label: { Label("Files", systemImage: "folder") }
            .accessibilityIdentifier("composer.files")
    }
}

extension View {
    @MainActor
    func workspaceAttachmentPicker(model: WorkspaceModel, selection: Binding<WorkspaceAttachmentSource?>) -> some View {
        modifier(AttachmentPicker(model: model, selection: selection))
    }
}

struct WorkspaceAttachmentPreview: View {
    @ObservedObject var model: WorkspaceModel

    var body: some View {
        if model.importingAttachment {
            ProgressView("Preparing Attachment…").font(.caption).padding(.horizontal, 12)
        } else if let item = model.attachment {
            HStack(spacing: 10) {
                if let bytes = item.imageData, let image = UIImage(data: bytes) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: item.document?.mimeType == "application/pdf" ? "doc.richtext" : "doc")
                        .font(.title3).foregroundStyle(.primary).frame(width: 42, height: 46)
                        .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.document?.name ?? String(localized: "Photo"))
                        .font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if let progress = model.attachmentProgress {
                        ProgressView(value: progress)
                    } else {
                        HStack(spacing: 6) {
                            Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(item.data.count), countStyle: .file))
                            if item.document != nil && !model.usesWebGateway && model.mobileCapabilities["attachments"]?.boolean != true {
                                Text("Sent as text")
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Button { model.attachment = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                        .symbolRenderingMode(.hierarchical).frame(width: 44, height: 44)
                }
                .disabled(model.busy).accessibilityLabel("Remove Attachment")
                .accessibilityIdentifier("composer.removeAttachment")
            }
            .padding(.leading, 12).padding(.top, 8)
        }
    }
}

private struct AttachmentPicker: ViewModifier {
    @ObservedObject var model: WorkspaceModel
    @Binding var selection: WorkspaceAttachmentSource?
    @State private var context = UUID()
    @State private var armed = false
    @State private var next: WorkspaceAttachmentSource?
    @State private var replacing = false
    @State private var library = false
    @State private var files = false
    @State private var camera = false
    @State private var photo: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .onChange(of: selection) { source in
                guard let source else { return }
                selection = nil
                guard !model.busy && !model.importingAttachment else { model.report(AttachmentIssue.busy); return }
                guard model.state == .ready && !model.readOnlyAccount && model.selected?.readOnly != true else {
                    model.report(AttachmentIssue.changed)
                    return
                }
                context = UUID()
                if model.attachment != nil {
                    next = source
                    replacing = true
                } else { present(source) }
            }
            .confirmationDialog("Replace Attachment?", isPresented: $replacing, titleVisibility: .visible) {
                Button("Choose Replacement") { if let next { present(next) } }
                Button("Cancel", role: .cancel) { next = nil }
            } message: {
                Text("One attachment per message. Your original stays until the new attachment is ready.")
            }
            .photosPicker(isPresented: $library, selection: $photo, matching: .images, preferredItemEncoding: .current)
            .onChange(of: photo) { item in
                guard let item else { return }
                photo = nil
                load {
                    guard let selected = try await item.loadTransferable(type: SelectedPhoto.self) else {
                        throw AttachmentIssue.image
                    }
                    return selected.attachment
                }
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let choices):
                    guard let url = choices.first else { return }
                    load { try AttachmentReader.document(url) }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { model.report(error) }
                }
            }
            .fullScreenCover(isPresented: $camera) {
                SystemCamera { image in
                    camera = false
                    if let image {
                        load {
                            guard let data = image.jpegData(compressionQuality: 0.95) else { throw AttachmentIssue.image }
                            return try AttachmentReader.photo(data)
                        }
                    }
                }.ignoresSafeArea()
            }
            .onChange(of: model.server?.id) { _ in invalidate() }
            .onChange(of: model.selected?.id) { _ in invalidate() }
            .onChange(of: model.state) { state in if state != .ready { invalidate() } }
    }

    private func invalidate() {
        context = UUID()
        armed = false
        next = nil
        library = false
        camera = false
        files = false
        replacing = false
        photo = nil
        model.importingAttachment = false
    }

    private func present(_ choice: WorkspaceAttachmentSource) {
        armed = true
        switch choice {
        case .photos: library = true
        case .files: files = true
        case .camera:
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                model.report(AttachmentIssue.camera)
                return
            }
            let ticket = context
            Task {
                let permitted = await AVCaptureDevice.requestAccess(for: .video)
                guard ticket == context else { return }
                if permitted { camera = true } else { model.report(AttachmentIssue.camera) }
            }
        }
    }

    private func load(_ operation: @escaping @Sendable () async throws -> DraftAttachment) {
        guard armed else { return }
        armed = false
        let ticket = context
        let server = model.server?.id, thread = model.selected?.id
        model.importingAttachment = true
        Task {
            defer { if ticket == context { model.importingAttachment = false } }
            do {
                let attachment = try await Task.detached(priority: .userInitiated) { try await operation() }.value
                guard ticket == context, server == model.server?.id, thread == model.selected?.id,
                      model.state == .ready, !model.busy else { throw AttachmentIssue.changed }
                if let document = attachment.document, !model.usesWebGateway, model.mobileCapabilities["attachments"]?.boolean != true {
                    _ = try document.textPart(uploadedPath: nil)
                }
                model.attachment = attachment
            } catch {
                if ticket == context { model.report(error) }
            }
        }
    }
}

// PhotosPicker supplies a temporary representation for only the chosen asset.
// Read and downsample inside its lifetime, never requesting photo-library access.
private struct SelectedPhoto: Transferable {
    let attachment: DraftAttachment

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            let bytes = try AttachmentReader.bytes(file.file, photo: true)
            return SelectedPhoto(attachment: try AttachmentReader.photo(bytes))
        }
    }
}

// NSFileCoordinator invokes its accessor synchronously, possibly on another
// queue. Only the accessor writes; the caller reads after coordinate returns.
private final class CoordinatedRead: @unchecked Sendable {
    var value: Result<DraftAttachment, Error>?
}

private enum AttachmentReader {
    static func bytes(_ url: URL, photo: Bool) throws -> Data {
        guard url.isFileURL else { throw AttachmentIssue.invalid }
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true else { throw AttachmentIssue.invalid }
        let limit = photo ? 32 * 1024 * 1024 : AttachedFile.maximum
        let failure: AttachmentIssue = photo ? .image : .size
        guard (meta.fileSize ?? 0) <= limit else { throw failure }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var data = Data()
        while let page = try reader.read(upToCount: 256 * 1024), !page.isEmpty {
            try Task.checkCancellation()
            guard data.count + page.count <= limit else { throw failure }
            data.append(page)
        }
        guard !data.isEmpty else { throw AttachmentIssue.invalid }
        return data
    }

    static func document(_ url: URL) throws -> DraftAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var issue: NSError?
        let selected = CoordinatedRead()
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &issue) { source in
            selected.value = Result {
                let type = try source.resourceValues(forKeys: [.contentTypeKey]).contentType
                    ?? UTType(filenameExtension: url.pathExtension) ?? .data
                let media = type.conforms(to: .image) && !type.conforms(to: .svg)
                let body = try bytes(source, photo: media)
                if media { return try photo(body) }
                let file = AttachedFile(name: url.lastPathComponent,
                                        mimeType: type.preferredMIMEType ?? "application/octet-stream",
                                        data: body)
                try file.validate()
                return DraftAttachment(document: file)
            }
        }
        if let issue { throw issue }
        guard let result = selected.value else { throw AttachmentIssue.invalid }
        return try result.get()
    }

    static func photo(_ data: Data) throws -> DraftAttachment {
        guard data.count <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw AttachmentIssue.image }
        // Re-encode pixels only (no GPS/EXIF); leave space for text and JSON in the 1 MiB Bridge envelope.
        for dimension in [1600, 1200, 960, 720] {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: dimension,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary) else { throw AttachmentIssue.image }
            let output = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw AttachmentIssue.image }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw AttachmentIssue.image }
            if output.length <= 550_000 { return DraftAttachment(data: output as Data) }
        }
        throw AttachmentIssue.image
    }
}

private struct SystemCamera: UIViewControllerRepresentable {
    let completion: @MainActor (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.cameraCaptureMode = .photo
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: @MainActor (UIImage?) -> Void
        init(completion: @escaping @MainActor (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            completion(info[.originalImage] as? UIImage)
        }
    }
}

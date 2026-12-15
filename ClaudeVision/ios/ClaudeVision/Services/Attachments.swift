import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Something the user attached to a message: a picture from the library or camera, or any file.
struct ChatAttachment: Identifiable {
    let id = UUID()
    let name: String
    let mime: String
    /// The bytes to send. Empty on copies kept in the transcript.
    let data: Data
    let thumbnail: UIImage?

    var isImage: Bool { mime.hasPrefix("image/") }

    /// The version kept in the chat history: no file contents, just what is needed to draw it.
    var forTranscript: ChatAttachment { ChatAttachment(name: name, mime: mime, data: Data(), thumbnail: thumbnail) }
}

enum AttachmentMaker {
    /// Matches the server's limit per file.
    static let maxBytes = 25_000_000
    static let maxCount = 10

    /// A JPEG no wider than 2048 px: plenty for a model to read, small enough to upload on cellular.
    static func photo(_ image: UIImage, name: String = "Photo.jpg") -> ChatAttachment? {
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 2048 / max(longest, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = resized.jpegData(compressionQuality: 0.85) else { return nil }
        return ChatAttachment(name: name, mime: "image/jpeg", data: data, thumbnail: thumbnail(of: resized))
    }

    static func photo(data: Data, name: String = "Photo.jpg") -> ChatAttachment? {
        UIImage(data: data).flatMap { photo($0, name: name) }
    }

    /// Reads a file picked in Files (needs the security-scoped access the picker grants).
    static func file(at url: URL) throws -> ChatAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else { throw AttachmentError.tooBig(url.lastPathComponent) }
        let data = try Data(contentsOf: url)
        let type = UTType(filenameExtension: url.pathExtension)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        // A picture picked as a file is treated like a photo, so it shows as one.
        if type?.conforms(to: .image) == true, let image = UIImage(data: data), data.count > 3_000_000 || !["jpg", "jpeg", "png"].contains(url.pathExtension.lowercased()),
           let made = photo(image, name: url.deletingPathExtension().lastPathComponent + ".jpg") { return made }
        return ChatAttachment(name: url.lastPathComponent, mime: mime, data: data,
                              thumbnail: type?.conforms(to: .image) == true ? UIImage(data: data).flatMap(thumbnail(of:)) : nil)
    }

    private static func thumbnail(of image: UIImage) -> UIImage? {
        let side: CGFloat = 480
        let scale = min(1, side / max(max(image.size.width, image.size.height), 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

enum AttachmentError: LocalizedError {
    case tooBig(String)
    var errorDescription: String? {
        switch self {
        case .tooBig(let name): return "\"\(name)\" is over \(AttachmentMaker.maxBytes / 1_000_000) MB, too big to send."
        }
    }
}

// MARK: - Camera

/// The system camera, for "Take Photo".
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

// MARK: - Views

/// Attachments waiting to be sent, above the message field (like iMessage).
struct AttachmentTray: View {
    @Binding var items: [ChatAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    ZStack(alignment: .topTrailing) {
                        AttachmentThumb(item: item, size: 64)
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { items.removeAll { $0.id == item.id } }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 20))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.black.opacity(0.65))
                        }
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("Remove \(item.name)")
                    }
                    .padding(.top, 6).padding(.trailing, 6)
                }
            }
        }
        .frame(height: 76)
    }
}

/// A square preview: the picture itself, or a document icon with the file name.
struct AttachmentThumb: View {
    let item: ChatAttachment
    let size: CGFloat

    var body: some View {
        Group {
            if let image = item.thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "doc.fill").font(.system(size: size * 0.34)).foregroundStyle(.white.opacity(0.9))
                    Text(item.name).font(.system(size: 9)).lineLimit(2).multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.8)).padding(.horizontal, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.12))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Attachments inside a chat bubble: pictures as pictures, other files as a name chip.
struct AttachmentStrip: View {
    let items: [ChatAttachment]
    let trailing: Bool

    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            ForEach(items) { item in
                if item.isImage, let image = item.thumbnail {
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                        .frame(maxWidth: 240, maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.fill").font(.system(size: 18)).foregroundStyle(.white.opacity(0.9))
                        Text(item.name).font(.system(size: 15)).foregroundStyle(.white).lineLimit(1)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .liquidGlass(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Color.white.opacity(0.12))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
    }
}

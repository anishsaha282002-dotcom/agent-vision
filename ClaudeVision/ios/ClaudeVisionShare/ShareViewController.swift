import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// "Send to Agent" in the share sheet: a link, some text, a photo or a file goes to your assistant on the Mac,
/// with an optional note of what you want done with it.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

@MainActor
final class ShareModel: ObservableObject {
    let context: NSExtensionContext?
    @Published var note = ""
    @Published var summary = "Loading…"
    @Published var sending = false
    @Published var error: String?
    @Published var agent = SharedConnection.load()?.agent ?? "Agent"
    private var text: [String] = []
    private var files: [(name: String, data: Data, mime: String)] = []

    init(context: NSExtensionContext?) { self.context = context }

    func load() async {
        var parts: [String] = []
        for item in (context?.inputItems as? [NSExtensionItem]) ?? [] {
            if let t = item.attributedContentText?.string, !t.isEmpty { text.append(t) }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier), let data = await data(provider, UTType.image) {
                    files.append((name: "photo-\(files.count + 1).jpg", data: data, mime: "image/jpeg")); parts.append("a photo")
                } else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier), let data = await data(provider, UTType.pdf) {
                    files.append((name: "document-\(files.count + 1).pdf", data: data, mime: "application/pdf")); parts.append("a PDF")
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier), let u = await load(provider, UTType.url) as? URL {
                    if u.isFileURL, let d = try? Data(contentsOf: u), d.count < 20_000_000 {
                        files.append((name: u.lastPathComponent, data: d, mime: "application/octet-stream")); parts.append(u.lastPathComponent)
                    } else { text.append(u.absoluteString); parts.append("a link") }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), let t = await load(provider, UTType.plainText) as? String {
                    text.append(t); parts.append("some text")
                }
            }
        }
        summary = parts.isEmpty ? "Nothing to send." : "Sending " + Array(Set(parts)).sorted().joined(separator: ", ")
        if SharedConnection.load() == nil { error = "Open the app once and connect to your Mac first." }
    }

    private func load(_ p: NSItemProvider, _ t: UTType) async -> NSSecureCoding? {
        await withCheckedContinuation { c in p.loadItem(forTypeIdentifier: t.identifier, options: nil) { item, _ in c.resume(returning: item) } }
    }

    private func data(_ p: NSItemProvider, _ t: UTType) async -> Data? {
        let item = await load(p, t)
        if let d = item as? Data { return d }
        if let u = item as? URL { return try? Data(contentsOf: u) }
        if let i = item as? UIImage { return i.jpegData(compressionQuality: 0.85) }
        return nil
    }

    func send() async {
        guard let connection = SharedConnection.load() else { return }
        sending = true; error = nil
        var message = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { message += (message.isEmpty ? "" : "\n\n") + "Shared from the share sheet:\n" + text.joined(separator: "\n") }
        if message.isEmpty { message = "I shared this with you." }
        do {
            try await ChannelClient(connection: connection).upload(text: message, files: files)
            context?.completeRequest(returningItems: nil)
        } catch {
            self.error = error.localizedDescription
            sending = false
        }
    }

    func cancel() { context?.cancelRequest(withError: NSError(domain: "visionclaude.share", code: 0)) }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(model.summary) }
                Section("What should \(model.agent) do with it?") {
                    TextField("Optional, e.g. summarise this", text: $model.note, axis: .vertical).lineLimit(1...5)
                }
                if let e = model.error { Section { Text(e).foregroundStyle(.red) } }
            }
            .navigationTitle("Send to \(model.agent)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    if model.sending { ProgressView() } else { Button("Send") { Task { await model.send() } }.bold() }
                }
            }
        }
    }
}

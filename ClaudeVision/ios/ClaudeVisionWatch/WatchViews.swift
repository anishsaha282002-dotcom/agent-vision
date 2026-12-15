import SwiftUI

struct WatchRoot: View {
    @ObservedObject var model: WatchModel

    var body: some View {
        NavigationStack {
            if let a = model.approvals.first {
                ApprovalPage(model: model, approval: a)
            } else {
                HomePage(model: model)
            }
        }
    }
}

/// The two-button permission request: what Claude wants to do, Approve and Deny. A risky command asks twice.
struct ApprovalPage: View {
    @ObservedObject var model: WatchModel
    let approval: Approval
    @State private var confirming = false

    private var tint: Color { approval.risk == .high ? .red : .orange }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Label(approval.title, systemImage: approval.symbol)
                    .font(.headline).foregroundStyle(tint).multilineTextAlignment(.center)
                if model.approvals.count > 1 { Text("1 of \(model.approvals.count)").font(.caption2).foregroundStyle(.secondary) }
                if !approval.detail.isEmpty {
                    Text(approval.detail).font(.system(.caption2, design: .monospaced)).lineLimit(6)
                        .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
                Button {
                    if approval.risk == .high && !confirming {
                        confirming = true
                        Task { try? await Task.sleep(for: .seconds(4)); confirming = false }
                    } else {
                        Task { await model.answer(approval, .allow) }
                    }
                } label: {
                    Text(confirming ? "Tap again to run it" : "Approve").frame(maxWidth: .infinity)
                }
                .tint(.green).buttonStyle(.borderedProminent)
                Button(role: .destructive) { Task { await model.answer(approval, .deny) } } label: {
                    Text("Deny").frame(maxWidth: .infinity)
                }
                .tint(.red).buttonStyle(.bordered)
            }
        }
        .containerBackground(tint.gradient, for: .navigation)
        .id(approval.id)
        .onChange(of: approval.id) { _, _ in confirming = false }
    }
}

struct HomePage: View {
    @ObservedObject var model: WatchModel
    @State private var asking = false
    @State private var noting = false
    @State private var text = ""

    private var status: (String, Color) {
        switch model.link {
        case .direct: return ("Mac connected", .green)
        case .phone: return ("Through iPhone", .yellow)
        case .none: return ("Not connected", .red)
        }
    }

    var body: some View {
        List {
            Label(status.0, systemImage: "circle.fill").font(.caption2).foregroundStyle(status.1)
                .listRowBackground(Color.clear)
            Button { text = ""; asking = true } label: { Label("Ask \(model.agent)", systemImage: "sparkles") }
            Button { text = ""; noting = true } label: { Label("Take a note", systemImage: "note.text") }
            Button { Task { await model.send("listen") } } label: { Label("Listen on iPhone", systemImage: "mic.fill") }
            Button { Task { await model.send("meeting") } } label: { Label("Meeting notes", systemImage: "person.2.wave.2") }
            if model.busy { ProgressView().frame(maxWidth: .infinity) }
            if let r = model.reply { Text(r).font(.footnote).listRowBackground(Color.clear) }
        }
        .navigationTitle(model.agent)
        .sheet(isPresented: $asking) { entry("Ask", "ask", $asking) }
        .sheet(isPresented: $noting) { entry("Note", "note", $noting) }
    }

    /// Dictation, scribble or the keyboard: the watch's own text entry.
    private func entry(_ title: String, _ command: String, _ shown: Binding<Bool>) -> some View {
        VStack {
            TextField(title, text: $text)
                .submitLabel(.send)
                .onSubmit {
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    shown.wrappedValue = false
                    if !t.isEmpty { Task { await model.send(command, text: t) } }
                }
        }
    }
}

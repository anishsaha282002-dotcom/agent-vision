import SwiftUI

/// The permission request from Claude, floating above the message field: what it wants to do, then two big buttons.
struct ApprovalBar: View {
    @ObservedObject var center: ApprovalCenter

    var body: some View {
        VStack(spacing: 8) {
            if let a = center.pending.first {
                card(a)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let result = center.lastResult {
                Text(result)
                    .scaledFont(12, weight: .medium).foregroundStyle(Color.ink.opacity(0.7))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .liquidGlassCapsule()
                    .padding(.bottom, 6)
                    .task { try? await Task.sleep(for: .seconds(3)); center.clearResult() }
            }
        }
        .animation(.spring(duration: 0.3), value: center.pending)
    }

    private func tint(_ a: Approval) -> Color { a.risk == .high ? .red : Color.anthropicOrange }

    private func card(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: a.symbol).scaledFont(17).foregroundStyle(tint(a))
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.title).scaledFont(15, weight: .semibold).foregroundStyle(Color.ink)
                    Text(center.pending.count > 1 ? "Claude is asking · 1 of \(center.pending.count)" : "Claude is asking")
                        .scaledFont(11).foregroundStyle(Color.ink.opacity(0.6))
                }
                Spacer(minLength: 0)
            }
            if !a.detail.isEmpty {
                Text(a.detail)
                    .scaledFont(12, design: .monospaced).foregroundStyle(Color.ink.opacity(0.85))
                    .lineLimit(4).multilineTextAlignment(.leading)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 10) {
                Button { Task { await center.answer(a.id, .deny) } } label: {
                    Label("Deny", systemImage: "xmark").scaledFont(15, weight: .semibold).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .foregroundStyle(.red)
                .liquidGlass(Capsule(), tint: Color.red.opacity(0.18), interactive: true)
                Button { Task { await center.answer(a.id, .allow) } } label: {
                    Label("Approve", systemImage: "checkmark").scaledFont(15, weight: .semibold).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .foregroundStyle(.green)
                .liquidGlass(Capsule(), tint: Color.green.opacity(0.22), interactive: true)
            }
        }
        .padding(14)
        .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous), tint: tint(a).opacity(0.14))
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
    }
}

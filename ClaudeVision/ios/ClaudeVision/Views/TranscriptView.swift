import SwiftUI

struct TranscriptView: View {
    let messages: [TranscriptMessage]
    /// Shown above replies: the wake word, so it matches whatever you call your assistant.
    var assistantName: String = "Assistant"

    /// Same sender and same assistant back to back counts as one run (like iMessage).
    private func sameRun(_ a: TranscriptMessage, _ b: TranscriptMessage) -> Bool {
        a.role == b.role && a.speaker == b.speaker
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                GlassGroup(spacing: 14) {
                    // 2 pt inside a run, 10 pt between runs, like iMessage.
                    LazyVStack(spacing: 0) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            let first = index == 0 || !sameRun(messages[index - 1], message)
                            let last = index == messages.count - 1 || !sameRun(message, messages[index + 1])
                            MessageBubble(message: message, assistantName: assistantName,
                                          isFirstInRun: first, isLastInRun: last)
                                .padding(.top, index == 0 ? 0 : (first ? 10 : 2))
                                .id(message.id)
                        }
                    }
                }
                .padding(.vertical, 12)
            }
            .onChange(of: messages.count) { _, _ in
                if let last = messages.last {
                    withAnimation(.easeOut(duration: 0.3)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }
}

/// iMessage metrics: 17 pt text, 12 × 7 pt inside the bubble, 18 pt corners with a small
/// tail corner only on the last bubble of a run, bubbles never wider than about 3/4 of the screen.
struct MessageBubble: View {
    let message: TranscriptMessage
    var assistantName: String = "Assistant"
    var isFirstInRun: Bool = true
    var isLastInRun: Bool = true

    private var isUser: Bool { message.role == .user }

    private var bubbleShape: UnevenRoundedRectangle {
        let tail: CGFloat = isLastInRun ? 5 : 18
        return UnevenRoundedRectangle(
            topLeadingRadius: 18,
            bottomLeadingRadius: isUser ? 18 : tail,
            bottomTrailingRadius: isUser ? tail : 18,
            topTrailingRadius: 18,
            style: .continuous)
    }

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 2) {
            // Who is speaking, once per run and outside the bubble. Your own messages need no label.
            if !isUser && isFirstInRun {
                Text(message.speaker ?? assistantName)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.cyan)
                    .padding(.horizontal, 12)
            }

            if !message.attachments.isEmpty {
                AttachmentStrip(items: message.attachments, trailing: isUser)
                    .padding(.leading, isUser ? 64 : 0)
                    .padding(.trailing, isUser ? 0 : 64)
            }

            if !message.text.isEmpty { HStack(spacing: 0) {
                if isUser { Spacer(minLength: 64) }

                VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                    Text(message.text)
                        .font(.system(size: 17))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if !message.toolCalls.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 10))
                                .foregroundColor(.purple)
                            ForEach(message.toolCalls.prefix(2), id: \.name) { tool in
                                Text(tool.name)
                                    .font(.system(size: 11))
                                    .foregroundColor(.purple)
                            }
                            if message.toolCalls.count > 2 {
                                Text("+\(message.toolCalls.count - 2)")
                                    .font(.system(size: 11))
                                    .foregroundColor(.gray)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .liquidGlass(bubbleShape, tint: isUser ? Color.anthropicOrange.opacity(0.55) : Color.indigo.opacity(0.35))

                if !isUser { Spacer(minLength: 64) }
            } }
        }
    }
}

// Rounded corner helper
extension View {
    func cornerRadius(_ radius: CGFloat, corners: UIRectCorner) -> some View {
        clipShape(RoundedCornerShape(radius: radius, corners: corners))
    }
}

struct RoundedCornerShape: Shape {
    var radius: CGFloat
    var corners: UIRectCorner

    func path(in rect: CGRect) -> Path {
        let path = UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(path.cgPath)
    }
}

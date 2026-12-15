import SwiftUI

struct TranscriptView: View {
    let messages: [TranscriptMessage]
    /// Shown above replies: the wake word, so it matches whatever you call your assistant.
    var assistantName: String = "Assistant"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                GlassGroup(spacing: 14) {
                    LazyVStack(spacing: 8) {
                        ForEach(messages) { message in
                            MessageBubble(message: message, assistantName: assistantName)
                                .id(message.id)
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 4)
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

struct MessageBubble: View {
    let message: TranscriptMessage
    var assistantName: String = "Assistant"

    private var isUser: Bool { message.role == .user }

    /// Rounded bubble with a small tail corner toward the speaker.
    private var bubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 20,
            bottomLeadingRadius: isUser ? 20 : 6,
            bottomTrailingRadius: isUser ? 6 : 20,
            topTrailingRadius: 20,
            style: .continuous)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if isUser { Spacer(minLength: 60) }

            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                // Role label
                Text(isUser ? "You" : message.speaker ?? assistantName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isUser ? Color.white.opacity(0.8) : Color.cyan)
                    .textCase(.uppercase)

                // Message text
                Text(message.text)
                    .font(.system(size: 14))
                    .foregroundColor(.white)
                    .multilineTextAlignment(isUser ? .trailing : .leading)
                    .fixedSize(horizontal: false, vertical: true)

                // Tool call badges
                if !message.toolCalls.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 8))
                            .foregroundColor(.purple)
                        ForEach(message.toolCalls.prefix(2), id: \.name) { tool in
                            Text(tool.name)
                                .font(.system(size: 9))
                                .foregroundColor(.purple)
                        }
                        if message.toolCalls.count > 2 {
                            Text("+\(message.toolCalls.count - 2)")
                                .font(.system(size: 9))
                                .foregroundColor(.gray)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlass(bubbleShape, tint: isUser ? Color.anthropicOrange.opacity(0.55) : Color.indigo.opacity(0.35))

            if !isUser { Spacer(minLength: 60) }
        }
        .padding(.horizontal, 8)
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

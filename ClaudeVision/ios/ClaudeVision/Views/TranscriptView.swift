import SwiftUI

/// What the agent is doing right now, shown as the last bubble in the thread (like iMessage's typing indicator).
struct ThreadStatus: Equatable {
    enum Kind { case listening, thinking, speaking }
    var kind: Kind
    /// For listening: the words heard so far.
    var text: String = ""
}

/// Text with a soft light moving across it, for "Thinking" and friends.
private struct ShimmerText: View {
    let text: String
    var size: CGFloat = 14

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let x = (t.truncatingRemainder(dividingBy: 1.8) / 1.8) * 1.6 - 0.3      // sweeps across and a little past
            Text(text)
                .scaledFont(size)
                .foregroundStyle(Color.ink.opacity(0.4))
                .overlay {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, Color.ink.opacity(0.95), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.45)
                            .offset(x: geo.size.width * x - geo.size.width * 0.1)
                    }
                    .mask(Text(text).scaledFont(size))
                }
        }
    }
}

/// What the agent is doing, as a line of animated text between the bubbles (no bubble).
struct StatusBubble: View {
    let status: ThreadStatus
    var assistantName: String = "Assistant"

    /// Every status is the agent's action, so it sits on the agent's side.
    private var isUser: Bool { false }

    private var label: String {
        switch status.kind {
        case .listening: return "Listening"
        case .thinking: return status.text.isEmpty ? "Thinking" : status.text
        case .speaking: return "Responding"
        }
    }

    @ViewBuilder private var icon: some View {
        switch status.kind {
        case .thinking: Image(systemName: "sparkle").symbolEffect(.pulse, options: .repeating)
        case .listening: Image(systemName: "waveform").symbolEffect(.variableColor.iterative.reversing, options: .repeating)
        case .speaking: Image(systemName: "speaker.wave.2.fill").symbolEffect(.variableColor.iterative, options: .repeating)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if isUser { Spacer(minLength: 64) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 3) {
                HStack(spacing: 6) {
                    icon.scaledFont(12, weight: .medium).foregroundStyle(Color.ink.opacity(0.55))
                    ShimmerText(text: label + "…")
                }
                // The words heard so far, plain, while you talk.
                if status.kind == .listening, !status.text.isEmpty {
                    Text(status.text)
                        .scaledFont(14)
                        .foregroundStyle(Color.ink.opacity(0.85))
                        .multilineTextAlignment(isUser ? .trailing : .leading)
                        .lineLimit(4)
                }
            }
            .padding(.horizontal, 12)
            if !isUser { Spacer(minLength: 64) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}

/// What the assistant did before answering, folded into one quiet line between the bubbles. Tap to open it.
struct ActivityRow: View {
    let message: TranscriptMessage
    @State private var open = false

    private var summary: String {
        let steps = message.steps
        let first = steps.first?.title ?? "Worked"
        var text = steps.count > 1 ? "\(first) and \(steps.count - 1) more" : first
        if let d = message.duration, d >= 3 { text += " · \(Int(d.rounded())) s" }
        return text
    }

    private func icon(_ kind: ActivityStep.Kind) -> String {
        switch kind { case .thinking: return "brain"; case .tool: return "wrench.and.screwdriver"; case .note: return "text.quote" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle").scaledFont(11)
                    Text(summary).scaledFont(12).lineLimit(1)
                    Image(systemName: "chevron.right").scaledFont(9, weight: .semibold).rotationEffect(.degrees(open ? 90 : 0))
                }
                .foregroundStyle(Color.ink.opacity(0.5))
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(message.steps) { step in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: icon(step.kind)).scaledFont(10).frame(width: 14).padding(.top, 2)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(step.title).scaledFont(12, weight: .medium)
                                if let d = step.detail, !d.isEmpty {
                                    Text(d).scaledFont(11, design: .monospaced).lineLimit(6).textSelection(.enabled)
                                }
                            }
                        }
                        .foregroundStyle(Color.ink.opacity(0.6))
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(Color.ink.opacity(0.18)).frame(width: 2) }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The message you are replying to, above the message field.
struct ReplyChip: View {
    let message: TranscriptMessage
    let speaker: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.anthropicOrange).frame(width: 3).clipShape(Capsule())
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(message.role == .user ? "yourself" : speaker)").scaledFont(11, weight: .semibold).foregroundStyle(Color.anthropicOrange)
                Text(message.text).scaledFont(13).foregroundStyle(Color.ink.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill").scaledFont(18).foregroundStyle(Color.ink.opacity(0.45))
            }
            .accessibilityLabel("Cancel reply")
        }
        .frame(height: 38)
    }
}

struct TranscriptView: View {
    let messages: [TranscriptMessage]
    /// Shown above replies: the wake word, so it matches whatever you call your assistant.
    var assistantName: String = "Assistant"
    /// Scroll-back: when the top of the list comes into view, ask for 20 earlier messages.
    var canLoadEarlier = false
    var isLoadingEarlier = false
    var onLoadEarlier: () -> Void = {}
    /// Listening, thinking or speaking: a bubble after the last message.
    var status: ThreadStatus?
    /// Long-press a message, then Reply.
    var onReply: (TranscriptMessage) -> Void = { _ in }

    /// Same sender and same assistant back to back counts as one run (like iMessage).
    private func sameRun(_ a: TranscriptMessage, _ b: TranscriptMessage) -> Bool {
        a.role == b.role && a.speaker == b.speaker
    }

    /// A time caption above the first message and wherever 30 quiet minutes pass: "Today 3:20 PM".
    private func caption(at index: Int) -> String? {
        let m = messages[index]
        if index > 0, m.timestamp.timeIntervalSince(messages[index - 1].timestamp) < 30 * 60 { return nil }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f.string(from: m.timestamp)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                GlassGroup(spacing: 14) {
                    // 2 pt inside a run, 10 pt between runs, like iMessage.
                    LazyVStack(spacing: 0) {
                        if canLoadEarlier || isLoadingEarlier {
                            // A fresh conversation stays clean: with only a few messages, earlier ones load when you
                            // tap. Once there is enough to scroll, reaching the top loads 20 more by itself.
                            Button {
                                if canLoadEarlier && !isLoadingEarlier { onLoadEarlier() }
                            } label: {
                                HStack(spacing: 8) {
                                    if isLoadingEarlier { ProgressView().scaleEffect(0.7).tint(Color.ink) }
                                    else { Image(systemName: "clock.arrow.circlepath").scaledFont(11) }
                                    Text(isLoadingEarlier ? "Loading earlier messages" : "Show earlier messages").scaledFont(12)
                                }
                                .foregroundStyle(Color.ink.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 10)
                            .onAppear { if messages.count >= 10 && canLoadEarlier && !isLoadingEarlier { onLoadEarlier() } }
                        }
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            let first = index == 0 || !sameRun(messages[index - 1], message)
                            let last = index == messages.count - 1 || !sameRun(message, messages[index + 1])
                            let stamp = caption(at: index)
                            VStack(spacing: 0) {
                                if let stamp {
                                    Text(stamp)
                                        .scaledFont(11)
                                        .foregroundStyle(Color.ink.opacity(0.5))
                                        .padding(.top, index == 0 ? 0 : 14)
                                        .padding(.bottom, 6)
                                }
                                if message.role == .activity {
                                    ActivityRow(message: message)
                                        .padding(.top, index == 0 || stamp != nil ? 0 : 8)
                                } else {
                                    MessageBubble(message: message, assistantName: assistantName,
                                                  isFirstInRun: first || stamp != nil, isLastInRun: last,
                                                  onReply: onReply,
                                                  onQuoteTap: { id in withAnimation { proxy.scrollTo(id, anchor: .center) } })
                                        .padding(.top, index == 0 || stamp != nil ? 0 : (first ? 10 : 2))
                                }
                            }
                            .id(message.id)
                        }
                        if let status {
                            StatusBubble(status: status, assistantName: assistantName)
                                .padding(.top, 10)
                                .id("thread-status")
                                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: status.kind == .listening ? .bottomTrailing : .bottomLeading)))
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: status?.kind)
                }
                .padding(.vertical, 12)
            }
            // New message at the bottom: follow it. Earlier messages added at the top: stay where you were.
            .onChange(of: messages.last?.id) { _, _ in
                if let last = messages.last {
                    withAnimation(.easeOut(duration: 0.3)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .onChange(of: status) { old, new in
                // The bubble appearing, or the words growing, stays in view.
                if new != nil { proxy.scrollTo("thread-status", anchor: .bottom) }
            }
            .onChange(of: messages.first?.id) { old, new in
                if let old, old != new { proxy.scrollTo(old, anchor: .top) }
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
    var onReply: (TranscriptMessage) -> Void = { _ in }
    var onQuoteTap: (UUID) -> Void = { _ in }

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
                    .scaledFont(12)
                    .foregroundStyle(Color.cyan)
                    .padding(.horizontal, 12)
            }

            if let quote = message.quote {
                // The message being replied to, smaller and dimmer above the reply, as in iMessage.
                Button { if let id = quote.id { onQuoteTap(id) } } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(quote.speaker).scaledFont(11, weight: .semibold).foregroundStyle(Color.ink.opacity(0.55))
                        Text(quote.text).scaledFont(13).foregroundStyle(Color.ink.opacity(0.6)).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color(UIColor.systemGray6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.leading, isUser ? 64 : 0).padding(.trailing, isUser ? 0 : 64)
                .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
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
                        .scaledFont(17)
                        .foregroundColor(isUser ? .white : Color.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if !message.toolCalls.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "wrench.and.screwdriver")
                                .scaledFont(10)
                                .foregroundColor(.purple)
                            ForEach(message.toolCalls.prefix(2), id: \.name) { tool in
                                Text(tool.name)
                                    .scaledFont(11)
                                    .foregroundColor(.purple)
                            }
                            if message.toolCalls.count > 2 {
                                Text("+\(message.toolCalls.count - 2)")
                                    .scaledFont(11)
                                    .foregroundColor(.gray)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isUser ? Color.anthropicOrange : Color(UIColor.systemGray5), in: bubbleShape)
                .contextMenu {
                    Button { onReply(message) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                    Button { UIPasteboard.general.string = message.text } label: { Label("Copy", systemImage: "doc.on.doc") }
                }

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

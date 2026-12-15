import WidgetKit
import SwiftUI
import AppIntents
import ActivityKit

@main
struct AgentWidgets: WidgetBundle {
    var body: some Widget {
        AgentSummaryWidget()
        AgentLiveActivity()
        if #available(iOS 18.0, *) {
            ListenControl()
            MeetingControl()
        }
    }
}

// MARK: - Controls (Control Center, Lock Screen buttons, the Action Button)

@available(iOS 18.0, *)
struct ListenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.visionclaude.control.listen") {
            ControlWidgetButton(action: OpenAgentIntent()) {
                Label("Listen", systemImage: "mic.fill")
            }
        }
        .displayName("Listen")
        .description("Open the app, connect and start listening.")
    }
}

@available(iOS 18.0, *)
struct MeetingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.visionclaude.control.meeting") {
            ControlWidgetButton(action: StartMeetingNotesIntent()) {
                Label("Meeting notes", systemImage: "person.2.wave.2")
            }
        }
        .displayName("Meeting notes")
        .description("Start taking meeting notes on this iPhone.")
    }
}

// MARK: - Home Screen and Lock Screen widget

struct SummaryEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SummaryProvider: TimelineProvider {
    func placeholder(in context: Context) -> SummaryEntry {
        SummaryEntry(date: .now, snapshot: WidgetSnapshot(agent: "Agent", lastReply: "Here is what's on for today.", at: .now, pendingApprovals: 0))
    }
    func getSnapshot(in context: Context, completion: @escaping (SummaryEntry) -> Void) { completion(SummaryEntry(date: .now, snapshot: WidgetSnapshot.load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SummaryEntry>) -> Void) {
        completion(Timeline(entries: [SummaryEntry(date: .now, snapshot: WidgetSnapshot.load())], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

struct AgentSummaryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.visionclaude.widget.summary", provider: SummaryProvider()) { entry in
            SummaryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "visionclaude://listen"))
        }
        .configurationDisplayName("Agent")
        .description("The last thing your assistant said. Tap to talk.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct SummaryView: View {
    let entry: SummaryEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let s = entry.snapshot
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: s?.pendingApprovals ?? 0 > 0 ? "exclamationmark.bubble.fill" : "sparkles")
                    .foregroundStyle(.orange)
                Text(s?.agent ?? "Agent").font(.caption.weight(.semibold))
                Spacer(minLength: 0)
                if let s, s.pendingApprovals > 0 { Text("\(s.pendingApprovals) to approve").font(.caption2).foregroundStyle(.orange) }
            }
            Text(s?.lastReply.isEmpty == false ? s!.lastReply : "Tap to start talking.")
                .font(family == .accessoryRectangular ? .caption2 : .footnote)
                .lineLimit(family == .systemSmall ? 5 : 3)
            if let s, family != .accessoryRectangular { Text(s.at, style: .relative).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Live Activity (Lock Screen and Dynamic Island)

struct AgentLiveActivity: Widget {
    private func symbol(_ phase: String) -> String {
        switch phase {
        case "meeting": return "person.2.wave.2.fill"
        case "approval": return "exclamationmark.bubble.fill"
        case "speaking": return "waveform"
        default: return "ellipsis.bubble.fill"
        }
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: symbol(context.state.phase)).font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                    Text(context.attributes.agent).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if context.state.phase == "meeting" { Text(context.state.since, style: .timer).monospacedDigit().font(.title3) }
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.6))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: symbol(context.state.phase)).foregroundStyle(.orange) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.title).lineLimit(1) }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.phase == "meeting" { Text(context.state.since, style: .timer).monospacedDigit().frame(width: 60) }
                }
                DynamicIslandExpandedRegion(.bottom) { Text(context.attributes.agent).font(.caption).foregroundStyle(.secondary) }
            } compactLeading: {
                Image(systemName: symbol(context.state.phase)).foregroundStyle(.orange)
            } compactTrailing: {
                if context.state.phase == "meeting" { Text(context.state.since, style: .timer).monospacedDigit().frame(width: 44) }
            } minimal: {
                Image(systemName: symbol(context.state.phase)).foregroundStyle(.orange)
            }
        }
    }
}

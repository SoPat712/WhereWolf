import SwiftUI
import Charts

struct CoverageView: View {
    @State private var bridge = GLManagerBridge.shared
    @State private var days = 1
    @State private var report: CoverageReport?
    @State private var gap: CoverageSpan?
    @State private var loading = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                Picker("Window", selection: $days) {
                    Text("Last 24 Hours").tag(1)
                    Text("Last 7 Days").tag(7)
                }
            } header: {
                SettingsSectionHeader(title: "History Window", topic: .coverage)
            } footer: {
                Text("Covers the \(HistorySettingsView.duration(bridge.historyRetentionHours)) of history kept on this iPhone. A gap is over 10 minutes without an accepted fix while tracking was on and not paused.")
            }
            if let report {
                Section("Timeline") {
                    ForEach(windows(report), id: \.start) { window in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(window.start.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                            CoverageTimeline(spans: report.spans, start: window.start, end: window.end) { gap = $0 }
                        }
                    }
                    // Five entries outgrow one row at large text sizes; they stack instead.
                    ViewThatFits(in: .horizontal) {
                        HStack { legendItems }
                        VStack(alignment: .leading, spacing: 4) { legendItems }
                    }
                    .font(.caption2)
                }
                Section("Totals") {
                    LabeledContent("Points Recorded", value: report.pointCount.formatted())
                        .accessibilityIdentifier("wherewolf.coverage.points")
                    LabeledContent("Longest Gap", value: duration(report.longestGap))
                        .accessibilityIdentifier("wherewolf.coverage.longestGap")
                    LabeledContent("Sends Succeeded", value: report.sendsSucceeded.formatted())
                        .accessibilityIdentifier("wherewolf.coverage.sendsSucceeded")
                    LabeledContent("Sends Failed", value: report.sendsFailed.formatted())
                        .accessibilityIdentifier("wherewolf.coverage.sendsFailed")
                    if let error = report.lastError { LabeledContent("Last Send Error", value: bridge.latestSendError ?? error) }
                    LabeledContent("Points Still Queued", value: bridge.queueCount.formatted())
                        .accessibilityIdentifier("wherewolf.coverage.queued")
                }
                Section("Points per Hour") {
                    Chart(report.hours) { hour in
                        BarMark(x: .value("Hour", hour.start, unit: .hour), y: .value("Points", hour.points))
                    }
                    .frame(height: 150)
                    .accessibilityLabel("Points recorded each hour")
                }
                if !report.gaps.isEmpty {
                    Section("Gaps") {
                        ForEach(report.gaps) { span in
                            Button { gap = span } label: {
                                LabeledContent(span.start.formatted(date: .abbreviated, time: .shortened), value: duration(span.duration))
                            }
                        }
                    }
                }
            } else {
                Section { ProgressView("Reading Coverage…").accessibilityIdentifier("wherewolf.coverage.loading") }
            }
            Section {
                Button("Refresh") { Task { await load() } }.disabled(loading)
            } footer: {
                Text("Totals cover this window. Nothing in this report is uploaded.")
            }
        }
        .navigationTitle("Coverage")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(days)-\(bridge.historyRetentionHours)-\(scenePhase == .active)") {
            guard scenePhase == .active else { return }; await load()
        }
        .sheet(item: $gap) { span in
            NavigationStack {
                Form {
                    LabeledContent("Start", value: span.start.formatted(date: .complete, time: .standard))
                    LabeledContent("End", value: span.end.formatted(date: .complete, time: .standard))
                    LabeledContent("Duration", value: duration(span.duration))
                    Text("No accepted fix for over 10 minutes while tracking was on and not paused. Check Background Reliability, Permissions, and the Saved Points filters in Tracking & Accuracy.")
                }
                .navigationTitle("Recording Gap")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { gap = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
    }
    @ViewBuilder private var legendItems: some View {
        ForEach([CoverageSpan.Kind.recorded, .paused, .off, .gap, .unknown], id: \.self) { kind in
            HStack(spacing: 3) {
                Circle().fill(CoverageTimeline.color(kind)).frame(width: 5, height: 5)
                Text(CoverageTimeline.title(kind)).fixedSize()
            }
        }
    }
    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        return formatter
    }()
    private func duration(_ seconds: TimeInterval) -> String {
        Self.durationFormatter.string(from: seconds) ?? "0s"
    }
    private func windows(_ report: CoverageReport) -> [DateInterval] {
        guard days > 1 else { return [DateInterval(start: report.start, end: report.end)] }
        var result: [DateInterval] = []
        var date = report.start
        while date < report.end {
            let next = min(report.end, Calendar.current.dateInterval(of: .day, for: date)?.end ?? date.addingTimeInterval(86400))
            result.append(DateInterval(start: date, end: next)); date = next
        }
        return result
    }
    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        bridge.refresh()
        async let times: [Date] = withCheckedContinuation { continuation in
            RecentLocationHistory.shared.loadTimestamps { continuation.resume(returning: $0) }
        }
        async let log: CoverageLogSnapshot = withCheckedContinuation { continuation in
            TrackingTransitionLog.shared.load { continuation.resume(returning: $0) }
        }
        let (timestamps, snapshot) = await (times, log)
        guard !Task.isCancelled else { return }
        let end = Date()
        let start = end.addingTimeInterval(-min(Double(days * 24), bridge.historyRetentionHours) * 3600)
        let queued = bridge.queueCount
        report = await Task.detached(priority: .utility) {
            CoverageReport.compute(timestamps: timestamps, transitions: snapshot.transitions, sends: snapshot.sends,
                                   start: start, end: end, queued: queued)
        }.value
    }
}

// VoiceOver reads the bar as one summary of the window, then each gap with its times. The other spans are
// drawn only: as separate elements they repeated "Recorded" and "Paused" dozens of times, many of them too
// narrow to see.
private struct CoverageTimeline: View {
    let spans: [CoverageSpan]
    let start: Date
    let end: Date
    let select: (CoverageSpan) -> Void
    private var duration: Double { max(1, end.timeIntervalSince(start)) }
    private var visible: [CoverageSpan] { spans.filter { $0.end > start && $0.start < end } }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Color.gray.opacity(0.2)
                    .accessibilityElement()
                    .accessibilityLabel("Timeline")
                    .accessibilityValue(summary)
                ForEach(visible) { span in
                    let a = max(span.start, start), b = min(span.end, end)
                    let width = b.timeIntervalSince(a) / duration * geometry.size.width
                    let offset = a.timeIntervalSince(start) / duration * geometry.size.width
                    if span.kind == .gap {
                        Button { select(span) } label: { Self.color(span.kind).frame(width: width, height: 30) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Gap, \(Self.spoken(span.duration)), \(Self.range(span))")
                            .accessibilityHidden(width < 1)
                            .offset(x: offset)
                    } else {
                        Self.color(span.kind).frame(width: width, height: 30).offset(x: offset)
                            .accessibilityHidden(true)
                    }
                }
            }
            .clipped()
            .accessibilityElement(children: .contain)
        }
        .frame(height: 30)
    }

    // Totals for this window in legend order, leaving out states with no time.
    private var summary: String {
        var totals: [CoverageSpan.Kind: TimeInterval] = [:]
        var gaps = 0
        for span in visible {
            totals[span.kind, default: 0] += min(span.end, end).timeIntervalSince(max(span.start, start))
            if span.kind == .gap { gaps += 1 }
        }
        let parts: [String] = [CoverageSpan.Kind.recorded, .paused, .off, .gap, .unknown].compactMap { kind in
            guard let total = totals[kind], total >= 1 else { return nil }
            if kind == .gap { return "\(gaps) \(gaps == 1 ? "gap" : "gaps"), \(Self.spoken(total))" }
            return "\(Self.title(kind)) \(Self.spoken(total))"
        }
        return parts.isEmpty ? "No data" : parts.joined(separator: "; ")
    }

    private static let spokenFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 2
        return formatter
    }()
    static func spoken(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "under a minute" : spokenFormatter.string(from: seconds) ?? ""
    }
    static func range(_ span: CoverageSpan) -> String {
        let sameDay = Calendar.current.isDate(span.start, inSameDayAs: span.end)
        return "from " + span.start.formatted(date: .abbreviated, time: .shortened)
            + " to " + span.end.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
    }
    static func title(_ kind: CoverageSpan.Kind) -> String {
        switch kind {
        case .recorded: return "Recorded"; case .paused: return "Paused"; case .off: return "Off"
        case .gap: return "Gap"; case .unknown: return "Unknown"
        }
    }
    static func color(_ kind: CoverageSpan.Kind) -> Color {
        switch kind {
        case .recorded: return .green; case .paused: return .orange; case .off: return .gray
        case .gap: return .red; case .unknown: return .gray.opacity(0.4)
        }
    }
}

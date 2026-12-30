import AppIntents
import SwiftUI

struct TrackingLockScreenCard: View {
    let state: TrackingActivityAttributes.ContentState
    var isStale = false
    var preview = false

    private var needsReopen: Bool { isStale || state.reminderDeadline.map { $0 <= Date() } == true }
    private var status: String {
        if needsReopen { return "Open WhereWolf" }
        switch state.trackingStatus ?? .tracking {
        case .tracking: return "Tracking"
        case .paused: return "Paused"
        case .stopped: return "Stopped"
        }
    }
    private var statusColor: Color { needsReopen ? .orange : state.trackingStatus == .stopped ? .secondary : .green }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 24, height: 24).background(.blue, in: RoundedRectangle(cornerRadius: 6))
                Text("WhereWolf").font(.system(.subheadline, weight: .semibold))
                Spacer(minLength: 0)
                Label(status, systemImage: needsReopen ? "exclamationmark.triangle.fill" : "circle.fill")
                    .font(.caption).foregroundStyle(statusColor)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(statusColor.opacity(0.12), in: Capsule())
            }
            if state.showsTrip, let start = state.tripStart {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(state.tripModeName ?? "Trip") · \(distance)")
                        .font(.system(.title3, weight: .bold))
                    Text(timerInterval: start...max(start, Date().addingTimeInterval(365 * 86400)), countsDown: false)
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
            } else {
                HStack(spacing: 4) {
                    Text("Last fix")
                    if let date = state.lastFix { Text(date, style: .relative) + Text(" ago") }
                    else { Text("—") }
                }
                .font(.subheadline)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { details; Spacer(minLength: 0); actions }
                VStack(alignment: .leading, spacing: 8) { details; actions }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, preview ? 12 : 14)
        .accessibilityElement(children: .contain)
    }

    private var asksToEnd: Bool { state.isTrip && state.askingToEndUntil.map { $0 > Date() } == true }

    private var distance: String {
        "\(TripActivityFormat.distance(max(0, state.tripDistance ?? 0))) \(TripActivityFormat.distanceUnit)"
    }

    // The question keeps the card's usual shape, so Keep Going covers the place End Trip had and a second tap there
    // keeps the trip.
    @ViewBuilder private var details: some View {
        if asksToEnd {
            sending.hidden().overlay(alignment: .leading) {
                Text("End trip?").font(.subheadline.weight(.semibold)).fixedSize()
            }
        } else {
            sending
        }
    }

    private var sending: some View {
        HStack(spacing: 0) {
            if let date = state.lastSent { Text("Sent ") + Text(date, style: .relative) + Text(" ago") }
            else { Text("Not sent yet") }
            Text(" · \(state.queuedCount ?? 0) waiting")
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        Group {
            if asksToEnd { usualActions.hidden().overlay { answers } } else { usualActions }
        }
        .font(.caption.weight(.semibold))
        .controlSize(.small)
        .disabled(preview)
    }

    private var answers: some View {
        HStack(spacing: 6) {
            Button(intent: EndTripIntent()) { Text("End Trip").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(.red)
            Button(intent: KeepTripGoingIntent()) { Text("Keep Going") }
                .buttonStyle(.bordered)
                .layoutPriority(1)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var usualActions: some View {
        HStack(spacing: 6) {
            Button(intent: SendNowIntent()) {
                HStack(spacing: 4) {
                    if let feedback = state.sendFeedback { Image(systemName: feedback.symbol) }
                    Text(state.sendFeedback?.title ?? "Send Now")
                    ActivityQueueBadge(count: state.queuedCount ?? 0)
                }
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(state.sendFeedback?.title ?? "Send Now")
            .accessibilityValue("\(state.queuedCount ?? 0) points waiting")
            if state.isTrip {
                Button(intent: AskToEndTripIntent()) { Text("End Trip") }
                    .buttonStyle(.bordered).tint(.red)
            }
        }
    }
}

struct ActivityQueueBadge: View {
    let count: Int

    var body: some View {
        Text(ActivitySendFeedback.badge(count))
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.blue.opacity(0.2), in: Capsule())
            .accessibilityHidden(true)
    }
}

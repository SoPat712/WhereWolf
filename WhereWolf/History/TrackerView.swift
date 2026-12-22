import SwiftUI
import UIKit

struct TrackerView: View {
    var history: HistoryPlaybackModel
    var onLive: () -> Void
    var onLiveButton: (() -> Void)? = nil
    // The drawer keeps this page built behind Trip, so it refreshes when shown rather than on appear.
    var shown = true
    @State private var confirmingStop = false
    @State private var showingDetails = false
    // Follows `history.isBrowsing` in its own transaction, so the swap's animation cannot reach the ruler, whose
    // height changes in the same update and is placed by the drawer at once.
    @State private var historyControls = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bridge = GLManagerBridge.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 8) {
            HistoryRuler(history: history, onLive: onLive, trips: TripLog.trips.map { $0.start...$0.end },
                         onLiveButton: onLiveButton)
            // The two rows share one place, and one leaves before the other arrives: a slide made the buttons
            // seem to shift, and a crossfade showed both rows' buttons at once, two Details among them.
            ZStack(alignment: .top) {
                if historyControls {
                    HistoryPlaybackView(history: history)
                        .transition(controlsSwap)
                } else {
                    VStack(spacing: 8) {
                        // At the largest text sizes a single row broke its labels mid-word, a few letters a
                        // line: the row gives way to the tracking button above the other two, then to a column.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                trackingButton
                                detailsButton
                                sendButton
                            }
                            VStack(spacing: 8) {
                                trackingButton
                                HStack(spacing: 8) {
                                    detailsButton
                                    sendButton
                                }
                            }
                            VStack(spacing: 8) {
                                trackingButton
                                detailsButton
                                sendButton
                            }
                        }
                        .controlSize(.small)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 16)
                        if showingDetails { overview }
                    }
                    .transition(controlsSwap)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: history.isBrowsing, initial: true) { _, _ in swapControls() }
        .onChange(of: history.isRulerInteracting) { _, _ in swapControls() }
        .confirmStopTracking($confirmingStop) { bridge.trackingOn = false }
        .onChange(of: shown, initial: true) { _, shown in
            guard shown else { return }
            bridge.refresh()
            history.reload()
        }
    }

    private var controlsSwap: AnyTransition {
        reduceMotion ? .identity : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.09)),
                                               removal: .opacity.animation(.easeIn(duration: 0.09)))
    }

    private func swapControls() {
        let browsing = history.isBrowsing
        guard browsing != historyControls else { return }
        // Both rows are one height, so they trade places under a moving ruler. Open details make this page
        // taller than the other, and a drawer resizing for that would move the ruler: it waits for the finger.
        if history.isRulerInteracting, showingDetails { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.23)) {
            historyControls = browsing
        }
    }

    private var statusLine: String {
        let state = bridge.trackingEnabled ? bridge.engineStatus + " · " + bridge.authorizationStatus : "Tracking off"
        guard bridge.lastLocationAge != "–" else { return bridge.trackingEnabled ? "\(state) · Waiting for a location" : state }
        return "\(state) · Updated \(bridge.lastLocationAge) ago"
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(statusLine)
                .font(.caption)
                .foregroundStyle(.secondary)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    locationDetails
                    locationAccuracy
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    locationDetails
                    Spacer(minLength: 0)
                    locationAccuracy
                }
            }
            Divider()
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { metrics }
            } else {
                HStack(alignment: .top, spacing: 12) { metrics }
            }
            Divider()
            health
        }
        .drawerCard()
    }

    private var locationDetails: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Current location", systemImage: "location.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(bridge.lastLocationText == "–" ? "No location yet"
                 : dynamicTypeSize.isAccessibilitySize ? bridge.lastLocationText
                 : bridge.lastLocationText.replacingOccurrences(of: "\n", with: ", "))
                .font(.body.weight(.medium).monospacedDigit())
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var locationAccuracy: some View {
        if bridge.lastLocationText != "–" {
            Text(bridge.lastAccuracyText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var metrics: some View {
        deliveryMetric("Queued", value: bridge.queueCount.formatted(), icon: "tray.full")
        deliveryMetric(bridge.savesToICloudDrive ? "Last saved" : "Last sent", value: bridge.lastSentText, icon: "paperplane")
        deliveryMetric("Auto-send", value: bridge.sendIntervalValue < 1
                       ? "Off" : SettingFormat.seconds(bridge.sendIntervalValue), icon: "timer")
    }

    private func deliveryMetric(_ title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var health: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Health")
                .font(.caption.weight(.semibold))
            healthRow("Received fix", value: receivedFixSummary, icon: "location")
            healthRow("Saved point", value: savedPointSummary, icon: "checkmark.circle")
            healthRow("Upload", value: uploadSummary, icon: "arrow.up.circle")
            if bridge.adaptiveTrackingStatus != "Off" {
                healthRow("Adaptive", value: bridge.adaptiveTrackingStatus, icon: "dial.low")
            }
            if bridge.rejectedJumpCount > 0 {
                Text("\(bridge.rejectedJumpCount.formatted()) jump candidate\(bridge.rejectedJumpCount == 1 ? "" : "s") rejected")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func healthRow(_ title: String, value: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
        }
    }

    private var receivedFixSummary: String {
        guard bridge.lastReceivedLocationAge != "–" else { return "No fix received" }
        return "\(bridge.lastReceivedLocationAge) ago · \(bridge.lastReceivedAccuracyText)"
    }

    private var savedPointSummary: String {
        guard bridge.lastLocationAge != "–" else { return "No point saved" }
        return "\(bridge.lastLocationAge) ago · \(bridge.lastAccuracyText)"
    }

    // The reason is in Details; a sentence above the ruler cost a row for what the symbol says.
    private var uploadProblemSymbol: String? {
        let upload = bridge.uploadPresentation
        if upload.sending { return nil }
        if upload.showsStatus, upload.waitingToRetry || bridge.uploadsBlocked || upload.failureReason != nil { return "icloud.slash" }
        if bridge.waitingForWifi && bridge.queueCount > 0 { return "wifi.slash" }
        return bridge.latestSendError == nil ? nil : "exclamationmark.triangle.fill"
    }

    private var uploadSummary: String {
        if !bridge.destinationSet { return bridge.queueCount > 0 ? "No destination set" : "Not set up" }
        if bridge.uploadPresentation.showsStatus { return bridge.uploadPresentation.statusText }
        if let error = bridge.latestSendError { return "Last send failed: \(error)" }
        if bridge.waitingForWifi && bridge.queueCount > 0 { return "Waiting for Wi-Fi" }
        if bridge.pendingUploads { return "Pending" }
        return "Up to date"
    }

    private var detailsButton: some View {
        DrawerDetailsButton(expanded: $showingDetails, subject: "location", willToggle: history.stopRuler)
    }

    private var sendButton: some View {
        Button { bridge.retryPendingUpload() } label: {
            HStack(spacing: 5) {
                if let uploadProblemSymbol {
                    Image(systemName: uploadProblemSymbol)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                Text(bridge.uploadPresentation.buttonTitle)
            }
            .font(.caption.weight(.semibold))
            .frame(minHeight: DrawerMetrics.controlContent)
        }
        .glassButtonStyle()
        .buttonBorderShape(.capsule)
        .disabled(!bridge.uploadPresentation.canSend)
        .accessibilityValue(uploadProblemSymbol == nil ? "\(bridge.queueCount) points waiting" : uploadSummary)
    }

    private var trackingButton: some View {
        Button {
            if bridge.trackingEnabled {
                confirmingStop = true
            } else {
                bridge.trackingOn = true
            }
            bridge.refresh()
        } label: {
            Label(bridge.trackingEnabled ? "Stop Tracking" : "Start Tracking",
                  systemImage: bridge.trackingEnabled ? "stop.fill" : "play.fill")
                .font(.subheadline.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: DrawerMetrics.controlContent)
        }
        .glassButtonStyle(prominent: true, tint: bridge.trackingEnabled ? .red : .blue)
    }
}

struct TrackerSpeedometer: View {
    var replaySpeed: Double? = nil
    var isReplaying = false
    @State private var bridge = GLManagerBridge.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var speedValue: Int? {
        guard isReplaying else { return bridge.speed }
        guard let replaySpeed, replaySpeed.isFinite else { return nil }
        let multiplier = bridge.speedUnit == "KM/H" ? 3.6 : 2.23694
        return max(0, Int((replaySpeed * multiplier).rounded()))
    }

    private var displayedSpeed: String { speedValue.map(String.init) ?? "–" }

    // A speed limit sign as wide as the control column beneath it: SPEED, the number and its unit inside a thin
    // inset border, on a rounded rectangle tall enough that its corners leave the text alone. A capsule crowded
    // the label into its round ends, and a disc read as a dial. Replay tints the number, since the status panel
    // beside it says what is playing.
    var body: some View {
        VStack(spacing: -2) {
            Text("SPEED")
                .font(.system(size: 8, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(.secondary)
            SlidingSpeedReadout(value: speedValue, animated: !reduceMotion, color: isReplaying ? .tintColor : .label)
                .frame(width: MapChrome.width - 12, height: 30)
            Text(bridge.speedUnit)
                .font(.system(size: 8, weight: .semibold))
                .tracking(0.3)
                .foregroundStyle(.secondary)
        }
        .frame(width: MapChrome.width, height: MapChrome.speedometerHeight)
        .overlay {
            RoundedRectangle(cornerRadius: MapChrome.speedometerRadius - 4, style: .continuous)
                .strokeBorder(.primary.opacity(0.5), lineWidth: 1.5)
                .padding(4)
        }
        .glassPanel(cornerRadius: MapChrome.speedometerRadius)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isReplaying ? "Recorded" : "Current") speed \(displayedSpeed) \(bridge.speedUnit)")
        .accessibilityIdentifier("wherewolf.map.speed")
    }
}

struct ReplayStatusOverlay: View {
    var history: HistoryPlaybackModel
    var active: Bool
    var height: CGFloat
    @State private var bridge = GLManagerBridge.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var status: ReplayStatus? { active ? history.replayStatus : nil }
    private var metric: Bool { bridge.speedUnit == "KM/H" }

    var body: some View {
        ZStack {
            if let status {
                panel(status)
                    .padding(.leading, MapChrome.replayStatusClearance)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: status == nil)
    }

    // A steady size keeps the panel from shifting as values change. Readings that do not fit stack
    // instead of truncating, and the panel then grows past the speedometer's height.
    private func panel(_ status: ReplayStatus) -> some View {
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 2) {
                title(status)
                time(status)
                HStack(spacing: 10) {
                    altitude(status)
                    distance(status)
                }
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 2) {
                title(status)
                time(status)
                altitude(status)
                distance(status)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: MapChrome.replayStatusWidth, minHeight: height)
        .glassPanel(cornerRadius: MapChrome.speedometerRadius)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(status))
        .accessibilityIdentifier("wherewolf.map.replay-status")
    }

    private func title(_ status: ReplayStatus) -> some View {
        Label {
            Text(status.title).font(.callout.weight(.semibold))
        } icon: {
            Image(systemName: status.symbol).font(.subheadline.weight(.semibold))
                .foregroundStyle(status.stop.map { WifiPlace.tint(for: $0.color) } ?? .accentColor)
        }
    }

    private func time(_ status: ReplayStatus) -> some View {
        Text(timeText(status.time)).metricStyle()
    }

    @ViewBuilder
    private func altitude(_ status: ReplayStatus) -> some View {
        if let altitude = status.altitude {
            HStack(spacing: 3) {
                Image(systemName: trendSymbol(status.altitudeTrend))
                Text(ReplayStatus.altitudeText(altitude, metric: metric))
            }
            .metricStyle()
        }
    }

    @ViewBuilder
    private func distance(_ status: ReplayStatus) -> some View {
        if let distance = status.legDistance, distance >= 100 {
            HStack(spacing: 3) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                Text(ReplayStatus.distanceText(distance, metric: metric))
            }
            .metricStyle()
        }
    }

    private func trendSymbol(_ trend: Int) -> String {
        trend > 0 ? "arrow.up.right" : trend < 0 ? "arrow.down.right" : "mountain.2"
    }

    private func timeText(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private func accessibilityText(_ status: ReplayStatus) -> String {
        var parts = [status.title, timeText(status.time)]
        if let altitude = status.altitude {
            let trend = status.altitudeTrend > 0 ? ", rising" : status.altitudeTrend < 0 ? ", falling" : ""
            parts.append("Altitude \(ReplayStatus.altitudeText(altitude, metric: metric))\(trend)")
        }
        if let distance = status.legDistance, distance >= 100 {
            parts.append("\(ReplayStatus.distanceText(distance, metric: metric)) since last stop")
        }
        return parts.joined(separator: ", ")
    }
}

private extension View {
    func metricStyle() -> some View {
        font(.footnote.monospacedDigit().weight(.medium)).foregroundStyle(.secondary)
    }
}

private struct SlidingSpeedReadout: UIViewRepresentable {
    let value: Int?
    let animated: Bool
    var color: UIColor = .label

    func makeUIView(context: Context) -> SlidingSpeedLabel {
        SlidingSpeedLabel()
    }

    func updateUIView(_ view: SlidingSpeedLabel, context: Context) {
        view.color = color
        view.setValue(value, animated: animated)
    }

    static func dismantleUIView(_ view: SlidingSpeedLabel, coordinator: ()) {
        view.finishImmediately()
    }
}

final class SlidingSpeedLabel: UIView {
    private var currentLabel = UILabel()
    private var incomingLabel = UILabel()
    private let stationaryLabel = UILabel()
    private(set) var displayedValue: Int?
    var color: UIColor = .label {
        didSet {
            guard color != oldValue else { return }
            for label in [currentLabel, incomingLabel, stationaryLabel] { label.textColor = color }
        }
    }
    private var requestedValue: Int?
    private var animator: UIViewPropertyAnimator?
    private var settleWork: DispatchWorkItem?
    private var generation = 0

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        let font = UIFont.monospacedDigitSystemFont(ofSize: 28, weight: .semibold)
        let descriptor = font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor
        for label in [currentLabel, incomingLabel, stationaryLabel] {
            label.font = UIFont(descriptor: descriptor, size: 28)
            label.textColor = .label
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.5
            label.isAccessibilityElement = false
            addSubview(label)
        }
        currentLabel.text = "–"
        incomingLabel.isHidden = true
        stationaryLabel.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        for label in [currentLabel, incomingLabel, stationaryLabel] {
            label.bounds = bounds
            label.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { finishImmediately() }
    }

    func setValue(_ value: Int?, animated: Bool) {
        requestedValue = value
        guard animated, window != nil, value != nil, displayedValue != nil else {
            finishImmediately()
            return
        }
        slideToLatest()
    }

    func finishImmediately() {
        generation += 1
        animator?.stopAnimation(true)
        animator = nil
        settleWork?.cancel()
        settleWork = nil
        UIView.performWithoutAnimation {
            currentLabel.transform = .identity
            incomingLabel.transform = .identity
            currentLabel.attributedText = nil
            stationaryLabel.isHidden = true
            currentLabel.text = requestedValue.map { $0.formatted(.number.grouping(.never)) } ?? "–"
            currentLabel.isHidden = false
            incomingLabel.isHidden = true
        }
        displayedValue = requestedValue
    }

    private func slideToLatest() {
        guard animator == nil, settleWork == nil,
              let source = displayedValue, let destination = requestedValue,
              source != destination else { return }
        layoutIfNeeded()
        let distance = max(1, bounds.height) * (destination > source ? 1 : -1)
        UIView.performWithoutAnimation {
            let from = source.formatted(.number.grouping(.never))
            let to = destination.formatted(.number.grouping(.never))
            let sameWidth = from.utf16.count == to.utf16.count
            let unchanged = sameWidth ? zip(from.utf16, to.utf16).map { $0.0 == $0.1 } : []
            func text(_ value: String, stationary: Bool) -> NSAttributedString {
                let text = NSMutableAttributedString(string: value)
                for index in 0..<value.utf16.count {
                    let fixed = sameWidth && unchanged[index]
                    text.addAttribute(.foregroundColor, value: fixed == stationary ? self.color : UIColor.clear,
                                      range: NSRange(location: index, length: 1))
                }
                return text
            }
            // One transition owns the reading: unchanged digits stay still, changing digits slide
            // together, so carries cannot briefly display a speed that was never measured.
            currentLabel.attributedText = text(from, stationary: false)
            incomingLabel.attributedText = text(to, stationary: false)
            stationaryLabel.attributedText = text(from, stationary: true)
            stationaryLabel.isHidden = !sameWidth
            incomingLabel.transform = CGAffineTransform(translationX: 0, y: -distance)
            incomingLabel.isHidden = false
        }
        let revision = generation
        let transition = UIViewPropertyAnimator(duration: 0.10, curve: .easeOut) { [weak self] in
            self?.currentLabel.transform = CGAffineTransform(translationX: 0, y: distance)
            self?.incomingLabel.transform = .identity
        }
        animator = transition
        transition.addCompletion { [weak self] _ in
            guard let self, self.generation == revision else { return }
            self.animator = nil
            self.displayedValue = destination
            let previousLabel = self.currentLabel
            self.currentLabel = self.incomingLabel
            self.incomingLabel = previousLabel
            self.incomingLabel.isHidden = true
            self.incomingLabel.transform = .identity
            self.currentLabel.attributedText = nil
            self.currentLabel.text = destination.formatted(.number.grouping(.never))
            self.stationaryLabel.isHidden = true
            // Finish each slide and hold the reading; fast updates replace one pending value.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == revision else { return }
                self.settleWork = nil
                self.slideToLatest()
            }
            self.settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: work)
        }
        transition.startAnimation()
    }
}

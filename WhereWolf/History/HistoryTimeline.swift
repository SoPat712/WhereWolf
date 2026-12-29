import SwiftUI

// What the rows around the track say about the time under the needle: the date and frame above it, and what was
// there below it.
struct HistoryTimelineStatus: Equatable {
    var frame: HistoryRulerFrame = .day
    var title = "Today"
    var caption: HistoryTimelineCaption?
}

struct HistoryTimelineCaption: Equatable {
    var symbol: String?
    // A place's color name; nil draws the symbol in the text's color.
    var color: String?
    var title: String
    var detail = ""
}

enum HistoryTimelineFrames {
    // The frames this history is long enough for, then All. Under a day there is nothing to choose.
    static func available(span: TimeInterval) -> [HistoryRulerFrame] {
        let day = 86_400.0
        guard span >= day else { return [] }
        return [.day] + [(HistoryRulerFrame.week, 7.0), (.month, 30), (.year, 365)].filter { span >= $0.1 * day }.map(\.0) + [.all]
    }

    // Where the frame in view has no button of its own, the nearest coarser one stands for it.
    static func selected(_ frame: HistoryRulerFrame, in frames: [HistoryRulerFrame]) -> HistoryRulerFrame? {
        let order = HistoryRulerFrame.allCases
        let rank = order.firstIndex(of: frame) ?? 0
        return frames.first { (order.firstIndex(of: $0) ?? 0) >= rank }
    }
}

// Finds what is under the needle on every frame, and words it only when that changes.
struct HistoryTimelineReader {
    enum Subject: Equatable {
        case stop(Int, since: Bool)
        case left(Int)
        case gap(Int)
        case nothing(DateInterval)
        case loading(Date, String)
        case moving(before: Int?, after: Int?, trip: Bool)
        case day(Int)
        case month(Int)
        case year(Int)
    }

    let landmarks: HistoryLandmarks
    var trips: [ClosedRange<Date>] = []
    var metric = true
    // Tracking is on, so a stay that reaches the newest fix is still going.
    var recording = false
    var calendar = Calendar.current
    var locale = Locale.current

    func subject(level: HistoryRulerLevel, index: Double, time: Date, live: Bool, pointCount: Int) -> Subject? {
        guard pointCount > 0 else { return nil }
        switch level {
        case .days:
            if let nothing = landmarks.emptyStretch(at: time) { return .nothing(nothing) }
            return cell(landmarks.dayCells, at: time) { $0.day }.map(Subject.day)
        case .months:
            return cell(landmarks.monthCells, at: time) { $0.start }.map(Subject.month)
        case .years:
            return cell(landmarks.yearCells, at: time) { $0.start }.map(Subject.year)
        case .points, .stops:
            break
        }
        let newest = Double(pointCount - 1), index = min(newest, max(0, index))
        let stops = landmarks.stops
        let next = HistoryLandmarks.lowerBound(stops.count) { Double(stops[$0].end) >= index }
        if stops.indices.contains(next), Double(stops[next].id) <= index {
            return .stop(next, since: live && recording && Double(stops[next].end) >= newest)
        }
        if live { return next > 0 ? .left(next - 1) : nil }
        if let nothing = landmarks.emptyStretch(at: time) { return .nothing(nothing) }
        let gap = HistoryLandmarks.lowerBound(landmarks.gaps.count) { Double(landmarks.gaps[$0].index) >= index }
        if landmarks.gaps.indices.contains(gap), Double(landmarks.gaps[gap].index - 1) <= index { return .gap(gap) }
        if let day = landmarks.loadingDay(at: index) { return .loading(day.day, day.label) }
        return .moving(before: next > 0 ? next - 1 : nil, after: stops.indices.contains(next) ? next : nil,
                       trip: trips.contains { $0.contains(time) })
    }

    private func cell<Cell>(_ cells: [Cell], at time: Date, start: (Cell) -> Date) -> Int? {
        guard !cells.isEmpty else { return nil }
        return max(0, HistoryLandmarks.lowerBound(cells.count) { start(cells[$0]) > time } - 1)
    }

    func caption(for subject: Subject) -> HistoryTimelineCaption {
        switch subject {
        case .stop(let index, let since):
            let stop = landmarks.stops[index]
            return .init(symbol: stop.symbol, color: stop.color, title: stop.title,
                         detail: since ? "since \(clock(stop.arrival))" : times(stop.arrival, stop.departure))
        case .left(let index):
            let stop = landmarks.stops[index]
            return .init(symbol: "arrow.up.right", title: "Left \(stop.title)", detail: clock(stop.departure))
        case .gap(let index):
            let gap = landmarks.gaps[index], end = landmarks.rulerTimestamp(at: gap.index)
            let span = times(end.addingTimeInterval(-gap.duration), end)
            guard let flight = gap.flight else { return .init(title: "No data", detail: span) }
            return .init(symbol: "airplane", color: "blue", title: flight.route, detail: span)
        case .nothing(let days):
            let first = text(days.start, "MMM d"), last = text(days.end.addingTimeInterval(-1), "MMM d")
            return .init(title: "No data", detail: first == last ? "" : "\(first) to \(last)")
        case .loading(_, let label):
            return .init(symbol: "icloud", title: label)
        case .moving(let before, let after, let trip):
            let from = before.flatMap { landmarks.stops[$0].name }, to = after.flatMap { landmarks.stops[$0].name }
            let way: String
            switch (from, to) {
            case (let from?, let to?): way = from == to ? "from \(from) and back" : "\(from) to \(to)"
            case (let from?, nil): way = "from \(from)"
            case (nil, let to?): way = "to \(to)"
            case (nil, nil): way = ""
            }
            return .init(symbol: trip ? "record.circle" : nil, color: trip ? "red" : nil, title: trip ? "Trip" : "Moving", detail: way)
        case .day(let index):
            let cell = landmarks.dayCells[index]
            let label = landmarks.loadingDays.first { $0.day == cell.day }?.label
            if cell.state != .loaded, let label {
                return cell.distance > 0 ? .init(symbol: "icloud", title: distance(cell.distance), detail: label) : .init(symbol: "icloud", title: label)
            }
            let end = calendar.date(byAdding: .day, value: 1, to: cell.day) ?? cell.day.addingTimeInterval(86_400)
            return .init(title: distance(cell.distance), detail: ([tripCount(cell.day, end)].compactMap { $0 } + cell.places
                + (cell.hasGap ? ["some time missing"] : [])).joined(separator: ", "))
        case .month(let index): return period(landmarks.monthCells[index])
        case .year(let index): return period(landmarks.yearCells[index])
        }
    }

    private func period(_ cell: HistoryPeriodCell) -> HistoryTimelineCaption {
        let last = landmarks.dayCells[cell.days.upperBound].day
        if let nothing = landmarks.emptyStretch(at: landmarks.dayCells[cell.days.lowerBound].day), nothing.end > last {
            return .init(title: "No data")
        }
        // Nothing measured yet in days whose totals are still to come is not a distance of zero.
        if cell.distance == 0, let day = landmarks.visibleLoadingDays(in: cell.range).first(where: { $0.pointCount == nil }) {
            return .init(symbol: "icloud", title: day.label)
        }
        let moved = landmarks.homeMoves.contains { $0.day >= cell.start && $0.day < cell.end }
        // Nights away are counted from the period's usual place, which a move leaves without a meaning.
        let away = moved || cell.nightsAway == 0 ? nil : cell.nightsAway == 1 ? "1 night away" : "\(cell.nightsAway) nights away"
        return .init(title: distance(cell.distance), detail: [tripCount(cell.start, cell.end), away, moved ? "moved home" : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }

    private func tripCount(_ start: Date, _ end: Date) -> String? {
        let count = trips.filter { $0.lowerBound < end && $0.upperBound > start }.count
        return count == 0 ? nil : count == 1 ? "1 trip" : "\(count) trips"
    }

    // A year of driving needs no tenths.
    private func distance(_ meters: Double) -> String {
        let value = metric ? meters / 1_000 : meters / 1_609.344
        guard value >= 100 else { return ReplayStatus.distanceText(meters, metric: metric) }
        return Int(value.rounded()).formatted(.number.locale(locale)) + (metric ? " km" : " mi")
    }

    // The start and end of a stay: clock times, or dates once it is longer than a clock can say.
    private func times(_ start: Date, _ end: Date) -> String {
        guard end.timeIntervalSince(start) < 86_400 else { return "\(text(start, "MMM d")) to \(text(end, "MMM d"))" }
        return "\(clock(start)) to \(clock(end))"
    }

    private func clock(_ date: Date) -> String { text(date, nil) }

    private func text(_ date: Date, _ template: String?) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if let template { formatter.setLocalizedDateFormatFromTemplate(template) } else { formatter.timeStyle = .short }
        return formatter.string(from: date)
    }

    // The date above the track, as wide as the frame in view: a day, the month a week or month sits in, or the year.
    // All of a short history is as wide as that history.
    func title(frame: HistoryRulerFrame, time: Date, now: Date) -> String {
        let thisYear = calendar.isDate(time, equalTo: now, toGranularity: .year)
        let days = landmarks.historySpan / 86_400
        switch frame == .all ? days < 2 ? .day : days < 180 ? .month : .all : frame {
        case .day:
            if calendar.isDate(time, inSameDayAs: now) { return "Today" }
            return text(time, thisYear ? "EEE MMM d" : "MMM d yyyy")
        case .week, .month: return text(time, thisYear ? "MMMM" : "MMM yyyy")
        case .year, .all: return text(time, "yyyy")
        }
    }
}

// Reaches 44 points without taking the sides from a neighbor.
private struct TimelineTarget: Shape {
    func path(in rect: CGRect) -> Path {
        let extra = max(0, 44 - rect.height) / 2
        return Path(rect.insetBy(dx: 0, dy: -extra))
    }
}

private struct TimelinePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// The date opens the calendar; the buttons set how much time the track shows around the needle.
struct HistoryTimelineHeader: View {
    var history: HistoryPlaybackModel
    var onDate: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    static let height: CGFloat = 38

    var body: some View {
        let status = history.timelineStatus
        let empty = history.rulerPointCount == 0
        let frames = empty ? [] : HistoryTimelineFrames.available(span: history.rulerLandmarks.historySpan)
        HStack(spacing: 4) {
            Button(action: onDate) {
                HStack(spacing: 4) {
                    Text(status.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 8)
                .frame(minWidth: 44, minHeight: 30, alignment: .leading)
                .contentShape(.interaction, TimelineTarget())
            }
            .buttonStyle(TimelinePress())
            .disabled(empty)
            .accessibilityLabel("Go To")
            .accessibilityValue(status.title)
            Spacer(minLength: 0)
            if !frames.isEmpty {
                // By the number of buttons and the text size alone: fitting them beside the date would swap words for
                // letters as the date's own length changed.
                HistoryFrameControl(frames: frames, selected: HistoryTimelineFrames.selected(status.frame, in: frames),
                                    letters: textSize > .large && frames.count > 3) { history.showTimelineFrame($0) }
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

// The system's segmented control, whose glass lifts under a finger, stretches as it slides and settles with a bounce.
struct HistoryFrameControl: UIViewRepresentable {
    var frames: [HistoryRulerFrame]
    var selected: HistoryRulerFrame?
    var letters: Bool
    var onSelect: (HistoryRulerFrame) -> Void

    func makeUIView(context: Context) -> HistoryFrameSegments { HistoryFrameSegments() }

    func updateUIView(_ view: HistoryFrameSegments, context: Context) {
        view.onSelect = onSelect
        view.configure(frames: frames, letters: letters)
        view.show(selected, animated: context.environment.accessibilityReduceMotion == false)
    }
}

final class HistoryFrameSegments: UISegmentedControl {
    var onSelect: (HistoryRulerFrame) -> Void = { _ in }
    private var frames: [HistoryRulerFrame] = []
    private var letters: Bool?
    private var shown: HistoryRulerFrame?
    private var pressed: Int?
    // The track names a new frame once its zoom has settled; until then the finger's choice stands.
    private var choiceHolds = false
    private var release: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        apportionsSegmentWidthsByContent = true
        addTarget(self, action: #selector(choose), for: .valueChanged)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(frames: [HistoryRulerFrame], letters: Bool) {
        guard frames != self.frames || letters != self.letters else { return }
        self.frames = frames
        self.letters = letters
        let size = UIFont.preferredFont(forTextStyle: .footnote).pointSize
        let font = UIFont.systemFont(ofSize: size, weight: .medium), bold = UIFont.systemFont(ofSize: size, weight: .semibold)
        setTitleTextAttributes([.font: font, .foregroundColor: UIColor.secondaryLabel], for: .normal)
        setTitleTextAttributes([.font: bold, .foregroundColor: UIColor.label], for: .selected)
        removeAllSegments()
        for (index, frame) in frames.enumerated() {
            let title = letters && frame != .all ? String(frame.rawValue.prefix(1)) : frame.rawValue
            insertSegment(withTitle: title, at: index, animated: false)
            setWidth(ceil((title as NSString).size(withAttributes: [.font: bold]).width) + (letters ? 22 : 14), forSegmentAt: index)
        }
        selectedSegmentIndex = shown.flatMap { frames.firstIndex(of: $0) } ?? UISegmentedControl.noSegment
        invalidateIntrinsicContentSize()
    }

    func show(_ frame: HistoryRulerFrame?, animated: Bool) {
        shown = frame
        guard !choiceHolds, !isTracking else { return }
        let index = frame.flatMap { frames.firstIndex(of: $0) } ?? UISegmentedControl.noSegment
        guard index != selectedSegmentIndex else { return }
        guard animated, window != nil else { selectedSegmentIndex = index; return }
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.selectedSegmentIndex = index
            self.layoutIfNeeded()
        }
    }

    // A tap on the frame already chosen reports no change, but fits that frame again after a pinch.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        pressed = selectedSegmentIndex
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if let pressed, pressed == selectedSegmentIndex, touches.contains(where: { bounds.contains($0.location(in: self)) }) { choose() }
        pressed = nil
    }

    private final class SpokenSegment: UIAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityActivate() -> Bool { press(); return true }
    }

    // Large text leaves a letter on each segment; VoiceOver still says the word.
    override var accessibilityElements: [Any]? {
        get {
            guard letters == true else { return super.accessibilityElements }
            var left: CGFloat = 0
            return frames.enumerated().map { index, frame in
                let element = SpokenSegment(accessibilityContainer: self), width = widthForSegment(at: index)
                element.accessibilityLabel = frame.rawValue
                element.accessibilityTraits = index == selectedSegmentIndex ? [.button, .selected] : .button
                element.accessibilityFrameInContainerSpace = CGRect(x: left, y: 0, width: width, height: bounds.height)
                element.press = { [weak self] in self?.selectedSegmentIndex = index; self?.choose() }
                left += width
                return element
            }
        }
        set { super.accessibilityElements = newValue }
    }

    @objc private func choose() {
        guard frames.indices.contains(selectedSegmentIndex) else { return }
        pressed = nil
        choiceHolds = true
        release?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.choiceHolds = false
            self.show(self.shown, animated: true)
        }
        release = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        onSelect(frames[selectedSegmentIndex])
    }
}

struct HistoryTimelineFooter: View {
    var history: HistoryPlaybackModel
    var onLive: () -> Void
    // Follows `isBrowsing` a transaction later, so its fade cannot animate the rows that change with it.
    @State private var browsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 34

    var body: some View {
        HStack(spacing: 8) {
            caption
            Spacer(minLength: 0)
            if browsing {
                Button(action: onLive) {
                    HStack(spacing: 4) {
                        Image(systemName: "location.fill").font(.system(size: 10, weight: .semibold))
                        Text("Live")
                    }
                }
                .buttonStyle(DrawerChipButtonStyle(tint: .blue))
                .accessibilityLabel("Return to Live")
                .transition(.opacity)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: Self.height)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onChange(of: history.isBrowsing, initial: true) { _, value in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { browsing = value }
        }
    }

    @ViewBuilder private var caption: some View {
        if let caption = history.timelineStatus.caption {
            HStack(spacing: 7) {
                if let symbol = caption.symbol {
                    if let color = caption.color {
                        Image(systemName: symbol).resizable().scaledToFit()
                            .fontWeight(.semibold).foregroundStyle(.white)
                            .padding(4.5).frame(width: 20, height: 20)
                            .background(WifiPlace.tint(for: color), in: Circle())
                    } else {
                        Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                Text(caption.title).font(.subheadline.weight(.semibold)).layoutPriority(1)
                Text(caption.detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(caption.detail.isEmpty ? caption.title : "\(caption.title), \(caption.detail)")
        } else {
            HStack(spacing: 6) {
                Circle().fill(.blue).frame(width: 6, height: 6)
                Text("Live").font(.subheadline.weight(.semibold)).foregroundStyle(.blue)
            }
            .accessibilityHidden(true)
        }
    }
}

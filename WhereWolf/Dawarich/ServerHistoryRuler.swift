import Foundation

struct HistoryLoadingDay: Equatable {
    let day: Date
    let range: ClosedRange<Double>
    let state: ServerHistoryDayState
    let pointCount: Int?
    var startedAt: Date? = nil

    // A week's scale downloads only the hours around the needle, so a day can stay partial with nothing under way.
    var isLoading: Bool { state == .loading }
    // The server confirms it has points for a day with that day's totals, or by having sent some of them.
    var isOnServer: Bool { !isLoading && (state == .partial || (pointCount ?? 0) > 0) }
    var label: String { isLoading ? "Loading…" : isOnServer ? "On Dawarich" : "Not downloaded" }
}

// Missing days supply time anchors, never invented locations. Only the real points enter map geometry.
final class ServerHistoryRuler {
    let timestamps: [Date]
    let positions: [Int]
    let count: Int
    let sourcePositions: [Int]
    let routeBreaks: IndexSet
    private let sourceIndices: [Int?]
    let loadingDays: [HistoryLoadingDay]
    var serverStretches: [DateInterval] {
        var stretches: [DateInterval] = []
        for day in loadingDays where day.isOnServer {
            let start = timestamp(at: Int(day.range.lowerBound.rounded())), end = timestamp(at: Int(day.range.upperBound.rounded()))
            guard end > start else { continue }
            if let last = stretches.last, start.timeIntervalSince(last.end) < 1 {
                stretches[stretches.count - 1] = DateInterval(start: last.start, end: end)
            } else { stretches.append(DateInterval(start: start, end: end)) }
        }
        return stretches
    }
    let detailDays: Set<Date>
    let phoneStart: Date
    let snapshot: ServerHistorySnapshot
    // Runs of whole days the server has nothing for.
    let emptyStretches: [DateInterval]
    // The same stretches on the ruler, reaching to the fixes on either side where nothing is left to download between.
    let emptyRanges: [ClosedRange<Int>]
    // A silence is at least this many bars a day long. One bar for a whole quiet day left empty and nearly empty days
    // too thin for Day or Week to fill the track; busy days, with thousands of bars, keep their spacing.
    static let quietDayWidth = 48.0

    init(points: [RecordedLocation], phoneStart: Date, snapshot: ServerHistorySnapshot, now: Date) {
        self.phoneStart = phoneStart
        self.snapshot = snapshot
        let calendar = snapshot.calendar
        let sourceTimes = Set(points.map(\.timestamp))
        var anchors = Set<Date>()
        var entries = points.enumerated().map { (time: $0.element.timestamp, source: Optional($0.offset)) }
        func anchor(_ date: Date) {
            if !sourceTimes.contains(date), anchors.insert(date).inserted { entries.append((date, nil)) }
        }
        let detailDays = Set(points.map { calendar.startOfDay(for: $0.timestamp) })
        self.detailDays = detailDays
        let summaries = Dictionary(snapshot.days.map { ($0.day, $0) }, uniquingKeysWith: { _, new in new })
        let phone = points.filter { $0.id >= 0 }
        let mean = phone.count > 1 ? phone.last!.timestamp.timeIntervalSince(phone.first!.timestamp) / Double(phone.count - 1) : 60
        let nominal = max(1, mean.isFinite && mean > 0 ? mean : 60)
        var pending: [(Date, Date, Date, ServerHistoryDayState, Int?)] = []
        var reserved: [(start: Date, end: Date, count: Int)] = []
        var empty: [DateInterval] = []
        if var day = snapshot.firstDay {
            let last = min(now, phoneStart)
            while day < last {
                guard let end = calendar.date(byAdding: .day, value: 1, to: day), end > day else { break }
                let upper = min(last, end)
                // A total of zero already says what a download would.
                let nothing = snapshot.points[day]?.isEmpty != false
                    && summaries[day].map { $0.hasSummary && $0.pointCount == 0 } == true
                let missing = nothing ? [] : ServerHistoryWindow(start: day, end: upper).subtracting(snapshot.coverage(on: day))
                for window in missing where window.end > window.start {
                    let through = window.end.addingTimeInterval(-0.001)
                    anchor(window.start); anchor(through)
                    let state: ServerHistoryDayState = snapshot.loadingDays.contains(day) || summaries[day]?.state == .loading ? .loading
                        : (snapshot.windows[day]?.isEmpty == false ? .partial : .notDownloaded)
                    let fraction = window.end.timeIntervalSince(window.start) / end.timeIntervalSince(day)
                    let estimate = summaries[day].flatMap { $0.hasSummary ? Double($0.pointCount) * fraction : nil }
                        ?? window.end.timeIntervalSince(window.start) / nominal
                    let count = max(2, estimate, Self.quietDayWidth * fraction)
                    reserved.append((window.start, through, Int(min(100_000_000, count))))
                    pending.append((day, window.start, through, state, summaries[day]?.hasSummary == true ? summaries[day]?.pointCount : nil))
                }
                if nothing || (missing.isEmpty && snapshot.points[day]?.isEmpty == true) {
                    anchor(day); anchor(upper.addingTimeInterval(-0.001))
                    if let last = empty.last, last.end == day { empty[empty.count - 1] = DateInterval(start: last.start, end: upper) }
                    else { empty.append(DateInterval(start: day, end: upper)) }
                }
                day = end
            }
        }
        emptyStretches = empty
        entries.sort { $0.time == $1.time ? ($0.source ?? -1) < ($1.source ?? -1) : $0.time < $1.time }
        let ordered = entries.map { $0.time }
        timestamps = ordered
        sourceIndices = entries.map { $0.source }
        var knots = [Int](repeating: 0, count: entries.count)
        var sourcePositions = [Int](repeating: 0, count: points.count)
        var missing = 0
        for index in entries.indices {
            if index > 0 {
                while missing < reserved.count, reserved[missing].end <= entries[index - 1].time { missing += 1 }
                let silence = entries[index].time.timeIntervalSince(entries[index - 1].time)
                var width = entries[index].time <= phoneStart ? max(1, Int((silence / 86_400 * Self.quietDayWidth).rounded())) : 1
                if missing < reserved.count {
                    let day = reserved[missing]
                    if entries[index - 1].time >= day.start, entries[index].time <= day.end {
                        let fraction = silence / max(0.001, day.end.timeIntervalSince(day.start))
                        width = max(1, Int((Double(day.count - 1) * fraction).rounded()))
                    }
                }
                knots[index] = knots[index - 1] + width
            }
            if let source = entries[index].source { sourcePositions[source] = knots[index] }
        }
        positions = knots
        count = knots.last.map { $0 + 1 } ?? 0
        self.sourcePositions = sourcePositions
        func index(at time: Date) -> Double {
            let sample = HistoryRulerFraming.index(at: time, timestamps: ordered)
            guard !knots.isEmpty else { return 0 }
            let lo = Int(sample), hi = min(knots.count - 1, lo + 1)
            return Double(knots[lo]) + Double(knots[hi] - knots[lo]) * (sample - Double(lo))
        }
        emptyRanges = empty.compactMap { stretch in
            var lower = HistoryLandmarks.lowerBound(ordered.count) { ordered[$0] >= stretch.start }
            var upper = HistoryLandmarks.lowerBound(ordered.count) { ordered[$0] >= stretch.end } - 1
            guard lower < upper else { return nil }
            if lower > 0, entries[lower - 1].source != nil { lower -= 1 }
            if upper + 1 < entries.count, entries[upper + 1].source != nil { upper += 1 }
            return knots[lower]...knots[upper]
        }
        loadingDays = pending.map { day, start, end, state, count in
            .init(day: day, range: index(at: start)...index(at: end), state: state, pointCount: count, startedAt: start)
        }
        var breaks = IndexSet(), gap = 0
        for index in sourcePositions.indices.dropFirst() {
            let start = Double(sourcePositions[index - 1]), end = Double(sourcePositions[index])
            while gap < loadingDays.count, loadingDays[gap].range.upperBound <= start { gap += 1 }
            guard gap < loadingDays.count, loadingDays[gap].range.lowerBound < end else { continue }
            // Fixes waiting to upload can be older than the phone's own history. Nothing is missing between two in a row;
            // breaking at each made every fix a line of its own, thousands of them after a long outage, and drew no trail.
            let previous = points[index - 1], next = points[index]
            if ServerHistoryMerge.isRecordedHere(previous.id), ServerHistoryMerge.isRecordedHere(next.id),
               next.timestamp.timeIntervalSince(previous.timestamp) < CoverageReport.gapThreshold { continue }
            breaks.insert(index)
        }
        routeBreaks = breaks
    }

    func index(forSourcePosition position: Double) -> Double {
        guard !sourcePositions.isEmpty else { return 0 }
        let value = min(Double(sourcePositions.count - 1), max(0, position))
        let lo = Int(value), hi = min(sourcePositions.count - 1, lo + 1)
        return Double(sourcePositions[lo]) + Double(sourcePositions[hi] - sourcePositions[lo]) * (value - Double(lo))
    }

    func sourcePosition(at index: Double) -> Double? {
        guard index >= 0, index < Double(count), !positions.isEmpty else { return nil }
        let hi = min(positions.count - 1, HistoryLandmarks.lowerBound(positions.count) { Double(positions[$0]) >= index })
        if Double(positions[hi]) == index { return sourceIndices[hi].map(Double.init) }
        let lo = max(0, hi - 1)
        guard let first = sourceIndices[lo], let last = sourceIndices[hi] else { return nil }
        let fraction = (index - Double(positions[lo])) / Double(max(1, positions[hi] - positions[lo]))
        return Double(first) + Double(last - first) * fraction
    }

    func index(at time: Date) -> Double {
        guard !positions.isEmpty else { return 0 }
        let sample = HistoryRulerFraming.index(at: time, timestamps: timestamps)
        let lo = Int(sample), hi = min(positions.count - 1, lo + 1)
        return Double(positions[lo]) + Double(positions[hi] - positions[lo]) * (sample - Double(lo))
    }

    func timestamp(at index: Int) -> Date { time(at: Double(index)) ?? .distantPast }

    func time(at index: Double) -> Date? {
        guard !timestamps.isEmpty else { return nil }
        let bounded = min(Double(max(0, count - 1)), max(0, index))
        let hi = min(positions.count - 1, HistoryLandmarks.lowerBound(positions.count) { Double(positions[$0]) >= bounded })
        let lo = max(0, hi - 1)
        let fraction = (bounded - Double(positions[lo])) / Double(max(1, positions[hi] - positions[lo]))
        return timestamps[lo].addingTimeInterval(timestamps[hi].timeIntervalSince(timestamps[lo]) * fraction)
    }

    func emptyStretch(at time: Date) -> DateInterval? {
        let next = HistoryLandmarks.lowerBound(emptyStretches.count) { emptyStretches[$0].end > time }
        return next < emptyStretches.count && emptyStretches[next].start <= time ? emptyStretches[next] : nil
    }

    func loadingDay(at index: Double) -> HistoryLoadingDay? {
        let next = HistoryLandmarks.lowerBound(loadingDays.count) { loadingDays[$0].range.upperBound >= index }
        return next < loadingDays.count && loadingDays[next].range.contains(index) ? loadingDays[next] : nil
    }
}

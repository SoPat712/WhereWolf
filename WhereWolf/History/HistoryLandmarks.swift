import Foundation
import CoreLocation

// Eleven immutable prefix sums cover the dial. Building them with the landmarks keeps powers and
// collection walks off the gesture path; a frame interpolates two scalars, or binary-searches them.
final class HistoryRulerAxis {
    static let weightSteps = 10
    let count: Int
    let interval: TimeInterval?
    private let cumulative: [[Double]]
    private let samplePositions: [Int]?
    // Time share by progress from five minutes to a day per bar, or nil where the plain curve already holds.
    private let schedule: [Double]?

    init(timestamps: [Date], positions: [Int]? = nil) {
        samplePositions = positions
        let pointCount = positions?.last.map { $0 + 1 } ?? timestamps.count
        count = pointCount
        let span = timestamps.last.flatMap { last in timestamps.first.map { last.timeIntervalSince($0) } } ?? 0
        let mean = pointCount > 1 ? span / Double(pointCount - 1) : 0
        let meanInterval = mean.isFinite && mean > 0 ? mean : nil
        interval = meanInterval
        guard pointCount > 1, let interval = meanInterval else { cumulative = []; schedule = nil; return }
        let intervals = timestamps.indices.dropFirst().map { index -> (duration: Double, width: Double) in
            let value = timestamps[index].timeIntervalSince(timestamps[index - 1])
            let width = Double(positions.map { $0[index] - $0[index - 1] } ?? 1)
            return (value.isFinite && value >= 0 ? max(0.000_001, value) / interval / width : 1, width)
        }
        let stay = Self.stayInterval(intervals)
        var stayWidths = [1.0]
        cumulative = (0...Self.weightSteps).map { step in
            if step == 0 { return positions?.map(Double.init) ?? (0..<timestamps.count).map(Double.init) }
            let weight = Double(step) / Double(Self.weightSteps)
            var sum = 0.0
            var prefix = [0.0]
            prefix.reserveCapacity(timestamps.count)
            for interval in intervals { sum += interval.width * pow(interval.duration, weight); prefix.append(sum) }
            let normalization = Double(pointCount - 1) / sum
            for index in prefix.indices { prefix[index] *= normalization }
            prefix[prefix.count - 1] = Double(pointCount - 1)
            stayWidths.append(normalization * pow(stay, weight))
            return prefix
        }
        schedule = Self.schedule(stayWidths: stayWidths)
    }

    // The approved sketch's beta is 1-w. Keep its smoothstep in log time, without quantizing gestures.
    static func weight(secondsPerBar: TimeInterval) -> Double {
        let t = progress(secondsPerBar: secondsPerBar)
        return t * t * (3 - 2 * t)
    }

    private static let span = log(86_400.0 / 300)

    private static func progress(secondsPerBar: TimeInterval) -> Double {
        secondsPerBar > 300 ? min(1, log(secondsPerBar / 300) / span) : 0
    }

    func weight(secondsPerBar: TimeInterval) -> Double {
        guard let schedule else { return Self.weight(secondsPerBar: secondsPerBar) }
        let place = Self.progress(secondsPerBar: secondsPerBar) * Double(schedule.count - 1)
        let lower = Int(place)
        guard lower + 1 < schedule.count else { return 1 }
        return schedule[lower] + (schedule[lower + 1] - schedule[lower]) * (place - Double(lower))
    }

    // A stay's fixes are far apart, so it widens as time takes over from points. The spacing between its fixes,
    // as a multiple of the average: nine tenths of recorded time passes in intervals no longer than this.
    private static func stayInterval(_ intervals: [(duration: Double, width: Double)]) -> Double {
        let sorted = intervals.sorted { $0.duration < $1.duration }
        let total = sorted.reduce(0) { $0 + $1.duration * $1.width }
        var sum = 0.0
        for interval in sorted {
            sum += interval.duration * interval.width
            if sum >= total * 0.9 { return interval.duration }
        }
        return 1
    }

    // Zooming out must never widen a stay: time then takes over only as fast as the bars shrink, and catches up
    // with the plain curve by a day per bar. Where no curve can do that, spread the growth evenly.
    static func schedule(stayWidths: [Double], count: Int = 96) -> [Double]? {
        guard let last = stayWidths.last, last > 1, stayWidths.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        func width(_ weight: Double) -> Double {
            let place = weight * Double(stayWidths.count - 1)
            let lower = min(stayWidths.count - 2, Int(place))
            return stayWidths[lower] + (stayWidths[lower + 1] - stayWidths[lower]) * (place - Double(lower))
        }
        func weight(reaching target: Double, from low: Double, to high: Double) -> Double {
            var low = low, high = high
            for _ in 0..<30 {
                let middle = (low + high) / 2
                if width(middle) <= target { low = middle } else { high = middle }
            }
            return low
        }
        let growth = exp(0.95 * span / Double(count))
        var result = [0.0]
        var limited = false
        for step in 1...count {
            let t = Double(step) / Double(count), previous = result[step - 1]
            let plain = max(previous, t * t * (3 - 2 * t))
            let limit = width(previous) * growth
            if width(plain) <= limit { result.append(plain) }
            else { limited = true; result.append(weight(reaching: limit, from: previous, to: plain)) }
        }
        guard limited else { return nil }
        if result[count] < 0.999 {
            result = (0...count).map { weight(reaching: pow(last, Double($0) / Double(count)), from: 0, to: 1) }
        }
        result[0] = 0
        result[count] = 1
        return result
    }

    func mapping(pointsPerBar: Double, pointCount: Int, interval: TimeInterval? = nil) -> Mapping {
        let interval = interval ?? self.interval ?? 0
        let weight = weight(secondsPerBar: interval * pointsPerBar)
        // Even a sparse archive's Every point remains literal. Open its dial smoothly over the first
        // octave when the average interval already exceeds five minutes; ordinary phone history uses 1.
        let opening = interval > 300 ? min(1, max(0, log(max(1, pointsPerBar)) / log(2))) : 1
        return mapping(weight: weight * opening * opening * (3 - 2 * opening), pointCount: pointCount)
    }

    func mapping(weight: Double, pointCount: Int) -> Mapping {
        Mapping(axis: self, weight: weight, pointCount: pointCount)
    }

    struct Mapping: Equatable {
        let axis: HistoryRulerAxis?
        let weight: Double
        let pointCount: Int
        private let lower: Int
        private let upper: Int
        private let fraction: Double

        init(axis: HistoryRulerAxis? = nil, weight: Double = 0, pointCount: Int) {
            self.axis = axis
            self.weight = axis?.cumulative.isEmpty == false && weight.isFinite ? min(1, max(0, weight)) : 0
            self.pointCount = max(0, pointCount)
            let dial = self.weight * Double(HistoryRulerAxis.weightSteps)
            lower = Int(floor(dial))
            upper = min(HistoryRulerAxis.weightSteps, lower + 1)
            fraction = dial - Double(lower)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.weight == rhs.weight && lhs.pointCount == rhs.pointCount && (lhs.weight == 0 || lhs.axis === rhs.axis)
        }

        private func rawPrefix(at index: Int) -> Double {
            guard weight > 0, let axis, index < axis.count else { return Double(index) }
            func sample(_ index: Int) -> Double {
                let a = axis.cumulative[lower][index]
                return a + (axis.cumulative[upper][index] - a) * fraction
            }
            guard let positions = axis.samplePositions else { return sample(index) }
            let next = HistoryLandmarks.lowerBound(positions.count) { positions[$0] >= index }
            guard next > 0 else { return sample(0) }
            guard next < positions.count else { return sample(positions.count - 1) }
            let t = Double(index - positions[next - 1]) / Double(positions[next] - positions[next - 1])
            return sample(next - 1) + (sample(next) - sample(next - 1)) * t
        }

        private func prefix(at index: Int) -> Double {
            let last = min(pointCount, axis?.count ?? 0) - 1
            if let axis, last > 0, pointCount < axis.count {
                return rawPrefix(at: index) * Double(last) / rawPrefix(at: last)
            }
            return rawPrefix(at: index)
        }

        func coordinate(at index: Double) -> Double {
            // Extend pending appends and the last point-to-Live interval uniformly. Live is always count.
            guard weight > 0, let axis, index > 0, index < Double(min(pointCount, axis.count) - 1) else { return index }
            let lo = Int(floor(index)), t = index - floor(index)
            return prefix(at: lo) + (prefix(at: lo + 1) - prefix(at: lo)) * t
        }

        func index(at coordinate: Double) -> Double {
            guard weight > 0, let axis, coordinate > 0,
                  coordinate < Double(min(pointCount, axis.count) - 1) else { return coordinate }
            if let positions = axis.samplePositions, pointCount == axis.count {
                func value(_ sample: Int) -> Double {
                    let a = axis.cumulative[lower][sample]
                    return a + (axis.cumulative[upper][sample] - a) * fraction
                }
                var lo = 0, hi = positions.count - 1
                while hi - lo > 1 {
                    let mid = (lo + hi) / 2
                    if value(mid) <= coordinate { lo = mid } else { hi = mid }
                }
                let a = value(lo), b = value(hi)
                return Double(positions[lo]) + (coordinate - a) / max(Double.leastNormalMagnitude, b - a)
                    * Double(positions[hi] - positions[lo])
            }
            var lo = 0, hi = min(pointCount, axis.count) - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if prefix(at: mid) <= coordinate { lo = mid } else { hi = mid }
            }
            let a = prefix(at: lo), b = prefix(at: hi)
            return Double(lo) + (coordinate - a) / max(Double.leastNormalMagnitude, b - a)
        }

        func reverseCoordinate(at position: Double) -> Double {
            weight == 0 ? position : Double(pointCount) - coordinate(at: Double(pointCount) - position)
        }

        func reversePosition(at coordinate: Double) -> Double {
            weight == 0 ? coordinate : Double(pointCount) - index(at: Double(pointCount) - coordinate)
        }
    }
}

enum HistoryRulerFrame: String, CaseIterable, Hashable {
    case day = "Day", week = "Week", month = "Month", year = "Year", all = "All"

    func interval(containing date: Date, calendar: Calendar) -> DateInterval? {
        switch self {
        case .day: return calendar.dateInterval(of: .day, for: date)
        case .week:
            // The sketch uses Monday weeks, independently of the first weekday in the locale.
            var calendar = calendar
            calendar.firstWeekday = 2
            return calendar.dateInterval(of: .weekOfYear, for: date)
        case .month: return calendar.dateInterval(of: .month, for: date)
        case .year: return calendar.dateInterval(of: .year, for: date)
        case .all: return nil
        }
    }
}

struct HistoryRulerStretch: Equatable {
    var range: ClosedRange<Double>
    let title: String
    var timeRange: ClosedRange<Date>? = nil
    var frame: HistoryRulerFrame? = nil
    var accessibility: String {
        "Fit \(title)" + (timeRange.map { ", \($0.lowerBound.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }
}

struct HistoryRulerHitTarget: Equatable {
    let frame: CGRect
    let stretch: HistoryRulerStretch
    var priority = 0

    var touchFrame: CGRect {
        frame.insetBy(dx: -max(0, 44 - frame.width) / 2, dy: -max(0, 44 - frame.height) / 2)
    }

    func touchFrame(in bounds: CGRect) -> CGRect {
        var target = touchFrame
        target.origin.x = max(bounds.minX, min(bounds.maxX - target.width, target.minX))
        target.origin.y = max(bounds.minY, min(bounds.maxY - target.height, target.minY))
        return target.intersection(bounds)
    }

    static func pick(at point: CGPoint, in targets: [Self], bounds: CGRect? = nil) -> Self? {
        targets.filter { target in
            (bounds.map { target.touchFrame(in: $0) } ?? target.touchFrame).contains(point)
        }.min {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return hypot($0.frame.midX - point.x, $0.frame.midY - point.y)
                < hypot($1.frame.midX - point.x, $1.frame.midY - point.y)
        }
    }
}

enum HistoryRulerFraming {
    struct Fit {
        let step: Double
        let position: Double
        let stretch: HistoryRulerStretch
    }

    static func nearestFrame(to step: Double, fits: [(HistoryRulerFrame, Fit)]) -> HistoryRulerFrame? {
        fits.min { abs(log(max(1, $0.1.step) / max(1, step)))
            < abs(log(max(1, $1.1.step) / max(1, step))) }?.0
    }

    static func index(at time: Date, timestamps: [Date]) -> Double {
        index(at: time, pointCount: timestamps.count, timestampAt: { timestamps[$0] })
    }

    static func index(at time: Date, pointCount: Int, timestampAt: (Int) -> Date) -> Double {
        guard pointCount > 0 else { return 0 }
        let next = HistoryLandmarks.lowerBound(pointCount) { timestampAt($0) >= time }
        guard next > 0 else { return 0 }
        guard next < pointCount else { return Double(pointCount - 1) }
        let duration = timestampAt(next).timeIntervalSince(timestampAt(next - 1))
        return Double(next - 1) + (duration > 0 ? time.timeIntervalSince(timestampAt(next - 1)) / duration : 1)
    }

    // `fill` is the share of the ruler the stretch takes: 92% for a whole frame, less for the part of one
    // that history reaches when the needle sits near its first or newest fix.
    static func fit(_ stretch: HistoryRulerStretch, axis: HistoryRulerAxis,
                    detents: HistoryRulerCoarseDrag.Detents, width: CGFloat, pointCount: Int? = nil,
                    interval: TimeInterval? = nil, fill: Double = 0.92) -> Fit {
        let count = pointCount ?? axis.count
        let last = Double(max(0, count - 1))
        let lo = min(last, max(0, stretch.range.lowerBound))
        let hi = min(last, max(lo, stretch.range.upperBound))
        let target = max(1, Double(width) * fill)
        func screenWidth(at step: Double) -> Double {
            let mapping = axis.mapping(pointsPerBar: step, pointCount: count, interval: interval)
            let spacing = HistoryRulerCoarseDrag.scale(step: step, coarsest: detents.steps[0]).spacing
            return (mapping.coordinate(at: hi) - mapping.coordinate(at: lo)) / step * Double(spacing)
        }
        // A sparse silence can grow before it shrinks as Blend opens. Search the bounded dial first,
        // then refine its last descending crossing; a binary search from Every point misses that frame.
        let end = log(detents.steps[0])
        let samples = 64
        var best = 0.0, error = abs(log(max(0.000_001, screenWidth(at: 1)) / target))
        var previous = screenWidth(at: 1)
        var crossing: (lower: Double, upper: Double, descending: Bool)?
        for sample in 1...samples {
            let value = end * Double(sample) / Double(samples)
            let width = screenWidth(at: exp(value))
            let nextError = abs(log(max(0.000_001, width) / target))
            if nextError < error { best = value; error = nextError }
            if previous >= target && width <= target {
                crossing = (end * Double(sample - 1) / Double(samples), value, true)
            } else if previous <= target && width >= target && crossing == nil {
                crossing = (end * Double(sample - 1) / Double(samples), value, false)
            }
            previous = width
        }
        if var crossing {
            for _ in 0..<40 {
                let middle = (crossing.lower + crossing.upper) / 2
                let tooWide = screenWidth(at: exp(middle)) > target
                if tooWide == crossing.descending { crossing.lower = middle } else { crossing.upper = middle }
            }
            best = crossing.descending ? crossing.upper : crossing.lower
        }
        let step = exp(best)
        let mapping = axis.mapping(pointsPerBar: step, pointCount: count, interval: interval)
        let midpoint = (mapping.coordinate(at: lo) + mapping.coordinate(at: hi)) / 2
        var stretch = stretch
        stretch.range = lo...hi
        return Fit(step: step, position: Double(count) - mapping.index(at: midpoint), stretch: stretch)
    }
}

struct HistoryStop: Identifiable, Equatable {
    let id: Int
    let end: Int
    let arrival: Date
    let departure: Date
    let name: String?
    let symbol: String
    let color: String
    let nameID: String?

    let label: String
    var accessibility: String {
        "\(name ?? "Stop"), arrived \(arrival.formatted(date: .omitted, time: .shortened))"
    }
    var title: String { name ?? "Stop" }

    init(id: Int, end: Int, arrival: Date, departure: Date, name: String?, symbol: String, color: String, nameID: String? = nil) {
        self.id = id
        self.end = end
        self.arrival = arrival
        self.departure = departure
        self.name = name
        self.symbol = symbol
        self.color = color
        self.nameID = nameID
        label = name ?? "Stop · \(max(1, Int(departure.timeIntervalSince(arrival) / 60))) min"
    }
}

// A silence of at least Coverage's gap length between two stored fixes outside a stop. A phone that logs
// only when it moves goes quiet while parked, so a stop explains its own silences.
struct HistoryGap: Equatable {
    let index: Int
    let duration: TimeInterval
    // A recorded flight that explains the silence: the phone was in the air, not losing data.
    var flight: DawarichFlight? = nil
    var label: String { "\(flight?.route ?? "No data") · \(ReplayActivity.format(duration))" }
    var title: String { flight.map { "\($0.accessibility), \(ReplayActivity.format(duration))" } ?? label }
}

// Built once with the landmarks. A gap is a flight's when the flight covers most of it, or when the gap lies
// within the flight padded by an hour each side, since phones often log a few fixes at the gate.
struct HistoryFlightMatcher {
    static let padding: TimeInterval = 3_600
    private let flights: [(flight: DawarichFlight, window: DateInterval)]
    private let latestEnds: [Date]

    init(_ flights: [DawarichFlight]) {
        self.flights = flights.compactMap { flight in flight.window.map { (flight, $0) } }
            .sorted { ($0.window.start, $0.flight.id) < ($1.window.start, $1.flight.id) }
        var end = Date.distantPast
        latestEnds = self.flights.map { end = max(end, $0.window.end); return end }
    }

    var isEmpty: Bool { flights.isEmpty }

    // The edges a flight explains. The route line breaks across them, since a line through the air would cross
    // the flight's arc, straight where the arc curves; the marker flies the great circle instead.
    func breaks(_ timestamps: [Date]) -> IndexSet {
        guard !isEmpty else { return [] }
        var result = IndexSet()
        for index in timestamps.indices.dropFirst()
        where timestamps[index].timeIntervalSince(timestamps[index - 1]) >= CoverageReport.gapThreshold
            && flight(from: timestamps[index - 1], to: timestamps[index]) != nil {
            result.insert(index)
        }
        return result
    }

    func flight(from start: Date, to end: Date) -> DawarichFlight? {
        guard end > start, !flights.isEmpty else { return nil }
        let first = HistoryLandmarks.lowerBound(latestEnds.count) { latestEnds[$0] > start.addingTimeInterval(-Self.padding) }
        let last = HistoryLandmarks.lowerBound(flights.count) { flights[$0].window.start >= end.addingTimeInterval(Self.padding) }
        guard first < last else { return nil }
        let duration = end.timeIntervalSince(start)
        var best: (flight: DawarichFlight, overlap: TimeInterval)?
        for (flight, window) in flights[first..<last] {
            let overlap = max(0, min(end, window.end).timeIntervalSince(max(start, window.start)))
            let inside = window.start.addingTimeInterval(-Self.padding) <= start && end <= window.end.addingTimeInterval(Self.padding)
            guard overlap > 0, inside || overlap * 2 > duration else { continue }
            if best.map({ overlap > $0.overlap }) ?? true { best = (flight, overlap) }
        }
        return best?.flight
    }
}

struct HistoryStopBoundary: Equatable {
    let index: Int
    let stop: HistoryStop
    let isArrival: Bool
    let event: String
    var accessibility: String {
        let clock = time.formatted(date: .omitted, time: .shortened)
        return isArrival ? "\(stop.title), arrived \(clock)" : "left \(stop.title) \(clock)"
    }
    var time: Date { isArrival ? stop.arrival : stop.departure }

    func clamped(to pointCount: Int) -> HistoryStopBoundary? {
        guard pointCount > 0 else { return nil }
        let index = min(pointCount - 1, max(0, index))
        return index == self.index ? self : HistoryStopBoundary(index: index, stop: stop, isArrival: isArrival)
    }

    init(index: Int, stop: HistoryStop, isArrival: Bool) {
        self.index = index
        self.stop = stop
        self.isArrival = isArrival
        if let name = stop.name { event = isArrival ? "Arrived at \(name)" : "Left \(name)" }
        else { event = isArrival ? "Arrived at a stop" : "Left a stop" }
    }
}

struct HistoryTimeMark: Hashable {
    enum Style: Hashable { case year, month, weekday, weekdayLetter, minute, hour }
    let index: Int
    let time: Date
    let style: Style
    var position: Double? = nil
}

struct HistoryJourneyRow: Identifiable, Equatable {
    let start: Int
    let end: Int
    var id: String { "\(start)-\(end)-\(isStop)" }
    let startTime: Date
    let endTime: Date
    let title: String
    let symbol: String
    let color: String
    let distance: Double?
    let isStop: Bool

    var timeRange: String {
        "\(startTime.formatted(date: .omitted, time: .shortened)) – \(endTime.formatted(date: .omitted, time: .shortened))"
    }
    func detail(metric: Bool) -> String {
        guard let distance else { return timeRange }
        return "\(timeRange) · \(ReplayStatus.distanceText(distance, metric: metric))"
    }
    func contains(_ position: Double) -> Bool { position >= Double(start) && position <= Double(end) }
    func viewingText(at position: Double) -> String? { contains(position) ? "Viewing" : nil }
}

struct HistoryJourneyDay: Identifiable {
    let id: Date
    let rows: [HistoryJourneyRow]
}

// Immutable point-index metadata shared by UIKit drawing, navigation and the Go To sheet.
// Only the bounded, main-actor text cache mutates after publication.
final class HistoryLandmarks {
    static let timeMinutes = [1, 5, 15, 60, 360]
    let timestamps: [Date]
    let rulerAxis: HistoryRulerAxis
    let rulerFrames: [HistoryRulerFrame]
    private let rulerDayStretches: [Date: HistoryRulerStretch]
    let stops: [HistoryStop]
    let boundaries: [HistoryStopBoundary]
    let gaps: [HistoryGap]
    let days: [HistoryTimeMark]
    let months: [HistoryTimeMark]
    let years: [HistoryTimeMark]
    let loadingDays: [HistoryLoadingDay]
    // Runs of days the server holds and this phone has not downloaded.
    let serverStretches: [DateInterval]
    let isServerRuler: Bool
    private let serverRuler: ServerHistoryRuler?
    let timeMarks: [[HistoryTimeMark]]
    let journey: [HistoryJourneyDay]
    let daySummaries: PhoneHistoryDaySummaryProvider
    // Mix cells, built here so a frame reads ranges and totals instead of walking points.
    let dayCells: [HistoryDayCell]
    let monthCells: [HistoryPeriodCell]
    let yearCells: [HistoryPeriodCell]
    let homeMoves: [HistoryHomeMove]
    let historySpan: TimeInterval
    private let distancePrefix: [Double]
    private let calendar: Calendar
    private let locale: Locale
    @MainActor private var textCache: [HistoryTimeMark: String] = [:]
    @MainActor private var formatters: [HistoryTimeMark.Style: DateFormatter] = [:]
    @MainActor var cachedMarkTextCount: Int { textCache.count }

    typealias Builder = ([RecordedLocation], ReplayTimeline, [WifiPlace], Calendar, Locale,
                         @escaping (HistoryLandmarks) -> Void) -> Void
    private static let buildQueue = DispatchQueue(label: "me.joshpatra.WhereWolf.history-landmarks", qos: .utility)

    static func build(points: [RecordedLocation], timeline: ReplayTimeline, places: [WifiPlace],
                      calendar: Calendar, locale: Locale, completion: @escaping (HistoryLandmarks) -> Void) {
        buildQueue.async {
            let landmarks = HistoryLandmarks(points: points, timeline: timeline, places: places,
                                              calendar: calendar, locale: locale)
            DispatchQueue.main.async { completion(landmarks) }
        }
    }

    init(points: [RecordedLocation], timeline: ReplayTimeline, places: [WifiPlace],
         calendar: Calendar = .current, locale: Locale = .current,
         matchDistance: Double = GLWifiPlaceMatchDistance, ruler: ServerHistoryRuler? = nil,
         timeDetailDays: Set<Date>? = nil, stopNames: DawarichStopNames = DawarichStopNames(), axis: HistoryRulerAxis? = nil) {
        self.calendar = calendar
        self.locale = locale
        let timestamps = ruler?.timestamps ?? points.map(\.timestamp)
        loadingDays = ruler?.loadingDays ?? []
        serverStretches = ruler?.serverStretches ?? []
        isServerRuler = ruler != nil
        serverRuler = ruler
        self.timestamps = timestamps
        rulerAxis = axis ?? HistoryRulerAxis(timestamps: timestamps, positions: ruler?.positions)
        if let first = timestamps.first, let last = timestamps.last, timestamps.count > 1 {
            let days = (calendar.dateComponents([.day], from: calendar.startOfDay(for: first),
                                               to: calendar.startOfDay(for: last)).day ?? 0) + 1
            rulerFrames = HistoryRulerFrame.allCases.filter { frame in
                guard frame != .all else { return true }
                guard let interval = frame.interval(containing: last, calendar: calendar) else { return false }
                let needed = calendar.dateComponents([.day], from: interval.start, to: interval.end).day ?? 1
                return days >= needed
            }
        } else { rulerFrames = [] }
        var names = stopNames
        if let ruler {
            let additional = ruler.snapshot.days.flatMap(\.stops).compactMap { interval -> DawarichStopVisit? in
                guard !names.days.contains(calendar.startOfDay(for: interval.startedAt)),
                      let visit = interval.visit else { return nil }
                return visit.clipped(from: interval.startedAt, to: interval.endedAt)
            }
            names.visits += additional
        }
        let namer = HistoryStopNamer(wifi: places, names: names, distance: matchDistance)
        var detected = timeline.stays.map { stay in
            let first = points[stay.start]
            // Unwrap longitude about the first fix so a stay at the dateline has a local center.
            let latitudes = points[stay.start...stay.end].map(\.latitude)
            let longitudes = points[stay.start...stay.end].map { point -> Double in
                let delta = point.longitude - first.longitude
                return first.longitude + delta - (delta / 360).rounded() * 360
            }
            var longitude = (longitudes.min()! + longitudes.max()!) / 2
            longitude -= floor((longitude + 180) / 360) * 360
            let center = CLLocation(latitude: (latitudes.min()! + latitudes.max()!) / 2, longitude: longitude)
            let name = namer.name(at: center, from: first.timestamp, to: points[stay.end].timestamp)
            return HistoryStop(id: ruler.map { Int($0.index(at: points[stay.start].timestamp).rounded()) } ?? stay.start,
                               end: ruler.map { Int($0.index(at: points[stay.end].timestamp).rounded()) } ?? stay.end,
                               arrival: points[stay.start].timestamp,
                               departure: points[stay.end].timestamp, name: name?.title,
                               symbol: name?.symbol ?? "mappin", color: name?.color ?? "gray", nameID: name?.identity)
        }
        if let ruler {
            // A day's visits stand until its downloaded windows cover them: the first pages of a day hold only a
            // few hours, and replacing every visit with the stays found in them took the day's stops off the
            // ruler until the last page arrived.
            let visits = ruler.snapshot.days.flatMap { day -> [ServerHistoryInterval] in
                let coverage = ruler.snapshot.points[day.day] == nil ? [] : ruler.snapshot.coverage(on: day.day)
                return day.stops.filter { visit in
                    !coverage.contains { $0.start <= visit.startedAt && $0.end >= visit.endedAt }
                }
            }.filter { $0.startedAt < ruler.phoneStart }
            if !visits.isEmpty {
                detected.removeAll { stop in
                    stop.departure < ruler.phoneStart && visits.contains {
                        $0.startedAt <= stop.departure && $0.endedAt >= stop.arrival
                    }
                }
                detected += visits.map { visit in
                    let center = visit.visit?.place?.location
                    let name = center.flatMap { namer.name(at: $0, from: visit.startedAt, to: visit.endedAt) }
                    return HistoryStop(id: Int(ruler.index(at: visit.startedAt).rounded()),
                        end: Int(ruler.index(at: min(visit.endedAt, ruler.phoneStart)).rounded()),
                        arrival: visit.startedAt, departure: min(visit.endedAt, ruler.phoneStart),
                        name: name?.title, symbol: name?.symbol ?? "mappin", color: name?.color ?? "gray", nameID: name?.identity)
                }
                detected.sort { $0.id == $1.id ? $0.end < $1.end : $0.id < $1.id }
            }
        }
        // A fix that strays out of the box splits one visit in two; show it once. An unnamed pair must touch,
        // so two places across town minutes apart stay separate.
        var stops: [HistoryStop] = []
        for stop in detected {
            if let previous = stops.last, (previous.nameID ?? previous.name) == (stop.nameID ?? stop.name),
               stop.arrival.timeIntervalSince(previous.departure) < CoverageReport.gapThreshold,
               stop.name != nil || stop.id - previous.end <= 1 {
                stops[stops.count - 1] = HistoryStop(id: previous.id, end: stop.end, arrival: previous.arrival,
                    departure: stop.departure, name: previous.name, symbol: previous.symbol, color: previous.color, nameID: previous.nameID)
            } else {
                stops.append(stop)
            }
        }
        self.stops = stops
        boundaries = stops.flatMap { stop in
            [HistoryStopBoundary(index: stop.id, stop: stop, isArrival: true),
             HistoryStopBoundary(index: stop.end, stop: stop, isArrival: false)]
        }.sorted { $0.index == $1.index ? !$0.isArrival && $1.isArrival : $0.index < $1.index }
        let flights = HistoryFlightMatcher(stopNames.flights)
        gaps = timestamps.indices.dropFirst().compactMap { index in
            let duration = timestamps[index].timeIntervalSince(timestamps[index - 1])
            guard duration >= CoverageReport.gapThreshold else { return nil }
            let flight = flights.flight(from: timestamps[index - 1], to: timestamps[index])
            // Downloaded server days show no silences, only a flight between two real fixes; missing windows read as loading.
            if let ruler, timestamps[index - 1] < ruler.phoneStart {
                guard flight != nil, ruler.loadingDay(at: Double(ruler.positions[index - 1])) == nil,
                      ruler.loadingDay(at: Double(ruler.positions[index])) == nil else { return nil }
            }
            let projected = ruler?.positions[index] ?? index
            let stop = Self.lowerBound(stops.count) { stops[$0].end >= projected }
            if stops.indices.contains(stop), stops[stop].id < projected { return nil }
            return HistoryGap(index: projected, duration: duration, flight: flight)
        }
        let marks = Self.marks(timestamps: timestamps, calendar: calendar,
                               detailDays: ruler?.detailDays ?? timeDetailDays)
        func project(_ mark: HistoryTimeMark) -> HistoryTimeMark {
            guard let ruler else { return mark }
            return HistoryTimeMark(index: ruler.positions[min(ruler.positions.count - 1, mark.index)],
                time: mark.time, style: mark.style, position: ruler.index(at: mark.time))
        }
        days = marks.days.map(project)
        months = ruler == nil ? [] : Self.calendarMarks(.month, style: .month, timestamps: timestamps, calendar: calendar).map(project)
        years = ruler == nil ? [] : Self.calendarMarks(.year, style: .year, timestamps: timestamps, calendar: calendar).map(project)
        rulerDayStretches = Dictionary(uniqueKeysWithValues: marks.days.compactMap { mark -> (Date, HistoryRulerStretch)? in
            guard let day = calendar.dateInterval(of: .day, for: mark.time) else { return nil }
            let start = ruler?.index(at: day.start) ?? HistoryRulerFraming.index(at: day.start, timestamps: timestamps)
            let end = ruler?.index(at: day.end) ?? HistoryRulerFraming.index(at: day.end, timestamps: timestamps)
            let range = start...end
            return (mark.time, HistoryRulerStretch(range: range, title: "Day", timeRange: day.start...day.end, frame: .day))
        })
        timeMarks = marks.levels.map { $0.map(project) }
        journey = ruler == nil ? Self.journey(points: points, timeline: timeline, stops: stops, calendar: calendar) : []
        daySummaries = PhoneHistoryDaySummaryProvider(timestamps: timestamps, journey: journey, calendar: calendar)
        var prefix = [Double](repeating: 0, count: points.count)
        if points.count > 1 {
            for index in 1..<points.count { prefix[index] = prefix[index - 1] + timeline.distance(from: index - 1, through: index) }
        }
        distancePrefix = prefix
        historySpan = timestamps.count > 1 ? timestamps[timestamps.count - 1].timeIntervalSince(timestamps[0]) : 0
        let cells = Self.cells(timestamps: timestamps, stops: stops, gaps: gaps, loadingDays: loadingDays,
                               calendar: calendar, prefix: prefix, ruler: ruler)
        dayCells = cells.days
        monthCells = cells.months
        yearCells = cells.years
        homeMoves = cells.moves
    }

    // Corrected distance from the first stored fix to a ruler index, through the server ruler's source positions.
    func distance(atRulerIndex index: Double) -> Double? {
        guard !distancePrefix.isEmpty else { return nil }
        let source: Double
        if let serverRuler {
            guard let position = serverRuler.sourcePosition(at: index) else { return nil }
            source = position
        } else { source = index }
        let bounded = min(Double(distancePrefix.count - 1), max(0, source))
        let lo = Int(floor(bounded)), hi = min(distancePrefix.count - 1, lo + 1)
        return distancePrefix[lo] + (distancePrefix[hi] - distancePrefix[lo]) * (bounded - Double(lo))
    }

    func visibleDayCells(in range: ClosedRange<Double>) -> ArraySlice<HistoryDayCell> {
        let first = Self.lowerBound(dayCells.count) { dayCells[$0].range.upperBound >= range.lowerBound }
        let end = Self.lowerBound(dayCells.count) { dayCells[$0].range.lowerBound > range.upperBound }
        return dayCells[first..<max(first, end)]
    }

    func visiblePeriodCells(_ cells: [HistoryPeriodCell], in range: ClosedRange<Double>) -> ArraySlice<HistoryPeriodCell> {
        let first = Self.lowerBound(cells.count) { cells[$0].range.upperBound >= range.lowerBound }
        let end = Self.lowerBound(cells.count) { cells[$0].range.lowerBound > range.upperBound }
        return cells[first..<max(first, end)]
    }

    private static func cells(timestamps: [Date], stops: [HistoryStop], gaps: [HistoryGap], loadingDays: [HistoryLoadingDay],
                              calendar: Calendar, prefix: [Double], ruler: ServerHistoryRuler?)
        -> (days: [HistoryDayCell], months: [HistoryPeriodCell], years: [HistoryPeriodCell], moves: [HistoryHomeMove]) {
        guard let first = timestamps.first, let last = timestamps.last, timestamps.count > 1 else { return ([], [], [], []) }
        func index(at time: Date) -> Double { ruler?.index(at: time) ?? HistoryRulerFraming.index(at: time, timestamps: timestamps) }
        func distance(at index: Double) -> Double? {
            let source: Double
            if let ruler { guard let position = ruler.sourcePosition(at: index) else { return nil }; source = position }
            else { source = index }
            guard !prefix.isEmpty else { return nil }
            let bounded = min(Double(prefix.count - 1), max(0, source))
            let lo = Int(floor(bounded)), hi = min(prefix.count - 1, lo + 1)
            return prefix[lo] + (prefix[hi] - prefix[lo]) * (bounded - Double(lo))
        }
        let summaries = Dictionary(ruler?.snapshot.days.map { ($0.day, $0) } ?? [], uniquingKeysWith: { _, new in new })
        let loadingByDay = Dictionary(loadingDays.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
        var days: [HistoryDayCell] = []
        var day = calendar.startOfDay(for: first)
        while day <= last {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            let start = max(first, day), end = min(last, next)
            let range = index(at: start)...index(at: end)
            let night = day.addingTimeInterval(3 * 3_600)
            let nightStop: HistoryStop? = {
                let upper = lowerBound(stops.count) { stops[$0].departure >= night }
                guard stops.indices.contains(upper), stops[upper].arrival <= night else { return nil }
                return stops[upper]
            }()
            var visited: [String] = []
            var stop = lowerBound(stops.count) { stops[$0].departure >= start }
            while stop < stops.count, stops[stop].arrival < end {
                if stops[stop].name != nil, !visited.contains(stops[stop].color) { visited.append(stops[stop].color) }
                stop += 1
            }
            var gap = lowerBound(gaps.count) { Double(gaps[$0].index) >= range.lowerBound }
            while gap < gaps.count, Double(gaps[gap].index - 1) <= range.upperBound, gaps[gap].flight != nil { gap += 1 }
            let hasGap = gap < gaps.count && Double(gaps[gap].index - 1) <= range.upperBound
            let loading = loadingByDay[day]
            let measured: Double? = {
                guard let a = distance(at: range.lowerBound), let b = distance(at: range.upperBound) else { return nil }
                return max(0, b - a)
            }()
            let meters = measured ?? summaries[day]?.distance ?? 0
            days.append(HistoryDayCell(day: day, range: range, distance: meters, night: nightStop.map { .init(stop: $0) },
                visited: Array(visited.prefix(4)), hasGap: hasGap,
                state: loading.map { $0.state == .loading ? .loading : .missing } ?? .loaded))
            day = next
        }
        func periods(_ component: Calendar.Component) -> [HistoryPeriodCell] {
            var cells: [HistoryPeriodCell] = []
            var start = 0
            while start < days.count {
                guard let interval = calendar.dateInterval(of: component, for: days[start].day) else { break }
                var end = start
                while end + 1 < days.count, days[end + 1].day < interval.end { end += 1 }
                let slice = days[start...end]
                let known = slice.compactMap(\.night?.identity)
                let home = Dictionary(known.map { ($0, 1) }, uniquingKeysWith: +).max { $0.value < $1.value }?.key
                cells.append(HistoryPeriodCell(start: interval.start, end: interval.end,
                    range: slice.first!.range.lowerBound...slice.last!.range.upperBound,
                    distance: slice.reduce(0) { $0 + $1.distance },
                    nightsAway: slice.filter { $0.night != nil && $0.night?.identity != home }.count, days: start...end))
                start = end + 1
            }
            return cells
        }
        // A move: the night place changes and the new one then holds most of the next two weeks, as the old one held before.
        var moves: [HistoryHomeMove] = []
        for index in days.indices.dropFirst() {
            guard let night = days[index].night?.identity, days[index - 1].night?.identity != night else { continue }
            func majority(_ slice: ArraySlice<HistoryDayCell>) -> String? {
                let known = slice.compactMap(\.night?.identity)
                guard known.count >= 7 else { return nil }
                let best = Dictionary(known.map { ($0, 1) }, uniquingKeysWith: +).max { $0.value < $1.value }!
                return best.value * 2 > known.count ? best.key : nil
            }
            guard let before = majority(days[max(0, index - 14)..<index]), before != night,
                  majority(days[index..<min(days.count, index + 14)]) == night,
                  moves.last.map({ days[index].day.timeIntervalSince($0.day) > 14 * 86_400 }) ?? true else { continue }
            moves.append(HistoryHomeMove(day: days[index].day, index: days[index].range.lowerBound, color: days[index].night!.color))
        }
        return (days, periods(.month), periods(.year), moves)
    }

    @MainActor func text(for mark: HistoryTimeMark) -> String {
        if let text = textCache[mark] { return text }
        let formatter: DateFormatter
        if let cached = formatters[mark.style] { formatter = cached }
        else {
            formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            switch mark.style {
            case .year: formatter.setLocalizedDateFormatFromTemplate("yyyy")
            case .month: formatter.setLocalizedDateFormatFromTemplate("MMM")
            case .weekday: formatter.dateFormat = "EEE"
            case .weekdayLetter: formatter.setLocalizedDateFormatFromTemplate("ccccc")
            case .minute: formatter.dateStyle = .none; formatter.timeStyle = .short
            case .hour: formatter.setLocalizedDateFormatFromTemplate("j")
            }
            formatters[mark.style] = formatter
        }
        let text = formatter.string(from: mark.time)
        if textCache.count >= 128 { textCache.removeAll(keepingCapacity: true) }
        textCache[mark] = text
        return text
    }

    private static func marks(timestamps: [Date], calendar: Calendar, detailDays: Set<Date>? = nil)
        -> (days: [HistoryTimeMark], levels: [[HistoryTimeMark]]) {
        var days: [HistoryTimeMark] = []
        var levels = [[HistoryTimeMark]](repeating: [], count: timeMinutes.count)
        guard let first = timestamps.first, let last = timestamps.last else { return (days, levels) }
        var day = calendar.startOfDay(for: first)
        var index = 0
        let zone = calendar.timeZone
        while day <= last {
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day), nextDay > day else { break }
            if let detailDays, !detailDays.contains(day) {
                if day >= first {
                    let index = lowerBound(timestamps.count) { timestamps[$0] >= day }
                    if index < timestamps.count {
                        days.append(HistoryTimeMark(index: index, time: day, style: .weekday,
                            position: HistoryRulerFraming.index(at: day, timestamps: timestamps)))
                    }
                }
                day = nextDay
                continue
            }
            var boundary = day
            // One pass over absolute minutes, split at offset changes. Calendar and time-zone
            // lookups happen per day/transition; every level shares the wall-minute arithmetic.
            while boundary < nextDay && boundary <= last {
                let offset = zone.secondsFromGMT(for: boundary)
                let transition = zone.nextDaylightSavingTimeTransition(after: boundary) ?? nextDay
                let end = min(nextDay, transition)
                while boundary < end && boundary <= last {
                    if boundary >= first {
                        while index < timestamps.count && timestamps[index] < boundary { index += 1 }
                        if index < timestamps.count {
                            let position: Double
                            if index > 0, timestamps[index] > timestamps[index - 1] {
                                position = Double(index - 1) + boundary.timeIntervalSince(timestamps[index - 1])
                                    / timestamps[index].timeIntervalSince(timestamps[index - 1])
                            } else { position = Double(index) }
                            if boundary == day {
                                days.append(HistoryTimeMark(index: index, time: boundary, style: .weekday, position: position))
                            }
                            let absoluteMinute = Int(floor((boundary.timeIntervalSince1970 + Double(offset)) / 60))
                            let wallMinute = (absoluteMinute % 1_440 + 1_440) % 1_440
                            for level in timeMinutes.indices where wallMinute.isMultiple(of: timeMinutes[level]) {
                                levels[level].append(HistoryTimeMark(index: index, time: boundary,
                                    style: timeMinutes[level] >= 60 ? .hour : .minute, position: position))
                            }
                        }
                    }
                    boundary = boundary.addingTimeInterval(60)
                }
            }
            day = nextDay
        }
        return (days, levels)
    }

    private static func calendarMarks(_ component: Calendar.Component, style: HistoryTimeMark.Style,
                                      timestamps: [Date], calendar: Calendar) -> [HistoryTimeMark] {
        guard let first = timestamps.first, let last = timestamps.last,
              var boundary = calendar.dateInterval(of: component, for: first)?.start else { return [] }
        var marks: [HistoryTimeMark] = []
        while boundary <= last {
            if boundary >= first {
                let index = lowerBound(timestamps.count) { timestamps[$0] >= boundary }
                marks.append(.init(index: index, time: boundary, style: style,
                    position: HistoryRulerFraming.index(at: boundary, timestamps: timestamps)))
            }
            guard let next = calendar.date(byAdding: component, value: 1, to: boundary), next > boundary else { break }
            boundary = next
        }
        return marks
    }

    func rulerTimestamp(at index: Int) -> Date {
        if let serverRuler { return serverRuler.timestamp(at: index) }
        guard !timestamps.isEmpty else { return .distantPast }
        return timestamps[min(timestamps.count - 1, max(0, index))]
    }

    func loadingDay(at index: Double) -> HistoryLoadingDay? {
        let next = Self.lowerBound(loadingDays.count) { loadingDays[$0].range.upperBound >= index }
        return next < loadingDays.count && loadingDays[next].range.contains(index) ? loadingDays[next] : nil
    }

    func visibleLoadingDays(in range: ClosedRange<Double>) -> ArraySlice<HistoryLoadingDay> {
        let first = Self.lowerBound(loadingDays.count) { loadingDays[$0].range.upperBound >= range.lowerBound }
        let end = Self.lowerBound(loadingDays.count) { loadingDays[$0].range.lowerBound > range.upperBound }
        return loadingDays[first..<max(first, end)]
    }

    func stop(containing position: Double, pointCount: Int? = nil) -> HistoryStop? {
        let count = pointCount ?? serverRuler?.count ?? timestamps.count
        guard position >= 0, position <= Double(count - 1) else { return nil }
        let upper = Self.lowerBound(stops.count) { Double(stops[$0].end) >= position }
        guard stops.indices.contains(upper), Double(stops[upper].id) <= position else { return nil }
        return stops[upper]
    }

    func boundary(from position: Double, direction: Int, pointCount: Int? = nil) -> HistoryStopBoundary? {
        let count = pointCount ?? serverRuler?.count ?? timestamps.count
        guard direction != 0, count > 0 else { return nil }
        func clampedIndex(_ index: Int) -> Double { Double(min(count - 1, max(0, boundaries[index].index))) }
        let index: Int
        if direction > 0 {
            index = Self.lowerBound(boundaries.count) { clampedIndex($0) > position + 0.000001 }
        } else {
            index = Self.lowerBound(boundaries.count) { clampedIndex($0) >= position - 0.000001 } - 1
        }
        return boundaries.indices.contains(index) ? boundaries[index].clamped(to: count) : nil
    }

    func nearestPoint(to time: Date, pointCount: Int? = nil) -> Int? {
        let count = pointCount ?? serverRuler?.count ?? timestamps.count
        guard !timestamps.isEmpty, count > 0 else { return nil }
        let next = Self.lowerBound(timestamps.count) { timestamps[$0] >= time }
        let index: Int
        if next == 0 { index = 0 }
        else if next == timestamps.count { index = next - 1 }
        else { index = timestamps[next].timeIntervalSince(time) < time.timeIntervalSince(timestamps[next - 1]) ? next : next - 1 }
        return min(count - 1, max(0, serverRuler?.positions[index] ?? index))
    }

    func stretch(frame: HistoryRulerFrame, at index: Double) -> HistoryRulerStretch? {
        if let serverRuler, let time = serverRuler.time(at: index) { return stretch(frame: frame, at: time) }
        guard timestamps.count > 1 else { return nil }
        let index = min(Double(timestamps.count - 1), max(0, index))
        let lo = Int(floor(index)), hi = min(timestamps.count - 1, lo + 1)
        let time = timestamps[lo].addingTimeInterval(timestamps[hi].timeIntervalSince(timestamps[lo]) * (index - Double(lo)))
        return stretch(frame: frame, at: time)
    }

    func stretch(frame: HistoryRulerFrame, at time: Date) -> HistoryRulerStretch? {
        if frame == .day, let cached = rulerDayStretches[time] { return cached }
        guard let first = timestamps.first, let last = timestamps.last, timestamps.count > 1 else { return nil }
        let interval = frame.interval(containing: time, calendar: calendar) ?? DateInterval(start: first, end: last)
        let start = serverRuler?.index(at: max(first, interval.start))
            ?? HistoryRulerFraming.index(at: max(first, interval.start), timestamps: timestamps)
        let end = serverRuler?.index(at: min(last, interval.end))
            ?? HistoryRulerFraming.index(at: min(last, interval.end), timestamps: timestamps)
        return HistoryRulerStretch(range: start...end, title: frame.rawValue,
                                   timeRange: interval.start...interval.end, frame: frame)
    }

    func viewingRow(at position: Double) -> HistoryJourneyRow? {
        guard position >= 0, position <= Double(timestamps.count - 1) else { return nil }
        // Rows display newest first; search oldest first so the earlier row owns a shared boundary.
        let rows = journey.reversed().flatMap { $0.rows.reversed() }
        if let row = rows.first(where: { $0.isStop && $0.contains(position) })
            ?? rows.first(where: { $0.contains(position) }) { return row }
        // A day split can fall between fixes; the preceding fix owns that fractional segment.
        return rows.first { $0.contains(floor(position)) }
    }

    func window(now: Date) -> ClosedRange<Date>? {
        guard let first = timestamps.first else { return nil }
        return min(first, now)...now
    }

    func visibleGaps(in range: ClosedRange<Double>) -> ArraySlice<HistoryGap> {
        let first = Self.lowerBound(gaps.count) { Double(gaps[$0].index) >= range.lowerBound }
        let end = Self.lowerBound(gaps.count) { Double(gaps[$0].index - 1) > range.upperBound }
        return gaps[first..<max(first, end)]
    }

    func flightGap(containing position: Double) -> HistoryGap? {
        let next = Self.lowerBound(gaps.count) { Double(gaps[$0].index) >= position }
        guard gaps.indices.contains(next), Double(gaps[next].index - 1) <= position else { return nil }
        return gaps[next].flight == nil ? nil : gaps[next]
    }

    func visibleStops(in range: ClosedRange<Double>) -> ArraySlice<HistoryStop> {
        let first = Self.lowerBound(stops.count) { Double(stops[$0].end) >= range.lowerBound }
        let end = Self.lowerBound(stops.count) { Double(stops[$0].id) > range.upperBound }
        return stops[first..<max(first, end)]
    }

    static func visibleMarks(_ marks: [HistoryTimeMark], in range: ClosedRange<Double>) -> ArraySlice<HistoryTimeMark> {
        let first = lowerBound(marks.count) { Double(marks[$0].index) >= range.lowerBound }
        let end = lowerBound(marks.count) { Double(marks[$0].index) > range.upperBound }
        return marks[first..<end]
    }

    func markPosition(_ mark: HistoryTimeMark, mapping: HistoryRulerAxis.Mapping?) -> Double {
        let weight = mapping?.weight ?? 0
        guard weight > 0 else { return Double(mark.index) }
        let fractional = mark.position ?? HistoryRulerFraming.index(at: mark.time, timestamps: timestamps)
        return Double(mark.index) + (fractional - Double(mark.index)) * weight
    }

    @MainActor func letter(for day: HistoryTimeMark) -> String {
        text(for: HistoryTimeMark(index: day.index, time: day.time, style: .weekdayLetter))
    }

    // Which names win where few fit: fixed to the calendar, so the same ones win at any scroll position.
    func weekdayRank(_ day: HistoryTimeMark) -> Int {
        [6, 0, 4, 2, 5, 1, 3][calendar.component(.weekday, from: day.time) - 1]
    }

    func isNoon(_ mark: HistoryTimeMark) -> Bool { calendar.component(.hour, from: mark.time) == 12 }

    // Coarsen until every adjacent boundary in the viewport is at least 60 screen points apart.
    func timeLevel(in range: ClosedRange<Double>, pointsPerBar: Double, spacing: Double,
                   mapping: HistoryRulerAxis.Mapping? = nil) -> Int {
        for level in timeMarks.indices {
            let marks = Self.visibleMarks(timeMarks[level], in: range)
            if zip(marks, marks.dropFirst()).allSatisfy({
                let a = markPosition($0.0, mapping: mapping), b = markPosition($0.1, mapping: mapping)
                let distance = mapping.map { $0.coordinate(at: b) - $0.coordinate(at: a) } ?? (b - a)
                return distance * spacing / pointsPerBar >= 60
            }) { return level }
        }
        return timeMarks.count - 1
    }

    static func lowerBound(_ count: Int, predicate: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if predicate(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private static func journey(points: [RecordedLocation], timeline: ReplayTimeline,
                                stops: [HistoryStop], calendar: Calendar) -> [HistoryJourneyDay] {
        guard !points.isEmpty else { return [] }
        struct Span {
            let start: Int
            let end: Int
            let stop: HistoryStop?
        }
        var spans: [Span] = []
        var cursor = 0
        for stop in stops {
            if cursor < stop.id { spans.append(Span(start: cursor, end: stop.id, stop: nil)) }
            spans.append(Span(start: stop.id, end: stop.end, stop: stop))
            cursor = stop.end
        }
        if cursor < points.count - 1 || spans.isEmpty {
            spans.append(Span(start: cursor, end: points.count - 1, stop: nil))
        }
        var grouped: [Date: [HistoryJourneyRow]] = [:]
        for span in spans {
            var start = span.start
            while start <= span.end {
                let day = calendar.startOfDay(for: points[start].timestamp)
                let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!
                let next = lowerBound(points.count) { points[$0].timestamp >= nextDay }
                let end = min(span.end, max(start, next - 1))
                let movement = span.stop == nil ? Self.movement(timeline: timeline, range: start...end) : nil
                let distance = span.stop == nil ? timeline.distance(from: start > span.start ? start - 1 : start, through: end) : nil
                grouped[day, default: []].append(HistoryJourneyRow(
                    start: start, end: end, startTime: points[start].timestamp, endTime: points[end].timestamp,
                    title: span.stop?.title ?? movement?.title ?? "Moving",
                    symbol: span.stop?.symbol ?? movement?.symbol ?? ReplayActivity.moving.symbol,
                    color: span.stop?.color ?? movement?.color ?? "gray", distance: distance, isStop: span.stop != nil))
                start = end + 1
            }
        }
        return grouped.keys.sorted(by: >).map { HistoryJourneyDay(id: $0, rows: grouped[$0]!.reversed()) }
    }

    private static func movement(timeline: ReplayTimeline,
                                 range: ClosedRange<Int>) -> (title: String, symbol: String, color: String) {
        let choices: [(ReplayActivity, String, String)] = [(.flying, "Flight", "purple"), (.driving, "Drive", "blue"),
                                                          (.cycling, "Cycle", "orange"), (.walking, "Walk", "green"),
                                                          (.moving, "Moving", "gray")]
        var counts = [Int](repeating: 0, count: choices.count)
        var distances = [Double](repeating: 0, count: choices.count)
        for index in range {
            let choice = choices.firstIndex { $0.0 == timeline.inferredActivity(at: index) } ?? choices.count - 1
            counts[choice] += 1
            // Corrected distance, so a stray fix far off a drive, which travels nowhere, cannot make it a flight.
            if index > 0 { distances[choice] += timeline.distance(from: index - 1, through: index) }
        }
        // Name the activity that covered the most ground, but call it a flight once flying covers a quarter.
        let total = distances.reduce(0, +)
        let weights = total > 0 ? distances : counts.map(Double.init)
        let winner = total > 0 && distances[0] * 4 >= total ? 0
            : weights.indices.dropFirst().max { weights[$0] < weights[$1] }!
        return (choices[winner].1, choices[winner].0.symbol, choices[winner].2)
    }
}

struct HistoryRulerLabelLayout {
    enum Priority: Int { case year, month, day, started, stop, loading, gap, time }
    struct Candidate {
        let id: Int
        let priority: Priority
        let frame: CGRect
        var symbolFrame: CGRect? = nil
        // A capsule keeps its padding in both forms: the label layout treats it like any other frame.
        var capsule = false
    }
    struct Placement {
        let id: Int
        let frame: CGRect
        let symbolOnly: Bool
    }

    static func resolve(_ candidates: [Candidate]) -> [Placement] {
        var result: [Placement] = []
        for candidate in candidates.sorted(by: {
            $0.priority.rawValue == $1.priority.rawValue ? $0.id < $1.id : $0.priority.rawValue < $1.priority.rawValue
        }) {
            func fits(_ frame: CGRect) -> Bool {
                !result.contains { $0.frame.insetBy(dx: -3, dy: 0).intersects(frame) }
            }
            if fits(candidate.frame) {
                result.append(Placement(id: candidate.id, frame: candidate.frame, symbolOnly: false))
            } else if let frame = candidate.symbolFrame, fits(frame) {
                result.append(Placement(id: candidate.id, frame: frame, symbolOnly: true))
            }
        }
        return result
    }
}

// Every day keeps its line, and a day with less room gets a shorter name instead of being left out. Leaving days
// out by distance from the first one on screen swapped the lines for other days' during a pinch, which read as
// the ruler moving against the fingers.
enum HistoryRulerDayLines {
    enum Name: Equatable { case full, letter, none }
    static let merge: CGFloat = 2

    // Midnights inside one silence share a position while fixes are evenly spaced; the last names the day the
    // recording resumed.
    static func merged(_ xs: [CGFloat]) -> [Int] {
        xs.indices.filter { $0 == xs.count - 1 || xs[$0 + 1] - xs[$0] >= merge }
    }

    static func opacity(gap: CGFloat) -> CGFloat { min(1, max(0.25, (gap - merge) / 8)) }

    static func names(xs: [CGFloat], full: [CGFloat], letter: [CGFloat], ranks: [Int]) -> [Name] {
        var result = [Name](repeating: .none, count: xs.count)
        var taken: [ClosedRange<CGFloat>] = []
        var tight: [Int] = []
        for index in xs.indices {
            let gap = index + 1 < xs.count ? xs[index + 1] - xs[index] : .infinity
            result[index] = gap >= full[index] + 6 ? .full : gap >= letter[index] + 4 ? .letter : .none
            guard result[index] != .none else { tight.append(index); continue }
            taken.append(xs[index]...(xs[index] + (result[index] == .full ? full : letter)[index]))
        }
        for index in tight.sorted(by: { (ranks[$0], $0) < (ranks[$1], $1) }) {
            for (name, width) in [(Name.full, full[index]), (.letter, letter[index])] {
                let span = xs[index]...(xs[index] + width)
                guard !taken.contains(where: { $0.lowerBound < span.upperBound + 4 && span.lowerBound < $0.upperBound + 4 })
                else { continue }
                result[index] = name
                taken.append(span)
                break
            }
        }
        return result
    }
}

struct HistoryStopSnap {
    private(set) var boundary: HistoryStopBoundary?
    private var fingerAtSnap: Double = 0
    private var releasedIndex: Int?

    mutating func reset() { self = Self() }

    mutating func move(position: Double, translation: Double, finger: Double, pointsPerBar: Double,
                       spacing: Double, pointCount: Int, landmarks: HistoryLandmarks,
                       mapping: HistoryRulerAxis.Mapping? = nil) -> Double {
        guard pointsPerBar > 1, pointCount > 0 else { reset(); return position + translation * pointsPerBar / spacing }
        boundary = boundary?.clamped(to: pointCount)
        if let boundary {
            guard abs(finger - fingerAtSnap) > 10 else { return Double(pointCount - boundary.index) }
            // Rebase at the current finger: discard the escape distance, then continue 1:1.
            self.boundary = nil
            releasedIndex = boundary.index
            return position
        }
        let mapping = mapping.flatMap { $0.weight > 0 ? $0 : nil }
        let axisPosition = mapping?.reverseCoordinate(at: position) ?? position
        let proposedCoordinate = axisPosition + translation * pointsPerBar / spacing
        let proposed = mapping?.reversePosition(at: proposedCoordinate) ?? proposedCoordinate
        let index = Double(pointCount) - proposed
        func distance(to boundary: Int) -> Double {
            guard let mapping else { return abs(Double(boundary) - index) * spacing / pointsPerBar }
            let coordinate = mapping.reverseCoordinate(at: Double(pointCount - boundary))
            return abs(coordinate - proposedCoordinate) * spacing / pointsPerBar
        }
        if let releasedIndex, distance(to: releasedIndex) > 6 {
            self.releasedIndex = nil
        }
        let next = HistoryLandmarks.lowerBound(landmarks.boundaries.count) {
            Double(min(pointCount - 1, max(0, landmarks.boundaries[$0].index))) >= index
        }
        let nearby = [next - 1, next].filter { landmarks.boundaries.indices.contains($0) }
            .compactMap { landmarks.boundaries[$0].clamped(to: pointCount) }
        if let target = nearby.filter({ $0.index != releasedIndex }).min(by: {
            distance(to: $0.index) < distance(to: $1.index)
        }), distance(to: target.index) <= 6 {
            boundary = target
            fingerAtSnap = finger
            return Double(pointCount - target.index)
        }
        return proposed
    }
}

// MARK: - Mix levels, cells, crumbs

enum HistoryRulerLevel: Int, CaseIterable, Comparable {
    case points, stops, days, months, years
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

// The level is chosen from how wide a day draws. Each boundary sits between two frame fits, so a day fit lands
// mid-stops, a week and a month fit inside days, a year fit inside months, and All in years.
struct HistoryRulerLevels: Equatable {
    static let crossfadeDuration = 0.25
    static let hysteresis = 0.04

    static func pixelsPerDay(secondsPerBar: TimeInterval, spacing: CGFloat) -> Double {
        guard secondsPerBar.isFinite, secondsPerBar > 0 else { return .infinity }
        return 86_400 / secondsPerBar * Double(spacing)
    }

    static func thresholds(width: CGFloat) -> [Double] {
        let day = 0.92 * Double(max(1, width))
        return [day * 4.5, sqrt(day * day / 7), sqrt(day / 30 * day / 365), day / 365 / 2.2]
    }

    static func maximumLevel(span: TimeInterval) -> HistoryRulerLevel {
        span >= 2 * 365 * 86_400 ? .years : span >= 60 * 86_400 ? .months : span >= 2 * 86_400 ? .days : .stops
    }

    // Integer part is the level, the fraction how far into it from the finer boundary.
    static func continuousLevel(pixelsPerDay: Double, width: CGFloat, span: TimeInterval) -> Double {
        let bounds = thresholds(width: width).map(log)
        let value = log(max(1e-9, pixelsPerDay))
        var level = 4.999
        if value >= bounds[0] { level = 0 }
        else {
            for index in 0..<4 {
                let upper = bounds[index], lower = index < 3 ? bounds[index + 1] : bounds[index] - log(6)
                if value >= lower { level = Double(index + 1) + min(0.999, (upper - value) / (upper - lower)); break }
            }
        }
        return min(level, Double(maximumLevel(span: span).rawValue) + 0.999)
    }

    private(set) var current: HistoryRulerLevel?
    private(set) var leaving: HistoryRulerLevel?
    private(set) var changedAt = 0.0

    struct Layer: Equatable {
        let level: HistoryRulerLevel
        let alpha: Double
        let labels: Bool
    }

    // A change crossfades over time, never over a stretch of scale, so a fit landing near a boundary picks one level.
    @discardableResult
    mutating func update(continuousLevel value: Double, now: TimeInterval, reduceMotion: Bool = false) -> Bool {
        let candidate = HistoryRulerLevel(rawValue: min(4, max(0, Int(floor(value)))))!
        let fraction = value - floor(value)
        guard let current else { self.current = candidate; return true }
        guard candidate != current else { return false }
        let near = (candidate > current && fraction < Self.hysteresis) || (candidate < current && fraction > 1 - Self.hysteresis)
        guard !near || abs(candidate.rawValue - current.rawValue) >= 2 else { return false }
        leaving = reduceMotion ? nil : current
        self.current = candidate
        changedAt = now
        return true
    }

    mutating func reset() { self = Self() }

    var isFading: Bool { leaving != nil }

    mutating func layers(now: TimeInterval) -> [Layer] {
        guard let current else { return [] }
        if let leaving {
            let t = min(1, max(0, (now - changedAt) / Self.crossfadeDuration))
            if t < 1 {
                return [Layer(level: leaving, alpha: 0.5 * (1 - t) * (1 - t), labels: false),
                        Layer(level: current, alpha: min(1, t * 1.4), labels: true)]
            }
            self.leaving = nil
        }
        return [Layer(level: current, alpha: 1, labels: true)]
    }
}

struct HistoryNightPlace: Equatable {
    let identity: String
    let color: String
    let symbol: String
    let name: String?

    init(stop: HistoryStop) {
        identity = stop.nameID ?? stop.name ?? "stop-\(stop.id)"
        color = stop.color
        symbol = stop.symbol
        name = stop.name
    }
}

struct HistoryDayCell: Equatable {
    enum State { case loaded, loading, missing }
    let day: Date
    let range: ClosedRange<Double>
    let distance: Double
    let night: HistoryNightPlace?
    let visited: [String]
    let hasGap: Bool
    let state: State
}

struct HistoryPeriodCell: Equatable {
    let start: Date
    let end: Date
    let range: ClosedRange<Double>
    let distance: Double
    let nightsAway: Int
    let days: ClosedRange<Int>
}

struct HistoryHomeMove: Equatable {
    let day: Date
    let index: Double
    let color: String
}

struct HistoryRulerCrumb: Equatable {
    let frame: HistoryRulerFrame
    let title: String
    let accessibility: String
}

enum HistoryRulerCrumbs {
    // Only the frames the history spans, finer than the cells on screen; the day crumb always remains.
    static func items(at time: Date, span: TimeInterval, level: HistoryRulerLevel, today: Date,
                      calendar: Calendar, locale: Locale) -> [HistoryRulerCrumb] {
        var items: [HistoryRulerCrumb] = []
        func text(_ template: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter.string(from: time)
        }
        let day = 86_400.0
        if span >= 365 * day { items.append(.init(frame: .year, title: text("yyyy"), accessibility: "Fit \(text("yyyy"))")) }
        if span >= 30 * day, level < .years {
            items.append(.init(frame: .month, title: text("MMM"), accessibility: "Fit \(text("MMMM yyyy"))"))
        }
        if span >= 7 * day, level < .months,
           let week = HistoryRulerFrame.week.interval(containing: time, calendar: calendar),
           let month = calendar.dateInterval(of: .month, for: time),
           let end = calendar.date(byAdding: .day, value: -1, to: week.end) {
            func dateText(_ date: Date, _ template: String) -> String {
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                return formatter.string(from: date)
            }
            // Count the Monday–Sunday calendar rows intersecting the selected month,
            // including its partial first week, to match the interval the chip fits.
            let offset = (calendar.component(.weekday, from: month.start) - 2 + 7) % 7
            let number = (calendar.component(.day, from: time) + offset - 1) / 7 + 1
            let spoken = dateText(week.start, "MMMM d yyyy") + " through " + dateText(end, "MMMM d yyyy")
            items.append(.init(frame: .week, title: "Week \(number)",
                               accessibility: "Fit week \(number) of \(text("MMMM")), \(spoken)"))
        }
        if level < .days || items.isEmpty {
            let isToday = calendar.isDate(time, inSameDayAs: today)
            let title = span < day && isToday ? "Today" : text("EEE d")
            items.append(.init(frame: .day, title: title, accessibility: "Fit \(text("EEEE, MMMM d"))"))
        }
        return items
    }
}

enum HistoryRulerCells {
    // Bars scale to the visible maximum, by square root so quiet days still show, with a floor so a single short day is not a full bar.
    static func share(distance: Double, farthest: Double, floor: Double) -> Double {
        let top = max(floor, farthest)
        guard top > 0 else { return 0 }
        return min(1, sqrt(max(0, distance) / top))
    }
}

// Two frames follow the stretch the ruler shows. The view frame is the one the ruler is in, the finest that
// holds what it shows: the crumb's pill and the map's route mask. The shelf frame is its surroundings, the
// finest at least 2.2 times that stretch, so a fitted day sits in its week and a fitted week in its month.
enum HistoryShelfFraming {
    private static let lengths: [(HistoryRulerFrame, TimeInterval)] =
        [(.day, 86_400), (.week, 7 * 86_400), (.month, 30 * 86_400), (.year, 365 * 86_400)]

    private static func order(_ frame: HistoryRulerFrame) -> Int { HistoryRulerFrame.allCases.firstIndex(of: frame) ?? 0 }

    // The finest frame the history spans that is at least `factor` times the visible stretch, else All.
    static func frame(visible: TimeInterval, span: TimeInterval, factor: Double) -> HistoryRulerFrame {
        for (frame, length) in lengths {
            if length > span * 1.05 { break }
            if length >= visible * factor { return frame }
        }
        return .all
    }

    // A frame in use gives way to a finer one as soon as that fits, but to a coarser one only once it is
    // short by the `keep` margin, so scrolling through uneven history near a threshold does not flip it.
    private static func settled(_ current: HistoryRulerFrame?, visible: TimeInterval, span: TimeInterval,
                                factor: Double, keep: Double) -> HistoryRulerFrame {
        let nominal = frame(visible: visible, span: span, factor: factor)
        guard let current, order(current) < order(nominal),
              lengths.contains(where: { $0.0 == current && $0.1 <= span * 1.05 }) else { return nominal }
        return order(current) >= order(frame(visible: visible, span: span, factor: keep)) ? current : nominal
    }

    static func automaticFrame(visible: TimeInterval, span: TimeInterval, current: HistoryRulerFrame? = nil) -> HistoryRulerFrame {
        settled(current, visible: visible, span: span, factor: 2.2, keep: 1.9)
    }

    // A fit leaves its frame filling the ruler's middle, so the stretch measured there is just under the
    // frame's length; 0.95 also admits a 25-hour day and a 31-day month against their nominal lengths.
    static func viewFrame(visible: TimeInterval, span: TimeInterval, current: HistoryRulerFrame? = nil) -> HistoryRulerFrame {
        settled(current, visible: visible, span: span, factor: 0.95, keep: 0.8)
    }

    // At Live the shelf's frame ends now instead of at the calendar's edge, so it holds the day, week,
    // month or year just lived rather than one mostly still to come: a calendar day is empty at 12:20 AM,
    // and a calendar week on a Monday. The end is rounded up so the strip moves on only now and then.
    static func rollingInterval(_ frame: HistoryRulerFrame, now: Date, calendar: Calendar) -> DateInterval? {
        let midnight = calendar.startOfDay(for: now)
        func rounded(to step: TimeInterval) -> Date {
            midnight.addingTimeInterval((now.timeIntervalSince(midnight) / step).rounded(.up) * step)
        }
        let end: Date?, start: Date?
        switch frame {
        case .day:
            end = rounded(to: 1_800)
            start = end?.addingTimeInterval(-86_400)
        case .week:
            end = rounded(to: 6 * 3_600)
            start = end?.addingTimeInterval(-7 * 86_400)
        case .month:
            end = calendar.date(byAdding: .day, value: 1, to: midnight)
            start = end.flatMap { calendar.date(byAdding: .day, value: -30, to: $0) }
        case .year:
            end = calendar.dateInterval(of: .month, for: now)?.end
            start = end.flatMap { calendar.date(byAdding: .year, value: -1, to: $0) }
        case .all:
            return nil
        }
        guard let start, let end, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    // The shelf stays at every level and scale once there are three hours of history, so the drawer keeps
    // one height while browsing. Folding it when the ruler showed all history moved every control beneath
    // it by 52 points, away from the finger that had just tapped All.
    static func wanted(span: TimeInterval, pointCount: Int) -> Bool {
        pointCount > 0 && span >= 3 * 3_600
    }
}

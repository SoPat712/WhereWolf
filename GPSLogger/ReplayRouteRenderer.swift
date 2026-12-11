import MapKit

// Replace the snapshot when tracks change. Complete raw days take precedence;
// preferredDays retain full tracks while only part of a day's points is available.
final class ReplayDayTracks {
    let days: [Date: [MKMapPoint]]
    let segments: [Date: [[MKMapPoint]]]
    let needsSimplification: Bool
    let preferredDays: Set<Date>

    init(days: [Date: [MKMapPoint]], preferredDays: Set<Date> = []) {
        self.days = days
        segments = days.mapValues { [$0] }
        needsSimplification = false
        self.preferredDays = preferredDays
    }

    init(segments: [Date: [[MKMapPoint]]], preferredDays: Set<Date> = []) {
        self.segments = segments
        days = segments.mapValues { $0.flatMap { $0 } }
        needsSimplification = true
        self.preferredDays = preferredDays
    }
}

// Camera bounds only; these corners never enter the route or its marker indices.
final class ReplayHistoryFrame {
    let coordinates: [CLLocationCoordinate2D]

    init?(points: [RecordedLocation], tracks: ReplayDayTracks?, range: ClosedRange<Date>, calendar: Calendar) {
        var origin: Double?, minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        func include(_ point: MKMapPoint) {
            if origin == nil { origin = point.x }
            let x = point.x - ((point.x - origin!) / MKMapRect.world.width).rounded() * MKMapRect.world.width
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        let first = HistoryLandmarks.lowerBound(points.count) { points[$0].timestamp >= range.lowerBound }
        let last = HistoryLandmarks.lowerBound(points.count) { points[$0].timestamp > range.upperBound }
        for point in points[first..<last] { include(MKMapPoint(point.coordinate)) }
        for (day, lines) in tracks?.segments ?? [:]
            where day <= range.upperBound && calendar.date(byAdding: .day, value: 1, to: day)! > range.lowerBound {
            for line in lines { for point in line { include(point) } }
        }
        guard origin != nil else { return nil }
        coordinates = [MKMapPoint(x: minX, y: minY).coordinate, MKMapPoint(x: maxX, y: minY).coordinate,
                       MKMapPoint(x: minX, y: maxY).coordinate, MKMapPoint(x: maxX, y: maxY).coordinate]
    }
}

enum ReplayRouteDetail {
    static let day: TimeInterval = 86_400
    static let maximumSegments = 1_024
    static let maximumLength = 100_000.0
    // Includes section joins and both colors during a settle-then-swap. The exact opened
    // trip is a separate native overlay; neither it nor the stored route is decimated.
    static let vertexBudget = 16_384
    static let geometryBudget = 3_584

    static func simplified(secondsPerBar: TimeInterval) -> Bool {
        secondsPerBar.isFinite && secondsPerBar >= day
    }

    // Half octaves keep the error between 0.7 and 1 screen point, without rebuilding during zoom.
    static func zoomBucket(mapPointsPerPoint: Double) -> Int {
        guard mapPointsPerPoint.isFinite, mapPointsPerPoint > 0 else { return 0 }
        return Int(min(80, max(-80, floor(log2(mapPointsPerPoint) * 2))))
    }

    static func tolerance(bucket: Int) -> Double { exp2(Double(bucket) / 2) }

    static func continuousRanges(_ range: ClosedRange<Int>, breaks: IndexSet) -> [ClosedRange<Int>] {
        var start = range.lowerBound
        var result: [ClosedRange<Int>] = []
        for boundary in breaks where boundary > range.lowerBound && boundary <= range.upperBound {
            result.append(start...(boundary - 1))
            start = boundary
        }
        result.append(start...range.upperBound)
        return result
    }

    static func distanceSquared(_ point: MKMapPoint, from a: MKMapPoint, to b: MKMapPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
        let fraction = length > 0 ? min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length)) : 0
        let x = point.x - a.x - fraction * dx, y = point.y - a.y - fraction * dy
        return x * x + y * y
    }

    // Iterative Douglas–Peucker; long jumps and the opened trip cannot be shortcut away.
    static func retainedIndices(_ points: [MKMapPoint], tolerance: Double,
                                preserving: ClosedRange<Int>? = nil, anchors: IndexSet = []) -> [Int] {
        guard points.count > 2 else { return Array(points.indices) }
        var kept = IndexSet([0, points.count - 1])
        kept.formUnion(anchors.intersection(IndexSet(integersIn: points.indices)))
        if let preserving {
            let lower = max(0, preserving.lowerBound), upper = min(points.count - 1, preserving.upperBound)
            if lower <= upper { kept.insert(integersIn: lower..<(upper + 1)) }
        }
        for index in 1..<points.count where hypot(points[index].x - points[index - 1].x,
                                                points[index].y - points[index - 1].y) > maximumLength {
            kept.insert(index - 1); kept.insert(index)
        }
        var work = Array(zip(kept, kept.dropFirst()))
        let squared = max(0, tolerance.isFinite ? tolerance : 0) * max(0, tolerance.isFinite ? tolerance : 0)
        while let (first, last) = work.popLast() {
            guard last > first + 1 else { continue }
            var furthest = first, distance = squared
            for index in (first + 1)..<last {
                let value = distanceSquared(points[index], from: points[first], to: points[last])
                if value > distance { furthest = index; distance = value }
            }
            if furthest != first {
                kept.insert(furthest)
                work.append((first, furthest)); work.append((furthest, last))
            }
        }
        return Array(kept)
    }
}

struct ReplayDayGeometry {
    let points: [MKMapPoint]
    let spans: [ClosedRange<Int>]
    let sourceIndices: [Int]
    let renderedIndices: [Int]
    var sourceIDs: [Int64] = []
    var days: [Date: [ClosedRange<Int>]] = [:]
    var prepared: ReplayPreparedRoute? = nil
    var sourceSpans: [ClosedRange<Int>]? = nil

    func rebased(to ids: [Int64]) -> ReplayDayGeometry? {
        guard sourceIDs.count == renderedIndices.count else { return nil }
        var offsets: [Int64: Int] = [:]
        for (index, id) in ids.enumerated() { offsets[id] = index }
        var shift: Int?
        for (index, id) in sourceIDs.enumerated() {
            guard let offset = offsets[id] else { continue }
            let delta = offset - sourceIndices[index]
            if let shift, shift != delta { return nil }
            shift = delta
        }
        guard let shift else { return nil }
        // Retain the outgoing anchor just before the new first point, for its fractional split.
        return ReplayDayGeometry(points: points, spans: spans, sourceIndices: sourceIndices.map { $0 + shift },
                                 renderedIndices: renderedIndices, sourceIDs: sourceIDs, days: days, prepared: prepared,
                                 sourceSpans: sourceSpans?.map { ($0.lowerBound + shift)...($0.upperBound + shift) })
    }

    func position(for source: Double) -> Double {
        guard source.isFinite, let first = sourceIndices.first, let last = sourceIndices.last else { return 0 }
        if source <= Double(first) { return Double(renderedIndices[0]) }
        if source >= Double(last) { return Double(renderedIndices[renderedIndices.count - 1]) }
        var lower = 0, upper = sourceIndices.count - 1
        while upper - lower > 1 {
            let middle = (lower + upper) / 2
            if Double(sourceIndices[middle]) <= source { lower = middle } else { upper = middle }
        }
        let fraction = (source - Double(sourceIndices[lower])) / Double(sourceIndices[upper] - sourceIndices[lower])
        return Double(renderedIndices[lower]) + fraction * Double(renderedIndices[upper] - renderedIndices[lower])
    }

    func range(for source: ClosedRange<Int>) -> ClosedRange<Int> {
        Int(position(for: Double(source.lowerBound)))...Int(position(for: Double(source.upperBound)))
    }

    func contains(source: Double) -> Bool {
        guard let first = sourceIndices.first, let last = sourceIndices.last,
              source >= Double(first), source <= Double(last) else { return false }
        let value = position(for: source)
        let index = HistoryLandmarks.lowerBound(spans.count) { Double(spans[$0].upperBound) >= value }
        return index < spans.count && Double(spans[index].lowerBound) <= value
    }

    func canContain(source: Double) -> Bool {
        guard let sourceSpans else { return contains(source: source) }
        let index = HistoryLandmarks.lowerBound(sourceSpans.count) { Double(sourceSpans[$0].upperBound) >= source }
        return index < sourceSpans.count && Double(sourceSpans[index].lowerBound) <= source
    }
}

// Quantize a padded viewport so tiny pans do not manufacture new cache requests. Mercator
// wrapping is handled here as well as in the foreground projection.
struct ReplayRouteViewport: Equatable {
    let x: Double, y: Double, width: Double, height: Double
    var rect: MKMapRect { MKMapRect(x: x, y: y, width: width, height: height) }

    // Padded by at least a whole viewport on every side: a pan, a zoom out to half scale or a
    // coarse follow refit of half a window stays inside the clipped geometry until the settle rebuild.
    init(_ rect: MKMapRect) {
        let side = max(1, max(rect.width, rect.height))
        let unit = exp2(floor(log2(side / 2)))
        let padding = ceil(side / unit) * unit
        x = floor(rect.minX / unit) * unit - padding
        y = floor(rect.minY / unit) * unit - padding
        width = ceil(rect.maxX / unit) * unit + padding - x
        height = ceil(rect.maxY / unit) * unit + padding - y
    }

    func intersects(_ a: MKMapPoint, _ b: MKMapPoint) -> Bool {
        let shift = ((rect.midX - (a.x + b.x) / 2) / MKMapRect.world.width).rounded() * MKMapRect.world.width
        guard max(a.x, b.x) + shift >= x, min(a.x, b.x) + shift <= x + width,
              max(a.y, b.y) >= y, min(a.y, b.y) <= y + height else { return false }
        var first = 0.0, last = 1.0
        let dx = b.x - a.x, dy = b.y - a.y
        for (p, q) in [(-dx, a.x + shift - x), (dx, x + width - a.x - shift),
                       (-dy, a.y - y), (dy, y + height - a.y)] {
            if p == 0 { if q < 0 { return false }; continue }
            if p < 0 { first = max(first, q / p) }
            else { last = min(last, q / p) }
            if first > last { return false }
        }
        return true
    }
}

struct ReplayRouteSection {
    let start: Int
    let end: Int
    let prefix: Int
    let polyline: MKPolyline
    let future: MKPolyline
}

struct ReplayPreparedRoute {
    let line: MKPolyline
    let sections: [ReplayRouteSection]
}

// All clipping, merging and MKPolyline allocation runs on the day cache's utility queue.
// Identity is keyed by the actual vertices, not the requested bucket: straight days often
// produce identical geometry at several zooms. Keep four bounded build variants.
struct ReplayViewportRouteBuilder {
    private struct Vertex: Hashable {
        let x: Double, y: Double
        init(_ point: MKMapPoint) { x = point.x; y = point.y }
    }
    private struct LineKey: Hashable {
        let vertices: [Vertex]
        let future: Bool
        var occurrence = 0
    }
    private var lines: [LineKey: MKPolyline] = [:]
    private var previousLines: [[LineKey: MKPolyline]] = []

    mutating func build(_ geometry: ReplayDayGeometry, viewport: ReplayRouteViewport,
                        bucket: Int, focus: Double, focusTime: Date? = nil, hasMarker: Bool = true,
                        highlight: ClosedRange<Int>? = nil) -> ReplayDayGeometry {
        let points = geometry.points
        let needle = geometry.position(for: focus)
        let hasNeedle = hasMarker && geometry.contains(source: focus)
        let sourceSpans = geometry.sourceSpans ?? geometry.spans.compactMap { span -> ClosedRange<Int>? in
            let first = HistoryLandmarks.lowerBound(geometry.renderedIndices.count) { geometry.renderedIndices[$0] >= span.lowerBound }
            let end = HistoryLandmarks.lowerBound(geometry.renderedIndices.count) { geometry.renderedIndices[$0] > span.upperBound }
            return first < end ? geometry.sourceIndices[first]...geometry.sourceIndices[end - 1] : nil
        }
        var protected = hasNeedle ? IndexSet([Int(floor(needle)), Int(ceil(needle))]) : IndexSet()
        if let highlight {
            let range = geometry.range(for: highlight)
            protected.insert(range.lowerBound); protected.insert(range.upperBound)
        }
        var runs: [[Int]] = []
        for span in geometry.spans {
            if span.count == 1 {
                let point = points[span.lowerBound]
                if (hasNeedle && needle == Double(span.lowerBound)) || viewport.intersects(point, point) {
                    runs.append([span.lowerBound])
                }
                continue
            }
            var run: [Int] = []
            for index in span.lowerBound..<span.upperBound {
                let atNeedle = hasNeedle && Double(index) <= needle && needle <= Double(index + 1)
                if atNeedle || viewport.intersects(points[index], points[index + 1]) {
                    if run.isEmpty { run.append(index) }
                    run.append(index + 1)
                } else if !run.isEmpty { runs.append(run); run = [] }
            }
            if !run.isEmpty { runs.append(run) }
        }
        // The budget bounds simplification, never what is shown: every path crossing the viewport
        // keeps at least its endpoints, so thousands of disconnected jumps overshoot it rather than
        // vanish until a refocus. Fits, playback and stored points stay complete regardless.
        let limit = ReplayRouteDetail.geometryBudget
        var tolerance = ReplayRouteDetail.tolerance(bucket: bucket)
        var kept = runs
        // If endpoints alone exceed the budget, none of the first 19 searches can
        // succeed. Preserve the final tolerance/pass (and section-length limit)
        // without repeatedly simplifying thousands of disconnected paths.
        let firstPass = runs.reduce(0) { $0 + min(2, $1.count) } > limit ? 19 : 0
        for _ in 0..<firstPass { tolerance *= 2 }
        for _ in firstPass..<20 {
            kept = runs.map { run in
                let first = run[0]
                let anchors = IndexSet(protected.compactMap { index in
                    let value = index - first
                    return run.indices.contains(value) ? value : nil
                })
                return ReplayRouteDetail.retainedIndices(run.map { points[$0] }, tolerance: tolerance,
                    anchors: anchors).map { run[$0] }
            }
            if kept.reduce(0, { $0 + $1.count }) <= limit { break }
            tolerance *= 2
        }
        // Indivisible long jumps may survive any tolerance. Distribute the remaining
        // vertices across paths, always keeping endpoints and the needle's two anchors.
        if kept.reduce(0, { $0 + $1.count }) > limit {
            var remaining = limit, remainingInput = kept.reduce(0) { $0 + $1.count }
            for index in kept.indices {
                let run = kept[index]
                let mandatory = Set([0, run.count - 1] + run.indices.filter { protected.contains(run[$0]) })
                let reserve = (kept.count - index - 1) * 2 + protected.count
                let quota = min(run.count, max(mandatory.count,
                    min(remaining - reserve, remaining * run.count / max(1, remainingInput))))
                var selection = mandatory
                for slot in 0..<quota where selection.count < quota {
                    selection.insert(slot * (run.count - 1) / max(1, quota - 1))
                }
                kept[index] = selection.sorted().map { run[$0] }
                remaining -= kept[index].count; remainingInput -= run.count
            }
        }
        var output: [MKMapPoint] = [], spans: [ClosedRange<Int>] = [], oldIndices: [Int] = []
        for run in kept {
            let start = output.count
            output += run.map { points[$0] }; oldIndices += run
            spans.append(start...(output.count - 1))
        }
        var indices: [Int: Int] = [:]
        for (index, old) in oldIndices.enumerated() { indices[old] = index }
        var source: [Int] = [], rendered: [Int] = [], ids: [Int64] = []
        for index in geometry.renderedIndices.indices {
            if let next = indices[geometry.renderedIndices[index]] {
                source.append(geometry.sourceIndices[index]); rendered.append(next)
                if geometry.sourceIDs.indices.contains(index) { ids.append(geometry.sourceIDs[index]) }
            }
        }
        var days: [Date: [ClosedRange<Int>]] = [:]
        for (day, ranges) in geometry.days {
            var visible: [ClosedRange<Int>] = []
            for range in ranges {
                let first = HistoryLandmarks.lowerBound(oldIndices.count) { oldIndices[$0] >= range.lowerBound }
                let end = HistoryLandmarks.lowerBound(oldIndices.count) { oldIndices[$0] > range.upperBound }
                var index = HistoryLandmarks.lowerBound(spans.count) { spans[$0].upperBound >= first }
                while first < end, index < spans.count, spans[index].lowerBound < end {
                    visible.append(max(first, spans[index].lowerBound)...min(end - 1, spans[index].upperBound))
                    index += 1
                }
            }
            if !visible.isEmpty { days[day] = visible }
        }
        // Joining equal endpoints preserves discontinuities and the chronological marker
        // split. A coarse section may be longer geographically, but is still <=1,024 segments.
        var merged: [ClosedRange<Int>] = []
        for span in spans {
            if let last = merged.last,
               oldIndices[span.lowerBound] <= oldIndices[last.upperBound] + 1,
               output[last.upperBound].x == output[span.lowerBound].x,
               output[last.upperBound].y == output[span.lowerBound].y {
                merged[merged.count - 1] = last.lowerBound...span.upperBound
            } else { merged.append(span) }
        }
        var nextLines: [LineKey: MKPolyline] = [:]
        func line(_ values: [MKMapPoint], future: Bool) -> MKPolyline {
            var key = LineKey(vertices: values.map(Vertex.init), future: future)
            while nextLines[key] != nil { key.occurrence += 1 }
            let value = lines[key] ?? previousLines.lazy.compactMap { $0[key] }.first
                ?? MKPolyline(points: values, count: values.count)
            nextLines[key] = value
            return value
        }
        var sections: [ReplayRouteSection] = []
        let maximumLength = max(ReplayRouteDetail.maximumLength, tolerance * 4_096)
        for span in merged {
            var start = span.lowerBound
            if start == span.upperBound {
                let values = [output[start]]
                sections.append(ReplayRouteSection(start: start, end: start, prefix: 0,
                    polyline: line(values, future: false), future: line(values, future: true)))
            }
            while start < span.upperBound {
                var end = start + 1
                var length = hypot(output[end].x - output[start].x, output[end].y - output[start].y)
                while end < span.upperBound, end - start < ReplayRouteDetail.maximumSegments {
                    let step = hypot(output[end + 1].x - output[end].x, output[end + 1].y - output[end].y)
                    if length + step > maximumLength { break }
                    length += step; end += 1
                }
                let values = Array(output[start...end])
                sections.append(ReplayRouteSection(start: start, end: end, prefix: 0,
                    polyline: line(values, future: false), future: line(Array(values.reversed()), future: true)))
                start = end
            }
        }
        previousLines.insert(lines, at: 0)
        if previousLines.count > 3 { previousLines.removeLast() }
        lines = nextLines
        return ReplayDayGeometry(points: output, spans: merged, sourceIndices: source, renderedIndices: rendered,
            sourceIDs: ids, days: days,
            prepared: ReplayPreparedRoute(line: MKPolyline(points: output, count: output.count), sections: sections),
            sourceSpans: sourceSpans)
    }
}

// Confined to the cache's utility queue. Reloads compare each day's contents, never just its endpoints.
struct ReplayDayRouteBuilder {
    private struct Source {
        let points: [MKMapPoint]
        let ids: [Int64]
        let dates: [Date]
        let offset: Int?
        let preserving: ClosedRange<Int>?
        var breaks = IndexSet()
        var simplify = false

        func matches(_ other: Source) -> Bool {
            ids == other.ids && dates == other.dates && preserving == other.preserving && breaks == other.breaks
                && simplify == other.simplify
                && (offset == nil) == (other.offset == nil) && points.count == other.points.count
                && zip(points, other.points).allSatisfy { pair in pair.0.x == pair.1.x && pair.0.y == pair.1.y }
        }
    }
    private struct Entry {
        let source: Source
        var buckets: [Int: [Int]] = [:]
    }
    private var entries: [Date: Entry] = [:]
    private var calendar: Calendar?
    private(set) var simplificationCount = 0
    var cachedDays: Set<Date> { Set(entries.keys) }

    mutating func build(points: [MKMapPoint], ids: [Int64], dates: [Date], tracks: ReplayDayTracks?,
                        calendar: Calendar, bucket: Int, highlight: ClosedRange<Int>?,
                        breaks: IndexSet = [], interval: DateInterval? = nil) -> ReplayDayGeometry {
        precondition(points.count == ids.count && points.count == dates.count)
        if self.calendar != calendar { entries.removeAll(); self.calendar = calendar }
        var sources: [Date: Source] = [:]
        var first = interval.map { range in HistoryLandmarks.lowerBound(dates.count) { dates[$0] >= range.start } } ?? 0
        let limit = interval.map { range in HistoryLandmarks.lowerBound(dates.count) { dates[$0] >= range.end } } ?? dates.count
        while first < limit {
            let day = calendar.startOfDay(for: dates[first])
            let end = calendar.date(byAdding: .day, value: 1, to: day)!
            var last = first + 1
            while last < limit, dates[last] < end { last += 1 }
            // Join consecutive loaded days, but never bridge missing days or an external track.
            let previousDay = calendar.date(byAdding: .day, value: -1, to: day)!
            let start = first > 0 && dates[first - 1] >= previousDay && !breaks.contains(first)
                && (interval == nil || dates[first - 1] >= interval!.start)
                && tracks?.preferredDays.contains(previousDay) != true ? first - 1 : first
            let preserved = highlight.flatMap { range -> ClosedRange<Int>? in
                let lower = max(start, range.lowerBound), upper = min(last - 1, range.upperBound)
                return lower <= upper ? (lower - start)...(upper - start) : nil
            }
            sources[day] = Source(points: Array(points[start..<last]), ids: Array(ids[start..<last]),
                dates: Array(dates[start..<last]), offset: start, preserving: preserved,
                breaks: IndexSet(breaks.filter { $0 > start && $0 < last }.map { $0 - start }))
            first = last
        }
        for (day, lines) in tracks?.segments ?? [:]
            where (sources[day] == nil || tracks?.preferredDays.contains(day) == true)
                && (interval == nil || (day >= interval!.start && day < interval!.end)) {
            var values: [MKMapPoint] = [], breaks = IndexSet()
            for line in lines where !line.isEmpty && line.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) {
                var unwrapped = line
                for index in unwrapped.indices.dropFirst() {
                    unwrapped[index].x -= ((unwrapped[index].x - unwrapped[index - 1].x) / MKMapRect.world.width).rounded()
                        * MKMapRect.world.width
                }
                breaks.insert(values.count)
                values += unwrapped
            }
            guard !values.isEmpty else { continue }
            sources[day] = Source(points: values, ids: [], dates: [], offset: nil, preserving: nil, breaks: breaks,
                                  simplify: tracks?.needsSimplification ?? false)
        }
        entries = entries.filter { sources[$0.key] != nil }
        var output: [MKMapPoint] = [], spans: [ClosedRange<Int>] = [], sourceIndices: [Int] = [], renderedIndices: [Int] = []
        var dayRanges: [Date: [ClosedRange<Int>]] = [:]
        for day in sources.keys.sorted() {
            let firstSpan = spans.count
            let source = sources[day]!
            var entry = entries[day].flatMap { $0.source.matches(source) ? $0 : nil } ?? Entry(source: source)
            let indices: [Int]
            if let cached = entry.buckets[bucket] { indices = cached }
            else {
                if source.offset == nil, !source.simplify { indices = Array(source.points.indices) }
                else {
                    indices = ReplayRouteDetail.continuousRanges(0...(source.points.count - 1), breaks: source.breaks)
                        .flatMap { span in
                            let preserving = source.preserving.flatMap { range -> ClosedRange<Int>? in
                                let first = max(span.lowerBound, range.lowerBound)
                                let last = min(span.upperBound, range.upperBound)
                                return first <= last ? (first - span.lowerBound)...(last - span.lowerBound) : nil
                            }
                            return ReplayRouteDetail.retainedIndices(Array(source.points[span]),
                                tolerance: ReplayRouteDetail.tolerance(bucket: bucket), preserving: preserving)
                                .map { $0 + span.lowerBound }
                        }
                    if source.offset != nil { simplificationCount += 1 }
                }
                // Bound zoom variants; days no longer in the input are evicted above.
                if entry.buckets.count >= 4, let oldest = entry.buckets.keys.max(by: { abs($0 - bucket) < abs($1 - bucket) }) {
                    entry.buckets.removeValue(forKey: oldest)
                }
                entry.buckets[bucket] = indices
            }
            entries[day] = entry
            var start = output.count
            for index in indices {
                if source.breaks.contains(index), start < output.count {
                    spans.append(start...(output.count - 1))
                    start = output.count
                }
                let sourceIndex = source.offset.map { $0 + index }
                if let sourceIndex, sourceIndices.last == sourceIndex, renderedIndices.last == output.count - 1 {
                    start = output.count - 1
                    continue
                }
                if let sourceIndex { sourceIndices.append(sourceIndex); renderedIndices.append(output.count) }
                output.append(source.points[index])
            }
            if start < output.count { spans.append(start...(output.count - 1)) }
            dayRanges[day] = Array(spans.dropFirst(firstSpan))
        }
        return ReplayDayGeometry(points: output, spans: spans, sourceIndices: sourceIndices,
                                 renderedIndices: renderedIndices, sourceIDs: sourceIndices.map { ids[$0] }, days: dayRanges)
    }
}

final class ReplayDayRouteCache {
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "me.joshpatra.WhereWolf.replay-days"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var pending: BlockOperation?
    private var builder = ReplayDayRouteBuilder()
    private var viewportBuilder = ReplayViewportRouteBuilder()

    func reset() {
        pending?.cancel(); pending = nil
        queue.addOperation { [weak self] in
            self?.builder = ReplayDayRouteBuilder()
            self?.viewportBuilder = ReplayViewportRouteBuilder()
        }
    }

    func request(route: MKPolyline, ids: [Int64], dates: [Date], tracks: ReplayDayTracks?, calendar: Calendar,
                 bucket: Int, highlight: ClosedRange<Int>?, breaks: IndexSet = [], viewport: ReplayRouteViewport,
                 focus: Double, focusTime: Date?, hasMarker: Bool, interval: DateInterval? = nil,
                 completion: @escaping (ReplayDayGeometry) -> Void) {
        pending?.cancel()
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let operation, !operation.isCancelled else { return }
            let points = Array(UnsafeBufferPointer(start: route.points(), count: route.pointCount))
            let full = self.builder.build(points: points, ids: ids, dates: dates, tracks: tracks,
                calendar: calendar, bucket: bucket, highlight: highlight, breaks: breaks, interval: interval)
            guard !operation.isCancelled else { return }
            let geometry = self.viewportBuilder.build(full, viewport: viewport, bucket: bucket, focus: focus,
                focusTime: focusTime, hasMarker: hasMarker, highlight: highlight)
            DispatchQueue.main.async { if !operation.isCancelled { completion(geometry) } }
        }
        pending = operation
        queue.addOperation(operation)
    }
}

enum ReplayRouteStyle {
    static let pastWidth: CGFloat = 2.5
    static let futureWidth: CGFloat = 1.25
    static let futureColor = UIColor.systemTeal.withAlphaComponent(0.55)
    // Wider than blue so an opened trip covers its own blue and dots completely.
    static let highlightWidth: CGFloat = 4
    static let flightDash: [NSNumber] = [6, 5]
}

// A day gets one entrance, even when its track is later replaced by full points or a new zoom bucket.
struct ReplayArrivalSchedule {
    static let duration: TimeInterval = 0.8
    static let maximumConcurrent = 2
    private var known: Set<Date>?
    private(set) var waiting: Set<Date> = []
    private(set) var started: [Date: TimeInterval] = [:]

    var days: Set<Date> { waiting.union(started.keys) }

    mutating func observe(_ days: Set<Date>, active: Bool, reduceMotion: Bool, needle: Date? = nil) {
        defer { known = days }
        guard active, !reduceMotion, let known else {
            waiting.removeAll(); started.removeAll(); return
        }
        waiting.formUnion(days.subtracting(known))
        waiting.formIntersection(days)
        started = started.filter { days.contains($0.key) }
        // The rest appear as native overlays. Do not queue a tour of distant days after
        // the download ends, or conceal thousands of sections while waiting their turn.
        let center = needle ?? days.max() ?? .distantPast
        let candidates = waiting.sorted {
            let a = abs($0.timeIntervalSince(center)), b = abs($1.timeIntervalSince(center))
            return a == b ? $0 < $1 : a < b
        }
        waiting = Set(candidates.prefix(max(0, Self.maximumConcurrent - started.count)))
    }

    mutating func start(_ day: Date, at time: TimeInterval) {
        if waiting.remove(day) != nil { started[day] = time }
    }

    func concealed(at time: TimeInterval) -> Set<Date> {
        waiting.union(started.compactMap { time < $0.value + Self.duration ? $0.key : nil })
    }

    func nextDeadline(after time: TimeInterval) -> TimeInterval? {
        started.values.map { $0 + Self.duration }.filter { $0 > time }.min()
    }

    mutating func finish(_ day: Date) { waiting.remove(day); started.removeValue(forKey: day) }

    mutating func finishAll() { waiting.removeAll(); started.removeAll() }
}

// The mask follows the day from start to end; the blue/dotted split remains at the unchanged needle.
// Core Animation owns the reveal. Projection work runs only when geometry, pose or camera changes.
@MainActor
final class ReplayArrivalLayer: CALayer {
    private let past = CAShapeLayer(), future = CAShapeLayer(), ink = CAShapeLayer()
    private struct Projection: Equatable {
        let route: ObjectIdentifier
        let ranges: [ClosedRange<Int>]
        let position: Double?
        let coordinate: ReplayCoordinate?
        let samples: [CGPoint]
        let bounds: CGRect
        let appearance: UIUserInterfaceStyle
    }
    private var projection: Projection?
    private(set) var began = false
    private(set) var visible = false
    private(set) var projectedVertices = 0

    override init() {
        super.init()
        for shape in [past, future, ink] {
            shape.fillColor = nil; shape.lineCap = .round; shape.lineJoin = .round
            shape.actions = ["path": NSNull(), "strokeEnd": NSNull(), "strokeColor": NSNull()]
        }
        past.lineWidth = ReplayRouteStyle.pastWidth
        future.lineWidth = ReplayRouteStyle.futureWidth
        future.lineDashPattern = [1, 5]
        ink.lineWidth = ReplayRouteStyle.pastWidth + 2
        ink.strokeColor = UIColor.black.cgColor
        addSublayer(future); addSublayer(past); mask = ink
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reveal(animated: Bool, elapsed: TimeInterval = 0) {
        began = true
        ink.removeAnimation(forKey: "arrival")
        ink.strokeEnd = 1
        guard animated, elapsed < ReplayArrivalSchedule.duration else { return }
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0; animation.toValue = 1
        animation.duration = ReplayArrivalSchedule.duration
        animation.beginTime = ink.convertTime(CACurrentMediaTime(), from: nil) - elapsed
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ink.add(animation, forKey: "arrival")
    }

    var isRevealing: Bool { ink.animation(forKey: "arrival") != nil }

    func update(route: ReplayRoutePresentation, ranges: [ClosedRange<Int>], position: Double?,
                coordinate: CLLocationCoordinate2D?, projection screen: ReplayScreenProjection,
                on map: MKMapView, below marker: MKAnnotationView?) {
        let position = route.isUnmarked ? nil : position
        let container = marker?.superview ?? map
        let next = Projection(route: ObjectIdentifier(route.fullRoute), ranges: ranges, position: position,
            coordinate: coordinate.map(ReplayCoordinate.init), samples: screen.samples, bounds: container.bounds,
            appearance: map.traitCollection.userInterfaceStyle)
        guard next != projection || superlayer !== container.layer else { return }
        let blue = CGMutablePath(), dots = CGMutablePath(), maskPath = CGMutablePath()
        let points = route.fullRoute.points()
        let endpoint = coordinate.map { screen.direct(MKMapPoint($0)) }
        func append(_ values: [CGPoint], to path: CGMutablePath) {
            guard let first = values.first else { return }
            path.move(to: first)
            for point in values.dropFirst() { path.addLine(to: point) }
        }
        for section in route.sections {
            let bounds = section.polyline.boundingMapRect
            guard screen.isVisible(CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)) else { continue }
            for range in ranges {
                let first = max(section.start, range.lowerBound), last = min(section.end, range.upperBound)
                guard first < last else { continue }
                projectedVertices += last - first + 1
                let fast = screen.canProject(route.fullRoute, start: first, end: last)
                let projected = (first...last).map { screen.point(points[$0], fast: fast) }
                guard projected.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { continue }
                append(projected, to: maskPath)
                guard let position, let endpoint else { append(projected, to: blue); continue }
                if position >= Double(last) { append(projected, to: blue) }
                else if position <= Double(first) { append(Array(projected.reversed()), to: dots) }
                else {
                    let split = Int(position) - first
                    append(Array(projected.prefix(split + 1)) + [endpoint], to: blue)
                    append(Array(projected.dropFirst(split + 1).reversed()) + [endpoint], to: dots)
                }
            }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if superlayer !== container.layer {
            if let marker, marker.superview === container { container.layer.insertSublayer(self, below: marker.layer) }
            else { container.layer.addSublayer(self) }
        }
        frame = container.bounds
        for shape in [past, future, ink] { shape.frame = bounds; shape.contentsScale = map.traitCollection.displayScale }
        past.strokeColor = UIColor.systemBlue.resolvedColor(with: map.traitCollection).cgColor
        future.strokeColor = ReplayRouteStyle.futureColor.resolvedColor(with: map.traitCollection).cgColor
        past.path = blue; future.path = dots; ink.path = maskPath
        visible = !maskPath.isEmpty
        isHidden = !visible
        CATransaction.commit()
        projection = next
    }
}

@MainActor
final class ReplayRoutePresentation {
    typealias Section = ReplayRouteSection

    struct Coverage: Equatable {
        let start: Int
        let end: Int
        let prefix: Bool
        let marker: Bool
        let bounds: CGRect
    }

    struct RenderState {
        let installed: Set<ObjectIdentifier>
        let waiting: Set<ObjectIdentifier>
        let rendering: Set<ObjectIdentifier>
        var confirmed: Set<ObjectIdentifier> { installed.subtracting(waiting) }
    }

    struct OverlayChange {
        var added: [MKOverlay] = []
        var removed: [MKOverlay] = []
        var addedDots: [MKOverlay] = []
        var removedDots: [MKOverlay] = []
        var addedHighlight: [MKOverlay] = []
        // Flight arcs sit beneath every route line; their removals travel in `removed`.
        var addedFlights: [MKOverlay] = []
        // An opened trip's red, already on the map, that new blue must stay beneath.
        var ceiling: MKOverlay?

        var isEmpty: Bool {
            added.isEmpty && removed.isEmpty && addedDots.isEmpty && removedDots.isEmpty && addedHighlight.isEmpty
                && addedFlights.isEmpty
        }

        mutating func append(_ other: Self) {
            added += other.added; removed += other.removed
            addedDots += other.addedDots; removedDots += other.removedDots
            addedHighlight += other.addedHighlight
            addedFlights += other.addedFlights
            ceiling = other.ceiling ?? ceiling
        }

        @MainActor func apply(to map: MKMapView) {
            // Remove obsolete colors before installing their replacements. Dots stay below blue, blue below red.
            let gone = removed + removedDots
            if !gone.isEmpty { map.removeOverlays(gone) }
            let tile = addedDots.isEmpty && addedFlights.isEmpty ? nil : map.overlays.first(where: { $0 is MKTileOverlay })
            for line in addedFlights + addedDots {
                if let tile { map.insertOverlay(line, above: tile) }
                else { map.insertOverlay(line, at: 0, level: .aboveRoads) }
            }
            if let ceiling { for line in added { map.insertOverlay(line, below: ceiling) } }
            else if !added.isEmpty { map.addOverlays(added, level: .aboveRoads) }
            if !addedHighlight.isEmpty { map.addOverlays(addedHighlight, level: .aboveRoads) }
        }
    }

    static let maximumSegments = ReplayRouteDetail.maximumSegments
    private static let maximumLength = ReplayRouteDetail.maximumLength
    static let renderTimeout: TimeInterval = 2
    private(set) var fullRoute = MKPolyline()
    private(set) var breaks = IndexSet()
    private(set) var sections: [Section] = []
    private(set) var overlays: [MKOverlay] = []
    private(set) var activeIndex = 0
    private(set) var position = 0.0
    private var coordinates: [CLLocationCoordinate2D] = []
    private var pointIDs: [Int64] = []
    private var dots = Set<ObjectIdentifier>()
    private var trails = Set<ObjectIdentifier>()
    private var installed = Set<ObjectIdentifier>()
    private var pending: [ObjectIdentifier: TimeInterval] = [:]
    private var rendering = Set<ObjectIdentifier>()
    private var unrendered = Set<ObjectIdentifier>()
    private(set) var highlightOverlays: [MKOverlay] = []
    private var reds = Set<ObjectIdentifier>()
    private var highlightKey: (range: ClosedRange<Int>, first: MKMapPoint, last: MKMapPoint, breaks: IndexSet)?
    private(set) var concealed: [ClosedRange<Int>] = []
    private var visibleSections: [Int: [Section]] = [:]
    private var unmarked = false
    private var preparedCoarse = false
    private var markerPresent = true
    private var markerBeforeStart = false

    var futureSections: [MKPolyline] { sections.map(\.future) }
    var nextCoverageDeadline: TimeInterval? { pending.values.min() }
    var isUnmarked: Bool { unmarked }

    init(coordinates: [CLLocationCoordinate2D], pointIDs: [Int64]? = nil,
         position: Double = 0, now: TimeInterval = CACurrentMediaTime(), breaks: IndexSet = []) {
        _ = update(coordinates: coordinates, pointIDs: pointIDs ?? coordinates.indices.map { Int64($0) },
                   position: position, now: now, breaks: breaks)
    }

    init(dayGeometry geometry: ReplayDayGeometry, position: Double, now: TimeInterval = CACurrentMediaTime()) {
        let points = geometry.points
        preparedCoarse = geometry.prepared != nil
        markerPresent = geometry.contains(source: position)
        markerBeforeStart = geometry.sourceIndices.first.map { position < Double($0) } ?? false
        fullRoute = geometry.prepared?.line ?? MKPolyline(points: points, count: points.count)
        sections = geometry.prepared?.sections ?? []
        for (previous, next) in zip(geometry.spans, geometry.spans.dropFirst())
            where next.lowerBound > previous.upperBound {
            breaks.insert(next.lowerBound)
        }
        for span in geometry.prepared == nil ? geometry.spans : [] {
            var start = span.lowerBound
            while start < span.upperBound {
                var end = start + 1
                var length = hypot(points[end].x - points[start].x, points[end].y - points[start].y)
                let tail = start > span.lowerBound && length <= Self.maximumLength - 100
                    ? Self.sharedTail(previous: points[start - 1], current: points[start]) : nil
                let prefix = tail == nil ? 0 : 1
                if let tail { length += hypot(tail.x - points[start].x, tail.y - points[start].y) }
                while end < span.upperBound, end - start + prefix < Self.maximumSegments {
                    let step = hypot(points[end + 1].x - points[end].x, points[end + 1].y - points[end].y)
                    if length + step > Self.maximumLength { break }
                    length += step; end += 1
                }
                var values = Array(points[start...end])
                if let tail { values.insert(tail, at: 0) }
                let reversed = Array(points[start...end].reversed())
                sections.append(Section(start: start, end: end, prefix: prefix,
                    polyline: MKPolyline(points: values, count: values.count),
                    future: MKPolyline(points: reversed, count: reversed.count)))
                start = end
            }
            if span.lowerBound == span.upperBound {
                let values = [points[span.lowerBound]]
                sections.append(Section(start: span.lowerBound, end: span.upperBound, prefix: 0,
                    polyline: MKPolyline(points: values, count: 1), future: MKPolyline(points: values, count: 1)))
            }
        }
        dots = Set(sections.map { ObjectIdentifier($0.future) })
        trails = Set(sections.map { ObjectIdentifier($0.polyline) })
        self.position = clamped(geometry.position(for: position))
        activeIndex = sectionIndex(containing: Int(self.position))
        _ = reconcile(previous: [], previousDots: [], now: now)
    }

    // Handoffs need a real render begun after installation; coverage's timeout is not evidence of one.
    var readyForHandoff: Bool { unrendered.isEmpty }

    var renderState: RenderState { RenderState(installed: installed, waiting: unrendered, rendering: rendering) }

    func inheritRenderState(confirmed: Set<ObjectIdentifier>, rendering: Set<ObjectIdentifier>) {
        let accepted = unrendered.intersection(confirmed)
        unrendered.subtract(accepted)
        for id in accepted { pending.removeValue(forKey: id) }
        self.rendering.subtract(accepted)
        self.rendering.formUnion(rendering.intersection(unrendered))
    }

    func prepareForDisplay(ceiling: MKOverlay?, installed: Set<ObjectIdentifier> = [],
                           confirmed: Set<ObjectIdentifier> = [], rendering: Set<ObjectIdentifier> = [],
                           now: TimeInterval = CACurrentMediaTime()) -> OverlayChange {
        self.rendering.removeAll()
        pending = pending.filter { reds.contains($0.key) }
        unrendered.removeAll()
        let added = overlays.filter { !installed.contains(ObjectIdentifier($0)) }
        for overlay in overlays where !confirmed.contains(ObjectIdentifier(overlay)) {
            let id = ObjectIdentifier(overlay)
            unrendered.insert(id)
            pending[id] = now + Self.renderTimeout
        }
        self.rendering = rendering.intersection(unrendered)
        return OverlayChange(added: added.filter { !isDots($0) }, addedDots: added.filter { isDots($0) }, ceiling: ceiling)
    }

    func isDots(_ overlay: MKOverlay) -> Bool { dots.contains(ObjectIdentifier(overlay)) }
    func contains(_ overlay: MKOverlay) -> Bool { installed.contains(ObjectIdentifier(overlay)) }

    // An outgoing simplified route may keep its existing gaps while new samples
    // arrive, but it cannot supply an edge newly declared unavailable.
    func containsBreaks(_ boundaries: IndexSet, for ids: [Int64]) -> Bool {
        guard pointIDs.count == fullRoute.pointCount else { return boundaries.isEmpty }
        var previous: [Int64: Int64] = [:]
        for boundary in breaks { previous[pointIDs[boundary]] = pointIDs[boundary - 1] }
        return boundaries.filter { $0 > 0 && $0 < ids.count }.allSatisfy {
            previous[ids[$0]] == ids[$0 - 1]
        }
    }

    // Only reloads inspect the point arrays. Retained section boundaries stay attached to the
    // same records, even when removing the front shifts every presentation index.
    func update(coordinates values: [CLLocationCoordinate2D], pointIDs ids: [Int64],
                position: Double, now: TimeInterval = CACurrentMediaTime(), breaks newBreaks: IndexSet = []) -> OverlayChange {
        precondition(values.count == ids.count)
        let newBreaks = IndexSet(newBreaks.filter { $0 > 0 && $0 < values.count })
        let previous = overlays, previousDots = dots
        var offset: Int?
        if let first = ids.first, let match = pointIDs.firstIndex(of: first) {
            let count = pointIDs.count - match
            if values.count >= count, (0..<count).allSatisfy({ index in
                pointIDs[match + index] == ids[index]
                    && coordinates[match + index].latitude == values[index].latitude
                    && coordinates[match + index].longitude == values[index].longitude
                    && (index == 0 || breaks.contains(match + index) == newBreaks.contains(index))
            }) { offset = match }
        }
        if offset == 0 && ids.count == pointIDs.count { return updatePosition(position, now: now) }
        let retainedCount = offset.map { pointIDs.count - $0 } ?? 0
        let oldSections = sections
        var points: [MKMapPoint] = []
        points.reserveCapacity(values.count)
        if let offset {
            points.append(contentsOf: UnsafeBufferPointer(start: fullRoute.points() + offset,
                                                          count: fullRoute.pointCount - offset))
        }
        let world = MKMapRect.world.width
        for coordinate in values.dropFirst(points.count) {
            var point = MKMapPoint(coordinate)
            if let previous = points.last {
                point.x -= ((point.x - previous.x) / world).rounded() * world
            }
            points.append(point)
        }
        fullRoute = MKPolyline(points: points, count: points.count)
        coordinates = values
        pointIDs = ids
        breaks = newBreaks
        sections = []
        if let offset {
            let appended = values.count > retainedCount
            for (index, section) in oldSections.enumerated() {
                if appended && index == oldSections.count - 1 { break }
                let start = max(0, section.start - offset), end = section.end - offset
                guard end >= start, end > 0 || values.count == 1 || breaks.contains(1) else { continue }
                if start == section.start - offset && !(offset > 0 && start == 0 && section.prefix > 0) {
                    sections.append(Section(start: start, end: end, prefix: section.prefix,
                                            polyline: section.polyline, future: section.future))
                } else {
                    let future = start == section.start - offset ? section.future : nil
                    sections.append(Self.section(points: points, start: start, end: end, future: future,
                                                 allowsPrefix: !breaks.contains(start)))
                }
            }
            if appended, let last = oldSections.last {
                appendSections(points: points, from: max(0, last.start - offset), reusing: last, offset: offset)
            }
        } else if !points.isEmpty {
            appendSections(points: points, from: 0)
        }
        dots = Set(sections.map { ObjectIdentifier($0.future) })
        trails = Set(sections.map { ObjectIdentifier($0.polyline) })
        self.position = clamped(position)
        activeIndex = sectionIndex(containing: Int(self.position))
        rebuildVisibleSections()
        return reconcile(previous: previous, previousDots: previousDots, now: now)
    }

    private func appendSections(points: [MKMapPoint], from first: Int, reusing old: Section? = nil, offset: Int = 0) {
        var start = first
        while start < points.count {
            let spanEnd = breaks.integerGreaterThan(start).map { $0 - 1 } ?? (points.count - 1)
            var end = min(start + 1, spanEnd)
            var length = hypot(points[end].x - points[start].x, points[end].y - points[start].y)
            while end < spanEnd, end - start < Self.maximumSegments {
                let step = hypot(points[end + 1].x - points[end].x, points[end + 1].y - points[end].y)
                if length + step > Self.maximumLength { break }
                length += step
                end += 1
            }
            if let old, start == old.start - offset, end == old.end - offset,
               !(offset > 0 && start == 0 && old.prefix > 0) {
                sections.append(Section(start: start, end: end, prefix: old.prefix,
                                        polyline: old.polyline, future: old.future))
            } else {
                let future = old.flatMap { start == $0.start - offset && end == $0.end - offset ? $0.future : nil }
                sections.append(Self.section(points: points, start: start, end: end, future: future,
                                             allowsPrefix: !breaks.contains(start)))
            }
            if end == points.count - 1 { break }
            start = breaks.contains(end + 1) ? end + 1 : end
        }
    }

    private static func section(points: [MKMapPoint], start: Int, end: Int, future: MKPolyline? = nil,
                                allowsPrefix: Bool = true) -> Section {
        var values = Array(points[start...end])
        var prefix = 0
        if allowsPrefix, start > 0, let tail = sharedTail(previous: points[start - 1], current: points[start]) {
            values.insert(tail, at: 0)
            prefix = 1
        }
        let line = MKPolyline(points: values, count: values.count)
        // Each section's far end anchors its dash phase, independently of the marker.
        let dots: MKPolyline
        if let future { dots = future }
        else {
            let reversed = Array(points[start...end].reversed())
            dots = MKPolyline(points: reversed, count: reversed.count)
        }
        return Section(start: start, end: end, prefix: prefix, polyline: line,
                       future: dots)
    }

    static func sharedTail(previous: MKMapPoint, current: MKMapPoint) -> MKMapPoint? {
        let distance = hypot(previous.x - current.x, previous.y - current.y)
        guard distance > 0.001 else { return nil }
        let amount = min(1, 100 / distance)
        return MKMapPoint(x: current.x + (previous.x - current.x) * amount,
                          y: current.y + (previous.y - current.y) * amount)
    }

    private func clamped(_ value: Double) -> Double {
        min(Double(max(0, fullRoute.pointCount - 1)), max(0, value.isFinite ? value : position))
    }

    func updatePosition(_ value: Double, markerPresent: Bool = true, beforeStart: Bool = false,
                        now: TimeInterval = CACurrentMediaTime()) -> OverlayChange {
        guard value.isFinite, !sections.isEmpty else { return OverlayChange() }
        position = clamped(value)
        let index = sectionIndex(containing: Int(position))
        guard index != activeIndex || self.markerPresent != markerPresent || markerBeforeStart != beforeStart else { return OverlayChange() }
        activeIndex = index
        self.markerPresent = markerPresent
        markerBeforeStart = beforeStart
        return reconcile(previous: overlays, previousDots: dots, now: now)
    }

    private func reconcile(previous: [MKOverlay], previousDots: Set<ObjectIdentifier>, now: TimeInterval) -> OverlayChange {
        func pieces(_ index: Int) -> [Section] { visibleSections[index] ?? [sections[index]] }
        overlays = sections.indices.filter { !unmarked && ($0 > activeIndex || (markerBeforeStart && $0 == activeIndex)) }
            .flatMap { pieces($0).map { $0.future as MKOverlay } }
            + sections.indices.filter { unmarked || $0 < activeIndex || (!markerBeforeStart && !markerPresent && $0 == activeIndex) }
                .flatMap { pieces($0).map { $0.polyline as MKOverlay } }
        let old = installed
        let next = Set(overlays.map { ObjectIdentifier($0) })
        installed = next.union(reds)
        var change = OverlayChange(ceiling: highlightOverlays.first)
        for line in previous where !next.contains(ObjectIdentifier(line)) {
            if previousDots.contains(ObjectIdentifier(line)) { change.removedDots.append(line) }
            else { change.removed.append(line) }
        }
        for line in overlays where !old.contains(ObjectIdentifier(line)) {
            if isDots(line) { change.addedDots.append(line) }
            else { change.added.append(line) }
            pending[ObjectIdentifier(line)] = now + Self.renderTimeout
            unrendered.insert(ObjectIdentifier(line))
        }
        pending = pending.filter { installed.contains($0.key) }
        unrendered.formIntersection(next)
        rendering.formIntersection(installed)
        return change
    }

    // Mask only the arriving segments. A section can straddle a day boundary, so retain its other pieces.
    static func visibleRanges(_ range: ClosedRange<Int>, excluding hidden: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
        var start = range.lowerBound
        var result: [ClosedRange<Int>] = []
        for cut in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard cut.upperBound > start, cut.lowerBound < range.upperBound else { continue }
            if cut.lowerBound > start { result.append(start...min(cut.lowerBound, range.upperBound)) }
            start = max(start, cut.upperBound)
        }
        if start < range.upperBound { result.append(start...range.upperBound) }
        return result
    }

    private func rebuildVisibleSections() {
        visibleSections.removeAll(keepingCapacity: true)
        dots = Set(sections.map { ObjectIdentifier($0.future) })
        trails = Set(sections.map { ObjectIdentifier($0.polyline) })
        guard !concealed.isEmpty else { return }
        let points = fullRoute.points()
        for (index, section) in sections.enumerated() {
            let range = section.start...section.end
            let ranges = Self.visibleRanges(range, excluding: concealed)
            guard ranges != [range] else { continue }
            let pieces = ranges.map { span -> Section in
                let values = Array(UnsafeBufferPointer(start: points + span.lowerBound, count: span.count))
                let reversed = Array(values.reversed())
                return Section(start: span.lowerBound, end: span.upperBound, prefix: 0,
                    polyline: MKPolyline(points: values, count: values.count),
                    future: MKPolyline(points: reversed, count: reversed.count))
            }
            visibleSections[index] = pieces
            dots.formUnion(pieces.map { ObjectIdentifier($0.future) })
            trails.formUnion(pieces.map { ObjectIdentifier($0.polyline) })
        }
    }

    func conceal(_ ranges: [ClosedRange<Int>], now: TimeInterval = CACurrentMediaTime()) -> OverlayChange {
        let ranges = ranges.sorted { $0.lowerBound < $1.lowerBound }
        guard ranges != concealed else { return .init() }
        let previousDots = dots
        concealed = ranges
        rebuildVisibleSections()
        return reconcile(previous: overlays, previousDots: previousDots, now: now)
    }

    func setUnmarked(_ value: Bool) -> OverlayChange {
        guard value != unmarked else { return .init() }
        unmarked = value
        return reconcile(previous: overlays, previousDots: dots, now: CACurrentMediaTime())
    }

    // An opened trip draws as MapKit overlays, sectioned like the blue, so it moves with the map itself.
    func highlight(_ range: ClosedRange<Int>?, now: TimeInterval = CACurrentMediaTime()) -> OverlayChange {
        let points = fullRoute.points()
        let wanted = range.flatMap { $0.lowerBound >= 0 && $0.upperBound < fullRoute.pointCount ? $0 : nil }
        if let wanted, let key = highlightKey, key.range == wanted,
           key.breaks == breaks,
           Self.same(key.first, points[wanted.lowerBound]), Self.same(key.last, points[wanted.upperBound]) {
            return OverlayChange()
        }
        var change = OverlayChange(removed: highlightOverlays)
        for id in reds { pending.removeValue(forKey: id); rendering.remove(id); installed.remove(id) }
        highlightOverlays = []
        reds = []
        highlightKey = nil
        guard let wanted else { return change }
        highlightKey = (wanted, points[wanted.lowerBound], points[wanted.upperBound], breaks)
        for span in ReplayRouteDetail.continuousRanges(wanted, breaks: breaks) {
            var start = span.lowerBound
            while start < span.upperBound {
                var end = start + 1
                var length = hypot(points[end].x - points[start].x, points[end].y - points[start].y)
                while end < span.upperBound, end - start < Self.maximumSegments {
                    let step = hypot(points[end + 1].x - points[end].x, points[end + 1].y - points[end].y)
                    if length + step > Self.maximumLength { break }
                    length += step
                    end += 1
                }
                highlightOverlays.append(MKPolyline(points: points + start, count: end - start + 1))
                start = end
            }
        }
        reds = Set(highlightOverlays.map { ObjectIdentifier($0) })
        installed.formUnion(reds)
        for id in reds { pending[id] = now + Self.renderTimeout }
        change.addedHighlight = highlightOverlays
        return change
    }

    // True once MapKit has drawn every red section, so the layer that drew the trip in can go.
    func highlightRendered(now: TimeInterval = CACurrentMediaTime()) -> Bool {
        expireCoverage(now: now)
        return highlightKey != nil && reds.allSatisfy { pending[$0] == nil }
    }

    private static func same(_ a: MKMapPoint, _ b: MKMapPoint) -> Bool { a.x == b.x && a.y == b.y }

    private func sectionIndex(containing fix: Int) -> Int {
        var lower = 0, upper = sections.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if sections[middle].start <= fix { lower = middle + 1 }
            else { upper = middle }
        }
        return max(0, lower - 1)
    }

    // A finish callback for a render already in flight cannot confirm a later overlay addition.
    func renderingBegan() { rendering = Set(pending.keys).union(unrendered) }

    func renderingFinished(fullyRendered: Bool) {
        guard fullyRendered else { return }
        for id in rendering { pending.removeValue(forKey: id) }
        unrendered.subtract(rendering)
        rendering.removeAll()
    }

    func expireCoverage(now: TimeInterval = CACurrentMediaTime()) {
        guard pending.values.contains(where: { $0 <= now }) else { return }
        pending = pending.filter { $0.value > now }
        rendering.formIntersection(Set(pending.keys).union(unrendered))
    }

    func layerCoverage(future: Bool, moving: Bool = false, now: TimeInterval = CACurrentMediaTime()) -> [Coverage] {
        if !moving { expireCoverage(now: now) }
        var result: [Coverage] = []
        if !moving && !preparedCoarse && !pending.isEmpty {
            for (index, section) in sections.enumerated() {
                guard unmarked ? !future : (future ? index > activeIndex : index < activeIndex) else { continue }
                for piece in visibleSections[index] ?? [section] {
                    let line = future ? piece.future : piece.polyline
                    guard pending[ObjectIdentifier(line)] != nil else { continue }
                    result.append(coverage(piece, future: future, marker: false))
                }
            }
        }
        if !unmarked, markerPresent, !sections.isEmpty {
            let section = sections[activeIndex]
            if future ? position < Double(section.end) : position > Double(section.start) {
                result.append(coverage(section, future: future, marker: position <= Double(section.end)))
            }
        }
        guard !concealed.isEmpty else { return result }
        return result.flatMap { span -> [Coverage] in
            let start = span.marker && future ? max(span.start, Int(position)) : span.start
            let end = span.marker && !future ? min(span.end, Int(ceil(position))) : span.end
            guard start <= end else { return [] }
            return Self.visibleRanges(start...end, excluding: concealed).map { range in
                Coverage(start: range.lowerBound, end: range.upperBound,
                    prefix: span.prefix && range.lowerBound == span.start
                        && !concealed.contains(where: { $0.contains(span.start - 1) && $0.contains(span.start) }),
                    marker: span.marker && Double(range.lowerBound) <= position && position <= Double(range.upperBound),
                    bounds: span.bounds)
            }
        }
    }

    private func coverage(_ section: Section, future: Bool, marker: Bool) -> Coverage {
        let rect = section.polyline.boundingMapRect
        return Coverage(start: section.start, end: section.end, prefix: !future && section.prefix > 0,
                        marker: marker, bounds: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
    }

    // Keep plain MKPolylineRenderer: path renderer subclasses become upscaled bitmap tiles.
    func renderer(for overlay: MKOverlay) -> MKOverlayPathRenderer? {
        let id = ObjectIdentifier(overlay)
        guard let line = overlay as? MKPolyline, dots.contains(id) || trails.contains(id) || reds.contains(id) else { return nil }
        let renderer = MKPolylineRenderer(polyline: line)
        renderer.lineJoin = .round
        if reds.contains(id) {
            renderer.lineWidth = ReplayRouteStyle.highlightWidth
            renderer.strokeColor = .systemRed
            renderer.lineCap = .round
        } else if dots.contains(id) {
            renderer.lineWidth = ReplayRouteStyle.futureWidth
            renderer.strokeColor = ReplayRouteStyle.futureColor
            renderer.lineDashPattern = [1, 5]
            renderer.lineCap = .round
        } else {
            renderer.lineWidth = ReplayRouteStyle.pastWidth
            renderer.strokeColor = .systemBlue
            renderer.lineCap = preparedCoarse ? .round : .butt
        }
        return renderer
    }

#if targetEnvironment(simulator)
    var auditValues: [String: Double] {
        ["nativeSectionCount": Double(sections.count),
         "nativeSectionStart": Double(sections.isEmpty ? 0 : sections[activeIndex].start)]
    }
#endif
}

@MainActor
final class ReplayRouteDisplay {
    private struct NativeSnapshot {
        let current: [MKOverlay]
        let incoming: [MKOverlay]
        let currentRender: ReplayRoutePresentation.RenderState
        let incomingRender: ReplayRoutePresentation.RenderState?
        var ids: Set<ObjectIdentifier> { Set((current + incoming).map(ObjectIdentifier.init)) }
        var confirmed: Set<ObjectIdentifier> { currentRender.confirmed.union(incomingRender?.confirmed ?? []) }
        var rendering: Set<ObjectIdentifier> { currentRender.rendering.union(incomingRender?.rendering ?? []) }
    }

    @MainActor private final class Variant {
        let presentation: ReplayRoutePresentation
        var geometry: ReplayDayGeometry?
        var historyHidden: [ClosedRange<Int>] = []

        init(_ presentation: ReplayRoutePresentation, geometry: ReplayDayGeometry? = nil) {
            self.presentation = presentation; self.geometry = geometry
        }

        func position(_ source: Double) -> Double { geometry?.position(for: source) ?? source }

        func updatePosition(_ source: Double, now: TimeInterval = CACurrentMediaTime()) -> ReplayRoutePresentation.OverlayChange {
            presentation.updatePosition(position(source), markerPresent: geometry?.contains(source: source) ?? true,
                beforeStart: geometry?.sourceIndices.first.map { source < Double($0) } ?? false, now: now)
        }
    }

    let fine: ReplayRoutePresentation
    private let original: Variant
    private var current: Variant
    private var incoming: Variant?
    private var fineDays: [Date: [ClosedRange<Int>]] = [:]
    private var concealedDays: Set<Date> = []
    private var historyInterval: DateInterval?
    private var historySource: ObjectIdentifier?
    private var historyDates: [Date] = []
    private var historyBounds: Range<Int>?
    private var unmarked = false
    private var flights: [DawarichFlight] = []
    private var flightSpan: ClosedRange<Date>?
    private var flightLines: [Int64: (flight: DawarichFlight, lines: [MKPolyline])] = [:]
    private var flightIDs = Set<ObjectIdentifier>()
    private(set) var flightOverlays: [MKOverlay] = []

    init(_ fine: ReplayRoutePresentation) {
        self.fine = fine
        original = Variant(fine)
        current = original
    }

    var presentation: ReplayRoutePresentation { current.presentation }
    var isSimplified: Bool { current.geometry != nil }
    var isSwitching: Bool { incoming != nil }
    var wantsSimplified: Bool { (incoming ?? current).geometry != nil }
    var overlays: [MKOverlay] {
        current.presentation.overlays + (incoming?.presentation.overlays ?? []) + fine.highlightOverlays + flightOverlays
    }
    var nextCoverageDeadline: TimeInterval? {
        [current.presentation.nextCoverageDeadline, incoming?.presentation.nextCoverageDeadline,
         fine.nextCoverageDeadline].compactMap { $0 }.min()
    }

    func position(_ source: Double) -> Double { current.position(source) }
    func range(_ source: ClosedRange<Int>) -> ClosedRange<Int> { current.geometry?.range(for: source) ?? source }
    func contains(source: Double) -> Bool { (incoming ?? current).geometry?.contains(source: source) ?? true }
    func needsMarkerGeometry(source: Double) -> Bool {
        guard let geometry = (incoming ?? current).geometry else { return false }
        return geometry.canContain(source: source) && !geometry.contains(source: source)
    }

    private var snapshot: NativeSnapshot {
        NativeSnapshot(current: current.presentation.overlays, incoming: incoming?.presentation.overlays ?? [],
            currentRender: current.presentation.renderState, incomingRender: incoming?.presentation.renderState)
    }

    // A shelf change masks display geometry only. Source indices, recorded fixes and marker
    // positions remain stable; repeated pose frames do not scan history or rebuild polylines.
    func setHistoryInterval(_ interval: DateInterval?, dates: [Date], source: ObjectIdentifier,
                            now: TimeInterval = CACurrentMediaTime()) -> ReplayRoutePresentation.OverlayChange {
        guard interval != historyInterval || source != historySource else { return .init() }
        historyInterval = interval
        historySource = source
        historyDates = dates
        historyBounds = interval.map { interval in
            let first = HistoryLandmarks.lowerBound(dates.count) { dates[$0] >= interval.start }
            let end = HistoryLandmarks.lowerBound(dates.count) { dates[$0] >= interval.end }
            return first..<end
        }
        let before = snapshot
        var change = ReplayRoutePresentation.OverlayChange()
        for variant in [current, incoming].compactMap({ $0 }) {
            variant.historyHidden = hiddenOutsideHistory(variant)
            change.append(applyMasks(to: variant, now: now))
        }
        change = sharing(change, before: before)
        change.append(reconcileFlights())
        return change
    }

    // Flights are timed, not indexed: an arc shows while its window meets the loaded route's span and the shelf's
    // interval. Replay playback still follows the recorded fixes; an arc is only drawn.
    func setFlights(_ flights: [DawarichFlight], span: ClosedRange<Date>?) -> ReplayRoutePresentation.OverlayChange {
        guard flights != self.flights || span != flightSpan else { return .init() }
        self.flights = flights
        flightSpan = span
        return reconcileFlights()
    }

    private func reconcileFlights() -> ReplayRoutePresentation.OverlayChange {
        let shown = flights.filter { flight in
            guard let window = flight.window, let span = flightSpan,
                  window.start <= span.upperBound, window.end >= span.lowerBound else { return false }
            return historyInterval.map { window.start < $0.end && window.end > $0.start } ?? true
        }
        var lines: [Int64: (flight: DawarichFlight, lines: [MKPolyline])] = [:]
        for flight in shown {
            lines[flight.id] = flightLines[flight.id].flatMap { $0.flight == flight ? $0 : nil } ?? (flight, Self.arcs(flight))
        }
        let overlays: [MKOverlay] = shown.flatMap { lines[$0.id]?.lines ?? [] }
        let next = Set(overlays.map(ObjectIdentifier.init))
        var change = ReplayRoutePresentation.OverlayChange()
        change.removed = flightOverlays.filter { !next.contains(ObjectIdentifier($0)) }
        change.addedFlights = overlays.filter { !flightIDs.contains(ObjectIdentifier($0)) }
        flightLines = lines
        flightOverlays = overlays
        flightIDs = next
        return change
    }

    // Dawarich draws a flight between airports as a great circle; a recorded track keeps its points.
    static func arcs(_ flight: DawarichFlight) -> [MKPolyline] {
        flight.lines.map { line in
            var coordinates = line.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            return coordinates.count == 2 ? MKGeodesicPolyline(coordinates: &coordinates, count: 2)
                : MKPolyline(coordinates: coordinates, count: coordinates.count)
        }
    }

    func isFlight(_ overlay: MKOverlay) -> Bool { flightIDs.contains(ObjectIdentifier(overlay)) }

    func visibleHighlight(_ range: ClosedRange<Int>) -> ClosedRange<Int>? {
        guard let bounds = historyBounds else { return range }
        let first = max(range.lowerBound, bounds.lowerBound)
        let last = min(range.upperBound, bounds.upperBound - 1)
        return first <= last ? first...last : nil
    }

    private func hiddenOutsideHistory(_ variant: Variant) -> [ClosedRange<Int>] {
        guard let interval = historyInterval else { return [] }
        let count = variant.presentation.fullRoute.pointCount
        guard count > 0 else { return [] }
        let allowed: [ClosedRange<Int>]
        if let geometry = variant.geometry {
            allowed = geometry.days.filter { $0.key >= interval.start && $0.key < interval.end }
                .values.flatMap { $0 }.compactMap { span in
                    var first = span.lowerBound
                    // A day's raw geometry can include the preceding fix to join consecutive days.
                    // Keep that join only when the preceding fix is inside the same shelf.
                    let offset = HistoryLandmarks.lowerBound(geometry.renderedIndices.count) { geometry.renderedIndices[$0] >= first }
                    if offset < geometry.renderedIndices.count, geometry.renderedIndices[offset] == first {
                        let source = geometry.sourceIndices[offset]
                        if historyDates.indices.contains(source), historyDates[source] < interval.start { first += 1 }
                    }
                    return first <= span.upperBound ? first...span.upperBound : nil
                }.sorted { $0.lowerBound < $1.lowerBound }
        } else if let bounds = historyBounds, !bounds.isEmpty {
            allowed = [bounds.lowerBound...(bounds.upperBound - 1)]
        } else { allowed = [] }
        // Day geometry is chronological. Its existing breaks already separate disconnected
        // runs, so the temporal mask needs only two boundaries even for a year-long shelf.
        guard let first = allowed.first?.lowerBound, let last = allowed.last?.upperBound else {
            return [-1...count]
        }
        return [-1...first, last...count]
    }

    private func applyMasks(to variant: Variant, now: TimeInterval) -> ReplayRoutePresentation.OverlayChange {
        let days = variant.geometry?.days ?? fineDays
        return variant.presentation.conceal(variant.historyHidden + concealedDays.flatMap { days[$0] ?? [] }, now: now)
    }

    func setArrivalDays(_ days: [Date: [ClosedRange<Int>]], concealed: Set<Date>,
                        now: TimeInterval = CACurrentMediaTime()) -> ReplayRoutePresentation.OverlayChange {
        let before = snapshot
        fineDays = days
        concealedDays = concealed
        var change = ReplayRoutePresentation.OverlayChange()
        for variant in [current, incoming].compactMap({ $0 }) {
            change.append(applyMasks(to: variant, now: now))
        }
        return sharing(change, before: before)
    }

    func setUnmarked(_ value: Bool) -> ReplayRoutePresentation.OverlayChange {
        let before = snapshot
        unmarked = value
        var change = ReplayRoutePresentation.OverlayChange()
        for variant in [current, incoming].compactMap({ $0 }) {
            change.append(variant.presentation.setUnmarked(value || variant.geometry?.sourceIndices.isEmpty == true))
        }
        return sharing(change, before: before)
    }

    // Reused overlays can belong to both variants until the handoff. A section crossing
    // or arrival mask in one variant must not remove a line still owned by the other.
    // Array snapshots are CoW; sets are built only when there is an actual overlay change.
    private func sharing(_ value: ReplayRoutePresentation.OverlayChange, before: NativeSnapshot)
        -> ReplayRoutePresentation.OverlayChange {
        guard !value.isEmpty else { return value }
        let old = before.ids
        let confirmed = before.confirmed, rendering = before.rendering
        for variant in [current, incoming].compactMap({ $0 }) {
            variant.presentation.inheritRenderState(confirmed: confirmed, rendering: rendering)
        }
        let next = Set((current.presentation.overlays + (incoming?.presentation.overlays ?? [])).map(ObjectIdentifier.init))
        var change = value, seen = Set<ObjectIdentifier>()
        change.added = value.added.filter { !old.contains(ObjectIdentifier($0)) && seen.insert(ObjectIdentifier($0)).inserted }
        change.addedDots = value.addedDots.filter { !old.contains(ObjectIdentifier($0)) && seen.insert(ObjectIdentifier($0)).inserted }
        seen.removeAll(keepingCapacity: true)
        change.removed = value.removed.filter { !next.contains(ObjectIdentifier($0)) && seen.insert(ObjectIdentifier($0)).inserted }
        change.removedDots = value.removedDots.filter { !next.contains(ObjectIdentifier($0)) && seen.insert(ObjectIdentifier($0)).inserted }
        return change
    }

    func arrival(on day: Date, position: Double, hiding sourceRange: ClosedRange<Int>? = nil)
        -> (route: ReplayRoutePresentation, ranges: [ClosedRange<Int>], position: Double)? {
        if let historyInterval, day < historyInterval.start || day >= historyInterval.end { return nil }
        for variant in [incoming, current].compactMap({ $0 }) {
            if let ranges = (variant.geometry?.days ?? fineDays)[day], !ranges.isEmpty {
                let hidden = sourceRange.map { variant.geometry?.range(for: $0) ?? $0 }
                let excluded = variant.historyHidden + (hidden.map { [$0] } ?? [])
                let visible = ranges.flatMap { ReplayRoutePresentation.visibleRanges($0, excluding: excluded) }
                return (variant.presentation, visible, variant.position(position))
            }
        }
        return nil
    }

    var arrivalsRendered: Bool { incoming == nil && current.presentation.readyForHandoff }

    func updatePosition(_ source: Double, now: TimeInterval = CACurrentMediaTime()) -> ReplayRoutePresentation.OverlayChange {
        if current === original, incoming == nil { return fine.updatePosition(source, now: now) }
        let before = snapshot
        var change = ReplayRoutePresentation.OverlayChange()
        if current === original || incoming === original { change = fine.updatePosition(source, now: now) }
        for variant in [current, incoming].compactMap({ $0 }) where variant !== original {
            change.append(variant.updatePosition(source, now: now))
        }
        change.ceiling = fine.highlightOverlays.first
        return sharing(change, before: before)
    }

    // Keep the outgoing days while replacements build, rebasing the marker by record ID. Presenting all
    // fine layers during a coarse reload would project months of raw points on each frame.
    func reload(coordinates: [CLLocationCoordinate2D], ids: [Int64], position: Double,
                breaks: IndexSet = []) -> ReplayRoutePresentation.OverlayChange {
        historySource = nil
        if fine.containsBreaks(breaks, for: ids), let rebased = current.geometry?.rebased(to: ids) {
            let kept = Set(current.presentation.overlays.map(ObjectIdentifier.init))
            var change = ReplayRoutePresentation.OverlayChange(removed:
                incoming?.presentation.overlays.filter { !kept.contains(ObjectIdentifier($0)) } ?? [])
            incoming = nil
            _ = fine.update(coordinates: coordinates, pointIDs: ids, position: position, breaks: breaks)
            current.geometry = rebased
            change.append(current.updatePosition(position))
            change.ceiling = fine.highlightOverlays.first
            return change
        }
        let fineShown = current === original || incoming === original
        var change = fine.update(coordinates: coordinates, pointIDs: ids, position: position, breaks: breaks)
        if !fineShown { change = fine.prepareForDisplay(ceiling: fine.highlightOverlays.first) }
        for variant in [current, incoming].compactMap({ $0 }) where variant !== original {
            change.removed += variant.presentation.overlays
        }
        current = original; incoming = nil
        return change
    }

    func stage(_ geometry: ReplayDayGeometry?, position: Double,
               now: TimeInterval = CACurrentMediaTime()) -> ReplayRoutePresentation.OverlayChange {
        var change = ReplayRoutePresentation.OverlayChange()
        let before = snapshot
        let currentIDs = Set(before.current.map(ObjectIdentifier.init))
        change.removed = before.incoming.filter { !currentIDs.contains(ObjectIdentifier($0)) }
        incoming = nil
        guard geometry != nil || current !== original else { return change }
        let next = geometry.map {
            Variant(ReplayRoutePresentation(dayGeometry: $0, position: position, now: now), geometry: $0)
        } ?? original
        next.historyHidden = hiddenOutsideHistory(next)
        _ = applyMasks(to: next, now: now)
        _ = next.presentation.setUnmarked(unmarked || next.geometry?.sourceIndices.isEmpty == true)
        _ = next.updatePosition(position, now: now)
        let nextIDs = Set(next.presentation.overlays.map(ObjectIdentifier.init))
        change.removed = before.incoming.filter { !currentIDs.contains(ObjectIdentifier($0)) && !nextIDs.contains(ObjectIdentifier($0)) }
        incoming = next
        change.append(next.presentation.prepareForDisplay(ceiling: fine.highlightOverlays.first,
            installed: before.ids, confirmed: before.confirmed, rendering: before.rendering, now: now))
        return change
    }

    func finishHandoff() -> ReplayRoutePresentation.OverlayChange {
        guard let incoming, incoming.presentation.readyForHandoff else { return .init() }
        let kept = Set(incoming.presentation.overlays.map(ObjectIdentifier.init))
        let change = ReplayRoutePresentation.OverlayChange(
            removed: current.presentation.overlays.filter { !kept.contains(ObjectIdentifier($0)) })
        current = incoming; self.incoming = nil
        return change
    }

    func renderingBegan() {
        fine.renderingBegan()
        for variant in [current, incoming].compactMap({ $0 }) where variant !== original { variant.presentation.renderingBegan() }
    }

    func renderingFinished(fullyRendered: Bool) {
        fine.renderingFinished(fullyRendered: fullyRendered)
        for variant in [current, incoming].compactMap({ $0 }) where variant !== original {
            variant.presentation.renderingFinished(fullyRendered: fullyRendered)
        }
    }

    func expireCoverage() {
        fine.expireCoverage()
        current.presentation.expireCoverage()
        incoming?.presentation.expireCoverage()
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayPathRenderer? {
        if isFlight(overlay), let line = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.lineWidth = ReplayRouteStyle.pastWidth
            renderer.strokeColor = .systemBlue
            renderer.lineDashPattern = ReplayRouteStyle.flightDash
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }
        if current === original, incoming == nil { return fine.contains(overlay) ? fine.renderer(for: overlay) : nil }
        if fine.highlightOverlays.contains(where: { $0 === overlay }) { return fine.renderer(for: overlay) }
        for variant in [current, incoming].compactMap({ $0 }) where variant.presentation.contains(overlay) {
            return variant.presentation.renderer(for: overlay)
        }
        return nil
    }
}

// A flat Mercator map projects through one homography, including camera pitch. Validate the
// fit independently and at each covered section; globe/terrain or horizon cases use MapKit.
@MainActor
struct ReplayScreenProjection {
    let samples: [CGPoint]
    private let origin: MKMapPoint
    private let unit: Double
    private let matrix: [Double]?
    private let map: MKMapView
    private let container: UIView

    init(map: MKMapView, container: UIView) {
        self.map = map
        self.container = container
        origin = MKMapPoint(map.camera.centerCoordinate)
        unit = max(1, map.visibleMapRect.width)
        var source: [CGPoint] = [], target: [CGPoint] = []
        for (x, y) in [(0.2, 0.25), (0.8, 0.25), (0.8, 0.75), (0.2, 0.75)] {
            let screen = CGPoint(x: map.bounds.minX + map.bounds.width * x, y: map.bounds.minY + map.bounds.height * y)
            let point = MKMapPoint(map.convert(screen, toCoordinateFrom: map))
            source.append(Self.normalized(point, origin: origin, unit: unit))
            let converted = map.convert(Self.wrapped(point).coordinate, toPointTo: container)
            target.append(CGPoint(x: converted.x - container.bounds.minX, y: converted.y - container.bounds.minY))
        }
        let candidate = map.camera.centerCoordinateDistance < 2_000_000 ? Self.fit(source, target) : nil
        var valid = candidate != nil
        if let candidate {
            for (x, y) in [(0.05, 0.05), (0.95, 0.05), (0.5, 0.5), (0.05, 0.95), (0.95, 0.95)] {
                let screen = CGPoint(x: map.bounds.minX + map.bounds.width * x, y: map.bounds.minY + map.bounds.height * y)
                let point = MKMapPoint(map.convert(screen, toCoordinateFrom: map))
                let expected = map.convert(Self.wrapped(point).coordinate, toPointTo: container)
                let actual = Self.project(Self.normalized(point, origin: origin, unit: unit), matrix: candidate)
                if !Self.close(actual, CGPoint(x: expected.x - container.bounds.minX, y: expected.y - container.bounds.minY)) { valid = false; break }
            }
        }
        matrix = valid ? candidate : nil
        samples = target + source + [CGPoint(x: origin.x, y: origin.y), CGPoint(x: unit, y: valid ? 1 : 0)]
    }

    private static func wrapped(_ point: MKMapPoint) -> MKMapPoint {
        let world = MKMapRect.world.width
        var x = point.x.truncatingRemainder(dividingBy: world)
        if x < 0 { x += world }
        return MKMapPoint(x: x, y: point.y)
    }

    private static func normalized(_ point: MKMapPoint, origin: MKMapPoint, unit: Double) -> CGPoint {
        let world = MKMapRect.world.width
        var dx = point.x - origin.x
        dx -= (dx / world).rounded() * world
        return CGPoint(x: dx / unit, y: (point.y - origin.y) / unit)
    }

    private static func close(_ a: CGPoint?, _ b: CGPoint) -> Bool {
        guard let a, a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return false }
        return hypot(a.x - b.x, a.y - b.y) <= 0.2
    }

    func direct(_ point: MKMapPoint) -> CGPoint {
        let value = map.convert(Self.wrapped(point).coordinate, toPointTo: container)
        return CGPoint(x: value.x - container.bounds.minX, y: value.y - container.bounds.minY)
    }

    func point(_ point: MKMapPoint, fast: Bool = true) -> CGPoint {
        if fast, let matrix, let value = Self.project(Self.normalized(point, origin: origin, unit: unit), matrix: matrix) { return value }
        return direct(point)
    }

    func canProject(_ route: MKPolyline, start: Int, end: Int) -> Bool {
        guard matrix != nil else { return false }
        for part in 0...4 {
            let point = route.points()[start + (end - start) * part / 4]
            if !Self.close(self.point(point), direct(point)) { return false }
        }
        return true
    }

    func isVisible(_ bounds: CGRect) -> Bool {
        let rect = map.visibleMapRect
        guard rect.width < MKMapRect.world.width / 2 else { return true }
        let world = MKMapRect.world.width
        let shift = ((Double(bounds.midX) - rect.midX) / world).rounded() * world
        let shifted = bounds.offsetBy(dx: -shift, dy: 0)
        let visible = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        return visible.insetBy(dx: -unit * 0.05, dy: -unit * 0.05).intersects(shifted.insetBy(dx: -1, dy: -1))
    }

    private static func project(_ p: CGPoint, matrix m: [Double]) -> CGPoint? {
        let x = Double(p.x), y = Double(p.y), w = m[6] * x + m[7] * y + 1
        guard w.isFinite, w > 0.000001 else { return nil }
        return CGPoint(x: (m[0] * x + m[1] * y + m[2]) / w, y: (m[3] * x + m[4] * y + m[5]) / w)
    }

    private static func fit(_ source: [CGPoint], _ target: [CGPoint]) -> [Double]? {
        var rows: [[Double]] = []
        for (p, q) in zip(source, target) {
            let x = Double(p.x), y = Double(p.y), u = Double(q.x), v = Double(q.y)
            rows.append([x, y, 1, 0, 0, 0, -u * x, -u * y, u])
            rows.append([0, 0, 0, x, y, 1, -v * x, -v * y, v])
        }
        for column in 0..<8 {
            guard let pivot = (column..<8).max(by: { abs(rows[$0][column]) < abs(rows[$1][column]) }),
                  abs(rows[pivot][column]) > 1e-12 else { return nil }
            rows.swapAt(column, pivot)
            let divisor = rows[column][column]
            for j in column...8 { rows[column][j] /= divisor }
            for i in 0..<8 where i != column {
                let amount = rows[i][column]
                for j in column...8 { rows[i][j] -= amount * rows[column][j] }
            }
        }
        let result = rows.map { $0[8] }
        return result.allSatisfy(\.isFinite) ? result : nil
    }
}

@MainActor
final class ReplayTrailLayer: CAShapeLayer {
    private(set) var coordinate: CLLocationCoordinate2D?
    private(set) var showsFuture = false
    private(set) var coveredSections = 0
    private(set) var projectedVertices = 0
    private var tint: UIColor?
    private struct Projection: Equatable {
        let route: ObjectIdentifier
        let position: Double
        let coverage: [ReplayRoutePresentation.Coverage]
        let hiding: ClosedRange<Int>?
        let coordinate: ReplayCoordinate
        let samples: [CGPoint]
        let center: CGPoint
        let bounds: CGRect
        let scale: CGFloat
        let appearance: UIUserInterfaceStyle
    }
    private var projection: Projection?

    override init() {
        super.init()
        fillColor = nil
        lineWidth = ReplayRouteStyle.pastWidth
        lineCap = .butt
        lineJoin = .round
        actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(),
                   "strokeColor": NSNull(), "contentsScale": NSNull(), "strokeEnd": NSNull()]
    }

    convenience init(future: Bool) {
        self.init()
        guard future else { return }
        showsFuture = true
        lineWidth = ReplayRouteStyle.futureWidth
        lineCap = .round
        lineDashPattern = [1, 5]
    }

    convenience init(highlight: Bool) {
        self.init()
        guard highlight else { return }
        tint = .systemRed
        lineWidth = ReplayRouteStyle.highlightWidth
        lineCap = .round
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    func hide() {
        coveredSections = 0
        projection = nil
        coordinate = nil
        path = nil
        removeFromSuperlayer()
    }

    static let revealDuration: TimeInterval = 1.2

    // An opened trip draws itself from its start to its end once the camera arrives.
    func conceal() {
        removeAnimation(forKey: "reveal")
        strokeEnd = 0
    }

    func reveal(animated: Bool) {
        removeAnimation(forKey: "reveal")
        strokeEnd = 1
        guard animated else { return }
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = Self.revealDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        add(animation, forKey: "reveal")
    }

    // `hiding` leaves out the segments between those fixes, which an opened trip's red overlays draw instead:
    // every layer sits above every overlay.
    func update(route: MKPolyline, position: Double, coordinate: CLLocationCoordinate2D,
                coverage: [ReplayRoutePresentation.Coverage], hiding: ClosedRange<Int>? = nil,
                projection screen: ReplayScreenProjection, on map: MKMapView, below marker: MKAnnotationView) {
        guard position.isFinite, route.pointCount > 0, CLLocationCoordinate2DIsValid(coordinate),
              let container = marker.superview else { hide(); return }
        let value = min(Double(route.pointCount - 1), max(0, position)), fix = Int(value)
        let endpoint = screen.direct(MKMapPoint(coordinate))
        let next = Projection(route: ObjectIdentifier(route), position: value, coverage: coverage, hiding: hiding,
            coordinate: ReplayCoordinate(coordinate), samples: screen.samples, center: endpoint,
            bounds: container.bounds, scale: map.traitCollection.displayScale,
            appearance: map.traitCollection.userInterfaceStyle)
        guard projection != next || superlayer !== container.layer else { return }
        let path = CGMutablePath()
        coveredSections = 0
        for span in coverage {
            guard span.start >= 0, span.end < route.pointCount, span.end >= span.start else { continue }
            guard screen.isVisible(span.bounds) else { continue }
            coveredSections += 1
            let start = span.marker && showsFuture ? fix + 1 : span.start
            let end = span.marker && !showsFuture ? fix : span.end
            guard end >= start else { continue }
            projectedVertices += end - start + 1
            let fast = screen.canProject(route, start: start, end: end)
            var began = false
            // A point joins the path unless the segment leading to it, between fixes `from` and `to`, is hidden.
            func add(_ point: CGPoint, from: Int, to: Int) -> Bool {
                guard point.x.isFinite, point.y.isFinite else { return false }
                if !began || hiding.map({ min(from, to) >= $0.lowerBound && max(from, to) <= $0.upperBound }) == true {
                    path.move(to: point); began = true
                } else { path.addLine(to: point) }
                return true
            }
            if !showsFuture, span.prefix, start > 0,
               let tail = ReplayRoutePresentation.sharedTail(previous: route.points()[start - 1], current: route.points()[start]) {
                guard add(screen.point(tail, fast: fast), from: start - 1, to: start) else { hide(); return }
            }
            if showsFuture {
                for index in stride(from: end, through: start, by: -1) {
                    guard add(screen.point(route.points()[index], fast: fast), from: index + 1, to: index) else { hide(); return }
                }
            } else {
                for index in start...end {
                    guard add(screen.point(route.points()[index], fast: fast), from: index - 1, to: index) else { hide(); return }
                }
            }
            if span.marker {
                guard add(endpoint, from: fix, to: fix + 1) else { hide(); return }
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if superlayer !== container.layer { container.layer.insertSublayer(self, below: marker.layer) }
        frame = container.bounds
        contentsScale = map.traitCollection.displayScale
        strokeColor = (tint ?? (showsFuture ? ReplayRouteStyle.futureColor : UIColor.systemBlue))
            .resolvedColor(with: map.traitCollection).cgColor
        self.path = path
        self.coordinate = coordinate
        CATransaction.commit()
        projection = next
    }
}

@MainActor
final class ReplayAccuracyLayer: CAShapeLayer {
    private struct Projection: Equatable {
        let coordinate: ReplayCoordinate
        let accuracy: Double
        let center: CGPoint
        let east: CGPoint
        let north: CGPoint
        let bounds: CGRect
        let appearance: UIUserInterfaceStyle
    }
    private var projection: Projection?

    override init() {
        super.init()
        lineWidth = 1
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    func hide() {
        projection = nil
        removeFromSuperlayer()
    }

    func update(coordinate: CLLocationCoordinate2D, accuracy: CLLocationAccuracy?,
                on map: MKMapView, below marker: MKAnnotationView) {
        guard let accuracy, accuracy.isFinite, accuracy > 0,
              CLLocationCoordinate2DIsValid(coordinate), let container = marker.superview else {
            hide()
            return
        }
        let world = MKMapRect.world
        let origin = MKMapPoint(coordinate)
        let radius = min(world.width, accuracy * MKMapPointsPerMeterAtLatitude(coordinate.latitude))
        func point(_ angle: Double) -> CGPoint {
            var x = (origin.x + cos(angle) * radius).truncatingRemainder(dividingBy: world.width)
            if x < 0 { x += world.width }
            let y = min(world.maxY, max(0, origin.y + sin(angle) * radius))
            let point = map.convert(MKMapPoint(x: x, y: y).coordinate, toPointTo: container)
            return CGPoint(x: point.x - container.bounds.minX, y: point.y - container.bounds.minY)
        }
        let center = map.convert(coordinate, toPointTo: container)
        let next = Projection(coordinate: ReplayCoordinate(coordinate), accuracy: accuracy,
            center: center, east: point(0), north: point(.pi / 2), bounds: container.bounds,
            appearance: map.traitCollection.userInterfaceStyle)
        guard next.center.x.isFinite, next.center.y.isFinite, next.east.x.isFinite,
              next.east.y.isFinite, next.north.x.isFinite, next.north.y.isFinite else {
            hide()
            return
        }
        guard projection != next || superlayer !== container.layer else { return }
        let path = CGMutablePath()
        for index in 0..<64 {
            let position = point(Double(index) / 64 * .pi * 2)
            guard position.x.isFinite, position.y.isFinite else { hide(); return }
            if index == 0 { path.move(to: position) }
            else { path.addLine(to: position) }
        }
        path.closeSubpath()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if superlayer !== container.layer { container.layer.insertSublayer(self, below: marker.layer) }
        frame = container.bounds
        self.path = path
        let blue = UIColor.systemBlue.resolvedColor(with: map.traitCollection)
        fillColor = blue.withAlphaComponent(0.12).cgColor
        strokeColor = blue.withAlphaComponent(0.25).cgColor
        CATransaction.commit()
        projection = next
    }
}

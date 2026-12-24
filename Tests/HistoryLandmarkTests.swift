import XCTest
import MapKit
@testable import WhereWolf

final class HistoryLandmarkTests: XCTestCase {
    func testStopNamesStayReadableOverTheirOwnTint() {
        func components(_ color: UIColor) -> [CGFloat] {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            return [red, green, blue]
        }
        func luminance(_ parts: [CGFloat]) -> CGFloat {
            let linear = parts.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        // The dark panel at its lightest over a map, washed with the capsule's 22% of the place's color.
        let panel: [CGFloat] = [0.36, 0.42, 0.50]
        let dark = UITraitCollection(userInterfaceStyle: .dark), light = UITraitCollection(userInterfaceStyle: .light)
        for name in ["blue", "green", "orange", "red", "purple", "pink", "teal", "gray"] {
            let tint = UIColor(WifiPlace.tint(for: name)), ink = WifiPlace.ink(for: name)
            let fill = zip(panel, components(tint.resolvedColor(with: dark))).map { $0 * 0.78 + $1 * 0.22 }
            let contrast = (luminance(components(ink.resolvedColor(with: dark))) + 0.05) / (luminance(fill) + 0.05)
            XCTAssertGreaterThan(contrast, 3, name)
            XCTAssertEqual(ink.resolvedColor(with: light), tint.resolvedColor(with: light), name)
        }
    }

    func testBlendWeightUsesTheApprovedLogSmoothstepCurve() {
        for (seconds, expected) in [(0.0, 0.0), (300, 0), (900, 0.09830489329104258),
                                    (3_600, 0.40865833517072364), (21_600, 0.8495588384125756),
                                    (86_400, 1), (604_800, 1)] {
            XCTAssertEqual(HistoryRulerAxis.weight(secondsPerBar: seconds), expected, accuracy: 1e-12)
        }
        XCTAssertEqual(HistoryRulerAxis.weight(secondsPerBar: .nan), 0)
        XCTAssertEqual(HistoryRulerAxis.weight(secondsPerBar: .infinity), 1)
        XCTAssertLessThan(HistoryRulerAxis.weight(secondsPerBar: 300.001), 1e-10)
        XCTAssertLessThan(1 - HistoryRulerAxis.weight(secondsPerBar: 86_399.99), 1e-10)
    }

    func testZoomingOutNeverWidensALongStay() {
        // Invented weeks: a fix a second on two drives a day, one every quarter, half or whole hour parked, five days at home.
        for parked in [900.0, 1_800, 3_600] {
            var times: [Date] = [], time = 0.0, home = 0..<0
            func add(_ duration: Double, every interval: Double) {
                for _ in 0..<Int(duration / interval) { times.append(Date(timeIntervalSince1970: time)); time += interval }
            }
            for day in 0..<14 {
                if day == 7 { let start = times.count; add(5 * 86_400, every: parked); home = start..<(times.count - 1) }
                for _ in 0..<2 { add(39_600, every: parked); add(1_800, every: 1) }
            }
            let axis = HistoryRulerAxis(timestamps: times)
            let detents = HistoryRulerCoarseDrag.Detents(tickCount: times.count, rulerWidth: 350)
            var narrowest = CGFloat.infinity, growth: CGFloat = 1
            for step in stride(from: 0.0, through: log(detents.steps[0]), by: 0.02).map(exp) {
                let mapping = axis.mapping(pointsPerBar: step, pointCount: times.count)
                let scale = HistoryRulerCoarseDrag.scale(step: step, coarsest: detents.steps[0])
                let width = CGFloat((mapping.coordinate(at: Double(home.upperBound)) - mapping.coordinate(at: Double(home.lowerBound))) / step) * scale.spacing
                narrowest = min(narrowest, width)
                growth = max(growth, width / narrowest)
            }
            // The plain curve widens these stays by half or more; interpolating the schedule leaves about a point.
            XCTAssertLessThan(growth, 1.02, "\(parked) s parked")
            XCTAssertEqual(axis.weight(secondsPerBar: 300), 0)
            XCTAssertEqual(axis.weight(secondsPerBar: 86_400), 1)
            XCTAssertEqual(axis.weight(secondsPerBar: 604_800), 1)
            XCTAssertEqual(axis.weight(secondsPerBar: .nan), 0)
        }
    }

    func testTimeScheduleRisesFromPointsToTimeAndStaysPlainWithoutLongStays() {
        XCTAssertNil(HistoryRulerAxis.schedule(stayWidths: [1, 1, 1]))
        XCTAssertNil(HistoryRulerAxis.schedule(stayWidths: [1, 1.1, 1.2]), "A little growth fits the plain curve")
        for last in [30.0, 200, 5_000] {
            let widths = (0...10).map { pow(last, Double($0) / 10) }
            guard let schedule = HistoryRulerAxis.schedule(stayWidths: widths) else { return XCTFail("Needs its own curve") }
            XCTAssertEqual(schedule.first, 0)
            XCTAssertEqual(schedule.last, 1)
            XCTAssertTrue(zip(schedule, schedule.dropFirst()).allSatisfy { $0 <= $1 })
        }
    }

    func testBlendFineScalesKeepTheExactPointAxisIncludingLive() {
        let timestamps = [0.0, 1, 2, 3, 240].map { Date(timeIntervalSince1970: $0) }
        let axis = HistoryRulerAxis(timestamps: timestamps)
        for step in [1.0, 1.3, 2, 4, 5] {
            let mapping = axis.mapping(pointsPerBar: step, pointCount: timestamps.count)
            XCTAssertEqual(mapping.weight, 0)
            for index in stride(from: 0.0, through: 5, by: 0.125) {
                XCTAssertEqual(mapping.coordinate(at: index), index)
                XCTAssertEqual(mapping.index(at: index), index)
                XCTAssertEqual(mapping.reverseCoordinate(at: index), index)
            }
        }
    }

    func testBlendCumulativeWidthsAreMonotoneAndInvertEveryPointAndEndpoint() {
        let timestamps = [0.0, 5, 5, 10, 310, 610, 86_400, 86_405].map { Date(timeIntervalSince1970: $0) }
        let axis = HistoryRulerAxis(timestamps: timestamps)
        for weight in stride(from: 0.0, through: 1, by: 0.025) {
            let mapping = axis.mapping(weight: weight, pointCount: timestamps.count)
            XCTAssertEqual(mapping.coordinate(at: 0), 0)
            XCTAssertEqual(mapping.coordinate(at: 7), 7)
            XCTAssertEqual(mapping.coordinate(at: 8), 8, "Live keeps its own endpoint")
            var previous = -Double.infinity
            for index in stride(from: 0.0, through: 8, by: 0.25) {
                let coordinate = mapping.coordinate(at: index)
                XCTAssertGreaterThan(coordinate, previous)
                // Duplicate timestamps retain tiny positive width even at pure time.
                XCTAssertEqual(mapping.index(at: coordinate), index, accuracy: 0.000_1)
                previous = coordinate
            }
        }
    }

    func testBlendHalfWeightUsesSquareRootPacingAndInterpolatesCachedNeighbors() {
        let axis = HistoryRulerAxis(timestamps: [0.0, 1, 101, 105].map { Date(timeIntervalSince1970: $0) })
        let half = axis.mapping(weight: 0.5, pointCount: 4)
        XCTAssertEqual((half.coordinate(at: 2) - half.coordinate(at: 1)) / half.coordinate(at: 1), 10, accuracy: 1e-10)
        let lower = axis.mapping(weight: 0.3, pointCount: 4)
        let upper = axis.mapping(weight: 0.4, pointCount: 4)
        let middle = axis.mapping(weight: 0.35, pointCount: 4)
        for index in [0.0, 0.5, 1, 1.5, 2, 3, 4] {
            XCTAssertEqual(middle.coordinate(at: index), (lower.coordinate(at: index) + upper.coordinate(at: index)) / 2,
                           accuracy: 1e-10)
        }
    }

    func testBlendPendingAppendAndPrunedCachesStayMonotoneWithoutRebuilding() {
        let axis = HistoryRulerAxis(timestamps: [0.0, 1, 10, 1_000, 1_010].map { Date(timeIntervalSince1970: $0) })
        for count in [0, 1, 3, 5, 8] {
            let mapping = axis.mapping(weight: 0.85, pointCount: count)
            XCTAssertEqual(mapping.coordinate(at: Double(count)), Double(count))
            var previous = -Double.infinity
            for index in stride(from: 0.0, through: Double(count), by: 0.25) {
                let coordinate = mapping.coordinate(at: index)
                XCTAssertGreaterThan(coordinate, previous)
                XCTAssertEqual(mapping.index(at: coordinate), index, accuracy: 1e-8)
                previous = coordinate
            }
        }
    }

    func testBlendEveryPointStaysLiteralForSparseOrEqualTimestampHistory() {
        for offsets in [[0.0, 0, 0], [0, 86_400, 86_401]] {
            let axis = HistoryRulerAxis(timestamps: offsets.map { Date(timeIntervalSince1970: $0) })
            XCTAssertEqual(axis.mapping(pointsPerBar: 1, pointCount: 3).weight, 0)
            XCTAssertEqual(axis.mapping(pointsPerBar: 1.000_001, pointCount: 3).coordinate(at: 1), 1, accuracy: 1e-9)
        }
    }

    func testBlendPureTimeGivesSilencesAndEveryDayTheirTimeShare() throws {
        let points = [0.0, 60, 120, 172_800].enumerated().map {
            fix($0.offset, at: date("2026-06-01T04:00:00Z").addingTimeInterval($0.element), north: Double($0.offset) * 1_000)
        }
        let landmarks = makeLandmarks(points)
        let mapping = landmarks.rulerAxis.mapping(weight: 1, pointCount: points.count)
        let gap = try XCTUnwrap(landmarks.gaps.first)
        XCTAssertEqual(mapping.coordinate(at: Double(gap.index)) - mapping.coordinate(at: Double(gap.index - 1)),
                       gap.duration / 172_800 * 3, accuracy: 1e-10)
        let days = landmarks.days.map { mapping.coordinate(at: landmarks.markPosition($0, mapping: mapping)) }
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[1] - days[0], days[2] - days[1], accuracy: 1e-10)
        XCTAssertEqual(landmarks.markPosition(landmarks.days[1], mapping: nil), 3,
                       "Fine labels still belong to the first fix after the boundary")
    }

    func testFrameAvailabilityUsesLoadedCalendarDaysAndKeepsServerFramesHiddenOnPhone() {
        let start = date("2026-06-01T04:00:00Z")
        XCTAssertEqual(makeLandmarks([]).rulerFrames, [])
        XCTAssertEqual(makeLandmarks(route(count: 25, start: start, every: 3_600, metersPerPoint: 100)).rulerFrames, [.day, .all])
        XCTAssertEqual(makeLandmarks(route(count: 168, start: start, every: 3_600, metersPerPoint: 100)).rulerFrames,
                       [.day, .week, .all])
    }

    func testDayAndWeekFramesUseCalendarBoundsIncludingDSTAndMondayWeeks() throws {
        for (time, hours) in [("2026-03-08T12:00:00Z", 23.0), ("2026-11-01T12:00:00Z", 25.0)] {
            let interval = try XCTUnwrap(HistoryRulerFrame.day.interval(containing: date(time), calendar: calendar))
            XCTAssertEqual(interval.duration, hours * 3_600)
        }
        let week = try XCTUnwrap(HistoryRulerFrame.week.interval(containing: date("2026-06-04T18:00:00Z"), calendar: calendar))
        XCTAssertEqual(week.start, date("2026-06-01T04:00:00Z"))
        XCTAssertEqual(week.end, date("2026-06-08T04:00:00Z"))
        let leap = try XCTUnwrap(HistoryRulerFrame.year.interval(containing: date("2024-06-01T12:00:00Z"), calendar: calendar))
        XCTAssertEqual(calendar.dateComponents([.day], from: leap.start, to: leap.end).day, 366)
    }

    func testFrameFitUsesNinetyTwoPercentAndCentersTheBlendedStretch() throws {
        let points = route(count: 1_009, every: 600, metersPerPoint: 100)
        let landmarks = makeLandmarks(points)
        let day = try XCTUnwrap(landmarks.stretch(frame: .day, at: 500))
        let detents = HistoryRulerCoarseDrag.Detents(tickCount: points.count, rulerWidth: 350)
        for stretch in [day, HistoryRulerStretch(range: 50...800, title: "trip"),
                        HistoryRulerStretch(range: 10...20, title: "No data")] {
            let fit = HistoryRulerFraming.fit(stretch, axis: landmarks.rulerAxis, detents: detents, width: 350)
            let mapping = landmarks.rulerAxis.mapping(pointsPerBar: fit.step, pointCount: points.count)
            let a = mapping.coordinate(at: stretch.range.lowerBound), b = mapping.coordinate(at: stretch.range.upperBound)
            let scale = HistoryRulerCoarseDrag.scale(step: fit.step, coarsest: detents.steps[0])
            let size = (b - a) / fit.step * Double(scale.spacing)
            XCTAssertLessThanOrEqual(size, 350 * 0.92 + 1e-7)
            if fit.step > 1 { XCTAssertEqual(size, 350 * 0.92, accuracy: 1e-6) }
            XCTAssertEqual(mapping.coordinate(at: Double(points.count) - fit.position), (a + b) / 2, accuracy: 1e-8)
            XCTAssertEqual(fit.stretch.range, stretch.range)
        }
    }

    func testDayLabelAndGapHitsFitTheirExactStretchWithFortyFourPointTargets() throws {
        let points = route(count: 49, every: 3_600, metersPerPoint: 100)
        let landmarks = makeLandmarks(points)
        let day = try XCTUnwrap(landmarks.stretch(frame: .day, at: 30))
        XCTAssertEqual(day.range, 24...48)
        let dayHit = HistoryRulerHitTarget(frame: CGRect(x: 20, y: 0, width: 18, height: 16), stretch: day)
        let gap = HistoryRulerStretch(range: 2...3, title: "No data")
        let gapHit = HistoryRulerHitTarget(frame: CGRect(x: 120, y: 18, width: 4, height: 36), stretch: gap, priority: 3)
        let bounds = CGRect(x: 0, y: 0, width: 350, height: 56)
        for target in [dayHit, gapHit] {
            XCTAssertGreaterThanOrEqual(target.touchFrame(in: bounds).width, 44)
            XCTAssertGreaterThanOrEqual(target.touchFrame(in: bounds).height, 44)
            XCTAssertEqual(HistoryRulerHitTarget.pick(at: CGPoint(x: target.frame.midX, y: 40),
                in: [dayHit, gapHit], bounds: bounds)?.stretch, target.stretch)
        }
        XCTAssertTrue(day.accessibility.hasPrefix("Fit Day, "))
        XCTAssertEqual(gap.accessibility, "Fit No data")
        XCTAssertNil(HistoryRulerHitTarget.pick(at: CGPoint(x: 300, y: 30), in: [dayHit, gapHit], bounds: bounds))
    }

    func testSparseSilenceFramingSearchesTheBlendDialInsteadOfCollapsingToEveryPoint() {
        let axis = HistoryRulerAxis(timestamps: (0...1_000).map { index in
            Date(timeIntervalSince1970: Double(index) * 5 + (index >= 500 ? 172_800 : 0))
        })
        let detents = HistoryRulerCoarseDrag.Detents(tickCount: axis.count, rulerWidth: 350)
        let fit = HistoryRulerFraming.fit(.init(range: 499...500, title: "No data"), axis: axis,
                                         detents: detents, width: 350)
        XCTAssertGreaterThan(fit.step, 1)
        let mapping = axis.mapping(pointsPerBar: fit.step, pointCount: axis.count)
        let scale = HistoryRulerCoarseDrag.scale(step: fit.step, coarsest: detents.steps[0])
        XCTAssertGreaterThan((mapping.coordinate(at: 500) - mapping.coordinate(at: 499))
            / fit.step * Double(scale.spacing), 12)
        XCTAssertEqual(fit.stretch.range, 499...500)
    }

    func testBlendHeldStopSnapsUseScreenDistanceAndRebaseAfterEscape() throws {
        let (points, places) = twoStops()
        let landmarks = makeLandmarks(points, places: places)
        let mapping = landmarks.rulerAxis.mapping(weight: 0.7, pointCount: points.count)
        let boundary = try XCTUnwrap(landmarks.boundaries.first { $0.index == 5 })
        let reversed = Double(points.count - boundary.index)
        let position = mapping.reversePosition(at: mapping.reverseCoordinate(at: reversed) + 5 * 2 / 12)
        var snap = HistoryStopSnap()
        XCTAssertEqual(snap.move(position: position, translation: 0, finger: 100, pointsPerBar: 2, spacing: 12,
            pointCount: points.count, landmarks: landmarks, mapping: mapping), reversed)
        XCTAssertEqual(snap.boundary?.index, boundary.index)
        XCTAssertEqual(snap.move(position: reversed, translation: 20, finger: 111, pointsPerBar: 2, spacing: 12,
            pointCount: points.count, landmarks: landmarks, mapping: mapping), reversed)
        XCTAssertNil(snap.boundary)
    }

    func testTimeLevelsKeepNeighboringMarksAtLeastSixtyScreenPointsApart() {
        let points = route(count: 8_641, every: 10, metersPerPoint: 10)
        let landmarks = makeLandmarks(points)
        let range = 0.0...Double(points.count - 1)
        let scales: [(Double, Int)] = [(1, 0), (2, 1), (10, 2), (30, 3), (100, 4)]

        for (pointsPerBar, expectedLevel) in scales {
            let level = landmarks.timeLevel(in: range, pointsPerBar: pointsPerBar, spacing: 12)
            XCTAssertEqual(level, expectedLevel, "points per bar: \(pointsPerBar)")
            let marks = HistoryLandmarks.visibleMarks(landmarks.timeMarks[level], in: range)
            XCTAssertGreaterThan(marks.count, 1)
            for (previous, next) in zip(marks, marks.dropFirst()) {
                XCTAssertGreaterThanOrEqual(Double(next.index - previous.index) * 12 / pointsPerBar, 60)
            }
        }
        XCTAssertEqual(HistoryLandmarks.timeMinutes, [1, 5, 15, 60, 360])
    }

    func testTimeLevelUsesTheDensityInTheVisibleWindow() {
        var points = route(count: 361, every: 10, metersPerPoint: 10)
        let start = points[0].timestamp
        points += (1...60).map {
            fix(360 + $0, at: start.addingTimeInterval(3_600 + Double($0) * 60), north: 3_600 + Double($0) * 100)
        }
        let landmarks = makeLandmarks(points)

        XCTAssertEqual(landmarks.timeLevel(in: 0...350, pointsPerBar: 2, spacing: 12), 1)
        XCTAssertEqual(landmarks.timeLevel(in: 361...420, pointsPerBar: 2, spacing: 12), 2)
    }

    func testLocalMidnightsFollowSpringAndFallDayLengths() {
        let cases: [(String, [String], [TimeInterval])] = [
            ("2026-03-07T05:00:00Z", ["2026-03-07T05:00:00Z", "2026-03-08T05:00:00Z",
                                      "2026-03-09T04:00:00Z", "2026-03-10T04:00:00Z"],
             [86_400, 82_800, 86_400]),
            ("2026-10-31T04:00:00Z", ["2026-10-31T04:00:00Z", "2026-11-01T04:00:00Z",
                                      "2026-11-02T05:00:00Z", "2026-11-03T05:00:00Z"],
             [86_400, 90_000, 86_400])
        ]
        for (first, midnights, lengths) in cases {
            let start = date(first)
            let end = date(midnights.last!)
            let count = Int(end.timeIntervalSince(start) / 1_800) + 1
            let points = route(count: count, start: start, every: 1_800, metersPerPoint: 100)
            let landmarks = makeLandmarks(points)

            XCTAssertEqual(landmarks.days.map(\.time), midnights.map(date))
            XCTAssertEqual(zip(landmarks.days, landmarks.days.dropFirst()).map {
                $0.1.time.timeIntervalSince($0.0.time)
            }, lengths)
            for mark in landmarks.days {
                XCTAssertEqual(points[mark.index].timestamp, mark.time)
                XCTAssertEqual(calendar.component(.hour, from: mark.time), 0)
            }
        }
    }

    func testHourlyMarksSkipTheSpringHourAndRetainBothFallHours() {
        let spring = makeLandmarks(route(count: 24, start: date("2026-03-08T05:00:00Z"),
                                     every: 3_600, metersPerPoint: 100))
        let fall = makeLandmarks(route(count: 26, start: date("2026-11-01T04:00:00Z"),
                                   every: 3_600, metersPerPoint: 100))
        let springHours = spring.timeMarks[3]
        let fallHours = fall.timeMarks[3]

        XCTAssertEqual(springHours.count, 24)
        XCTAssertFalse(springHours.contains { calendar.component(.hour, from: $0.time) == 2 })
        let repeated = fallHours.filter { calendar.component(.hour, from: $0.time) == 1 }
        XCTAssertEqual(fallHours.count, 26)
        XCTAssertEqual(repeated.count, 2)
        XCTAssertEqual(repeated[1].time.timeIntervalSince(repeated[0].time), 3_600)
        XCTAssertNotEqual(repeated[0].index, repeated[1].index)
        for landmarks in [spring, fall] {
            XCTAssertEqual(landmarks.timeMarks[4].map { calendar.component(.hour, from: $0.time) }, [0, 6, 12, 18, 0])
        }
        XCTAssertEqual(spring.timeMarks[4][1].time.timeIntervalSince(spring.timeMarks[4][0].time), 5 * 3_600)
        XCTAssertEqual(fall.timeMarks[4][1].time.timeIntervalSince(fall.timeMarks[4][0].time), 7 * 3_600)
    }

    @MainActor func testMidnightMarkUsesTheFirstRecordedPointAfterTheBoundary() {
        let points = [fix(0, at: date("2026-06-02T03:55:00Z"), north: 0),
                      fix(1, at: date("2026-06-02T04:10:00Z"), north: 100),
                      fix(2, at: date("2026-06-02T04:40:00Z"), north: 200)]
        let landmarks = makeLandmarks(points)
        let marks = landmarks.days

        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks[0].index, 1)
        XCTAssertEqual(marks[0].time, date("2026-06-02T04:00:00Z"))
        XCTAssertEqual(landmarks.text(for: marks[0]), "Tue")
    }

    func testMinuteMarksMapToTheFirstFixAfterEachBoundary() {
        let timestamps = ["2026-06-01T12:00:45Z", "2026-06-01T12:01:05Z",
                          "2026-06-01T12:01:55Z", "2026-06-01T12:02:15Z"].map(date)
        let points = timestamps.enumerated().map {
            fix($0.offset, at: $0.element, north: Double($0.offset) * 100)
        }
        let marks = makeLandmarks(points).timeMarks[0]

        XCTAssertEqual(marks.map(\.time), [date("2026-06-01T12:01:00Z"), date("2026-06-01T12:02:00Z")])
        XCTAssertEqual(marks.map(\.index), [1, 3])
    }

    func testStopsKeepReplayStayBoundsAndMatchTheNearestPlaceToTheirCenter() {
        let start = date("2026-06-01T12:00:00Z")
        let points = (0...10).map {
            fix($0, at: start.addingTimeInterval(Double($0) * 60), north: $0.isMultiple(of: 2) ? 12 : -12)
        }
        let timeline = ReplayTimeline(points: points)
        let near = place("Near", north: 2, symbol: "house.fill", color: "green")
        let farther = place("Farther", north: 20, symbol: "building.2.fill", color: "blue")
        let landmarks = HistoryLandmarks(points: points, timeline: timeline, places: [farther, near],
                                        calendar: calendar, locale: locale)

        XCTAssertEqual(timeline.stays, [ReplayStay(start: 0, end: 10, span: 600)])
        XCTAssertEqual(landmarks.stops.map(\.id), timeline.stays.map(\.start))
        XCTAssertEqual(landmarks.stops.map(\.end), timeline.stays.map(\.end))
        XCTAssertEqual(landmarks.stops[0].name, "Near")
        XCTAssertEqual(landmarks.stops[0].symbol, "house.fill")
        XCTAssertEqual(landmarks.stops[0].color, "green")
        XCTAssertEqual(landmarks.stops[0].arrival, points[0].timestamp)
        XCTAssertEqual(landmarks.stops[0].departure, points[10].timestamp)
    }

    func testSilencesOfTenMinutesOrMoreAreMarkedAsMissingData() {
        var points = route(count: 6, every: 60, metersPerPoint: 0)
        let start = points[0].timestamp
        points.append(fix(6, at: start.addingTimeInterval(300 + 540), north: 0))
        points.append(fix(7, at: start.addingTimeInterval(840 + 3_870), north: 5_000))
        let landmarks = makeLandmarks(points)

        XCTAssertEqual(landmarks.gaps, [HistoryGap(index: 7, duration: 3_870)])
        XCTAssertEqual(landmarks.gaps.first?.label, "No data · 1h 5m")
        XCTAssertEqual(Array(landmarks.visibleGaps(in: 0...6)), landmarks.gaps)
        XCTAssertEqual(Array(landmarks.visibleGaps(in: 7...7)), landmarks.gaps)
        XCTAssertTrue(landmarks.visibleGaps(in: 0...5).isEmpty)
        XCTAssertLessThan(HistoryRulerLabelLayout.Priority.stop.rawValue, HistoryRulerLabelLayout.Priority.gap.rawValue)
        XCTAssertLessThan(HistoryRulerLabelLayout.Priority.gap.rawValue, HistoryRulerLabelLayout.Priority.time.rawValue)
    }

    func testAStopExplainsItsOwnSilence() {
        var points = route(count: 6, every: 60, metersPerPoint: 0)
        let start = points[0].timestamp
        points.append(fix(6, at: start.addingTimeInterval(300 + 540), north: 0))
        // Parked, then the first fix across the lot: the silence belongs to the stop.
        points.append(fix(7, at: start.addingTimeInterval(840 + 3_870), north: 64))
        let landmarks = makeLandmarks(points)

        XCTAssertEqual(landmarks.stops.map(\.id), [0])
        XCTAssertEqual(landmarks.stops.map(\.end), [7])
        XCTAssertTrue(landmarks.gaps.isEmpty)
    }

    func testAnOutsidePlaceLeavesTheStopUnnamedAndDoesNotCreateStopsOnAMovingRoute() {
        let points = route(count: 11, every: 60, metersPerPoint: 0)
        let unnamed = makeLandmarks(points, places: [place("Outside", north: 400)])

        XCTAssertEqual(unnamed.stops.count, 1)
        XCTAssertNil(unnamed.stops[0].name)
        XCTAssertEqual(unnamed.stops[0].title, "Stop")
        XCTAssertEqual(unnamed.stops[0].label, "Stop · 10 min")
        XCTAssertEqual(unnamed.stops[0].symbol, "mappin")
        XCTAssertEqual(unnamed.stops[0].color, "gray")
        let moving = makeLandmarks(route(count: 11, every: 60, metersPerPoint: 100),
                               places: [place("Nearby", north: 500)])
        XCTAssertTrue(moving.stops.isEmpty)
        XCTAssertTrue(moving.boundaries.isEmpty)
    }

    func testStayCenterMatchingUnwrapsTheDateline() {
        let start = date("2026-06-01T12:00:00Z")
        let points = (0...10).map { index in
            RecordedLocation(id: Int64(index), timestamp: start.addingTimeInterval(Double(index) * 60),
                             latitude: 0, longitude: index.isMultiple(of: 2) ? 179.99995 : -179.99995)
        }
        let nearby = WifiPlace(id: "dateline", name: "Dateline", latitude: 0, longitude: 179.99999)
        let far = WifiPlace(id: "greenwich", name: "Greenwich", latitude: 0, longitude: 0)
        let landmarks = makeLandmarks(points, places: [far, nearby])

        XCTAssertEqual(landmarks.stops.count, 1)
        XCTAssertEqual(landmarks.stops[0].name, "Dateline")
    }

    func testLabelCollisionsPreferDaysThenStopsThenTimesAndKeepAStopSymbol() {
        let day = CGRect(x: 40, y: 0, width: 30, height: 12)
        let symbol = CGRect(x: 10, y: 0, width: 10, height: 12)
        let placements = HistoryRulerLabelLayout.resolve([
            .init(id: 3, priority: .time, frame: CGRect(x: 80, y: 0, width: 25, height: 12)),
            .init(id: 2, priority: .stop, frame: CGRect(x: 10, y: 0, width: 55, height: 12), symbolFrame: symbol),
            .init(id: 4, priority: .time, frame: CGRect(x: 31, y: 0, width: 7, height: 12)),
            .init(id: 5, priority: .stop, frame: CGRect(x: 45, y: 0, width: 40, height: 12)),
            .init(id: 1, priority: .day, frame: day)
        ])

        XCTAssertEqual(placements.map(\.id), [1, 2, 3])
        XCTAssertEqual(placements.map(\.symbolOnly), [false, true, false])
        XCTAssertEqual(placements[0].frame, day)
        XCTAssertEqual(placements[1].frame, symbol)
    }

    func testEqualPriorityLabelsResolveDeterministicallyAndUseFullLabelsWhenTheyFit() {
        let frame = CGRect(x: 10, y: 0, width: 50, height: 12)
        let placements = HistoryRulerLabelLayout.resolve([
            .init(id: 12, priority: .stop, frame: frame),
            .init(id: 11, priority: .stop, frame: frame,
                  symbolFrame: CGRect(x: 10, y: 0, width: 10, height: 12))
        ])

        XCTAssertEqual(placements.map(\.id), [11])
        XCTAssertEqual(placements[0].frame, frame)
        XCTAssertFalse(placements[0].symbolOnly)
    }

    @MainActor func testZoomingInOnlyAddsDayNamesAndNeverSwapsThem() {
        let landmarks = makeLandmarks(route(count: 15 * 24, every: 3_600, metersPerPoint: 0))
        let days = landmarks.days
        XCTAssertGreaterThanOrEqual(days.count, 14)
        let full = days.map { _ in CGFloat(20) }, letter = days.map { _ in CGFloat(7) }
        let ranks = days.map(landmarks.weekdayRank)
        XCTAssertEqual(Set(ranks.prefix(7)), Set(0..<7))
        var named = Set<Int>()
        for spacing in stride(from: CGFloat(3), through: 60, by: 0.5) {
            let xs = days.indices.map { CGFloat($0) * spacing }
            XCTAssertEqual(HistoryRulerDayLines.merged(xs), Array(days.indices), "Every day keeps its line")
            let names = HistoryRulerDayLines.names(xs: xs, full: full, letter: letter, ranks: ranks)
            let now = Set(names.indices.filter { names[$0] != .none })
            if spacing >= 11 { XCTAssertEqual(now.count, days.count, "Every day is named at \(spacing) points") }
            if spacing >= 26 { XCTAssertTrue(names.allSatisfy { $0 == .full }) }
            if spacing >= 11 { XCTAssertTrue(now.isSuperset(of: named)) }
            named = now
        }
    }

    func testMidnightsInsideOneSilenceShareTheLineOfTheDayItEnded() {
        XCTAssertEqual(HistoryRulerDayLines.merged([10, 50, 50, 50.5, 90]), [0, 3, 4])
        XCTAssertEqual(HistoryRulerDayLines.merged([]), [])
        XCTAssertEqual(HistoryRulerDayLines.opacity(gap: 0), 0.25)
        XCTAssertEqual(HistoryRulerDayLines.opacity(gap: 20), 1)
    }

    func testDayNamesNeverOverlapWithUnevenSpacing() {
        let xs: [CGFloat] = [0, 5, 9, 40, 52, 58, 61, 120]
        let full = xs.map { _ in CGFloat(20) }, letter = xs.map { _ in CGFloat(7) }
        let names = HistoryRulerDayLines.names(xs: xs, full: full, letter: letter, ranks: [3, 0, 1, 2, 6, 5, 4, 0])
        let spans = names.indices.filter { names[$0] != .none }.map { ($0, names[$0] == .full ? full[$0] : letter[$0]) }
        for (left, right) in zip(spans, spans.dropFirst()) {
            XCTAssertGreaterThanOrEqual(xs[right.0], xs[left.0] + left.1 + 3)
        }
        XCTAssertEqual(names[7], .full)
    }

    func testSnapEntersAtSixPointsAndHoldsUntilFingerTravelExceedsTen() {
        let points = route(count: 11, every: 60, metersPerPoint: 0)
        let landmarks = makeLandmarks(points)
        var snap = HistoryStopSnap()

        let outside = snap.move(position: 2.01, translation: 0, finger: 99, pointsPerBar: 2,
                                spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(outside, 2.01)
        XCTAssertNil(snap.boundary)
        let entry = snap.move(position: 3, translation: -6, finger: 100, pointsPerBar: 2,
                              spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(entry, 1)
        XCTAssertEqual(snap.boundary?.index, 10)
        XCTAssertEqual(snap.boundary?.event, "Left a stop")
        let held = snap.move(position: entry, translation: 30, finger: 110, pointsPerBar: 2,
                             spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(held, entry)
        XCTAssertNotNil(snap.boundary)

        let released = snap.move(position: held, translation: 30, finger: 110.1, pointsPerBar: 2,
                                 spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(released, held, "Escaping a stop must rebase without moving the ruler")
        XCTAssertNil(snap.boundary)
        snap.reset()
        let arrival = snap.move(position: 10, translation: 0, finger: 200, pointsPerBar: 2,
                                spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(arrival, 11)
        XCTAssertEqual(snap.boundary?.index, 0)
        XCTAssertEqual(snap.boundary?.event, "Arrived at a stop")
    }

    func testSnapDoesNotImmediatelyRecaptureAReleasedBoundary() {
        let points = route(count: 11, every: 60, metersPerPoint: 0)
        let landmarks = makeLandmarks(points)
        var snap = HistoryStopSnap()
        let entry = snap.move(position: 3, translation: -6, finger: 100, pointsPerBar: 2,
                              spacing: 12, pointCount: points.count, landmarks: landmarks)
        _ = snap.move(position: entry, translation: 12, finger: 111, pointsPerBar: 2,
                      spacing: 12, pointCount: points.count, landmarks: landmarks)
        let nearby = snap.move(position: entry, translation: 3, finger: 114, pointsPerBar: 2,
                               spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(nearby, 1.5)
        XCTAssertNil(snap.boundary)
        let away = snap.move(position: nearby, translation: 4, finger: 118, pointsPerBar: 2,
                             spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(away, nearby + 4.0 / 6, accuracy: 0.000001)
        XCTAssertNil(snap.boundary)
        let returned = snap.move(position: away, translation: -4, finger: 114, pointsPerBar: 2,
                                 spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(returned, entry)
        XCTAssertEqual(snap.boundary?.index, 10)
    }

    func testSnapKeepsItsFingerAnchorAcrossCoarseDetentChanges() {
        let points = route(count: 11, every: 60, metersPerPoint: 0)
        let landmarks = makeLandmarks(points)
        var snap = HistoryStopSnap()
        let entry = snap.move(position: 3, translation: -6, finger: 100, pointsPerBar: 2,
                              spacing: 12, pointCount: points.count, landmarks: landmarks)
        let held = snap.move(position: entry, translation: 9, finger: 109, pointsPerBar: 5,
                             spacing: 18, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(held, entry)
        XCTAssertEqual(snap.boundary?.index, 10)
        let released = snap.move(position: held, translation: 2, finger: 111, pointsPerBar: 5,
                                 spacing: 18, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(released, held)
        XCTAssertNil(snap.boundary)
    }

    func testPointPrecisionAndResetClearTheSnap() {
        let points = route(count: 11, every: 60, metersPerPoint: 0)
        let landmarks = makeLandmarks(points)
        var snap = HistoryStopSnap()
        let entry = snap.move(position: 3, translation: -6, finger: 100, pointsPerBar: 2,
                              spacing: 12, pointCount: points.count, landmarks: landmarks)
        let precise = snap.move(position: entry, translation: 4, finger: 104, pointsPerBar: 1,
                                spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(precise, entry + 4.0 / 12, accuracy: 0.000001)
        XCTAssertNil(snap.boundary)
        _ = snap.move(position: 3, translation: -6, finger: 110, pointsPerBar: 2,
                      spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertNotNil(snap.boundary)
        snap.reset()
        XCTAssertNil(snap.boundary)
        let afterReset = snap.move(position: entry, translation: 0, finger: 110, pointsPerBar: 2,
                                   spacing: 12, pointCount: points.count, landmarks: landmarks)
        XCTAssertEqual(afterReset, entry)
        XCTAssertNotNil(snap.boundary)
    }

    func testStopBoundaryNavigationIsStrictInBothDirectionsAndStopsAtTheEnds() {
        let (points, places) = twoStops()
        let landmarks = makeLandmarks(points, places: places)

        XCTAssertEqual(landmarks.boundaries.map(\.index), [0, 5, 6, 11])
        XCTAssertEqual(landmarks.boundaries.map(\.isArrival), [true, false, true, false])
        XCTAssertEqual(landmarks.boundaries.map(\.event),
                       ["Arrived at Home", "Left Home", "Arrived at Work", "Left Work"])
        for (position, expected) in [(-1.0, 0), (0, 5), (5, 6), (6, 11)] {
            XCTAssertEqual(landmarks.boundary(from: position, direction: 1)?.index, expected)
        }
        for (position, expected) in [(12.0, 11), (11, 6), (6, 5), (5, 0)] {
            XCTAssertEqual(landmarks.boundary(from: position, direction: -1)?.index, expected)
        }
        XCTAssertNil(landmarks.boundary(from: 11, direction: 1))
        XCTAssertNil(landmarks.boundary(from: 0, direction: -1))
        XCTAssertNil(landmarks.boundary(from: 4, direction: 0))
        XCTAssertEqual(landmarks.boundaries.map(\.time), [0, 5, 6, 11].map { points[$0].timestamp })
        XCTAssertEqual(landmarks.stop(containing: 2.5)?.name, "Home")
        XCTAssertNil(landmarks.stop(containing: 5.5))
        XCTAssertEqual(landmarks.visibleStops(in: 5...6).map(\.name), ["Home", "Work"])
        XCTAssertEqual(landmarks.visibleStops(in: 5.5...6).map(\.name), ["Work"])
    }

    func testNearestPointUsesTimestampDistanceAndEarlierPointForTies() {
        let start = date("2026-06-01T12:00:00Z")
        let points = [0.0, 60, 300].enumerated().map {
            fix($0.offset, at: start.addingTimeInterval($0.element), north: Double($0.offset) * 100)
        }
        let landmarks = makeLandmarks(points)
        for (offset, expected) in [(-60.0, 0), (0, 0), (30, 0), (50, 1), (180, 1), (181, 2), (600, 2)] {
            XCTAssertEqual(landmarks.nearestPoint(to: start.addingTimeInterval(offset)), expected)
        }
        let now = start.addingTimeInterval(600)
        XCTAssertEqual(landmarks.window(now: now), start...now)
        let beforeArchive = start.addingTimeInterval(-60)
        XCTAssertEqual(landmarks.window(now: beforeArchive), beforeArchive...beforeArchive)
    }

    func testEmptyAndMovingHistoriesHaveNoStopNavigation() {
        let empty = makeLandmarks([])
        XCTAssertTrue(empty.stops.isEmpty)
        XCTAssertTrue(empty.boundaries.isEmpty)
        XCTAssertTrue(empty.days.isEmpty)
        XCTAssertTrue(empty.timeMarks.allSatisfy(\.isEmpty))
        XCTAssertTrue(empty.journey.isEmpty)
        XCTAssertNil(empty.nearestPoint(to: date("2026-06-01T12:00:00Z")))
        XCTAssertNil(empty.window(now: date("2026-06-01T12:00:00Z")))
        XCTAssertNil(empty.viewingRow(at: 0))
        for history in [empty, makeLandmarks(route(count: 20, every: 10, metersPerPoint: 100))] {
            XCTAssertNil(history.boundary(from: 5, direction: 1))
            XCTAssertNil(history.boundary(from: 5, direction: -1))
        }
    }

    func testJourneyListsNewestDaysAndRowsFirst() {
        let (points, places) = twoStops(start: date("2026-06-02T03:57:00Z"))
        let landmarks = makeLandmarks(points, places: places)

        XCTAssertEqual(landmarks.journey.map(\.id), [date("2026-06-02T04:00:00Z"), date("2026-06-01T04:00:00Z")])
        XCTAssertEqual(landmarks.journey[0].rows.map(\.start), [6, 5, 3])
        XCTAssertEqual(landmarks.journey[0].rows.map(\.end), [11, 6, 5])
        XCTAssertEqual(landmarks.journey[1].rows.map(\.start), [0])
        XCTAssertEqual(landmarks.journey[1].rows.map(\.end), [2])
        XCTAssertEqual(landmarks.journey[0].rows.last?.title, "Home")
        XCTAssertEqual(landmarks.journey[1].rows.first?.title, "Home")
        XCTAssertEqual(landmarks.viewingRow(at: 2.5)?.start, 0)
        let rows = landmarks.journey.flatMap(\.rows)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        for day in landmarks.journey {
            for row in day.rows {
                XCTAssertEqual(calendar.startOfDay(for: row.startTime), day.id)
                XCTAssertEqual(calendar.startOfDay(for: row.endTime), day.id)
            }
            XCTAssertTrue(zip(day.rows, day.rows.dropFirst()).allSatisfy { $0.0.startTime >= $0.1.startTime })
        }
    }

    func testJourneyMovementNamesUseInferredActivityAndFlyingSpeed() {
        let cases: [(Double, String, String)] = [
            (1, "Walk", "figure.walk"), (12, "Drive", "car.fill"),
            (6, "Moving", "location.north.line"), (100, "Flight", "airplane")
        ]
        for (speed, title, symbol) in cases {
            let points = route(count: 9, every: 10, metersPerPoint: speed * 10)
            let rows = makeLandmarks(points).journey.flatMap(\.rows)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows[0].title, title, "speed: \(speed)")
            XCTAssertEqual(rows[0].symbol, symbol)
            XCTAssertFalse(rows[0].isStop)
        }
    }

    func testFlightTakesPrecedenceOverThePredominantInferredMovement() {
        let start = date("2026-06-01T12:00:00Z")
        let points = (0...12).map { index in
            fix(index, at: start.addingTimeInterval(Double(index) * 60),
                north: index < 10 ? Double(index) * 60 : 600 + Double(index - 9) * 12_000)
        }
        let timeline = ReplayTimeline(points: points)
        XCTAssertEqual(timeline.inferredActivity(at: 0), .walking)
        XCTAssertEqual(timeline.inferredActivity(at: 12), .flying)
        XCTAssertEqual(makeLandmarks(points).journey.first?.rows.first?.title, "Flight")
    }

    func testAStrayFixFarOffADriveDoesNotNameItAFlight() {
        let start = date("2026-06-01T12:00:00Z")
        var points = (0..<40).map { fix($0, at: start.addingTimeInterval(Double($0) * 60), north: Double($0) * 900) }
        // One sparse fix lands 10 km off the road, so its neighbors' net speeds look like flying.
        let stray = points[20]
        points[20] = RecordedLocation(id: stray.id, timestamp: stray.timestamp, latitude: stray.latitude,
                                      longitude: stray.longitude + 10_000 / (111_195 * cos(45 * Double.pi / 180)))
        let timeline = ReplayTimeline(points: points)
        XCTAssertEqual(timeline.inferredActivity(at: 19), .flying)
        let row = makeLandmarks(points).journey.first?.rows.first
        XCTAssertEqual(row?.title, "Drive")
        XCTAssertEqual(row?.symbol, "car.fill")
    }

    func testJourneyDistanceUsesTheSameJumpCorrectionAsTheReplayOverlay() {
        let start = date("2026-06-01T12:00:00Z")
        let north = [0.0, 10, 20, 1_000, 40, 50, 60]
        let points = north.enumerated().map {
            fix($0.offset, at: start.addingTimeInterval(Double($0.offset) * 10), north: $0.element)
        }
        let timeline = ReplayTimeline(points: points)
        let landmarks = HistoryLandmarks(points: points, timeline: timeline, places: [],
                                        calendar: calendar, locale: locale)
        let row = landmarks.journey[0].rows[0]
        let raw = zip(points, points.dropFirst()).reduce(0.0) { $0 + ReplayTimeline.distance($1.0, $1.1) }

        XCTAssertGreaterThan(raw, 1_900)
        XCTAssertEqual(row.distance!, 60, accuracy: 0.01)
        XCTAssertEqual(row.distance!, timeline.legDistance(at: points.count - 1)!, accuracy: 0.000001)
        XCTAssertEqual(row.distance!, timeline.distance(from: 0, through: points.count - 1), accuracy: 0.000001)
    }

    func testJourneyDetailsFormatBothUnitsAndViewingIncludesTheEndpoints() {
        let start = date("2026-06-01T12:00:00Z")
        let row = HistoryJourneyRow(start: 2, end: 8, startTime: start, endTime: start.addingTimeInterval(600),
                                    title: "Walk", symbol: "figure.walk", color: "gray", distance: 1_609.344, isStop: false)
        XCTAssertTrue(row.detail(metric: true).hasSuffix(" · 1.6 km"))
        XCTAssertTrue(row.detail(metric: false).hasSuffix(" · 1.0 mi"))
        XCTAssertTrue(row.detail(metric: true).hasPrefix(row.timeRange))
        XCTAssertEqual(row.viewingText(at: 2), "Viewing")
        XCTAssertEqual(row.viewingText(at: 5.5), "Viewing")
        XCTAssertEqual(row.viewingText(at: 8), "Viewing")
        XCTAssertNil(row.viewingText(at: 1.99))
        XCTAssertNil(row.viewingText(at: 8.01))

        let (points, places) = twoStops()
        let landmarks = makeLandmarks(points, places: places)
        let stop = landmarks.viewingRow(at: 5)!
        XCTAssertEqual(stop.title, "Home")
        XCTAssertTrue(stop.isStop)
        XCTAssertEqual(stop.detail(metric: true), stop.timeRange)
        XCTAssertFalse(landmarks.viewingRow(at: 5.5)!.isStop)
        XCTAssertEqual(landmarks.viewingRow(at: 6)?.title, "Work")
        XCTAssertNil(landmarks.viewingRow(at: -1))
        XCTAssertNil(landmarks.viewingRow(at: Double(points.count)))
    }

    func testArithmeticMinuteMarksMatchTheCalendarWalkAcrossDSTAndInAHalfHourZone() {
        let cases: [(String, String, TimeInterval)] = [
            ("America/New_York", "2026-03-08T05:00:00Z", 23 * 3_600),
            ("America/New_York", "2026-11-01T04:00:00Z", 25 * 3_600),
            ("Asia/Kolkata", "2026-06-01T18:30:00Z", 24 * 3_600)
        ]
        for (zone, first, duration) in cases {
            var calendar = self.calendar
            calendar.timeZone = TimeZone(identifier: zone)!
            // Non-minute fixes exercise the first-fix mapping and duplicate mark indices.
            let points = route(count: Int(duration / 137) + 1,
                               start: date(first).addingTimeInterval(-37), every: 137, metersPerPoint: 100)
            let landmarks = HistoryLandmarks(points: points, timeline: ReplayTimeline(points: points), places: [],
                                            calendar: calendar, locale: locale)
            let levels: [(Int?, [HistoryTimeMark])] = [(nil, landmarks.days)]
                + Array(zip(HistoryLandmarks.timeMinutes.map { Optional($0) }, landmarks.timeMarks))
            for (minutes, actual) in levels {
                let expected = calendarWalk(points, minutes: minutes, calendar: calendar, locale: locale)
                XCTAssertEqual(actual.map(\.time), expected.map(\.time), "\(zone), \(String(describing: minutes))")
                XCTAssertEqual(actual.map(\.index), expected.map(\.index), "\(zone), \(String(describing: minutes))")
            }
        }
    }

    @MainActor func testLazyMarkTextMatchesEagerFormattingAndKeepsABoundedCache() {
        for zone in ["America/New_York", "Asia/Kolkata"] {
            var calendar = self.calendar
            calendar.timeZone = TimeZone(identifier: zone)!
            for locale in [self.locale, Locale(identifier: "en_GB"), Locale(identifier: "fr_FR")] {
                let points = route(count: 541, start: date("2026-11-01T03:00:00Z"), every: 60, metersPerPoint: 100)
                let landmarks = HistoryLandmarks(points: points, timeline: ReplayTimeline(points: points), places: [],
                                                calendar: calendar, locale: locale)
                XCTAssertEqual(landmarks.cachedMarkTextCount, 0, "Building metadata must not format labels")
                let levels: [(Int?, [HistoryTimeMark])] = [(nil, landmarks.days)]
                    + Array(zip(HistoryLandmarks.timeMinutes.map { Optional($0) }, landmarks.timeMarks))
                for (minutes, marks) in levels {
                    let expected = calendarWalk(points, minutes: minutes, calendar: calendar, locale: locale)
                    XCTAssertEqual(marks.count, expected.count)
                    for (mark, eager) in zip(marks, expected) {
                        XCTAssertEqual(landmarks.text(for: mark), eager.text)
                        let cached = landmarks.cachedMarkTextCount
                        XCTAssertEqual(landmarks.text(for: mark), eager.text)
                        XCTAssertEqual(landmarks.cachedMarkTextCount, cached)
                        XCTAssertLessThanOrEqual(cached, 128)
                    }
                }
            }
        }
    }

    func testStaleStopSnapAndNavigationClampToTheCurrentPointCount() {
        let points = route(count: 11, every: 60, metersPerPoint: 0)
        let landmarks = makeLandmarks(points)
        var snap = HistoryStopSnap()
        _ = snap.move(position: 1, translation: 0, finger: 0, pointsPerBar: 2,
                      spacing: 12, pointCount: 11, landmarks: landmarks)
        XCTAssertEqual(snap.boundary?.index, 10)
        let held = snap.move(position: 1, translation: 0, finger: 0, pointsPerBar: 2,
                             spacing: 12, pointCount: 3, landmarks: landmarks)
        XCTAssertEqual(held, 1)
        XCTAssertEqual(snap.boundary?.index, 2)
        XCTAssertEqual(landmarks.boundary(from: 0, direction: 1, pointCount: 3)?.index, 2)
        XCTAssertNil(landmarks.boundary(from: 2, direction: 1, pointCount: 3))
        XCTAssertEqual(landmarks.nearestPoint(to: points.last!.timestamp, pointCount: 3), 2)
        XCTAssertNil(landmarks.boundary(from: 0, direction: 1, pointCount: 0))
        XCTAssertNil(landmarks.nearestPoint(to: points.last!.timestamp, pointCount: 0))
        _ = snap.move(position: 0, translation: 0, finger: 0, pointsPerBar: 2,
                      spacing: 12, pointCount: 0, landmarks: landmarks)
        XCTAssertNil(snap.boundary)
    }

    func testAStopSplitByAStrayFixIsShownOnce() throws {
        // Ten minutes in one place, a fix 70 m off, then ten more minutes back in the same place.
        let start = date("2026-06-01T04:00:00Z")
        var points = (0..<10).map { fix($0, at: start.addingTimeInterval(Double($0) * 60), north: 0) }
        points.append(fix(10, at: start.addingTimeInterval(570), north: 70))
        points += (0..<10).map { fix(11 + $0, at: start.addingTimeInterval(600 + Double($0) * 60), north: 0) }
        XCTAssertEqual(ReplayTimeline(points: points).stays.count, 2)

        let home = try XCTUnwrap(makeLandmarks(points, places: [place("Home", north: 0)]).stops.first)
        XCTAssertEqual(makeLandmarks(points, places: [place("Home", north: 0)]).stops.count, 1)
        XCTAssertEqual(home.name, "Home")
        XCTAssertLessThanOrEqual(home.id, 1)
        XCTAssertGreaterThanOrEqual(home.end, 19)
        XCTAssertEqual(makeLandmarks(points).stops.count, 2, "Unnamed stops merge only when they touch.")
    }

    // The round-1 calendar walk is the reference for arithmetic boundaries and eager text.
    private func calendarWalk(_ points: [RecordedLocation], minutes: Int?, calendar: Calendar, locale: Locale)
        -> [(index: Int, time: Date, text: String)] {
        guard let first = points.first?.timestamp, let last = points.last?.timestamp else { return [] }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE"
        if let minutes {
            if minutes >= 60 { formatter.setLocalizedDateFormatFromTemplate("j") }
            else { formatter.dateStyle = .none; formatter.timeStyle = .short }
        }
        var result: [(index: Int, time: Date, text: String)] = []
        var day = calendar.startOfDay(for: first)
        var index = 0
        while day <= last {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!
            var boundary = day
            while boundary < nextDay && boundary <= last {
                let components = calendar.dateComponents([.hour, .minute], from: boundary)
                let wallMinute = (components.hour ?? 0) * 60 + (components.minute ?? 0)
                if boundary >= first && (minutes == nil || wallMinute.isMultiple(of: minutes!)) {
                    while index < points.count && points[index].timestamp < boundary { index += 1 }
                    if index < points.count { result.append((index, boundary, formatter.string(from: boundary))) }
                }
                guard minutes != nil else { break }
                boundary = boundary.addingTimeInterval(60)
            }
            day = nextDay
        }
        return result
    }

    private var locale: Locale { Locale(identifier: "en_US_POSIX") }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func fix(_ index: Int, at time: Date, north: Double) -> RecordedLocation {
        RecordedLocation(id: Int64(index + 1), timestamp: time, latitude: 45 + north / 111_195,
                         longitude: -122)
    }

    private func route(count: Int, start: Date? = nil, every interval: TimeInterval,
                       metersPerPoint: Double) -> [RecordedLocation] {
        let start = start ?? date("2026-06-01T04:00:00Z")
        return (0..<count).map {
            fix($0, at: start.addingTimeInterval(Double($0) * interval), north: Double($0) * metersPerPoint)
        }
    }

    private func place(_ name: String, north: Double, symbol: String = "mappin", color: String = "blue") -> WifiPlace {
        WifiPlace(id: name, name: name, latitude: 45 + north / 111_195, longitude: -122,
                  symbol: symbol, color: color)
    }

    private func makeLandmarks(_ points: [RecordedLocation], places: [WifiPlace] = []) -> HistoryLandmarks {
        HistoryLandmarks(points: points, timeline: ReplayTimeline(points: points), places: places,
                         calendar: calendar, locale: locale)
    }

    private func twoStops(start: Date? = nil) -> ([RecordedLocation], [WifiPlace]) {
        let start = start ?? date("2026-06-01T12:00:00Z")
        let first = (0...5).map { fix($0, at: start.addingTimeInterval(Double($0) * 60), north: 0) }
        let second = (6...11).map { fix($0, at: start.addingTimeInterval(1_200 + Double($0 - 6) * 60), north: 1_000) }
        return (first + second, [place("Home", north: 0), place("Work", north: 1_000)])
    }
}

final class HistoryRulerMixTests: XCTestCase {
    private let width: CGFloat = 342

    private func pixelsPerDay(forFitOf days: Double) -> Double { 0.92 * Double(width) / days }

    func testFrameFitsLandInsideTheirLevelsAndEveryPointIsPoints() {
        let span = 5.0 * 365 * 86_400
        func level(_ pixels: Double) -> Double { HistoryRulerLevels.continuousLevel(pixelsPerDay: pixels, width: width, span: span) }
        XCTAssertEqual(Int(level(pixelsPerDay(forFitOf: 1))), HistoryRulerLevel.stops.rawValue)
        XCTAssertEqual(Int(level(pixelsPerDay(forFitOf: 7))), HistoryRulerLevel.days.rawValue)
        XCTAssertEqual(Int(level(pixelsPerDay(forFitOf: 30))), HistoryRulerLevel.days.rawValue)
        XCTAssertEqual(Int(level(pixelsPerDay(forFitOf: 365))), HistoryRulerLevel.months.rawValue)
        XCTAssertEqual(Int(level(pixelsPerDay(forFitOf: 5 * 365))), HistoryRulerLevel.years.rawValue)
        XCTAssertEqual(Int(level(12 * 86_400 / 5)), HistoryRulerLevel.points.rawValue, "Five-second fixes at Every point")
        // Each fit sits well inside its band: at least 15% from either boundary, beyond the 4% hysteresis.
        for days in [1.0, 7, 30, 365] {
            let fraction = level(pixelsPerDay(forFitOf: days)).truncatingRemainder(dividingBy: 1)
            XCTAssertGreaterThan(fraction, 0.15, "\(days)-day fit")
            XCTAssertLessThan(fraction, 0.85, "\(days)-day fit")
        }
    }

    func testThresholdsFollowTheRulerWidthAndShortHistoriesCapTheLevel() {
        let narrow = HistoryRulerLevels.thresholds(width: 300), wide = HistoryRulerLevels.thresholds(width: 400)
        for (a, b) in zip(narrow, wide) { XCTAssertEqual(b / a, 400 / 300, accuracy: 1e-9) }
        XCTAssertEqual(HistoryRulerLevels.maximumLevel(span: 3_600), .stops)
        XCTAssertEqual(HistoryRulerLevels.maximumLevel(span: 86_400), .stops)
        XCTAssertEqual(HistoryRulerLevels.maximumLevel(span: 7 * 86_400), .days)
        XCTAssertEqual(HistoryRulerLevels.maximumLevel(span: 90 * 86_400), .months)
        XCTAssertEqual(HistoryRulerLevels.maximumLevel(span: 3 * 365 * 86_400), .years)
        // A day of history never shows one stretched day cell, whatever the scale.
        XCTAssertLessThan(HistoryRulerLevels.continuousLevel(pixelsPerDay: 0.1, width: width, span: 86_400), 2)
    }

    func testLevelChangesUseHysteresisAndATimedCrossfadeThatReduceMotionSkips() {
        var state = HistoryRulerLevels()
        XCTAssertTrue(state.update(continuousLevel: 1.5, now: 0))
        XCTAssertEqual(state.current, .stops)
        XCTAssertFalse(state.update(continuousLevel: 2.02, now: 1), "Just across a boundary stays put")
        XCTAssertTrue(state.update(continuousLevel: 2.05, now: 1))
        XCTAssertEqual(state.current, .days)
        XCTAssertFalse(state.update(continuousLevel: 1.97, now: 2), "Coming back needs the same room")
        XCTAssertTrue(state.update(continuousLevel: 4.5, now: 2), "A jump of two levels never waits")
        XCTAssertEqual(state.current, .years)
        XCTAssertEqual(state.leaving, .days)
        let mid = state.layers(now: 2.1)
        XCTAssertEqual(mid.map(\.level), [.days, .years])
        XCTAssertFalse(mid[0].labels, "The leaving level draws no labels")
        XCTAssertTrue(mid[1].labels)
        XCTAssertLessThan(mid[0].alpha, 0.5)
        XCTAssertEqual(state.layers(now: 2.3), [.init(level: .years, alpha: 1, labels: true)])
        XCTAssertFalse(state.isFading)
        var reduced = HistoryRulerLevels()
        reduced.update(continuousLevel: 0.5, now: 0)
        reduced.update(continuousLevel: 3.5, now: 1, reduceMotion: true)
        XCTAssertEqual(reduced.layers(now: 1), [.init(level: .months, alpha: 1, labels: true)])
    }

    func testCrumbsShowOnlyTheLevelsTheHistorySpans() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let locale = Locale(identifier: "en_US")
        let today = DateComponents(calendar: calendar, year: 2026, month: 11, day: 12, hour: 14).date!
        func titles(span: TimeInterval, level: HistoryRulerLevel, at time: Date = Date()) -> [String] {
            HistoryRulerCrumbs.items(at: time, span: span, level: level, today: today, calendar: calendar, locale: locale).map(\.title)
        }
        let noon = DateComponents(calendar: calendar, year: 2026, month: 11, day: 12, hour: 12).date!
        XCTAssertEqual(titles(span: 5 * 365 * 86_400, level: .points, at: noon), ["2026", "Nov", "Week 3", "Thu 12"])
        XCTAssertEqual(titles(span: 5 * 365 * 86_400, level: .days, at: noon), ["2026", "Nov", "Week 3"])
        XCTAssertEqual(titles(span: 5 * 365 * 86_400, level: .months, at: noon), ["2026", "Nov"])
        XCTAssertEqual(titles(span: 5 * 365 * 86_400, level: .years, at: noon), ["2026"])
        XCTAssertEqual(titles(span: 7 * 86_400, level: .stops, at: noon), ["Week 3", "Thu 12"])
        XCTAssertEqual(titles(span: 86_400, level: .stops, at: noon), ["Thu 12"])
        XCTAssertEqual(titles(span: 3_600, level: .points, at: noon), ["Today"])
        let april = DateComponents(calendar: calendar, year: 2024, month: 4, day: 4, hour: 12).date!
        XCTAssertEqual(titles(span: 5 * 365 * 86_400, level: .points, at: april), ["2024", "Apr", "Week 1", "Thu 4"])
    }

    func testWeekCrumbNumbersTheMonthAndKeepsItsMondayRangeAccessible() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let locale = Locale(identifier: "en_US")
        for (year, month, day, expected, start, end) in [
            (2022, 9, 28, "Week 5", "September 26, 2022", "October 2, 2022"),
            (2022, 10, 1, "Week 1", "September 26, 2022", "October 2, 2022"),
            (2025, 1, 1, "Week 1", "December 30, 2024", "January 5, 2025"),
            (2026, 11, 1, "Week 1", "October 26, 2026", "November 1, 2026"),
            (2026, 11, 2, "Week 2", "November 2, 2026", "November 8, 2026")
        ] {
            let date = DateComponents(calendar: calendar, year: year, month: month, day: day, hour: 12).date!
            let crumb = HistoryRulerCrumbs.items(at: date, span: 400 * 86_400, level: .points,
                today: date, calendar: calendar, locale: locale).first { $0.frame == .week }
            XCTAssertEqual(crumb?.title, expected)
            XCTAssertTrue(crumb?.accessibility.contains("\(start) through \(end)") == true)
        }
    }

    func testShelfFrameAndVisibilityRules() {
        let day = 86_400.0
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 6 * 3_600, span: 5 * 365 * day), .day)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 2 * day, span: 5 * 365 * day), .week)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 10 * day, span: 5 * 365 * day), .month)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 100 * day, span: 5 * 365 * day), .year)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 2 * day, span: 6 * day), .all, "No week when the history has none")
        XCTAssertTrue(HistoryShelfFraming.wanted(span: 7 * day, pointCount: 10))
        XCTAssertTrue(HistoryShelfFraming.wanted(span: 3 * 3_600, pointCount: 2), "It stays even when the ruler shows all of it")
        XCTAssertFalse(HistoryShelfFraming.wanted(span: 2 * 3_600, pointCount: 10), "Under three hours the shelf adds nothing")
        XCTAssertFalse(HistoryShelfFraming.wanted(span: 7 * day, pointCount: 0))
    }

    // A fit leaves its frame over 92% of the ruler, so the middle nine tenths show 90/92 of it.
    func testAFittedFrameIsTheViewAndSitsInTheNextFrameUpOnTheShelf() {
        let day = 86_400.0, span = 5 * 365 * day
        let fits: [(HistoryRulerFrame, Double, HistoryRulerFrame)] = [
            (.day, day, .week), (.day, 25 * 3_600, .week), (.week, 7 * day, .month),
            (.month, 28 * day, .year), (.month, 31 * day, .year), (.year, 366 * day, .all)
        ]
        for (frame, length, surroundings) in fits {
            let shown = length * 0.90 / 0.92
            for current in [nil, HistoryRulerFrame.day, .week, .month, .year, .all] {
                XCTAssertEqual(HistoryShelfFraming.viewFrame(visible: shown, span: span, current: current), frame,
                               "\(frame) fitted from \(String(describing: current))")
            }
            XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: shown, span: span), surroundings, "\(frame)")
        }
        XCTAssertEqual(HistoryShelfFraming.viewFrame(visible: 20 * 60, span: span), .day, "Deep in a day the view is that day")
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 20 * 60, span: span), .day, "and so is the shelf")
        XCTAssertEqual(HistoryShelfFraming.viewFrame(visible: 0.9 * day, span: 5 * day), .day)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 0.9 * day, span: 5 * day), .all, "A short history frames a fitted day in all of it")
        XCTAssertEqual(HistoryShelfFraming.viewFrame(visible: 4 * day, span: 5 * day), .all)
    }

    func testAtLiveTheShelfFrameEndsNowInsteadOfAtTheCalendarsEdge() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, year: Int = 2026) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        // Twenty past midnight on a Tuesday: the calendar's day and week have barely begun.
        let now = date(11, 17, 0, 20)
        let day = try XCTUnwrap(HistoryShelfFraming.rollingInterval(.day, now: now, calendar: calendar))
        XCTAssertEqual(day.end, date(11, 17, 0, 30))
        XCTAssertEqual(day.start, date(11, 16, 0, 30))
        let week = try XCTUnwrap(HistoryShelfFraming.rollingInterval(.week, now: now, calendar: calendar))
        XCTAssertEqual(week.end, date(11, 17, 6))
        XCTAssertEqual(week.start, date(11, 10, 6))
        let month = try XCTUnwrap(HistoryShelfFraming.rollingInterval(.month, now: now, calendar: calendar))
        XCTAssertEqual(month.end, date(11, 18))
        XCTAssertEqual(month.start, date(10, 19))
        let year = try XCTUnwrap(HistoryShelfFraming.rollingInterval(.year, now: now, calendar: calendar))
        XCTAssertEqual(year.end, date(12, 1))
        XCTAssertEqual(year.start, date(12, 1, year: 2025))
        XCTAssertNil(HistoryShelfFraming.rollingInterval(.all, now: now, calendar: calendar))
        for frame in [HistoryRulerFrame.day, .week, .month, .year] {
            let interval = try XCTUnwrap(HistoryShelfFraming.rollingInterval(frame, now: now, calendar: calendar))
            XCTAssertTrue(interval.contains(now), "\(frame)")
            XCTAssertGreaterThan(now.timeIntervalSince(interval.start) / interval.duration, 0.9, "\(frame) is nearly all behind now")
        }
        // On a boundary the frame ends exactly now.
        XCTAssertEqual(HistoryShelfFraming.rollingInterval(.day, now: date(11, 17, 12), calendar: calendar)?.end, date(11, 17, 12))
    }

    func testFramesGiveWayToAFinerOneAtOnceButToACoarserOneOnlyPastAMargin() {
        let day = 86_400.0, span = 5 * 365 * day
        // 2.2 times the stretch reaches a day at 10.9 hours; a day in use holds until 1.9 times does, at 12.6.
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 12 * 3_600, span: span), .week)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 12 * 3_600, span: span, current: .day), .day)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 13 * 3_600, span: span, current: .day), .week)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 10 * 3_600, span: span, current: .week), .day)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 10 * 3_600, span: span, current: .all), .day)
        XCTAssertEqual(HistoryShelfFraming.viewFrame(visible: 1.1 * day, span: span), .week)
        XCTAssertEqual(HistoryShelfFraming.viewFrame(visible: 1.1 * day, span: span, current: .day), .day)
        XCTAssertEqual(HistoryShelfFraming.viewFrame(visible: 1.3 * day, span: span, current: .day), .week)
        XCTAssertEqual(HistoryShelfFraming.automaticFrame(visible: 12 * 3_600, span: 5 * day, current: .week), .all,
                       "A frame the history no longer spans is not kept")
    }

    func testShelfBandsNeverOverlapAndKeepShortStaysVisible() {
        typealias Band = HistoryShelfLane.Band
        func place(_ bands: [Band], hairline: CGFloat = 1.0 / 3) -> [Band] {
            HistoryShelfLane.placed(bands, minimum: 2, keep: 1, hairline: hairline, within: 0...300, scale: 3)
        }
        // A night at home, a sliver of a stop, two unnamed stops back to back, and one crowded out.
        let placed = place([Band(left: -20, right: 90, color: "blue"), Band(left: 100, right: 100.3, color: "gray"),
                            Band(left: 100.9, right: 101.2, color: "gray"), Band(left: 120, right: 160, color: "purple"),
                            Band(left: 160, right: 160.2, color: "orange"), Band(left: 160.1, right: 200, color: "green"),
                            Band(left: 290, right: 340, color: "blue")])
        XCTAssertEqual(placed.map(\.color), ["blue", "gray", "purple", "orange", "green", "blue"])
        XCTAssertEqual(placed[0].left, 0, "Bands stay on the strip")
        XCTAssertEqual(placed.last?.right, 300)
        XCTAssertGreaterThanOrEqual(placed[1].right - placed[1].left, 2, "A short stay keeps a visible width")
        XCTAssertEqual(placed.filter { $0.color == "gray" }.count, 1, "Neighbors of one place under a point apart join")
        for (earlier, later) in zip(placed, placed.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later.left - earlier.right, 1.0 / 3 - 0.0001, "A hairline separates places; nothing overlaps")
        }
        for band in placed { XCTAssertGreaterThanOrEqual(band.right - band.left, 0.999) }
        // One place split by a short walk is one band; a stay squeezed under a point by its neighbor is left out.
        XCTAssertEqual(place([Band(left: 10, right: 40, color: "blue"), Band(left: 40.6, right: 80, color: "blue")]),
                       [Band(left: 10, right: 80, color: "blue")])
        XCTAssertEqual(place([Band(left: 10, right: 40, color: "blue"), Band(left: 39.2, right: 40.4, color: "red")]).map(\.color), ["blue"])
        // A walk too short to draw closes to the hairline; a longer move keeps its gap for the thin line.
        XCTAssertEqual(place([Band(left: 10, right: 40, color: "blue"), Band(left: 41, right: 80, color: "purple")])[1].left, 40 + 1.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(place([Band(left: 10, right: 40, color: "blue"), Band(left: 43, right: 80, color: "purple")])[1].left, 43, accuracy: 0.0001)
        // Two places of one color stay two bands, and bands given newest first are still laid out in time order.
        let gray = place([Band(left: 40, right: 80, color: "gray", place: "Gym"), Band(left: 10, right: 40, color: "gray", place: "Office")])
        XCTAssertEqual(gray.map(\.place), ["Office", "Gym"])
        XCTAssertEqual(gray[1].left - gray[0].right, 1.0 / 3, accuracy: 0.0001)
    }

    func testCapsulesFallBackToTheirSymbolWhereTheyCollide() {
        let candidates = [
            HistoryRulerLabelLayout.Candidate(id: 0, priority: .stop, frame: CGRect(x: 10, y: 0, width: 80, height: 18),
                                              symbolFrame: CGRect(x: 40, y: 0, width: 22, height: 18), capsule: true),
            HistoryRulerLabelLayout.Candidate(id: 1, priority: .stop, frame: CGRect(x: 60, y: 0, width: 80, height: 18),
                                              symbolFrame: CGRect(x: 100, y: 0, width: 22, height: 18), capsule: true),
            HistoryRulerLabelLayout.Candidate(id: 2, priority: .time, frame: CGRect(x: 95, y: 0, width: 40, height: 16))
        ]
        let placements = HistoryRulerLabelLayout.resolve(candidates)
        XCTAssertEqual(placements.map(\.id), [0, 1])
        XCTAssertFalse(placements[0].symbolOnly)
        XCTAssertTrue(placements[1].symbolOnly, "The second capsule keeps its icon")
        XCTAssertEqual(placements[1].frame, CGRect(x: 100, y: 0, width: 22, height: 18))
    }

    func testDistanceBarsScaleToTheVisibleMaximumWithAFloor() {
        XCTAssertEqual(HistoryRulerCells.share(distance: 40_000, farthest: 40_000, floor: 20_000), 1)
        XCTAssertEqual(HistoryRulerCells.share(distance: 10_000, farthest: 40_000, floor: 20_000), 0.5, accuracy: 1e-9)
        XCTAssertEqual(HistoryRulerCells.share(distance: 5_000, farthest: 5_000, floor: 20_000), 0.5, accuracy: 1e-9, "A short day stays under the floor")
        XCTAssertEqual(HistoryRulerCells.share(distance: 0, farthest: 0, floor: 20_000), 0)
    }

    func testDayCellsCarryDistanceNightPlaceVisitsAndGaps() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let home = WifiPlace(id: "home", name: "Home", latitude: 45, longitude: -122, symbol: "house.fill", color: "blue")
        let work = WifiPlace(id: "work", name: "Work", latitude: 45 + 4_000 / 111_195, longitude: -122, symbol: "briefcase.fill", color: "purple")
        let start = DateComponents(calendar: calendar, year: 2026, month: 11, day: 10, hour: 0).date!
        var points: [RecordedLocation] = []
        var id: Int64 = 1
        func add(_ minutes: Double, north: Double) {
            points.append(RecordedLocation(id: id, timestamp: start.addingTimeInterval(minutes * 60), latitude: 45 + north / 111_195, longitude: -122))
            id += 1
        }
        for day in 0..<2 {
            let base = Double(day) * 1_440
            for minute in stride(from: 0.0, to: 480, by: 5) { add(base + minute, north: 0) }
            for minute in stride(from: 480.0, to: 500, by: 1) { add(base + minute, north: (minute - 480) * 200) }
            for minute in stride(from: 500.0, to: 1_020, by: 5) { add(base + minute, north: 4_000) }
            for minute in stride(from: 1_020.0, to: 1_040, by: 1) { add(base + minute, north: 4_000 - (minute - 1_020) * 200) }
            for minute in stride(from: day == 1 ? 1_070.0 : 1_040, to: 1_440, by: 5) { add(base + minute, north: 0) }
        }
        let landmarks = HistoryLandmarks(points: points, timeline: ReplayTimeline(points: points), places: [home, work],
                                         calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(landmarks.dayCells.count, 2)
        let first = try XCTUnwrap(landmarks.dayCells.first)
        XCTAssertEqual(first.distance, 8_000, accuracy: 400)
        XCTAssertEqual(first.night?.name, "Home")
        XCTAssertEqual(first.visited, ["blue", "purple"])
        XCTAssertFalse(first.hasGap)
        XCTAssertEqual(first.state, .loaded)
        XCTAssertTrue(landmarks.dayCells[1].hasGap, "A half-hour silence on the drive home is a gap")
        XCTAssertEqual(landmarks.monthCells.count, 1)
        XCTAssertEqual(landmarks.monthCells[0].distance, first.distance + landmarks.dayCells[1].distance, accuracy: 1e-6)
        XCTAssertEqual(landmarks.monthCells[0].nightsAway, 0)
        XCTAssertEqual(landmarks.yearCells.count, 1)
        XCTAssertEqual(landmarks.historySpan, points.last!.timestamp.timeIntervalSince(points.first!.timestamp))
        XCTAssertEqual(landmarks.distance(atRulerIndex: Double(points.count - 1)) ?? 0, landmarks.monthCells[0].distance, accuracy: 1e-6)
        XCTAssertTrue(landmarks.homeMoves.isEmpty)
    }

    func testServerResolutionFollowsTheRulerLevel() {
        XCTAssertEqual(ServerHistoryResolution(level: .points), .points)
        XCTAssertEqual(ServerHistoryResolution(level: .stops), .points, "Stop capsules still need the route under the needle")
        XCTAssertEqual(ServerHistoryResolution(level: .days), .days)
        XCTAssertEqual(ServerHistoryResolution(level: .months), .index)
        XCTAssertEqual(ServerHistoryResolution(level: .years), .index)
    }

    func testBlendAxisIsUntouchedByTheLevelMachinery() {
        let timestamps = (0..<200).map { Date(timeIntervalSince1970: Double($0) * 60 + ($0 >= 100 ? 36_000 : 0)) }
        let axis = HistoryRulerAxis(timestamps: timestamps)
        let before = (0...20).map { axis.mapping(pointsPerBar: 20, pointCount: 200).coordinate(at: Double($0) * 9.5) }
        var state = HistoryRulerLevels()
        for value in [0.5, 1.5, 2.5, 3.5] { state.update(continuousLevel: value, now: value) }
        _ = state.layers(now: 10)
        let after = (0...20).map { axis.mapping(pointsPerBar: 20, pointCount: 200).coordinate(at: Double($0) * 9.5) }
        XCTAssertEqual(before, after)
        XCTAssertEqual(HistoryRulerAxis.weight(secondsPerBar: 3_600), 0.41, accuracy: 0.02, "Blend's dial keeps the approved curve")
    }
}

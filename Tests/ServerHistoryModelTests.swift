import XCTest
import CoreLocation
@testable import WhereWolf

@MainActor
final class ServerHistoryModelTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private var now: Date { date("2026-11-12T18:00:00Z") }
    private var first: Date { calendar.startOfDay(for: date("2020-01-01T12:00:00Z")) }
    private func point(_ id: Int64, _ timestamp: Date) -> RecordedLocation {
        .init(id: id, timestamp: timestamp, latitude: 40 + Double(id % 10) / 100, longitude: -73)
    }
    private var phone: [RecordedLocation] {
        [point(1, now.addingTimeInterval(-600)), point(2, now.addingTimeInterval(-30))]
    }
    private func snapshot(state: ServerHistoryDayState = .notDownloaded) -> ServerHistorySnapshot {
        .init(firstDay: first, days: [.init(day: first, pointCount: 3, distance: 1_200, state: state)], calendar: calendar)
    }
    private func model(queue: [ServerHistoryPoint] = []) -> HistoryPlaybackModel {
        let phone = phone, now = now
        return HistoryPlaybackModel(pointLoader: { _, done in done(phone) }, payloadLoader: { _, done in done([:]) },
            places: { [] }, clock: { now }, serverHistory: nil, queueLoader: { $0(queue) })
    }
    private func apply(_ snapshot: ServerHistorySnapshot, to model: HistoryPlaybackModel) async {
        await withCheckedContinuation { continuation in
            model.applyServerHistory(snapshot) { continuation.resume() }
        }
    }

    func testMergeKeepsPhoneOverlapAndUnsentQueueAndEveryDistinctStoredFix() {
        let old = now.addingTimeInterval(-172_800)
        let server = [point(-1, old), point(-2, old), point(-1, old), point(-3, phone[0].timestamp),
                      point(-4, now.addingTimeInterval(-100))]
        let queued = [point(Int64.min + 1, old.addingTimeInterval(-60)), point(Int64.min + 2, phone[0].timestamp)]
        let merged = ServerHistoryMerge.points(phone: phone, server: server, queued: queued,
                                               retentionStart: now.addingTimeInterval(-86_400))
        XCTAssertEqual(Set(merged.map(\.id)), [1, 2, -1, -2, Int64.min + 1])
        XCTAssertEqual(merged.filter { $0.timestamp == old }.count, 2)
        XCTAssertTrue(zip(merged, merged.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp })
    }

    func testQueueWinsAgainstServerOutsidePhoneWindow() {
        let old = now.addingTimeInterval(-172_800)
        let queue = point(Int64.min + 42, old)
        let merged = ServerHistoryMerge.points(phone: phone, server: [point(-1, old)], queued: [queue], retentionStart: now)
        XCTAssertTrue(merged.contains { $0.id == queue.id })
        XCTAssertFalse(merged.contains { $0.id == -1 })
        let emptyPhone = ServerHistoryMerge.points(phone: [], server: [point(-1, old), point(-2, now)],
                                                   retentionStart: now.addingTimeInterval(-86_400))
        XCTAssertEqual(emptyPhone.map(\.id), [-1])
    }

    func testMergeKeepsDistinctQueueIDsWithTheSameSerializedTimestamp() throws {
        let old = now.addingTimeInterval(-172_800)
        func queued(_ key: String, at time: Date, latitude: Double) throws -> RecordedLocation {
            let record: [String: Any] = ["type": "Feature",
                "geometry": ["type": "Point", "coordinates": [-73.0, latitude]],
                "properties": ["timestamp": ISO8601DateFormatter().string(from: time)]]
            return try XCTUnwrap(ServerHistoryMerge.queuedPoint(["key": key, "record": record])).location
        }
        let first = try queued("same-second-first", at: old, latitude: 40)
        let second = try queued("same-second-second", at: old, latitude: 40.001)
        let overlap = try queued("phone-overlap", at: phone[0].timestamp, latitude: 40.002)
        let merged = ServerHistoryMerge.points(phone: phone,
            server: [point(-1, old), point(-2, old), point(-3, old.addingTimeInterval(-60))],
            queued: [first, second, first, overlap], retentionStart: now.addingTimeInterval(-86_400))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(Set(merged.map(\.id)), [first.id, second.id, -3, 1, 2])
        XCTAssertEqual(merged.filter { $0.timestamp == old }.count, 2)
        XCTAssertEqual(merged.filter { $0.timestamp == old }.map(\.coordinate.latitude).sorted(), [40, 40.001])
    }

    func testQueueParserExcludesImportedHealthRoutesAndNonLocations() throws {
        let record: [String: Any] = ["_type": "location", "tst": now.timeIntervalSince1970, "lat": 40, "lon": -73]
        let parsed = try XCTUnwrap(ServerHistoryMerge.queuedPoint(["key": "fixture", "record": record]))
        XCTAssertLessThan(parsed.location.id, -(1 << 62))
        XCTAssertTrue(parsed.location.timestamp == now)
        XCTAssertEqual(parsed.location.id, ServerHistoryMerge.queuedPoint(["key": "fixture", "record": record])?.location.id)
        let raw = try XCTUnwrap(parsed.payload?.rawJSON)
        XCTAssertLessThan(raw.withUnsafeBytes { malloc_size($0.baseAddress!) }, 1_024, "Each waiting point holds only its own bytes")
        XCTAssertNil(ServerHistoryMerge.queuedPoint(["key": "healthkit:fixture", "record": record]))
        XCTAssertNil(ServerHistoryMerge.queuedPoint(["key": "fixture", "record": ["_type": "transition"]]))
    }

    func testSparseIndexReachesFirstDayWithoutInventingMapPoints() {
        let ruler = ServerHistoryRuler(points: phone, phoneStart: phone[0].timestamp, snapshot: snapshot(), now: now)
        XCTAssertEqual(ruler.timestamps.first, first)
        XCTAssertEqual(ruler.timestamps.last, phone.last?.timestamp)
        XCTAssertLessThan(ruler.timestamps.count, 6_000, "Years use day anchors until points are requested")
        XCTAssertEqual(ruler.loadingDay(at: 0)?.pointCount, 3)
        XCTAssertEqual(ruler.loadingDay(at: 0)?.label, "On Dawarich", "The server's totals say it has points for the day")
        XCTAssertEqual(ruler.serverStretches.first?.start, first)
        var unknown = snapshot()
        unknown.days = []
        let quiet = ServerHistoryRuler(points: phone, phoneStart: phone[0].timestamp, snapshot: unknown, now: now)
        XCTAssertEqual(quiet.loadingDay(at: 0)?.label, "Not downloaded")
        XCTAssertTrue(quiet.serverStretches.isEmpty)
    }

    func testSparseCountsPreserveFinePointSpacingAndPureTimeAtDayScale() {
        let phone = [point(10, now.addingTimeInterval(-60)), point(11, now.addingTimeInterval(-30)), point(12, now)]
        let ruler = ServerHistoryRuler(points: phone, phoneStart: phone[0].timestamp, snapshot: snapshot(), now: now)
        let axis = HistoryRulerAxis(timestamps: ruler.timestamps, positions: ruler.positions)
        XCTAssertGreaterThan(ruler.count, ruler.timestamps.count * 100)
        let fine = axis.mapping(pointsPerBar: 5, pointCount: ruler.count)
        XCTAssertEqual(fine.weight, 0)
        XCTAssertEqual(fine.coordinate(at: Double(ruler.sourcePositions[2]))
            - fine.coordinate(at: Double(ruler.sourcePositions[1])), 1)
        let time = first.addingTimeInterval(43_200)
        let index = ruler.index(at: time)
        let pure = axis.mapping(pointsPerBar: 86_400 / axis.interval!, pointCount: ruler.count)
        XCTAssertEqual(pure.weight, 1, accuracy: 1e-10)
        let expected = Double(ruler.count - 1) * time.timeIntervalSince(ruler.timestamps.first!)
            / ruler.timestamps.last!.timeIntervalSince(ruler.timestamps.first!)
        XCTAssertEqual(pure.coordinate(at: index), expected, accuracy: 0.0001)
        XCTAssertEqual(pure.index(at: pure.coordinate(at: index)), index, accuracy: 0.0001)
        XCTAssertEqual(ruler.time(at: index), time)
    }

    // Three fixes on the first day, 40 days the server has nothing for, three more, then years still to list.
    private func quietHistory(downloaded: Bool = true) -> ServerHistorySnapshot {
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: first)! }
        let fixes = [0, 41].map { offset in
            (day(offset), [10.0, 13, 17].enumerated().map { ServerHistoryPoint(location:
                point(-Int64(offset * 10 + $0.offset + 1), day(offset).addingTimeInterval($0.element * 3_600))) })
        }
        var value = ServerHistorySnapshot(firstDay: first, days: (0..<42).map {
            .init(day: day($0), pointCount: $0 == 0 || $0 == 41 ? 3 : 0, distance: $0 == 0 || $0 == 41 ? 1_200 : 0,
                  state: downloaded && ($0 == 0 || $0 == 41) ? .loaded : .notDownloaded)
        }, calendar: calendar)
        if downloaded { value.points = Dictionary(uniqueKeysWithValues: fixes) }
        return value
    }
    private var quietNeedle: Date { calendar.date(byAdding: .day, value: 20, to: first)!.addingTimeInterval(4 * 3_600) }

    func testDaysTheServerHasNothingForAreWideEnoughToOpen() throws {
        let value = quietHistory(), points = value.points.values.flatMap { $0 }.map(\.location).sorted { $0.timestamp < $1.timestamp } + phone
        let ruler = ServerHistoryRuler(points: points, phoneStart: phone[0].timestamp, snapshot: value, now: now)
        let empty = try XCTUnwrap(ruler.emptyStretch(at: quietNeedle))
        XCTAssertEqual(ruler.emptyStretches, [empty])
        XCTAssertEqual(empty.start, calendar.date(byAdding: .day, value: 1, to: first))
        XCTAssertEqual(empty.end, calendar.date(byAdding: .day, value: 41, to: first))
        XCTAssertNil(ruler.emptyStretch(at: first)); XCTAssertNil(ruler.emptyStretch(at: empty.end)); XCTAssertNil(ruler.emptyStretch(at: now))
        XCTAssertFalse(ruler.loadingDays.contains { $0.day >= empty.start && $0.day < empty.end }, "There is nothing to download there")
        // The first day begins at its first fix.
        func bars(_ offset: Int, on ruler: ServerHistoryRuler) -> Double {
            let day = calendar.date(byAdding: .day, value: offset, to: first)!
            return ruler.index(at: day.addingTimeInterval(86_399)) - ruler.index(at: day)
        }
        for offset in [1, 20, 41] { XCTAssertEqual(bars(offset, on: ruler), 48, accuracy: 4, "Day \(offset)") }
        XCTAssertEqual(ruler.sourcePositions.last! - ruler.sourcePositions[points.count - 2], 1, "The phone's own fixes stay a bar apart")
        // Not downloaded, the day with fixes is as wide, so its arrival moves nothing.
        let before = ServerHistoryRuler(points: phone, phoneStart: phone[0].timestamp, snapshot: quietHistory(downloaded: false), now: now)
        XCTAssertEqual(bars(41, on: before), bars(41, on: ruler), accuracy: 4)
        XCTAssertEqual(before.emptyStretches, [empty])
    }

    func testFrameButtonsReachWeekAndDayWhereNothingWasRecorded() async throws {
        let model = model()
        model.setConsumerActive(true)
        defer { model.setConsumerActive(false) }
        await apply(quietHistory(), to: model)
        model.setRulerWidth(366)
        model.scrub(to: quietNeedle)
        for (frame, days) in [(HistoryRulerFrame.month, 30.0), (.week, 7), (.day, 1)] {
            model.showTimelineFrame(frame)
            let bars = Double(366 / HistoryRulerCoarseDrag.scale(step: model.rulerStep, coarsest: model.rulerDetents.steps[0]).spacing)
            let mapping = model.rulerLandmarks.rulerAxis.mapping(pointsPerBar: model.rulerStep, pointCount: model.rulerPointCount)
            let center = mapping.coordinate(at: Double(model.rulerPointCount) - model.rulerPlaybackPosition), half = model.rulerStep * bars / 2
            let ruler = try XCTUnwrap(model.serverRuler)
            let start = try XCTUnwrap(ruler.time(at: mapping.index(at: center - half)))
            let end = try XCTUnwrap(ruler.time(at: mapping.index(at: center + half)))
            let shown = end.timeIntervalSince(start)
            XCTAssertEqual(shown / 86_400 / days, 1 / 0.92, accuracy: 0.12, frame.rawValue)
            XCTAssertEqual(HistoryViewFraming.frame(visible: shown * 0.92, span: model.rulerLandmarks.historySpan), frame)
            XCTAssertEqual(try XCTUnwrap(model.rulerTime).timeIntervalSince(quietNeedle), 0, accuracy: 60, "The needle stays")
        }
    }

    func testMarkerRestsAtTheLastPlaceBeforeDaysWithoutFixes() async throws {
        let model = model()
        model.setConsumerActive(true)
        defer { model.setConsumerActive(false) }
        await apply(quietHistory(), to: model)
        model.setRulerStep(1)
        model.scrub(to: quietNeedle)
        XCTAssertTrue(model.showsLastPlace)
        XCTAssertFalse(model.awaitingHistory)
        XCTAssertNil(model.selectedPoint, "No fix belongs to this time")
        let last = point(-3, first)
        XCTAssertEqual(try XCTUnwrap(model.renderPose).coordinate.latitude, last.latitude, accuracy: 1e-9)
        XCTAssertEqual(model.cameraCenter, model.renderPose?.coordinate, "The map follows the marker there")
        let ruler = try XCTUnwrap(model.serverRuler)
        let needle = try XCTUnwrap(ruler.time(at: Double(model.rulerPointCount) - model.rulerPlaybackPosition))
        XCTAssertEqual(needle.timeIntervalSince(quietNeedle), 0, accuracy: 60, "The needle does not follow the marker back")
        await apply(quietHistory(), to: model)
        XCTAssertTrue(model.showsLastPlace)
        XCTAssertEqual(try XCTUnwrap(model.rulerTime), quietNeedle)
        model.togglePlayback()
        XCTAssertTrue(model.isPlaying, "Play starts at that place")
        XCTAssertFalse(model.showsLastPlace)
        XCTAssertEqual(model.selectedPoint?.id, -3)
        model.pause()
        model.scrub(to: calendar.date(byAdding: .day, value: 41, to: first)!.addingTimeInterval(13 * 3_600))
        XCTAssertFalse(model.showsLastPlace)
        XCTAssertEqual(model.selectedPoint?.id, -412)
    }

    func testMarkerWaitsForTheLastPlaceToDownload() async throws {
        let model = model()
        model.setConsumerActive(true)
        defer { model.setConsumerActive(false) }
        await apply(quietHistory(downloaded: false), to: model)
        model.setRulerWidth(366)
        model.scrub(to: quietNeedle)
        model.showTimelineFrame(.month)
        XCTAssertNil(model.renderPose)
        XCTAssertFalse(model.showsLastPlace)
        let arrivals = model.arrivalRevision
        await apply(quietHistory(), to: model)
        XCTAssertTrue(model.showsLastPlace)
        XCTAssertEqual(model.cameraCenter, model.renderPose?.coordinate)
        XCTAssertEqual(model.arrivalRevision, arrivals + 1, "The map goes there without a drag")
    }

    func testDaysWithoutFixesSaySo() throws {
        let value = quietHistory(), points = value.points.values.flatMap { $0 }.map(\.location).sorted { $0.timestamp < $1.timestamp } + phone
        let ruler = ServerHistoryRuler(points: points, phoneStart: phone[0].timestamp, snapshot: value, now: now)
        let landmarks = HistoryLandmarks(points: points, timeline: ReplayTimeline(points: points), places: [], calendar: calendar,
                                         locale: Locale(identifier: "en_US"), ruler: ruler)
        let reader = HistoryTimelineReader(landmarks: landmarks, calendar: calendar, locale: Locale(identifier: "en_US"))
        func caption(_ level: HistoryRulerLevel, _ time: Date) throws -> HistoryTimelineCaption {
            reader.caption(for: try XCTUnwrap(reader.subject(level: level, index: landmarks.rulerIndex(at: time), time: time, live: false,
                                                             pointCount: ruler.count)))
        }
        for level in [HistoryRulerLevel.points, .stops, .days] {
            XCTAssertEqual(try caption(level, quietNeedle), .init(title: "No data", detail: "Jan 2 to Feb 10"))
        }
        XCTAssertNotEqual(try caption(.days, first.addingTimeInterval(13 * 3_600)).title, "No data")
        // The track is dashed from the last fix to the days still to download, never drawn as movement.
        let empty = try XCTUnwrap(landmarks.visibleEmptyRanges(in: 0...Double(ruler.count)).first)
        XCTAssertEqual(ruler.emptyRanges.count, 1)
        XCTAssertLessThanOrEqual(Double(empty.lowerBound), ruler.index(at: first.addingTimeInterval(86_400)))
        XCTAssertTrue(empty.contains(Int(landmarks.rulerIndex(at: quietNeedle))))
        XCTAssertNotEqual(try caption(.months, quietNeedle).title, "No data", "January has a day with fixes")
        // The totals of the second year are still to come.
        let later = first.addingTimeInterval(500 * 86_400)
        for level in [HistoryRulerLevel.months, .years] {
            XCTAssertEqual(try caption(level, later), .init(symbol: "icloud", title: "Not downloaded"))
        }
    }

    func testFixesWaitingToUploadStayOneLineOnDaysStillToDownload() throws {
        func queued(_ key: Int, _ time: Date) throws -> RecordedLocation {
            let entry: NSDictionary = ["key": "waiting-\(key)", "record": ["_type": "location", "tst": time.timeIntervalSince1970,
                                                                         "lat": 40 + Double(key) / 10_000, "lon": -73.0]]
            return try XCTUnwrap(ServerHistoryMerge.queuedPoint(entry)).location
        }
        let start = first.addingTimeInterval(9 * 3_600)
        let waiting = try (0..<300).map { try queued($0, start.addingTimeInterval(Double($0) * 60 + ($0 >= 200 ? 3_600 : 0))) }
        XCTAssertTrue(waiting.allSatisfy { ServerHistoryMerge.isRecordedHere($0.id) })
        XCTAssertTrue(ServerHistoryMerge.isRecordedHere(7)); XCTAssertFalse(ServerHistoryMerge.isRecordedHere(-7))
        let points = waiting + phone
        let ruler = ServerHistoryRuler(points: points, phoneStart: phone[0].timestamp, snapshot: snapshot(state: .notDownloaded), now: now)
        XCTAssertEqual(Array(ruler.routeBreaks), [200, 300], "Only an hour's silence and the days to download break the line")
        let route = ReplayRoutePresentation(coordinates: points.map(\.coordinate), pointIDs: points.map(\.id), position: 0,
                                            breaks: ruler.routeBreaks)
        XCTAssertLessThan(route.sections.count, 10)
    }

    func testRulerKeepsDistinctFixesSharingATimestamp() {
        let points = [point(-1, first), point(-2, first), point(1, now)]
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = points.prefix(2).map { ServerHistoryPoint(location: $0) }
        let ruler = ServerHistoryRuler(points: points, phoneStart: now, snapshot: loaded, now: now)
        XCTAssertNotEqual(ruler.sourcePositions[0], ruler.sourcePositions[1])
        XCTAssertEqual(ruler.sourcePosition(at: Double(ruler.sourcePositions[1])), 1)
        XCTAssertEqual(ruler.index(forSourcePosition: 0.5), 0.5)
    }

    func testLoadingAndUndownloadedDaysAreNotPhoneGaps() throws {
        let ruler = ServerHistoryRuler(points: phone, phoneStart: phone[0].timestamp,
                                      snapshot: snapshot(state: .loading), now: now)
        let landmarks = HistoryLandmarks(points: phone, timeline: ReplayTimeline(points: phone), places: [],
                                         calendar: calendar, ruler: ruler)
        XCTAssertEqual(landmarks.loadingDay(at: 0)?.label, "Loading…")
        XCTAssertTrue(landmarks.gaps.allSatisfy { landmarks.rulerTimestamp(at: $0.index - 1) >= phone[0].timestamp })
        XCTAssertFalse(landmarks.loadingDays.isEmpty)
        XCTAssertTrue(landmarks.timeMarks[0].count < 3_000, "No minute arrays for unloaded years")
        XCTAssertEqual(try XCTUnwrap(landmarks.loadingDays.first).day, first)
    }

    func testYearAndMonthLabelsAndFrames() {
        let ruler = ServerHistoryRuler(points: phone, phoneStart: phone[0].timestamp, snapshot: snapshot(), now: now)
        let landmarks = HistoryLandmarks(points: phone, timeline: ReplayTimeline(points: phone), places: [],
                                         calendar: calendar, ruler: ruler)
        XCTAssertTrue(landmarks.rulerFrames.contains(.month))
        XCTAssertTrue(landmarks.rulerFrames.contains(.year))
        XCTAssertEqual(landmarks.years.count, 7)
        XCTAssertGreaterThan(landmarks.months.count, 80)
        let detents = HistoryRulerCoarseDrag.Detents(tickCount: ruler.count, rulerWidth: 350)
        let interval = landmarks.rulerAxis.interval!
        let dayStep = max(2, 86_400 / interval)
        XCTAssertEqual(landmarks.rulerAxis.mapping(pointsPerBar: dayStep, pointCount: ruler.count).weight, 1,
                       accuracy: 1e-10)
        let year = landmarks.stretch(frame: .year, at: first)!
        let fit = HistoryRulerFraming.fit(year, axis: landmarks.rulerAxis, detents: detents, width: 350)
        XCTAssertGreaterThan(fit.step, 1)
        XCTAssertTrue(fit.position.isFinite)
    }

    func testADaysVisitsStayOnTheRulerUntilItsDownloadedWindowsCoverThem() throws {
        let home = ServerHistoryInterval(startedAt: first.addingTimeInterval(2 * 3_600),
                                         endedAt: first.addingTimeInterval(8 * 3_600))
        let cafe = ServerHistoryInterval(startedAt: first.addingTimeInterval(13 * 3_600),
                                         endedAt: first.addingTimeInterval(15 * 3_600))
        func fix(_ id: Int64, _ hours: Double, north: Double) -> RecordedLocation {
            .init(id: -id, timestamp: first.addingTimeInterval(hours * 3_600), latitude: 40 + north, longitude: -73)
        }
        func landmarks(_ server: [RecordedLocation], covered: ServerHistoryWindow) -> HistoryLandmarks {
            var value = ServerHistorySnapshot(firstDay: first, days: [.init(day: first, pointCount: 200, distance: 9_000,
                state: .partial, stops: [home, cafe])], calendar: calendar)
            value.points[first] = server.map { ServerHistoryPoint(location: $0) }
            value.windows[first] = [.init(window: covered, nextPage: 0, totalPages: 1, coveredUntil: covered.end)]
            let points = server + phone
            let ruler = ServerHistoryRuler(points: points, phoneStart: phone[0].timestamp, snapshot: value, now: now)
            return HistoryLandmarks(points: points, timeline: ReplayTimeline(points: points), places: [],
                                    calendar: calendar, ruler: ruler)
        }
        // The first page holds only the central hour, a drive through neither visit.
        let drive: [RecordedLocation] = (0..<30).map { fix(Int64($0 + 1), 11.5 + Double($0) / 30, north: Double($0) * 0.01) }
        let partial = landmarks(drive, covered: .init(start: first.addingTimeInterval(11.5 * 3_600),
                                                      end: first.addingTimeInterval(12.5 * 3_600)))
        XCTAssertEqual(partial.stops.map(\.arrival), [home.startedAt, cafe.startedAt],
                       "A page that does not reach a visit must not take it off the ruler")
        // Once the day is covered, the downloaded fixes' own stays replace the visits.
        let night: [RecordedLocation] = (0..<37).map { fix(Int64($0 + 100), 2 + Double($0) / 6, north: 0) }
        let afternoon: [RecordedLocation] = (0..<13).map { fix(Int64($0 + 200), 13 + Double($0) / 6, north: 0.3) }
        let day = ServerHistoryWindow(start: first, end: first.addingTimeInterval(86_400))
        let whole = landmarks(night + drive + afternoon, covered: day)
        XCTAssertEqual(whole.stops.count, 2)
        XCTAssertEqual(whole.stops.first?.arrival, home.startedAt)
        XCTAssertEqual(whole.stops.last?.arrival, cafe.startedAt)
    }

    func testCalendarLabelPrioritiesWinCollisions() {
        let frame = CGRect(x: 0, y: 0, width: 60, height: 16)
        let priorities: [HistoryRulerLabelLayout.Priority] = [.time, .gap, .started, .day, .month, .year]
        let candidates = priorities.enumerated().map { HistoryRulerLabelLayout.Candidate(id: $0.offset,
            priority: $0.element, frame: frame) }
        XCTAssertEqual(HistoryRulerLabelLayout.resolve(candidates).map(\.id), [5])
        XCTAssertEqual(HistoryRulerLabelLayout.resolve(Array(candidates.dropLast())).map(\.id), [4])
    }

    func testArrivingDayWaitsForInteractionAndPreservesNeedleTimeAndScale() async throws {
        let model = model()
        model.setConsumerActive(true)
        await apply(snapshot(), to: model)
        let needle = first.addingTimeInterval(3_600)
        model.scrub(to: needle)
        model.setRulerStep(5)
        model.beginRulerInteraction()
        let position = model.rulerPosition, revision = model.rulerInteractionRevision
        let cameraIntent = model.cameraIntentRevision, cameraCenter = model.cameraCenter
        let seconds = model.rulerSecondsPerBar, originalCount = model.rulerPointCount
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [0.0, 3_600, 7_200].enumerated().map {
            ServerHistoryPoint(location: point(-Int64($0.offset + 1), first.addingTimeInterval($0.element)))
        }
        await apply(loaded, to: model)
        XCTAssertEqual(model.rulerPointCount, originalCount)
        XCTAssertEqual(model.points.count, phone.count)
        XCTAssertEqual(model.rulerPosition, position)
        model.endRulerInteraction(cancelled: false)
        XCTAssertEqual(model.rulerTime, needle)
        XCTAssertEqual(model.rulerInteractionRevision, revision)
        XCTAssertEqual(model.rulerSecondsPerBar, seconds, accuracy: 0.001)
        XCTAssertEqual(model.selectedPoint?.id, -2)
        XCTAssertEqual(model.cameraIntentRevision, cameraIntent)
        XCTAssertEqual(model.cameraCenter, model.renderPose?.coordinate, "The map goes to a marker that history just supplied")
        XCTAssertNotNil(model.renderPose)
        XCTAssertEqual(model.points.count, phone.count + 3)
        let ruler = try XCTUnwrap(model.serverRuler)
        XCTAssertEqual(ruler.time(at: Double(model.rulerPointCount) - model.rulerPlaybackPosition), needle)
        model.setConsumerActive(false)
    }

    func testContinuousPinchUsesDisplayedResolutionBeforeCommittingItsScale() async {
        let model = model()
        model.setConsumerActive(true)
        defer { model.setConsumerActive(false) }
        await apply(snapshot(), to: model)
        model.setRulerStep(1)
        model.beginRulerInteraction()
        let detents = model.rulerDetents
        model.sendRulerScaleFrame(.init(pointsPerBar: 1, detents: detents, width: 350, interval: 86_400))
        XCTAssertEqual(model.serverResolution, .days)
        model.sendRulerScaleFrame(.init(pointsPerBar: 2, detents: detents, width: 350, interval: 86_400))
        XCTAssertEqual(model.serverResolution, .days, "Two days per bar still draws day cells, which need summaries and tracks")
        model.sendRulerScaleFrame(.init(pointsPerBar: 10, detents: detents, width: 350, interval: 86_400))
        XCTAssertEqual(model.serverResolution, .index, "Month cells need only the day index")
        XCTAssertEqual(model.rulerStep, 1, "Displayed scale must guide downloads before the gesture commits")
        model.sendRulerScaleFrame(nil)
        model.endRulerInteraction(cancelled: false)
    }

    func testPartialWindowArrivalPreservesCameraNeedleAndUnknownRulerSpans() async throws {
        let model = model()
        model.setConsumerActive(true)
        defer { model.setConsumerActive(false) }
        await apply(snapshot(), to: model)
        let needle = first.addingTimeInterval(12 * 3_600)
        model.scrub(to: needle)
        model.setRulerStep(5)
        model.beginRulerInteraction()
        let center = model.cameraCenter, intent = model.cameraIntentRevision, seconds = model.rulerSecondsPerBar
        let window = ServerHistoryWindow(start: needle.addingTimeInterval(-1800), end: needle.addingTimeInterval(1800))
        var partial = snapshot(state: .partial)
        partial.points[first] = [-1200.0, 0, 1200].enumerated().map {
            .init(location: point(-Int64($0.offset + 1), needle.addingTimeInterval($0.element)))
        }
        partial.windows[first] = [.init(window: window, nextPage: 0, totalPages: 1, coveredUntil: window.end)]
        await apply(partial, to: model)
        XCTAssertEqual(model.points.count, phone.count)
        model.endRulerInteraction(cancelled: false)
        XCTAssertEqual(model.rulerTime, needle)
        XCTAssertNil(center)
        XCTAssertEqual(model.cameraCenter, model.renderPose?.coordinate)
        XCTAssertEqual(model.cameraIntentRevision, intent)
        XCTAssertEqual(model.rulerSecondsPerBar, seconds, accuracy: 0.001)
        XCTAssertEqual(model.selectedPoint?.id, -2)
        let ruler = try XCTUnwrap(model.serverRuler)
        XCTAssertNil(ruler.loadingDay(at: ruler.index(at: needle)))
        XCTAssertNotNil(ruler.loadingDay(at: ruler.index(at: first.addingTimeInterval(60))))
        XCTAssertNotNil(ruler.loadingDay(at: ruler.index(at: first.addingTimeInterval(23 * 3_600))))
        XCTAssertEqual(ruler.loadingDays.filter { $0.day == first }.count, 2)
        XCTAssertTrue(ruler.routeBreaks.contains(3), "No route edge may join the partial day to later phone history")
        XCTAssertEqual(model.routeGeometry?.breaks, ruler.routeBreaks)
    }

    func testAFitWindowKnowsWhenItReachesHoursStillOnTheServer() async throws {
        let model = model()
        model.setConsumerActive(true)
        defer { model.setConsumerActive(false) }
        let needle = first.addingTimeInterval(12 * 3_600)
        let window = ServerHistoryWindow(start: needle.addingTimeInterval(-1800), end: needle.addingTimeInterval(1800))
        var partial = snapshot(state: .partial)
        partial.points[first] = [-1200.0, 0, 1200].enumerated().map {
            .init(location: point(-Int64($0.offset + 1), needle.addingTimeInterval($0.element)))
        }
        partial.windows[first] = [.init(window: window, nextPage: 0, totalPages: 1, coveredUntil: window.end)]
        await apply(partial, to: model)
        model.setRulerStep(1)
        model.scrub(to: needle)
        let ruler = try XCTUnwrap(model.serverRuler), position = try XCTUnwrap(model.renderPose).position
        func hold(_ pointsPerBar: Double, _ ruler: ServerHistoryRuler?) -> ReplayRulerHold {
            ReplayRulerHold(pointsPerBar: pointsPerBar, visibleBars: 60, axis: model.rulerLandmarks.rulerAxis, serverRuler: ruler)
        }
        XCTAssertEqual(ruler.loadingDay(at: ruler.index(at: first.addingTimeInterval(60)))?.label, "On Dawarich",
                       "Nothing is being requested, so the rest of the day is not loading")
        XCTAssertTrue(hold(50, ruler).reachesUnloadedDays(at: position))
        XCTAssertFalse(hold(0.001, ruler).reachesUnloadedDays(at: position), "The hour around the needle is here")
        XCTAssertFalse(hold(50, nil).reachesUnloadedDays(at: position), "The phone's own history is always complete")
    }

    func testNeedleOutrunningTheDownloadHoldsTheLastFixUntilHistoryArrives() async throws {
        let model = model()
        model.setConsumerActive(true)
        defer { model.setConsumerActive(false) }
        let needle = first.addingTimeInterval(12 * 3_600)
        let window = ServerHistoryWindow(start: needle.addingTimeInterval(-1800), end: needle.addingTimeInterval(1800))
        var partial = snapshot(state: .partial)
        partial.points[first] = [-1200.0, 0, 1200].enumerated().map {
            .init(location: point(-Int64($0.offset + 1), needle.addingTimeInterval($0.element)))
        }
        partial.windows[first] = [.init(window: window, nextPage: 0, totalPages: 1, coveredUntil: window.end)]
        await apply(partial, to: model)
        model.setRulerStep(1)
        model.scrub(to: needle)
        XCTAssertEqual(model.selectedPoint?.id, -2)
        XCTAssertFalse(model.awaitingHistory)
        let shown = try XCTUnwrap(model.renderPose), center = model.cameraCenter

        let beyond = needle.addingTimeInterval(4 * 3_600)
        model.scrub(to: beyond)
        XCTAssertNil(model.selectedPoint)
        XCTAssertTrue(model.awaitingHistory)
        XCTAssertEqual(model.renderPose?.coordinate, shown.coordinate, "The marker holds the last fix instead of vanishing")
        XCTAssertEqual(model.cameraCenter, center, "The map keeps what it was following")
        XCTAssertEqual(model.rulerTime, beyond)
        let ruler = try XCTUnwrap(model.serverRuler)
        let needleTime = try XCTUnwrap(ruler.time(at: Double(model.rulerPointCount) - model.rulerPlaybackPosition))
        XCTAssertEqual(needleTime.timeIntervalSince(beyond), 0, accuracy: 1, "The needle stays in the stretch still loading")
        let arrivals = model.arrivalRevision

        var more = partial
        let later = ServerHistoryWindow(start: beyond.addingTimeInterval(-1800), end: beyond.addingTimeInterval(1800))
        more.points[first]?.append(.init(location: point(-7, beyond)))
        more.windows[first]?.append(.init(window: later, nextPage: 0, totalPages: 1, coveredUntil: later.end))
        await apply(more, to: model)
        XCTAssertFalse(model.awaitingHistory)
        XCTAssertEqual(model.selectedPoint?.id, -7)
        XCTAssertEqual(try XCTUnwrap(model.renderPose).coordinate.latitude, point(-7, beyond).latitude, accuracy: 1e-9)
        XCTAssertEqual(model.cameraCenter, model.renderPose?.coordinate, "The map goes to the marker when its history arrives")
        XCTAssertEqual(model.arrivalRevision, arrivals + 1)
        more.points[first]?.append(.init(location: point(-8, beyond.addingTimeInterval(600))))
        await apply(more, to: model)
        XCTAssertEqual(model.arrivalRevision, arrivals + 1, "Later pages leave a placed marker's map alone")

        model.scrub(to: beyond.addingTimeInterval(3 * 3_600))
        XCTAssertTrue(model.awaitingHistory)
        model.returnToLive()
        XCTAssertFalse(model.awaitingHistory)
        XCTAssertNil(model.renderPose)
    }

    func testServerPublicationRefreshesFrameBoundsWithoutCameraIntentDuringOrAfterAFrameFit() async throws {
        for waitForFrame in [false, true] {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let phone = phone, now = now
            let model = HistoryPlaybackModel(pointLoader: { _, done in done(phone) },
                payloadLoader: { _, done in done([:]) }, places: { [] }, clock: { now },
                queueLoader: { $0([]) }, serverProjectionQueue: queue)
            model.setConsumerActive(true)
            defer { model.setConsumerActive(false) }
            var loaded = snapshot(state: .loaded)
            loaded.points[first] = [point(-1, first), point(-2, first.addingTimeInterval(7_200))]
                .map { ServerHistoryPoint(location: $0) }
            await apply(loaded, to: model)
            queue.isSuspended = true
            model.fitRuler(HistoryRulerStretch(range: 0...0, title: "All", frame: .all))
            let needle = model.rulerTime, seconds = model.rulerSecondsPerBar
            let intent = model.cameraIntentRevision, frameRevision = model.rulerFrameRevision
            let focus = model.cameraCenter
            let drain = {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    queue.addOperation { DispatchQueue.main.async { continuation.resume() } }
                }
            }
            if waitForFrame { queue.isSuspended = false; await drain() }
            let previousFrame = model.replayFrame
            let nextDay = calendar.date(byAdding: .day, value: 1, to: first)!
            loaded.points[nextDay] = [ServerHistoryPoint(location: RecordedLocation(id: -3,
                timestamp: nextDay, latitude: -20, longitude: 140))]
            let published = expectation(description: "Server publication completes")
            model.applyServerHistory(loaded) { published.fulfill() }
            queue.isSuspended = false
            await fulfillment(of: [published], timeout: 2)
            await drain()
            XCTAssertEqual(model.rulerTime, needle)
            XCTAssertEqual(model.rulerSecondsPerBar, seconds, accuracy: 0.001)
            XCTAssertEqual(model.cameraCenter, focus)
            XCTAssertEqual(model.cameraIntentRevision, intent)
            XCTAssertEqual(model.rulerFrameRevision, frameRevision)
            let frame = try XCTUnwrap(model.replayFrame)
            if let previousFrame { XCTAssertFalse(frame === previousFrame) }
            XCTAssertTrue(frame.coordinates.contains { $0.latitude < 0 },
                          "Latest bounds are available for the next explicit fit without issuing one on publication")
            let ruler = try XCTUnwrap(model.serverRuler)
            XCTAssertEqual(ruler.time(at: Double(model.rulerPointCount) - model.rulerPlaybackPosition), needle)
            XCTAssertEqual(model.serverRouteDays, [first, nextDay])
        }
    }

    func testLettingGoOfADragKeepsItsZoom() async throws {
        let model = model()
        model.setConsumerActive(true)
        model.setRulerWidth(400)
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [point(-1, first), point(-2, first.addingTimeInterval(7_200))].map { ServerHistoryPoint(location: $0) }
        await apply(loaded, to: model)
        model.fitRuler(HistoryRulerStretch(range: 0...0, title: "All", frame: .all))
        for _ in 0..<100 where model.replayFrame == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(model.replayFrame, "A chosen frame fits the map to its whole stretch")
        let step = model.rulerStep
        XCTAssertNotEqual(model.serverResolution, .points)
        model.beginRulerInteraction()
        XCTAssertNil(model.replayFrame)
        model.scrub(rulerPosition: model.rulerPlaybackPosition + 40, liveEdge: now)
        let zoom = model.rulerZoom
        model.endRulerInteraction(cancelled: false)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(model.replayFrame, "Letting go fitted the whole visible ruler and threw the map out")
        XCTAssertEqual(model.rulerStep, step)
        XCTAssertEqual(model.rulerZoom?.pointsPerBar, zoom?.pointsPerBar)
        XCTAssertNil(model.rulerZoom?.frameRange)
    }

    func testLoadingKeepsTheDirectionOfTheDragAfterItEnds() async throws {
        let source = DemandLog(), phone = phone, now = now
        let model = HistoryPlaybackModel(pointLoader: { _, done in done(phone) }, payloadLoader: { _, done in done([:]) },
            places: { [] }, clock: { now }, serverHistory: source, queueLoader: { $0([]) })
        model.setConsumerActive(true)
        model.setRulerWidth(400)
        await apply(snapshot(), to: model)
        model.beginRulerInteraction()
        model.scrub(rulerPosition: 200, liveEdge: now)
        model.scrub(rulerPosition: 260, liveEdge: now)
        model.endRulerInteraction(cancelled: false)
        XCTAssertEqual(source.ruler?.direction, -1, "Scrolled back, so the past loads before what was passed")
        XCTAssertEqual(source.ruler?.moving, false)
        model.beginRulerInteraction()
        model.scrub(rulerPosition: 240, liveEdge: now)
        model.endRulerInteraction(cancelled: false)
        XCTAssertEqual(source.ruler?.direction, 1)
        model.fitRuler(HistoryRulerStretch(range: 0...0, title: "All", frame: .all))
        XCTAssertEqual(source.ruler?.direction, 0, "A jump has no direction and loads outward both ways")
    }

    func testScrubbingNewestServerRulerPointDuringPhoneExpiryKeepsTheMatchingFix() async throws {
        var current = now
        let samples = [point(1, current.addingTimeInterval(-86_370)), point(2, current.addingTimeInterval(-30))]
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        let model = HistoryPlaybackModel(pointLoader: { after, done in done(samples.filter { $0.id > after }) },
            payloadLoader: { _, done in done([:]) }, retentionDuration: { 86_400 }, places: { [] },
            clock: { current }, queueLoader: { $0([]) }, serverProjectionQueue: queue)
        model.setConsumerActive(true)
        defer { queue.isSuspended = false; model.setConsumerActive(false) }
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [ServerHistoryPoint(location: point(-1, first))]
        await apply(loaded, to: model)
        let ruler = try XCTUnwrap(model.serverRuler)
        let position = Double(ruler.count - ruler.sourcePositions.last!)
        queue.isSuspended = true
        current = current.addingTimeInterval(120)
        model.expireOldPoints()
        model.scrub(rulerPosition: position, liveEdge: current)
        XCTAssertEqual(model.selectedPoint?.id, 2)
        XCTAssertEqual(model.renderPose?.coordinate, ReplayCoordinate(samples[1].coordinate))
        XCTAssertEqual(model.rulerTime, samples[1].timestamp)
        queue.isSuspended = false
        await apply(loaded, to: model)
        XCTAssertEqual(model.points.map(\.id), [-1, 2])
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertEqual(model.renderPose?.position, 1)
        XCTAssertEqual(model.renderPose?.coordinate, ReplayCoordinate(samples[1].coordinate))
    }

    func testAPhoneAppendLetsTheProjectionInFlightPublishAndJoinsTheNextOne() async throws {
        var samples = phone
        let current = now
        var cursors: [Int64] = []
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        let model = HistoryPlaybackModel(pointLoader: { after, done in
            cursors.append(after)
            done(samples.filter { $0.id > after })
        }, payloadLoader: { _, done in done([:]) }, places: { [] }, landmarkClock: { 0 }, clock: { current },
           queueLoader: { $0([]) }, serverProjectionQueue: queue)
        model.setConsumerActive(true)
        defer { queue.isSuspended = false; model.setConsumerActive(false) }
        await apply(snapshot(), to: model)
        queue.isSuspended = true
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [ServerHistoryPoint(location: point(-1, first))]
        let placed = expectation(description: "Projection finished")
        model.applyServerHistory(loaded) { placed.fulfill() }
        samples.append(point(3, current))
        model.reload()
        queue.isSuspended = false
        await fulfillment(of: [placed], timeout: 2)
        XCTAssertEqual(model.points.map(\.id), [-1, 1, 2], "A fix must not hold back the downloaded day")
        // The queue cursor has advanced; another incremental read cannot recover an overwritten fix.
        model.reload()
        XCTAssertEqual(cursors.last, 3)
        model.refreshLandmarks()
        for _ in 0..<200 where model.points.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.points.map(\.id), [-1, 1, 2, 3], "The fix joins the next build without another snapshot")
        await apply(loaded, to: model)
        XCTAssertEqual(model.points.map(\.id), [-1, 1, 2, 3])
        XCTAssertEqual(model.liveRulerGeometry.pointIDs, model.points.map(\.id))
    }

    func testPhoneExpiryInvalidatesACompletedProjectionWaitingForInteraction() async {
        var current = now
        let samples = [point(1, current.addingTimeInterval(-86_370)), point(2, current.addingTimeInterval(-30))]
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        let model = HistoryPlaybackModel(pointLoader: { after, done in done(samples.filter { $0.id > after }) },
            payloadLoader: { _, done in done([:]) }, retentionDuration: { 86_400 }, places: { [] },
            clock: { current }, queueLoader: { $0([]) }, serverProjectionQueue: queue)
        model.setConsumerActive(true)
        defer { queue.isSuspended = false; model.setConsumerActive(false) }
        await apply(snapshot(), to: model)
        let previous = model.serverRuler
        model.beginRulerInteraction()
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [ServerHistoryPoint(location: point(-1, first))]
        await apply(loaded, to: model)
        XCTAssertTrue(model.serverRuler === previous)
        queue.isSuspended = true
        current = current.addingTimeInterval(120)
        model.expireOldPoints()
        model.endRulerInteraction(cancelled: false)
        XCTAssertTrue(model.serverRuler === previous, "Expiry must discard the completed pre-expiry projection too")
        queue.isSuspended = false
        await apply(loaded, to: model)
        XCTAssertEqual(model.points.map(\.id), [-1, 2])
    }

    func testPhoneAppendKeepsCompleteServerPresentationUntilReplacementPublishes() async throws {
        var samples = phone
        let current = now
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        let model = HistoryPlaybackModel(pointLoader: { after, done in done(samples.filter { $0.id > after }) },
            payloadLoader: { _, done in done([:]) }, places: { [] }, landmarkClock: { 0 }, clock: { current },
            queueLoader: { $0([]) }, serverProjectionQueue: queue)
        model.setConsumerActive(true)
        defer { queue.isSuspended = false; model.setConsumerActive(false) }
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [ServerHistoryPoint(location: point(-1, first)),
                               ServerHistoryPoint(location: point(-2, first.addingTimeInterval(60)))]
        await apply(loaded, to: model)
        model.scrub(to: samples[0].timestamp)
        let ids = model.points.map(\.id)
        let route = try XCTUnwrap(model.routeGeometry)
        let live = model.liveRulerGeometry
        let landmarks = model.landmarks
        let pose = model.renderPose
        queue.isSuspended = true
        samples.append(point(3, current))
        model.reload()
        XCTAssertEqual(model.points.map(\.id), ids)
        XCTAssertTrue(model.routeGeometry === route, "A map read must not rebuild downloaded geometry on the main actor")
        XCTAssertTrue(model.liveRulerGeometry === live)
        XCTAssertTrue(model.landmarks === landmarks)
        XCTAssertEqual(model.renderPose, pose)
        model.refreshLandmarks()
        XCTAssertTrue(model.routeGeometry === route, "Keep the complete presentation while the utility build is pending")
        queue.isSuspended = false
        await apply(loaded, to: model)
        XCTAssertEqual(model.points.map(\.id), ids + [3])
        XCTAssertEqual(model.routeGeometry?.pointIDs, ids + [3])
        XCTAssertEqual(model.liveRulerGeometry.pointIDs, ids + [3])
        XCTAssertEqual(model.landmarks.timestamps, model.points.map(\.timestamp))
        XCTAssertFalse(model.routeGeometry === route)
        XCTAssertEqual(model.selectedPoint?.id, 1)
        XCTAssertEqual(model.renderPose, pose)
    }

    func testDayAccessSummaryAndPlaybackDropsToFineScale() async {
        let model = model()
        model.setConsumerActive(true)
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [ServerHistoryPoint(location: point(-1, first.addingTimeInterval(3_600))),
                               ServerHistoryPoint(location: point(-2, first.addingTimeInterval(7_200)))]
        await apply(loaded, to: model)
        XCTAssertEqual(model.firstServerDay, first)
        XCTAssertEqual(model.serverDaySummary(on: first)?.distance, 1_200)
        let perDay = await model.serverPoints(on: first)
        XCTAssertEqual(perDay.map(\.id), [-1, -2])
        model.goTo(first.addingTimeInterval(3_600))
        model.setRulerStep(model.rulerDetents.steps[0])
        XCTAssertGreaterThanOrEqual(model.rulerSecondsPerBar, 86_400)
        model.togglePlayback()
        XCTAssertEqual(model.rulerStep, 1)
        XCTAssertTrue(model.isPlaying)
        model.pause()
        model.setConsumerActive(false)
    }

    func testRemovingServerSnapshotKeepsPhoneHistory() async {
        let model = model()
        model.setConsumerActive(true)
        var loaded = snapshot(state: .loaded)
        loaded.points[first] = [ServerHistoryPoint(location: point(-1, first))]
        await apply(loaded, to: model)
        model.retentionDidChange()
        XCTAssertTrue(model.points.contains { $0.id == -1 }, "Phone expiry cannot prune server cache points")
        await apply(.init(), to: model)
        XCTAssertNil(model.serverRuler)
        XCTAssertEqual(model.points.map(\.id), phone.map(\.id))
        XCTAssertNil(model.firstServerDay)
        model.setConsumerActive(false)
    }

    func testWithoutDawarichKeepsOriginalPhonePath() async {
        var queueReads = 0
        let phone = phone, now = now
        let model = HistoryPlaybackModel(pointLoader: { _, done in done(phone) }, payloadLoader: { _, done in done([:]) }, places: { [] }, clock: { now },
            serverHistory: nil, queueLoader: { done in queueReads += 1; done([]) })
        model.setConsumerActive(true)
        await apply(.init(), to: model)
        XCTAssertNil(model.serverRuler)
        XCTAssertEqual(model.rulerPointCount, phone.count)
        XCTAssertEqual(model.points.map(\.id), phone.map(\.id))
        XCTAssertEqual(queueReads, 0)
        model.setConsumerActive(false)
    }

    func testClearServerHistoryDeletesCacheAndSize() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(String(repeating: "a", count: 64))
        try await cache.setFirstPointDate(first)
        try await cache.storeDays(snapshot().days)
        try await cache.storePoints([.init(location: point(-1, first))], on: first)
        let store = ServerHistoryStore(cache: cache)
        await store.refreshStorageSize()
        XCTAssertGreaterThan(store.storageBytes, 0)
        await store.clear()
        XCTAssertEqual(store.storageBytes, 0)
        XCTAssertFalse(store.available)
        XCTAssertNil(store.errorMessage)
        let days = try await cache.days()
        let first = try await cache.firstPointDate()
        XCTAssertTrue(days.isEmpty)
        XCTAssertNil(first)
    }
}

@MainActor
private final class DemandLog: ServerHistorySource {
    var snapshot = ServerHistorySnapshot()
    private(set) var ruler: ServerHistoryDemand?
    func request(_ demand: ServerHistoryDemand?, source: ServerHistoryRequestSource) { if source == .ruler { ruler = demand } }
    func requestDays(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource) {}
    func points(on date: Date) async -> [RecordedLocation] { [] }
    func requestStopNames(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource) {}
    func requestTracks(in range: ClosedRange<Date>) {}
    func cancelPointRequests() {}
    func cancelTrackRequests() {}
}

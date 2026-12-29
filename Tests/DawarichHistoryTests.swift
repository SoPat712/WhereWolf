import XCTest
@testable import WhereWolf

final class DawarichHistoryTests: XCTestCase {
    override func tearDown() {
        HistoryTestProtocol.handler = nil
        super.tearDown()
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func client(version: String = "1.20.0") throws -> DawarichHistoryClient {
        let server = try XCTUnwrap(DawarichServer(endpoint: "https://wherewolf.test/prefix/api/v1/overland/batches", token: "fixture-history-key"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HistoryTestProtocol.self]
        return DawarichHistoryClient(server: server, headers: ["X-Proxy": "fixture-proxy"], version: version, configuration: configuration)
    }

    private func point(id: Int = 17, at timestamp: Date) -> [String: Any] {
        ["id": id, "latitude": "40.1", "longitude": "-73.2", "timestamp": timestamp.timeIntervalSince1970,
         "velocity": 36, "accuracy": 5, "altitude": 20, "battery": 80, "tracker_id": "fixture-device"]
    }

    func testUnauthenticatedSignatureCannotEnableHistory() throws {
        let url = URL(string: "https://wherewolf.test/api/v1/health")!
        for signature in ["unauthenticated", "not authenticated", "Hey, I'm alive!"] {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["X-Dawarich-Response": signature, "X-Dawarich-Version": "1.20.0"])!
            XCTAssertTrue(DawarichServer.classify(response) == .dawarich(version: "1.20.0", authenticated: false, account: nil))
        }
    }

    func testUnknownAndOlderVersionsNeverRequest() async throws {
        HistoryTestProtocol.handler = { mock in
            XCTFail("Unsupported version must not send history requests")
            mock.respond(status: 500, object: [:])
        }
        for version in ["", "unknown", "1.19.9", "0.99.0", "2.0.0", "1.20", "1.20.0-beta", "1.20.0+dev"] {
            do {
                _ = try await client(version: version).firstPointDate()
                XCTFail("Expected unsupported history")
            } catch { XCTAssertTrue(error as? DawarichHistoryError == .unsupportedVersion) }
        }
        XCTAssertTrue(DawarichHistoryClient.supports(version: "1.20.0"))
        XCTAssertTrue(DawarichHistoryClient.supports(version: "v1.22.0"))
    }

    func testFirstPointUsesBearerPrefixHeadersAndOneAscendingPoint() async throws {
        let timestamp = date("2014-05-20T13:00:00Z")
        HistoryTestProtocol.handler = { mock in
            let request = mock.request
            XCTAssertEqual(request.url?.path, "/prefix/api/v1/points")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-history-key")
            XCTAssertTrue(request.value(forHTTPHeaderField: "X-Proxy") == "fixture-proxy")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.httpBody)
            let query = mock.query
            XCTAssertEqual(query["per_page"], "1")
            XCTAssertNil(query["slim"], "Replay needs accuracy, altitude and battery, which slim omits")
            XCTAssertEqual(query["page"], "1")
            XCTAssertEqual(query["order"], "asc")
            XCTAssertEqual(query["mask_privacy_zones"], "true")
            XCTAssertNil(query["api_key"])
            XCTAssertNil(query["start_at"])
            mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "10"], object: [self.point(at: timestamp)])
        }
        let first = try await client().firstPointDate()
        XCTAssertEqual(first, timestamp)
    }

    func testPointsPaginationUsesLocalDayAndPreservesMetersPerSecondVelocity() async throws {
        let day = date("2026-03-08T05:00:00Z")
        let requests = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            requests.increment()
            XCTAssertEqual(mock.query["start_at"], "2026-03-08T05:00:00Z")
            XCTAssertEqual(mock.query["end_at"], "2026-03-09T03:59:59Z")
            XCTAssertEqual(mock.query["per_page"], "1000")
            XCTAssertNil(mock.query["slim"], "Accuracy, altitude and battery come only with full rows")
            XCTAssertEqual(mock.query["order"], "asc")
            XCTAssertEqual(mock.query["mask_privacy_zones"], "true")
            let page = Int(mock.query["page"]!)!
            mock.respond(headers: ["X-Current-Page": String(page), "X-Total-Pages": "2"],
                         object: [self.point(id: page, at: day.addingTimeInterval(Double(page) * 60))])
        }
        let points = try await client().points(on: day, calendar: calendar)
        XCTAssertEqual(requests.value, 2)
        XCTAssertEqual(points.map(\.location.id), [-1, -2])
        XCTAssertEqual(points.first?.payload?.speed, 36)
        XCTAssertEqual(points.first?.payload?.battery, "80%")
        XCTAssertTrue(points.first?.location.latitude == 40.1 && points.first?.location.longitude == -73.2)
    }

    func testDownloadedPointsHoldOnlyTheirOwnBytes() async throws {
        let day = date("2026-03-08T05:00:00Z")
        HistoryTestProtocol.handler = { mock in
            mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"], object: [self.point(id: 1, at: day.addingTimeInterval(60))])
        }
        let points = try await client().points(on: day, calendar: calendar)
        let raw = try XCTUnwrap(points.first?.payload?.rawJSON)
        XCTAssertGreaterThan(raw.count, 64)
        XCTAssertLessThan(raw.withUnsafeBytes { malloc_size($0.baseAddress!) }, 1_024)
    }

    func testWindowPageCheckpointExcludesItsLastSharedSecondUntilComplete() async throws {
        let start = date("2026-05-01T12:00:00Z"), end = date("2026-05-01T13:00:00Z")
        let window = ServerHistoryWindow(start: start, end: end)
        HistoryTestProtocol.handler = { mock in
            XCTAssertEqual(mock.query["slim"], "true", "The trail reads coordinates, times and speeds only")
            XCTAssertEqual(mock.query["per_page"], "5000")
            XCTAssertEqual(mock.query["mask_privacy_zones"], "true")
            XCTAssertEqual(mock.query["end_at"], "2026-05-01T12:59:59Z")
            mock.respond(headers: ["X-Current-Page": mock.query["page"]!, "X-Total-Pages": "2"],
                         object: [self.point(id: Int(mock.query["page"]!)!, at: start.addingTimeInterval(60))])
        }
        for version in ["1.20.0", "1.22.0"] {
            let client = try client(version: version)
            let first = try await client.pointPage(in: window)
            XCTAssertEqual(first.progress.nextPage, 2)
            XCTAssertEqual(first.progress.coveredUntil, start.addingTimeInterval(60))
            XCTAssertFalse(first.progress.coverage.contains(start.addingTimeInterval(60)))
            let last = try await client.pointPage(in: window, page: 2, expectedPages: 2)
            XCTAssertEqual(last.progress.nextPage, 0)
            XCTAssertEqual(last.progress.coveredUntil, end)
        }
    }

    func testRecordedVelocityUsesServerMetersPerSecondForHighwaySpeeds() async throws {
        let day = date("2026-07-04T04:00:00Z")
        let speeds: [Any] = [31.2928, "22.352", 0, -1, true, NSNull(), "not-a-speed"]
        HistoryTestProtocol.handler = { mock in
            let rows = speeds.enumerated().map { index, speed -> [String: Any] in
                var row = self.point(id: index + 1, at: day.addingTimeInterval(Double(index) * 60))
                row["velocity"] = speed
                return row
            }
            mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"], object: rows)
        }
        let points = try await client().points(on: day, calendar: calendar)
        XCTAssertEqual(points[0].payload?.speed, 31.2928)
        XCTAssertEqual(points[1].payload?.speed, 22.352)
        XCTAssertEqual(ReplayStatus.speedText(try XCTUnwrap(points[0].payload?.speed), metric: false), "70.0 mph")
        XCTAssertEqual(ReplayStatus.speedText(try XCTUnwrap(points[1].payload?.speed), metric: false), "50.0 mph")
        XCTAssertEqual(points[2].payload?.speed, 0)
        XCTAssertTrue(points.dropFirst(3).allSatisfy { $0.payload?.speed == nil })
    }

    func testSummaryRequestsOnlyStatisticsWithoutBoundaryPointsOrTimeline() async throws {
        let calls = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            calls.increment()
            XCTAssertEqual(mock.request.url?.path, "/prefix/api/v1/maps/statistics")
            XCTAssertNil(mock.query["slim"])
            XCTAssertNil(mock.query["per_page"])
            mock.respond(object: ["points": 20000, "distance_meters": 5000])
        }
        let summary = try await client().summary(on: date("2026-05-01T12:00:00Z"), calendar: calendar)
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(summary.pointCount, 20000)
        XCTAssertNil(summary.firstTimestamp)
        XCTAssertTrue(summary.hasSummary)
    }

    func testServerTripsKeepTheirModeAndLeaveOutDriftAndTracksBegunEarlier() async throws {
        let start = date("2026-05-01T04:00:00Z"), end = date("2026-06-01T04:00:00Z")
        func track(_ id: Int, _ offset: TimeInterval, minutes: Double, distance: Any?, mode: Any?) -> [String: Any] {
            let from = start.addingTimeInterval(offset), format = ISO8601DateFormatter()
            var properties: [String: Any] = ["id": id, "start_at": format.string(from: from),
                                             "end_at": format.string(from: from.addingTimeInterval(minutes * 60))]
            properties["distance"] = distance; properties["dominant_mode"] = mode
            return ["type": "Feature", "geometry": NSNull(), "properties": properties]
        }
        HistoryTestProtocol.handler = { mock in
            XCTAssertEqual(mock.request.url?.path, "/prefix/api/v1/tracks")
            XCTAssertEqual(mock.query["start_at"], "2026-05-01T04:00:00Z")
            XCTAssertEqual(mock.query["end_at"], "2026-06-01T03:59:59Z")
            let first = mock.query["page"] == "1"
            mock.respond(headers: ["X-Current-Page": mock.query["page"]!, "X-Total-Pages": "2"], object: [
                "type": "FeatureCollection",
                "features": first ? [track(1, 3_600, minutes: 20, distance: 9_000, mode: "driving"),
                                     track(2, 9_000, minutes: 30, distance: 60, mode: "walking"),
                                     track(3, 12_000, minutes: 90, distance: 400, mode: "stationary")]
                    : [track(1, 3_600, minutes: 20, distance: 9_000, mode: "driving"),
                       track(4, 90_000, minutes: 10, distance: nil, mode: nil),
                       track(5, -600, minutes: 20, distance: 5_000, mode: "cycling")]])
        }
        let trips = try await client().trips(in: DateInterval(start: start, end: end))
        XCTAssertEqual(trips.map(\.id), [4, 1])
        XCTAssertEqual(trips.map(\.name), ["Trip", TripModeStore.name("car")])
        XCTAssertEqual(trips.last?.distance, 9_000)
    }

    func testRecordedTripsWinOverTheSameServerTrip() {
        let start = date("2026-05-01T12:00:00Z")
        func found(_ id: Int64, _ offset: TimeInterval, _ minutes: Double) -> DawarichTrip {
            DawarichTrip(id: id, mode: "driving", start: start.addingTimeInterval(offset),
                         end: start.addingTimeInterval(offset + minutes * 60), distance: 8_000)
        }
        let recorded = TripSummary(mode: "car", start: start, end: start.addingTimeInterval(1_800), distance: 9_000, topSpeed: nil, climb: nil)
        let rows = TripRow.merged(recorded: [recorded], server: [found(1, 120, 25), found(2, 1_700, 20), found(3, 86_400, 5)])
        XCTAssertEqual(rows.map(\.id), ["dawarich-3", "dawarich-2", TripRow(recorded).id])
        XCTAssertEqual(rows.map(\.fromServer), [true, true, false])
    }

    @MainActor func testServerTripListPassesQuietMonthsAndRetriesTheMonthThatFailed() async {
        let now = date("2026-05-15T12:00:00Z"), first = date("2026-01-10T05:00:00Z")
        var asked: [DateInterval] = [], fails = true
        let list = DawarichTripList(calendar: calendar, clock: { now }) { interval in
            asked.append(interval)
            if interval.start < self.date("2026-04-01T04:00:00Z") {
                if fails { throw DawarichHistoryError.unavailable }
                guard interval.start == first else { return [] }
            }
            return [DawarichTrip(id: Int64(asked.count), mode: "driving", start: interval.start,
                                 end: interval.start.addingTimeInterval(600), distance: 5_000)]
        }
        func settle() async { while list.loading { await Task.yield() } }
        list.open(firstDay: first)
        await settle()
        XCTAssertEqual(asked, [DateInterval(start: date("2026-05-01T04:00:00Z"), end: now)])
        list.more(); await settle()
        XCTAssertEqual(list.trips.count, 2)
        list.more(); await settle()
        XCTAssertTrue(list.failed)
        XCTAssertFalse(list.finished)
        fails = false
        list.more(); await settle()
        XCTAssertFalse(list.failed)
        XCTAssertTrue(list.finished, "March and February are empty, and January reaches the first day")
        XCTAssertEqual(list.trips.count, 3)
        XCTAssertEqual(asked.last?.start, first)
        let count = asked.count
        list.more(); await settle()
        XCTAssertEqual(asked.count, count)
    }

    func testLaterPageFailureReturnsNoPartialDay() async throws {
        let day = date("2026-11-01T04:00:00Z")
        HistoryTestProtocol.handler = { mock in
            XCTAssertEqual(mock.query["end_at"], "2026-11-02T04:59:59Z")
            if mock.query["page"] == "1" {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "2"], object: [self.point(at: day)])
            } else { mock.respond(status: 401, object: ["error": "fixture"]) }
        }
        do {
            _ = try await client().points(on: day, calendar: calendar)
            XCTFail("Expected all-or-nothing day failure")
        } catch { XCTAssertTrue(error as? DawarichHistoryError == .authentication) }
    }

    func testChangingPageCountAndConflictingDuplicateIDsFailWholeDay() async throws {
        let day = date("2026-05-01T04:00:00Z")
        for changingPages in [true, false] {
            HistoryTestProtocol.handler = { mock in
                let page = mock.query["page"]!
                let total = changingPages && page == "2" ? "3" : "2"
                mock.respond(headers: ["X-Current-Page": page, "X-Total-Pages": total],
                             object: [self.point(at: day.addingTimeInterval(page == "2" ? 60 : 0))])
            }
            do {
                _ = try await client().points(on: day, calendar: calendar)
                XCTFail("Expected inconsistent page failure")
            } catch { XCTAssertTrue(error as? DawarichHistoryError == .invalidResponse) }
        }
    }

    func testIdenticalPageOverlapIsDeduplicatedByServerID() async throws {
        let day = date("2026-05-01T04:00:00Z")
        HistoryTestProtocol.handler = { mock in
            mock.respond(headers: ["X-Current-Page": mock.query["page"]!, "X-Total-Pages": "2"],
                         object: [self.point(at: day)])
        }
        let points = try await client().points(on: day, calendar: calendar)
        XCTAssertEqual(points.count, 1)
    }

    func testMissingPaginationCannotMarkDayComplete() async throws {
        HistoryTestProtocol.handler = { $0.respond(object: []) }
        do {
            _ = try await client().points(on: date("2026-05-01T04:00:00Z"), calendar: calendar)
            XCTFail("Missing pagination must fail")
        } catch { XCTAssertTrue(error as? DawarichHistoryError == .invalidResponse) }
    }

    func testEmptyDayHasZeroPages() async throws {
        HistoryTestProtocol.handler = { $0.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "0"], object: []) }
        let points = try await client().points(on: date("2026-05-01T04:00:00Z"), calendar: calendar)
        XCTAssertTrue(points.isEmpty)
    }

    func testLocalDayCountsUseExactStatisticsAndRebucketTimelineIntervals() async throws {
        let start = date("2026-03-08T05:00:00Z")
        let end = date("2026-03-09T04:00:00Z")
        let calls = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            calls.increment()
            if mock.request.url?.path == "/prefix/api/v1/timeline" {
                XCTAssertEqual(mock.query["distance_unit"], "km")
                XCTAssertEqual(mock.query["mask_privacy_zones"], "true")
                // An account-local date cannot be used as the device-local date.
                mock.respond(object: ["days": [["date": "2026-03-07", "summary": ["total_distance": 9999], "entries": [
                    ["type": "visit", "name": "Fixture Place", "started_at": "2026-03-08T04:00:00Z", "ended_at": "2026-03-09T06:00:00Z"]
                ]]]])
            } else if mock.request.url?.path == "/prefix/api/v1/points" {
                XCTAssertEqual(mock.query["per_page"], "1")
                XCTAssertEqual(mock.query["page"], "1")
                XCTAssertEqual(mock.query["mask_privacy_zones"], "true")
                XCTAssertEqual(mock.query["start_at"], "2026-03-08T05:00:00Z")
                XCTAssertEqual(mock.query["end_at"], "2026-03-09T03:59:59Z")
                let timestamp = mock.query["order"] == "asc" ? start.addingTimeInterval(60) : end.addingTimeInterval(-60)
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "7"], object: [self.point(at: timestamp)])
            } else {
                XCTAssertEqual(mock.request.url?.path, "/prefix/api/v1/maps/statistics")
                if mock.query["start_at"] == "2026-03-08T05:00:00Z" {
                    XCTAssertEqual(mock.query["end_at"], "2026-03-09T03:59:59Z")
                    mock.respond(object: ["points": 7, "distance_meters": 1200.5])
                } else {
                    XCTAssertEqual(mock.query["start_at"], "2026-03-09T04:00:00Z")
                    XCTAssertEqual(mock.query["end_at"], "2026-03-10T03:59:59Z")
                    mock.respond(object: ["points": 0, "distance_meters": 0])
                }
            }
        }
        let days = try await client().days(from: start, through: end, calendar: calendar)
        XCTAssertEqual(calls.value, 5)
        XCTAssertEqual(days.map(\.pointCount), [7, 0])
        XCTAssertEqual(days.map(\.distance), [1200.5, 0])
        XCTAssertEqual(days.map(\.day), [start, end])
        XCTAssertEqual(days.first?.stops.first?.startedAt, start)
        XCTAssertEqual(days.first?.stops.first?.endedAt, end)
        XCTAssertTrue(days.first?.stops.first?.name == "Fixture Place")
        XCTAssertTrue(days.allSatisfy { $0.state == .notDownloaded })
        XCTAssertEqual(days.first?.firstTimestamp, start.addingTimeInterval(60))
        XCTAssertEqual(days.first?.lastTimestamp, end.addingTimeInterval(-60))
        XCTAssertNil(days.last?.firstTimestamp)
        XCTAssertNil(days.last?.lastTimestamp)
    }

    func testDayIndexRejectsFirstPointOutsideItsLocalDay() async throws {
        let day = date("2026-03-08T05:00:00Z")
        HistoryTestProtocol.handler = { mock in
            switch mock.request.url?.path {
            case "/prefix/api/v1/timeline": mock.respond(object: ["days": []])
            case "/prefix/api/v1/maps/statistics": mock.respond(object: ["points": 1, "distance_meters": 0])
            default:
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                             object: [self.point(at: day.addingTimeInterval(-1))])
            }
        }
        do {
            _ = try await client().days(from: day, through: day, calendar: calendar)
            XCTFail("A boundary outside the requested day must not enter the index")
        } catch { XCTAssertTrue(error as? DawarichHistoryError == .invalidResponse) }
    }

    func testTimelineChunksNeverExceed31ElapsedDays() async throws {
        let start = date("2026-10-15T04:00:00Z")
        let end = date("2026-11-15T05:00:00Z")
        let timelineCalls = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            if mock.request.url?.path == "/prefix/api/v1/timeline" {
                timelineCalls.increment()
                let formatter = ISO8601DateFormatter()
                let from = formatter.date(from: mock.query["start_at"]!)!
                let through = formatter.date(from: mock.query["end_at"]!)!
                XCTAssertLessThan(through.timeIntervalSince(from), 31 * 24 * 60 * 60)
                mock.respond(object: ["days": []])
            } else { mock.respond(object: ["points": 0, "distance_meters": 0]) }
        }
        let days = try await client().days(from: start, through: end, calendar: calendar)
        XCTAssertEqual(days.count, 32)
        XCTAssertEqual(timelineCalls.value, 2)
    }

    func testRetryAfterSecondsDateAndExponentialFloor() {
        let url = URL(string: "https://wherewolf.test")!
        let now = date("2026-11-12T12:00:00Z")
        func response(_ value: String?) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: value.map { ["Retry-After": $0] })!
        }
        XCTAssertEqual(DawarichHistoryRetry.delay(response: response("7"), attempt: 0, now: now), 7)
        XCTAssertEqual(DawarichHistoryRetry.delay(response: response("Thu, 12 Nov 2026 12:00:12 GMT"), attempt: 0, now: now), 12)
        XCTAssertEqual(DawarichHistoryRetry.delay(response: response(nil), attempt: 2, now: now), 4)
        XCTAssertEqual(DawarichHistoryRetry.delay(response: response("invalid"), attempt: 1, now: now), 2)
    }

    func testRateLimitRetriesBeforeReturningFirstPoint() async throws {
        let calls = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            let number = calls.increment()
            if number == 1 { mock.respond(status: 429, headers: ["Retry-After": "0"], object: [:]) }
            else { mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "0"], object: []) }
        }
        let result = try await client().firstPointDate()
        XCTAssertNil(result)
        XCTAssertEqual(calls.value, 2)
    }

    func testOffServerRedirectAndPrefixEscapeAreRejected() throws {
        let delegate = DawarichHistoryRedirectDelegate(root: URL(string: "https://wherewolf.test/prefix")!)
        XCTAssertTrue(delegate.permits(URL(string: "https://wherewolf.test/prefix/api/v1/points")!))
        XCTAssertTrue(delegate.permits(URL(string: "https://wherewolf.test:443/prefix/api/v1/points")!))
        for value in ["http://wherewolf.test/prefix/api/v1/points", "https://other.wherewolf.test/prefix/api/v1/points",
                      "https://wherewolf.test:8443/prefix/api/v1/points", "https://wherewolf.test/prefix-other/api/v1/points",
                      "https://wherewolf.test/api/v1/points", "https://fixture@wherewolf.test/prefix/api/v1/points",
                      "https://wherewolf.test/prefix/../api/v1/points", "https://wherewolf.test/prefix/%2e%2e/api/v1/points"] {
            XCTAssertFalse(delegate.permits(URL(string: value)!))
        }
    }

    func testCancellationStopsPendingDayAndReturnsNoPoints() async throws {
        let started = expectation(description: "History request started")
        let stopped = expectation(description: "History request cancelled")
        HistoryTestProtocol.handler = { mock in
            mock.onStop = { stopped.fulfill() }
            started.fulfill()
        }
        let client = try client()
        let task = Task { try await client.points(on: self.date("2026-05-01T04:00:00Z"), calendar: self.calendar) }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        await fulfillment(of: [stopped], timeout: 2)
    }

    func testCancellationDuringBackoffDoesNotRetry() async throws {
        let requested = expectation(description: "Server rate limited request")
        let calls = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            calls.increment()
            mock.respond(status: 429, headers: ["Retry-After": "3600"], object: [:])
            requested.fulfill()
        }
        let client = try client()
        let task = Task { try await client.firstPointDate() }
        await fulfillment(of: [requested], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(calls.value, 1)
    }

    func testIdenticalPendingRequestsCoalesce() async throws {
        let entered = expectation(description: "All consumers started")
        entered.expectedFulfillmentCount = 8
        let requested = expectation(description: "Shared network request started")
        let calls = HistoryTestCounter()
        HistoryTestProtocol.handler = { _ in
            if calls.increment() == 1 { requested.fulfill() }
        }
        let client = try client()
        let tasks = (0..<8).map { _ in
            Task {
                entered.fulfill()
                return try await client.firstPointDate()
            }
        }
        await fulfillment(of: [entered, requested], timeout: 2)
        tasks.forEach { $0.cancel() }
        for task in tasks {
            do { _ = try await task.value; XCTFail("Expected cancellation") }
            catch { XCTAssertTrue(error is CancellationError) }
        }
        XCTAssertEqual(calls.value, 1)
    }

    func testDistinctDayRequestsHaveAtMostTwoInFlight() async throws {
        let entered = expectation(description: "All day consumers started")
        entered.expectedFulfillmentCount = 8
        let requested = expectation(description: "Two network requests started")
        requested.expectedFulfillmentCount = 2
        let calls = HistoryTestCounter()
        let activity = HistoryTestActivity()
        HistoryTestProtocol.handler = { mock in
            activity.start()
            mock.onStop = { activity.stop() }
            if calls.increment() <= 2 { requested.fulfill() }
        }
        let client = try client()
        let day = date("2026-05-01T04:00:00Z")
        let calendar = self.calendar
        let tasks = (0..<8).map { offset in
            Task {
                entered.fulfill()
                return try await client.points(on: day.addingTimeInterval(Double(offset) * 86400), calendar: calendar)
            }
        }
        await fulfillment(of: [entered, requested], timeout: 2)
        tasks.forEach { $0.cancel() }
        for task in tasks {
            do { _ = try await task.value; XCTFail("Expected cancellation") }
            catch { XCTAssertTrue(error is CancellationError) }
        }
        XCTAssertLessThanOrEqual(activity.maximum, 2)
    }

    func testOptionalNamesLeaveOneTransportSlotForNeedleWork() async throws {
        let namesStarted = expectation(description: "Optional names started")
        let pointStarted = expectation(description: "Needle request bypassed optional backlog")
        let names = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            if mock.request.url?.path == "/prefix/api/v1/places" {
                if names.increment() == 1 { namesStarted.fulfill() }
            } else {
                XCTAssertEqual(names.value, 1)
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "0"], object: [])
                pointStarted.fulfill()
            }
        }
        let client = try client()
        let optional = (1...2).map { page in
            Task { try await client.get("/api/v1/places", [.init(name: "page", value: String(page))]) }
        }
        await fulfillment(of: [namesStarted], timeout: 2)
        let needle = Task { try await client.firstPointDate() }
        await fulfillment(of: [pointStarted], timeout: 2)
        let result = try await needle.value
        XCTAssertNil(result)
        optional.forEach { $0.cancel() }
        for task in optional { _ = try? await task.value }
    }

    func testNetworkErrorsAreSanitized() async throws {
        HistoryTestProtocol.handler = { mock in
            let error = NSError(domain: NSURLErrorDomain, code: URLError.badServerResponse.rawValue,
                                userInfo: [NSURLErrorFailingURLStringErrorKey: "https://wherewolf.test/fixture-sensitive"])
            mock.client?.urlProtocol(mock, didFailWithError: error)
        }
        do { _ = try await client().firstPointDate(); XCTFail("Expected network error") }
        catch {
            XCTAssertTrue(error as? DawarichHistoryError == .network)
            XCTAssertFalse(error.localizedDescription.contains("wherewolf.test"))
            XCTAssertFalse(error.localizedDescription.contains("fixture-sensitive"))
        }
    }
}

final class ServerHistoryCacheTests: XCTestCase {
    private var directory: URL!
    private let identity = String(repeating: "a", count: 64)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ServerHistoryTests-" + UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func day(_ offset: Int) -> Date { Date(timeIntervalSince1970: 1_700_006_400 + Double(offset) * 86400) }
    private func point(_ id: Int64, on day: Date) -> ServerHistoryPoint {
        ServerHistoryPoint(location: RecordedLocation(id: -id, timestamp: day.addingTimeInterval(60), latitude: 40.1, longitude: -73.2),
                           payload: RecordedPayload(format: "Dawarich", speed: 10, accuracy: 5, altitude: 20,
                                                    device: "fixture", battery: "80%", rawJSON: Data("{}".utf8)))
    }

    func testCachedDawarichSpeedRecoversRawVelocityWithoutRepeatedConversion() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        let raw = Data(#"{"velocity":"31.2928"}"#.utf8)
        let legacy = ServerHistoryPoint(location: point(1, on: day(0)).location,
            payload: RecordedPayload(format: "Dawarich", speed: 31.2928 / 3.6, accuracy: 5,
                altitude: 20, device: "fixture", battery: "80%", rawJSON: raw))
        try await cache.storePoints([legacy], on: day(0))
        let corrected = try await cache.points(on: day(0))
        XCTAssertEqual(corrected.first?.payload?.speed, 31.2928)
        XCTAssertEqual(corrected.first?.payload?.rawJSON, raw)
        try await cache.storePoints(corrected, on: day(0))
        let reopened = ServerHistoryCache(directoryURL: directory)
        try await reopened.selectSource(identity)
        let readAgain = try await reopened.points(on: day(0))
        XCTAssertEqual(readAgain.first?.payload?.speed, 31.2928)
    }

    func testCachedInvalidDawarichVelocityClearsSpeedWithoutChangingOtherFormats() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        let invalid: [Any] = [-1, true, NSNull(), "invalid"]
        var points = try invalid.enumerated().map { index, velocity in
            ServerHistoryPoint(location: point(Int64(index + 1), on: day(0)).location,
                payload: RecordedPayload(format: "Dawarich", speed: 99, accuracy: nil, altitude: nil,
                    device: nil, battery: nil,
                    rawJSON: try JSONSerialization.data(withJSONObject: ["velocity": velocity])))
        }
        points.append(ServerHistoryPoint(location: point(5, on: day(0)).location,
            payload: RecordedPayload(format: "GeoJSON", speed: 12, accuracy: nil, altitude: nil,
                device: nil, battery: nil, rawJSON: Data(#"{"velocity":99}"#.utf8))))
        try await cache.storePoints(points, on: day(0))
        let loaded = try await cache.points(on: day(0))
        XCTAssertTrue(loaded.filter { $0.location.id != -5 }.allSatisfy { $0.payload?.speed == nil })
        XCTAssertEqual(loaded.first { $0.location.id == -5 }?.payload?.speed, 12)
    }

    func testViewedDayLRUEvictsPointsButPermanentlyKeepsMetadata() async throws {
        let cache = ServerHistoryCache(directoryURL: directory, maximumPointDays: 2)
        try await cache.selectSource(identity)
        for offset in 0..<3 {
            try await cache.storeDays([ServerHistoryDay(day: day(offset), pointCount: 1, distance: Double(offset + 1) * 100)])
        }
        try await cache.storePoints([point(1, on: day(0))], on: day(0))
        try await cache.storePoints([point(2, on: day(1))], on: day(1))
        try await cache.touch(day(0))
        try await cache.storePoints([point(3, on: day(2))], on: day(2))
        let days = try await cache.days()
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days.map(\.state), [.loaded, .notDownloaded, .loaded])
        XCTAssertEqual(days.map(\.distance), [100, 200, 300])
        XCTAssertEqual(days[1].pointCount, 1)
        XCTAssertEqual(days[1].firstTimestamp, day(1).addingTimeInterval(60))
        let evicted = try await cache.points(on: day(1))
        XCTAssertTrue(evicted.isEmpty)
        let loaded = try await cache.points(on: day(0))
        XCTAssertEqual(loaded.first?.payload?.speed, 10)
        try await cache.clear()
    }

    func testNoTouchDoesNotChangeEvictionOrder() async throws {
        let cache = ServerHistoryCache(directoryURL: directory, maximumPointDays: 2)
        try await cache.selectSource(identity)
        for offset in 0..<2 { try await cache.storePoints([point(Int64(offset + 1), on: day(offset))], on: day(offset)) }
        _ = try await cache.points(on: day(0), touch: false)
        try await cache.storePoints([point(3, on: day(2))], on: day(2))
        let days = try await cache.days()
        XCTAssertEqual(days.first?.state, .notDownloaded)
        try await cache.clear()
    }

    func testSourceChangeClearsAccountAndTimezoneData() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        try await cache.setFirstPointDate(day(-100))
        try await cache.storePoints([point(1, on: day(0))], on: day(0))
        try await cache.selectSource(String(repeating: "b", count: 64))
        let days = try await cache.days()
        let points = try await cache.points(on: day(0))
        let first = try await cache.firstPointDate()
        XCTAssertTrue(days.isEmpty)
        XCTAssertTrue(points.isEmpty)
        XCTAssertNil(first)
        do { try await cache.selectSource("https://wherewolf.test/fixture"); XCTFail("Raw source identity must be rejected") }
        catch { XCTAssertTrue(error is ServerHistoryCacheError) }
        try await cache.clear()
    }

    func testPointReplacementRollsBackInvalidOrDuplicateDay() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        try await cache.storePoints([point(1, on: day(0))], on: day(0))
        do {
            try await cache.storePoints([point(2, on: day(0)), point(2, on: day(0))], on: day(0))
            XCTFail("Duplicate points must not partially replace a day")
        } catch { XCTAssertTrue(error is ServerHistoryCacheError) }
        let retained = try await cache.points(on: day(0))
        XCTAssertEqual(retained.map(\.location.id), [-1])
        let days = try await cache.days()
        XCTAssertEqual(days.first?.state, .loaded)
        XCTAssertEqual(days.first?.pointCount, 1)
        try await cache.clear()
    }

    func testMetadataRefreshPreservesLoadedStateAndInvalidatesChangedCount() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        try await cache.storePoints([point(1, on: day(0))], on: day(0))
        try await cache.storeDays([ServerHistoryDay(day: day(0), pointCount: 1, distance: 150)])
        var days = try await cache.days()
        XCTAssertEqual(days.first?.state, .loaded)
        XCTAssertEqual(days.first?.firstTimestamp, day(0).addingTimeInterval(60))
        try await cache.storeDays([ServerHistoryDay(day: day(0), pointCount: 2, distance: 300)])
        days = try await cache.days()
        let points = try await cache.points(on: day(0))
        XCTAssertEqual(days.first?.state, .notDownloaded)
        XCTAssertEqual(days.first?.pointCount, 2)
        XCTAssertTrue(points.isEmpty)
        try await cache.clear()
    }

    func testPartialPagesReopenResumeAndCompleteOnlyAfterWholeDayCoverage() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        let start = day(0), end = day(1)
        let window = ServerHistoryWindow(start: start, end: start.addingTimeInterval(3_600))
        let first = point(1, on: start)
        let checkpoint = ServerHistoryWindowProgress(window: window, nextPage: 2, totalPages: 2,
                                                      coveredUntil: first.location.timestamp)
        try await cache.mergeWindow([first], on: start, endingAt: end, progress: checkpoint)
        var days = try await cache.days()
        XCTAssertEqual(days.first?.state, .partial)
        XCTAssertEqual(days.first?.hasSummary, false)
        XCTAssertNil(days.first?.firstTimestamp)
        let reopened = ServerHistoryCache(directoryURL: directory)
        try await reopened.selectSource(identity)
        let saved = try await reopened.windows(on: start)
        XCTAssertEqual(saved, [checkpoint])
        let savedPoints = try await reopened.points(on: start)
        XCTAssertEqual(savedPoints.map(\.location.id), [-1])
        // The first exact summary must not invalidate a geometry-only placeholder.
        try await reopened.storeDays([.init(day: start, pointCount: 2, distance: 100)])
        let second = point(2, on: start.addingTimeInterval(120))
        try await reopened.mergeWindow([first, second], on: start, endingAt: end,
            progress: .init(window: window, nextPage: 0, totalPages: 2, coveredUntil: window.end))
        days = try await reopened.days()
        XCTAssertEqual(days.first?.state, .partial)
        let points = try await reopened.points(on: start)
        XCTAssertEqual(points.map(\.location.id), [-1, -2], "Overlapping pages merge by ID")
        let rest = ServerHistoryWindow(start: window.end, end: end)
        try await reopened.mergeWindow([], on: start, endingAt: end,
            progress: .init(window: rest, nextPage: 0, totalPages: 0, coveredUntil: rest.end))
        days = try await reopened.days()
        XCTAssertEqual(days.first?.state, .loaded)
        XCTAssertEqual(days.first?.pointCount, 2)
        XCTAssertEqual(days.first?.distance, 100)
    }

    func testEmptyWindowCannotCompleteDayAndPartialDaysShareLRUAndSourceInvalidation() async throws {
        let cache = ServerHistoryCache(directoryURL: directory, maximumPointDays: 1)
        try await cache.selectSource(identity)
        for offset in 0...1 {
            let start = day(offset), end = day(offset + 1)
            let window = ServerHistoryWindow(start: start, end: start.addingTimeInterval(3_600))
            try await cache.mergeWindow([], on: start, endingAt: end,
                progress: .init(window: window, nextPage: 0, totalPages: 0, coveredUntil: window.end))
        }
        let days = try await cache.days()
        XCTAssertEqual(days.map(\.state), [.notDownloaded, .partial])
        let evicted = try await cache.windows(on: day(0))
        XCTAssertTrue(evicted.isEmpty)
        try await cache.selectSource(String(repeating: "c", count: 64))
        let cleared = try await cache.windows(on: day(1))
        XCTAssertTrue(cleared.isEmpty)
        try await cache.clear()
        let bytes = try await cache.storageBytes()
        XCTAssertEqual(bytes, 0)
    }

    func testValidatedPagePrefixAndOverlappingCompleteWindowCanCompleteDay() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        let start = day(0), end = day(1), middle = start.addingTimeInterval(12 * 3_600)
        let first = point(1, on: start), boundary = point(2, on: middle.addingTimeInterval(-60))
        try await cache.mergeWindow([first, boundary], on: start, endingAt: end,
            progress: .init(window: .init(start: start, end: end), nextPage: 2, totalPages: 2, coveredUntil: middle))
        try await cache.mergeWindow([boundary], on: start, endingAt: end,
            progress: .init(window: .init(start: middle, end: end), nextPage: 0, totalPages: 1, coveredUntil: end))
        let saved = try await cache.days(), points = try await cache.points(on: start)
        XCTAssertEqual(saved.first?.state, .loaded, "Every second has validated coverage even if an overlapping query was cancelled")
        XCTAssertEqual(points.count, 2)
    }

    func testChangedKnownSummaryInvalidatesPartialCheckpointsAndPoints() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        let start = day(0), window = ServerHistoryWindow(start: day(0), end: day(0).addingTimeInterval(3_600))
        try await cache.storeDays([.init(day: start, pointCount: 2)])
        try await cache.mergeWindow([point(1, on: start)], on: start, endingAt: day(1),
            progress: .init(window: window, nextPage: 0, totalPages: 1, coveredUntil: window.end))
        try await cache.storeDays([.init(day: start, pointCount: 3)])
        let points = try await cache.points(on: start), windows = try await cache.windows(on: start)
        let days = try await cache.days()
        XCTAssertTrue(points.isEmpty)
        XCTAssertTrue(windows.isEmpty)
        XCTAssertEqual(days.first?.state, .notDownloaded)
    }

    func testProtectionBackupExclusionAndClearSize() async throws {
        let cache = ServerHistoryCache(directoryURL: directory)
        try await cache.selectSource(identity)
        try await cache.storePoints([point(1, on: day(0))], on: day(0))
        let bytes = try await cache.storageBytes()
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertFalse(files.isEmpty)
        for file in files {
            XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
#if !targetEnvironment(simulator)
            // The simulator reports no data protection class.
            let protection = try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey] as? FileProtectionType
            XCTAssertEqual(protection, .completeUntilFirstUserAuthentication)
#endif
        }
        try await cache.clear()
        let clearedBytes = try await cache.storageBytes()
        XCTAssertEqual(clearedBytes, 0)
        try await cache.touch(day(0))
        let bytesAfterLateTouch = try await cache.storageBytes()
        XCTAssertEqual(bytesAfterLateTouch, 0, "A late view update cannot recreate a cleared cache")
        let clearedDays = try await cache.days()
        XCTAssertTrue(clearedDays.isEmpty)
        try await cache.clear()
    }

    func testSourceAndDayMetadataSurviveReopening() async throws {
        var cache: ServerHistoryCache? = ServerHistoryCache(directoryURL: directory)
        try await cache!.selectSource(identity)
        try await cache!.setFirstPointDate(day(-100))
        let stop = ServerHistoryInterval(startedAt: day(0), endedAt: day(0).addingTimeInterval(120), name: "Fixture Place")
        try await cache!.storeDays([ServerHistoryDay(day: day(0), pointCount: 4, distance: 123, stops: [stop])])
        cache = nil
        let reopened = ServerHistoryCache(directoryURL: directory)
        try await reopened.selectSource(identity)
        let days = try await reopened.days()
        let first = try await reopened.firstPointDate()
        XCTAssertEqual(first, day(-100))
        XCTAssertEqual(days.first?.pointCount, 4)
        XCTAssertEqual(days.first?.distance, 123)
        XCTAssertTrue(days.first?.stops.first?.name == "Fixture Place")
        XCTAssertEqual(days.first?.state, .notDownloaded)
        try await reopened.clear()
    }
}

final class ServerHistoryPlanTests: XCTestCase {
    func testDaysStartWhereTheClockSaysAfterAMidnightChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 1)))
        let days = ServerHistoryPlan.days(in: start...start.addingTimeInterval(12 * 86_400), calendar: calendar)
        XCTAssertGreaterThan(days.count, 10)
        XCTAssertTrue(days.contains { calendar.component(.hour, from: $0) == 1 }, "September 6 has no midnight")
        XCTAssertEqual(days, days.map { calendar.startOfDay(for: $0) })
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }

    func testADayLoadsTheNeedlesHoursThenBothSidesAndANeighborWhole() {
        let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000)), end = day.addingTimeInterval(86_400)
        func hours(_ from: Double, _ to: Double) -> ServerHistoryWindow {
            .init(start: day.addingTimeInterval(from * 3_600), end: day.addingTimeInterval(to * 3_600))
        }
        let windows = ServerHistoryPlan.windows(on: day, around: day.addingTimeInterval(12.75 * 3_600), calendar: calendar)
        XCTAssertEqual(windows, [hours(11, 14), hours(14, 24), hours(0, 11)], "The nearer side first")
        XCTAssertEqual(ServerHistoryPlan.windows(on: day, around: day.addingTimeInterval(12.25 * 3_600), calendar: calendar).first,
                       windows.first, "Scrolling within an hour keeps its request")
        XCTAssertEqual(ServerHistoryPlan.windows(on: day, around: day.addingTimeInterval(60), calendar: calendar),
                       [hours(0, 2), hours(2, 24)])
        XCTAssertEqual(ServerHistoryPlan.windows(on: day, around: end.addingTimeInterval(-60), calendar: calendar),
                       [hours(22, 24), hours(0, 22)])
        for outside in [day.addingTimeInterval(-60), end] {
            XCTAssertEqual(ServerHistoryPlan.windows(on: day, around: outside, calendar: calendar), [hours(0, 24)])
        }
    }

    func testScrollingBackLoadsThePastBeforeTheStretchAlreadyPassed() {
        let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000))
        let needle = day.addingTimeInterval(12.75 * 3_600)
        let forward = ServerHistoryPlan.windows(on: day, around: needle, calendar: calendar, direction: 1)
        let backward = ServerHistoryPlan.windows(on: day, around: needle, calendar: calendar, direction: -1)
        XCTAssertEqual(forward.first, backward.first, "The needle's own hours always come first")
        XCTAssertEqual(forward[1].start, forward[0].end)
        XCTAssertEqual(backward[1].end, backward[0].start)
        let days = (-2...2).map { calendar.date(byAdding: .day, value: $0, to: day)! }
        XCTAssertEqual(ServerHistoryPlan.orderedDays(days, around: needle, calendar: calendar, direction: -1),
                       [days[2], days[1], days[0], days[3], days[4]])
        XCTAssertEqual(ServerHistoryPlan.orderedDays(days, around: needle, calendar: calendar, direction: 1),
                       [days[2], days[3], days[4], days[1], days[0]])
        XCTAssertEqual(ServerHistoryPlan.orderedDays(days, around: needle, calendar: calendar),
                       [days[2], days[3], days[1], days[4], days[0]], "At rest it spreads out both ways")
    }

    func testRetargetStartsNewCentralHourAheadOfDistantLargeWindowCheckpoint() {
        let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000))
        let old = ServerHistoryWindow(start: day, end: day.addingTimeInterval(6 * 3_600))
        let saved = ServerHistoryWindowProgress(window: old, nextPage: 2, totalPages: 20,
                                               coveredUntil: day.addingTimeInterval(600))
        let needle = day.addingTimeInterval(5 * 3_600)
        let requests = ServerHistoryPlan.pendingWindows(on: day, around: needle, calendar: calendar, progress: [saved])
        XCTAssertEqual(requests.first, .init(start: needle.addingTimeInterval(-3_600), end: needle.addingTimeInterval(7_200)))
        XCTAssertFalse(requests.contains(old), "Do not page through midnight to reach a new five-AM needle")
        XCTAssertTrue(requests.allSatisfy { $0.start >= saved.coveredUntil }, "Keep the already received prefix")
    }

    func testWholeLocalDayCoverageAcrossBothDSTTransitions() {
        for text in ["2026-03-08T12:00:00Z", "2026-11-01T12:00:00Z"] {
            let needle = ISO8601DateFormatter().date(from: text)!
            let day = calendar.startOfDay(for: needle), end = calendar.date(byAdding: .day, value: 1, to: day)!
            let windows = ServerHistoryPlan.windows(on: day, around: needle, calendar: calendar)
            XCTAssertEqual(ServerHistoryWindow.merged(windows), [.init(start: day, end: end)])
            XCTAssertEqual(windows.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }, end.timeIntervalSince(day))
            XCTAssertNotEqual(end.timeIntervalSince(day), 86_400)
        }
    }

    func testResolutionUsesVisibleSpanAndNeverRawAtMonthYearScale() {
        XCTAssertEqual(ServerHistoryResolution(visibleSeconds: 86_399), .points)
        XCTAssertEqual(ServerHistoryResolution(visibleSeconds: 7 * 86_400), .days)
        XCTAssertEqual(ServerHistoryResolution(visibleSeconds: 30 * 86_400), .days)
        XCTAssertEqual(ServerHistoryResolution(visibleSeconds: 90 * 86_400), .index)
        XCTAssertEqual(ServerHistoryResolution(visibleSeconds: 365 * 86_400), .index)
    }
}

@MainActor
final class ServerHistoryFetchTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NeedleHistory-" + UUID().uuidString)
    private var store: ServerHistoryStore!
    private let calendar = Calendar.current
    private var day: Date { calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000)) }
    private var needle: Date { day.addingTimeInterval(12 * 3_600) }

    private func configure(_ demand: ServerHistoryDemand, discoveryRetryDelay: TimeInterval = 60, idleDelay: TimeInterval = 2,
                           cache: ServerHistoryCache? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HistoryTestProtocol.self]
        let now = day.addingTimeInterval(5 * 86_400 + 12 * 3_600)
        store = ServerHistoryStore(cache: cache ?? ServerHistoryCache(directoryURL: directory), configuration: configuration,
                                   clock: { now }, discoveryRetryDelay: discoveryRetryDelay, idleDelay: idleDelay)
        store.configure(endpoint: "https://wherewolf.test/api/v1/overland/batches", token: "fixture-key", headers: [:],
                        status: .dawarich(version: "1.20.0", authenticated: true, account: nil))
        store.request(demand)
    }

    private func finish() async {
        await store.clear()
        HistoryTestProtocol.handler = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func testTwentyThousandPointDayPaintsAfterOneSmallResponse() async throws {
        let day = day, needle = needle, raw = HistoryTestCounter(), completed = HistoryTestCounter()
        let painted = expectation(description: "Central window published")
        let fixture: [[String: Any]] = (0..<20_000).map { i in
            ["id": i + 1, "timestamp": day.addingTimeInterval(Double(i * 4)).timeIntervalSince1970,
             "latitude": "40.1", "longitude": "-73.2"]
        }
        HistoryTestProtocol.handler = { mock in
            guard mock.request.url?.path == "/api/v1/points" else { mock.respond(status: 401, object: [:]); return }
            if mock.query["start_at"] == nil {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "20000"], object: [fixture[0]])
                return
            }
            guard raw.increment() == 1 else { return } // Hold expansion to isolate the first useful paint.
            let formatter = ISO8601DateFormatter()
            XCTAssertEqual(formatter.date(from: mock.query["start_at"]!), needle.addingTimeInterval(-3_600))
            XCTAssertEqual(formatter.date(from: mock.query["end_at"]!), needle.addingTimeInterval(7_199))
            XCTAssertEqual(mock.query["slim"], "true")
            XCTAssertEqual(mock.query["per_page"], "5000")
            XCTAssertNil(mock.query["fields"])
            let rows = fixture.filter {
                let time = $0["timestamp"] as! Double
                return time >= needle.timeIntervalSince1970 - 3_600 && time < needle.timeIntervalSince1970 + 7_200
            }
            completed.increment()
            mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"], object: rows)
        }
        configure(.init(range: needle...needle, needle: needle, resolution: .points))
        var didPaint = false
        let observer = NotificationCenter.default.addObserver(forName: .serverHistoryChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !didPaint, self.store.snapshot.points[day]?.isEmpty == false else { return }
                didPaint = true
                XCTAssertEqual(completed.value, 1, "First paint must not wait for twenty whole-day pages")
                XCTAssertLessThanOrEqual(raw.value, 2, "Only the central window and one pending expansion may start before paint")
                XCTAssertEqual(self.store.snapshot.points[day]?.count, 2_700)
                XCTAssertEqual(self.store.daySummary(on: day)?.state, .partial)
                XCTAssertFalse(self.store.snapshot.contains(day))
                XCTAssertTrue(self.store.snapshot.contains(needle))
                painted.fulfill()
            }
        }
        await fulfillment(of: [painted], timeout: 2)
        NotificationCenter.default.removeObserver(observer)
        await finish()
    }

    func testNeedleMoveCancelsOldWindowAndStartsNewCentralWindow() async {
        let first = expectation(description: "Old window started"), stopped = expectation(description: "Old window cancelled")
        let second = expectation(description: "New central window started")
        let needle = needle, next = needle.addingTimeInterval(6 * 3_600), day = day
        let raw = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            guard mock.request.url?.path == "/api/v1/points" else { mock.respond(status: 401, object: [:]); return }
            if mock.query["start_at"] == nil {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                             object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
            } else if raw.increment() == 1 {
                mock.onStop = { stopped.fulfill() }
                first.fulfill()
            } else {
                XCTAssertEqual(ISO8601DateFormatter().date(from: mock.query["start_at"]!), next.addingTimeInterval(-3_600))
                second.fulfill()
            }
        }
        configure(.init(range: needle...needle, needle: needle, resolution: .points))
        await fulfillment(of: [first], timeout: 2)
        store.request(.init(range: next...next, needle: next, resolution: .points, direction: 1, moving: true))
        await fulfillment(of: [stopped, second], timeout: 2)
        await finish()
    }

    func testTheTrailArrivesFirstThenTheDetailsAtTheNeedle() async throws {
        let day = day, needle = needle, order = HistoryRequestLog()
        let detailed = expectation(description: "Details arrived")
        HistoryTestProtocol.handler = { mock in
            guard mock.request.url?.path == "/api/v1/points" else { mock.respond(status: 401, object: [:]); return }
            var row: [String: Any] = ["id": 9, "timestamp": needle.timeIntervalSince1970, "latitude": "40.1",
                                      "longitude": "-73.2", "velocity": "3.5"]
            guard let text = mock.query["start_at"], let start = ISO8601DateFormatter().date(from: text) else {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"], object: [row]); return
            }
            order.append(mock.query)
            if mock.query["slim"] == nil { row["accuracy"] = 6; row["altitude"] = 24; row["battery"] = 80 }
            let end = ISO8601DateFormatter().date(from: mock.query["end_at"]!)!
            let rows = needle >= start && needle <= end ? [row] : []
            mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": rows.isEmpty ? "0" : "1"], object: rows)
        }
        configure(.init(range: day...day.addingTimeInterval(86_399), needle: needle, resolution: .points))
        var done = false
        let observer = NotificationCenter.default.addObserver(forName: .serverHistoryChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !done, self.store.snapshot.points[day]?.first?.payload?.accuracy == 6 else { return }
                done = true; detailed.fulfill()
            }
        }
        await fulfillment(of: [detailed], timeout: 5)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertEqual(order.values.prefix(4).map { $0["slim"] }, ["true", "true", "true", nil],
                       "The whole visible day draws before accuracy, altitude and battery are read")
        XCTAssertEqual(store.snapshot.points[day]?.count, 1, "Details fill in the point; they do not add another")
        XCTAssertEqual(store.snapshot.points[day]?.first?.payload?.speed, 3.5)
        XCTAssertEqual(store.snapshot.points[day]?.first?.payload?.altitude, 24)
        XCTAssertEqual(store.daySummary(on: day)?.state, .loaded)
        await finish()
    }

    func testAPageForTheVisibleStretchFinishesWhileTheTimelineMoves() async {
        let started = expectation(description: "Window requested"), kept = expectation(description: "Window kept")
        let day = day, needle = needle, raw = HistoryTestCounter(), stops = HistoryTestCounter()
        var pending: HistoryTestProtocol?
        HistoryTestProtocol.handler = { mock in
            guard mock.request.url?.path == "/api/v1/points" else { mock.respond(status: 401, object: [:]); return }
            if mock.query["start_at"] == nil {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                             object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
            } else if raw.increment() == 1 {
                pending = mock
                mock.onStop = { stops.increment() }
                started.fulfill()
            } else if raw.value == 2 { kept.fulfill() }
        }
        func demand(_ hours: Double) -> ServerHistoryDemand {
            let time = needle.addingTimeInterval(hours * 3_600)
            return .init(range: time.addingTimeInterval(-7_200)...time.addingTimeInterval(7_200), needle: time,
                         resolution: .points, direction: -1, moving: true)
        }
        configure(demand(0))
        await fulfillment(of: [started], timeout: 2)
        for step in 1...8 { store.request(demand(Double(step) * -0.25)) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(stops.value, 0, "Moving the needle must not throw away a page that is still on screen")
        XCTAssertEqual(raw.value, 1)
        pending?.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                         object: [["id": 2, "timestamp": needle.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
        await fulfillment(of: [kept], timeout: 2)
        XCTAssertEqual(store.snapshot.points[day]?.count, 1)
        await finish()
    }

    func testScaleChangeCancelsRawWorkAndIndexesVisibleDaysNearestFirstThenToday() async {
        let first = expectation(description: "Raw window started"), stopped = expectation(description: "Raw window cancelled")
        let indexed = expectation(description: "Visible index and today requested")
        let day = day, needle = needle, calendar = calendar
        let dates = (0...2).map { calendar.date(byAdding: .day, value: $0, to: day)! }
        let center = dates[1].addingTimeInterval(12 * 3_600)
        let log = HistoryRequestLog(), raw = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            let path = mock.request.url!.path
            if path == "/api/v1/points" {
                if mock.query["start_at"] == nil {
                    mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                                 object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
                } else {
                    XCTAssertEqual(raw.increment(), 1, "Coarse views must cancel and stop requesting raw points")
                    mock.onStop = { stopped.fulfill() }; first.fulfill()
                }
            } else if path == "/api/v1/maps/statistics" {
                let count = log.append(mock.query)
                if count <= 3 { mock.respond(object: ["points": 1, "distance_meters": 10]) }
                else if count == 4 { indexed.fulfill() }
            } else {
                XCTAssertNotEqual(path, "/api/v1/tracks", "Month/year index cannot trigger expensive full tracks")
                mock.respond(status: 401, object: [:])
            }
        }
        configure(.init(range: needle...needle, needle: needle, resolution: .points))
        await fulfillment(of: [first], timeout: 2)
        XCTAssertEqual(store.snapshot.loadingDays, [calendar.startOfDay(for: needle)], "A wanted day reads as loading before its first page")
        store.request(.init(range: dates[0]...dates[2], needle: center, resolution: .index, moving: true))
        await fulfillment(of: [stopped, indexed], timeout: 2)
        XCTAssertTrue(store.snapshot.loadingDays.isEmpty, "A coarse view wants no points, so nothing reads as loading")
        let formatter = ISO8601DateFormatter()
        let starts = log.values.compactMap { row in row["start_at"].flatMap { formatter.date(from: $0) } }
        XCTAssertEqual(Array(starts.prefix(3)), [dates[1], dates[2], dates[0]])
        XCTAssertEqual(starts.last, calendar.startOfDay(for: day.addingTimeInterval(5 * 86_400 + 12 * 3_600)))
        await finish()
    }

    func testReturningToCancelledWindowResumesItsNextPage() async {
        let continuing = expectation(description: "Second page waiting"), cancelled = expectation(description: "Second page cancelled")
        let resumed = expectation(description: "Second page resumed")
        let needle = needle, day = day
        let initialPages = HistoryTestCounter(), secondPages = HistoryTestCounter()
        let start = needle.addingTimeInterval(-3_600)
        HistoryTestProtocol.handler = { mock in
            guard mock.request.url?.path == "/api/v1/points" else {
                if mock.request.url?.path != "/api/v1/maps/statistics" { mock.respond(status: 401, object: [:]) }
                return
            }
            if mock.query["start_at"] == nil {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                    object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
            } else if ISO8601DateFormatter().date(from: mock.query["start_at"]!) == start {
                if mock.query["page"] == "1" {
                    initialPages.increment()
                    mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "2"],
                        object: [["id": 2, "timestamp": start.addingTimeInterval(60).timeIntervalSince1970,
                                  "latitude": 40, "longitude": -73]])
                } else if secondPages.increment() == 1 {
                    mock.onStop = { cancelled.fulfill() }; continuing.fulfill()
                } else { resumed.fulfill() }
            }
        }
        configure(.init(range: needle...needle, needle: needle, resolution: .points, moving: true))
        await fulfillment(of: [continuing], timeout: 2)
        XCTAssertEqual(store.snapshot.windows[day]?.first?.nextPage, 2)
        XCTAssertEqual(store.snapshot.points[day]?.count, 1)
        let other = day.addingTimeInterval(86_400)
        store.request(.init(range: other...other, needle: other, resolution: .index, moving: true))
        await fulfillment(of: [cancelled], timeout: 2)
        store.request(.init(range: needle...needle, needle: needle, resolution: .points, moving: true))
        await fulfillment(of: [resumed], timeout: 2)
        XCTAssertEqual(initialPages.value, 1)
        XCTAssertEqual(secondPages.value, 2)
        await finish()
    }

    func testCachedCompleteDayHydratesAtDayScaleAfterReopening() async throws {
        let started = expectation(description: "Source selected before first-date probe")
        let stopped = expectation(description: "First store disconnected")
        let painted = expectation(description: "Complete cached day became visible")
        let cache = ServerHistoryCache(directoryURL: directory), day = day, needle = needle
        HistoryTestProtocol.handler = { mock in
            mock.onStop = { stopped.fulfill() }
            started.fulfill()
        }
        configure(.init(range: day...day, needle: needle, resolution: .days, moving: true), cache: cache)
        await fulfillment(of: [started], timeout: 2)
        let location = RecordedLocation(id: -7, timestamp: needle, latitude: 40, longitude: -73)
        try await cache.storeDays([.init(day: day, pointCount: 1, distance: 100)])
        try await cache.storePoints([.init(location: location)], on: day)
        try await cache.setFirstPointDate(day)
        store.configure(endpoint: "", token: "", headers: [:], status: .checking)
        await fulfillment(of: [stopped], timeout: 2)
        HistoryTestProtocol.handler = { mock in
            if mock.request.url?.path == "/api/v1/points", mock.query["start_at"] == nil {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                    object: [["id": 7, "timestamp": needle.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
            } else {
                XCTAssertNotEqual(mock.request.url?.path, "/api/v1/tracks", "A complete cached day already has geometry")
                XCTAssertFalse(mock.request.url?.path == "/api/v1/points", "No raw download is needed")
                mock.respond(status: 401, object: [:])
            }
        }
        configure(.init(range: day...day, needle: needle, resolution: .days, moving: true))
        var didPaint = false
        let observer = NotificationCenter.default.addObserver(forName: .serverHistoryChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !didPaint, self.store.snapshot.points[day]?.first?.location.id == -7 else { return }
                didPaint = true; painted.fulfill()
            }
        }
        await fulfillment(of: [painted], timeout: 2)
        NotificationCenter.default.removeObserver(observer)
        await finish()
    }

    func testFailedDiscoveryRetriesWithoutChangingSource() async {
        let recovered = expectation(description: "First-date discovery recovered")
        let day = day, count = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            guard mock.request.url?.path == "/api/v1/points" else { return }
            XCTAssertNil(mock.query["start_at"])
            if count.increment() == 1 { mock.respond(status: 401, object: [:]) }
            else {
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                    object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
                recovered.fulfill()
            }
        }
        configure(.init(range: day...day, needle: needle, resolution: .index), discoveryRetryDelay: 0)
        await fulfillment(of: [recovered], timeout: 2)
        XCTAssertEqual(count.value, 2)
        await finish()
    }

    func testCalendarMonthLoadsSummariesWithoutTrackOrPointDetail() async {
        let indexed = expectation(description: "Calendar advanced to its next summary")
        let day = day, summaries = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            switch mock.request.url!.path {
            case "/api/v1/points":
                XCTAssertNil(mock.query["start_at"])
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                    object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
            case "/api/v1/maps/statistics":
                if summaries.increment() == 1 { mock.respond(object: ["points": 20_000, "distance_meters": 100]) }
                else { indexed.fulfill() }
            default:
                XCTAssertNotEqual(mock.request.url?.path, "/api/v1/tracks")
                mock.respond(status: 401, object: [:])
            }
        }
        configure(.init(range: day...day, needle: needle, resolution: .index))
        store.request(nil)
        store.requestDays(in: day...day.addingTimeInterval(3 * 86_400), source: .calendarMonth)
        await fulfillment(of: [indexed], timeout: 2)
        await finish()
    }

    func testRestingDayCellReadsOnlyTheNeedlesHoursAfterVisibleSummaryAndTrack() async {
        let prefetched = expectation(description: "Idle central hour requested")
        let day = day, needle = needle, summaries = HistoryTestCounter(), tracks = HistoryTestCounter()
        HistoryTestProtocol.handler = { mock in
            switch mock.request.url!.path {
            case "/api/v1/points":
                if mock.query["start_at"] == nil {
                    mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                        object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
                } else {
                    XCTAssertEqual(summaries.value, 1)
                    XCTAssertEqual(tracks.value, 1)
                    XCTAssertEqual(ISO8601DateFormatter().date(from: mock.query["start_at"]!), needle.addingTimeInterval(-3_600))
                    XCTAssertEqual(ISO8601DateFormatter().date(from: mock.query["end_at"]!), needle.addingTimeInterval(7_199))
                    prefetched.fulfill()
                }
            case "/api/v1/maps/statistics":
                summaries.increment(); mock.respond(object: ["points": 20_000, "distance_meters": 100])
            case "/api/v1/tracks":
                tracks.increment()
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "0"],
                             object: ["type": "FeatureCollection", "features": []])
            default: mock.respond(status: 401, object: [:])
            }
        }
        configure(.init(range: day...day.addingTimeInterval(86_399), needle: needle, resolution: .days))
        await fulfillment(of: [prefetched], timeout: 2)
        await finish()
    }

    func testRestingOnDaysWithoutFixesReadsTheEndOfTheLastDayThatHasSome() async {
        for resolution in [ServerHistoryResolution.points, .days, .index] {
            let placed = expectation(description: "The last place was requested")
            placed.assertForOverFulfill = false
            // Its last fix is hours before midnight, so the first hours read come back empty.
            let day = day, last = day.addingTimeInterval(14 * 3_600)
            HistoryTestProtocol.handler = { mock in
                func date(_ key: String) -> Date? { mock.query[key].flatMap { ISO8601DateFormatter().date(from: $0) } }
                switch mock.request.url!.path {
                case "/api/v1/points":
                    guard let start = date("start_at"), let end = date("end_at") else {
                        mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                            object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
                        return
                    }
                    guard start <= last, last <= end else {
                        mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "0"], object: [])
                        return
                    }
                    mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                                 object: [["id": 2, "timestamp": last.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
                    placed.fulfill()
                case "/api/v1/maps/statistics":
                    mock.respond(object: ["points": date("start_at") == day ? 200 : 0, "distance_meters": 0])
                case "/api/v1/tracks":
                    mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "0"],
                                 object: ["type": "FeatureCollection", "features": []])
                default: mock.respond(status: 401, object: [:])
                }
            }
            let needle = day.addingTimeInterval(3 * 86_400 + 3_600)
            configure(.init(range: day.addingTimeInterval(2 * 86_400)...day.addingTimeInterval(4 * 86_400), needle: needle, resolution: resolution))
            await fulfillment(of: [placed], timeout: 5)
            await finish()
        }
    }

    func testDayCellsFetchStatisticsAndTracksWithoutRawPointsWhileMoving() async {
        let tracked = expectation(description: "Visible day track requested")
        let day = day, needle = needle, order = HistoryRequestLog()
        HistoryTestProtocol.handler = { mock in
            switch mock.request.url!.path {
            case "/api/v1/points":
                XCTAssertNil(mock.query["start_at"], "Only the one first-date probe may read points")
                mock.respond(headers: ["X-Current-Page": "1", "X-Total-Pages": "1"],
                             object: [["id": 1, "timestamp": day.timeIntervalSince1970, "latitude": 40, "longitude": -73]])
            case "/api/v1/maps/statistics":
                if order.append(mock.query) == 1 { mock.respond(object: ["points": 20_000, "distance_meters": 100]) }
            case "/api/v1/tracks": tracked.fulfill()
            default: mock.respond(status: 401, object: [:])
            }
        }
        configure(.init(range: day...day, needle: needle, resolution: .days, moving: true))
        await fulfillment(of: [tracked], timeout: 2)
        XCTAssertEqual(order.values.count, 1)
        await finish()
    }
}

private final class HistoryRequestLog {
    private let lock = NSLock()
    private var entries: [[String: String]] = []
    var values: [[String: String]] { lock.withLock { entries } }
    @discardableResult func append(_ value: [String: String]) -> Int {
        lock.withLock { entries.append(value); return entries.count }
    }
}

private final class HistoryTestCounter {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    @discardableResult func increment() -> Int { lock.withLock { count += 1; return count } }
}

private final class HistoryTestActivity {
    private let lock = NSLock()
    private var active = 0
    private var peak = 0
    var maximum: Int { lock.withLock { peak } }
    func start() { lock.withLock { active += 1; peak = max(peak, active) } }
    func stop() { lock.withLock { active -= 1 } }
}

private final class HistoryTestProtocol: URLProtocol {
    static var handler: ((HistoryTestProtocol) -> Void)?
    var onStop: (() -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "wherewolf.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.handler?(self) }
    override func stopLoading() { onStop?() }
    var query: [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
    }
    func respond(status: Int = 200, headers: [String: String] = [:], object: Any) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        let data = try! JSONSerialization.data(withJSONObject: object)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

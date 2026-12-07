#if !WHEREWOLF_APP_STORE
import XCTest
import SwiftUI
import CryptoKit
@testable import WhereWolf

@MainActor
final class HistoryPreviewTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }
    private var now: Date { ISO8601DateFormatter().date(from: "2026-11-12T18:00:00Z")! }

    func testArgumentsRequireAValidSourceAndOptionalOpeningIsOrderIndependent() {
        for source in ["phone", "dawarich"] {
            for opening in ["goto", "ruler", "month", "year", "all"] {
                for arguments in [
                    ["WhereWolf", "-WhereWolfHistoryPreview", source, "-WhereWolfHistoryPreviewOpen", opening],
                    ["WhereWolf", "-WhereWolfHistoryPreviewOpen", opening, "-WhereWolfHistoryPreview", source]
                ] {
                    let result = HistoryPreviewConfiguration.parse(arguments: arguments)
                    XCTAssertEqual(result?.source.rawValue, source)
                    XCTAssertEqual(result?.opening.rawValue, opening)
                }
            }
        }
        for arguments in [[], ["-WhereWolfHistoryPreview"], ["-WhereWolfHistoryPreview", "PHONE"],
                          ["-WhereWolfHistoryPreview", "unknown"], ["-WhereWolfHistoryPreviewOpen", "goto"],
                          ["-WhereWolfHistoryPreview", "-WhereWolfHistoryPreviewOpen", "year"]] {
            XCTAssertNil(HistoryPreviewConfiguration.parse(arguments: arguments))
        }
        for suffix in [[], ["-WhereWolfHistoryPreviewOpen"], ["-WhereWolfHistoryPreviewOpen", "invalid"]] {
            XCTAssertEqual(HistoryPreviewConfiguration.parse(arguments: ["-WhereWolfHistoryPreview", "phone"] + suffix)?.opening, .ruler)
        }
    }

    func testFixturesAreIdenticalThroughoutTheSameLocalDayAndAcrossSources() throws {
        let phone = HistoryPreviewFixture(source: .phone, now: now, calendar: calendar)
        let repeated = HistoryPreviewFixture(source: .phone, now: now.addingTimeInterval(60), calendar: calendar)
        let server = HistoryPreviewFixture(source: .dawarich, now: now, calendar: calendar)
        let serverAgain = HistoryPreviewFixture(source: .dawarich, now: now.addingTimeInterval(60), calendar: calendar)
        XCTAssertEqual(signature(phone.phone), signature(repeated.phone))
        XCTAssertEqual(signature(phone.phone), signature(server.phone))
        XCTAssertEqual(phone.payloads, repeated.payloads)
        XCTAssertEqual(phone.payloads, server.payloads)
        XCTAssertEqual(phone.places, repeated.places)
        XCTAssertEqual(phone.trips, repeated.trips)
        XCTAssertEqual(server.server.days, serverAgain.server.days)
        XCTAssertEqual(server.server.stopNames, serverAgain.server.stopNames)
        XCTAssertEqual(Set(server.server.points.keys), Set(serverAgain.server.points.keys))
        for (day, points) in server.serverDetails {
            XCTAssertEqual(signature(points.map(\.location)), signature(try XCTUnwrap(serverAgain.serverDetails[day]).map(\.location)))
        }
        XCTAssertEqual(Set(phone.phone.map(\.id)).count, phone.phone.count)
        XCTAssertTrue(zip(phone.phone, phone.phone.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
        XCTAssertTrue(phone.phone.allSatisfy { $0.timestamp < phone.now })
    }

    func testSixPhoneDaysHaveNamedStopsMovementAnOvernightStopGapAndTrip() throws {
        let fixture = HistoryPreviewFixture(source: .phone, now: now, calendar: calendar)
        let timeline = ReplayTimeline(points: fixture.phone)
        let landmarks = HistoryLandmarks(points: fixture.phone, timeline: timeline, places: fixture.places, calendar: calendar)
        let first = calendar.date(byAdding: .day, value: -6, to: fixture.now)!
        let summaries = landmarks.daySummaries.summaries(in: DateInterval(start: first, end: fixture.now))
        XCTAssertEqual(summaries.count, 6)
        XCTAssertEqual(summaries.reduce(0) { $0 + $1.pointCount }, fixture.phone.count)
        XCTAssertTrue(summaries.allSatisfy { $0.state == .phone && ($0.distance ?? 0) > 5_000 })
        XCTAssertEqual(Set(landmarks.stops.compactMap(\.name)), Set(fixture.places.map(\.name)))
        XCTAssertTrue(landmarks.stops.contains {
            $0.departure.timeIntervalSince($0.arrival) > 8 * 3_600 && !calendar.isDate($0.arrival, inSameDayAs: $0.departure)
        })
        XCTAssertEqual(landmarks.gaps.count, 1)
        XCTAssertEqual(try XCTUnwrap(landmarks.gaps.first).duration, 30 * 60, accuracy: 0.001)
        XCTAssertTrue(fixture.payloads.values.contains { $0.motion == ["walking"] })
        XCTAssertTrue(fixture.payloads.values.contains { $0.motion == ["driving"] })
        let log = TripLog(inMemory: fixture.trips)
        let trip = try XCTUnwrap(log.previewTrips.first)
        XCTAssertEqual(log.previewTrips.count, 1)
        XCTAssertEqual(trip.end.timeIntervalSince(trip.start), 7 * 60)
        XCTAssertGreaterThan(trip.distance, 4_000)
        XCTAssertTrue(fixture.phone.contains { $0.timestamp == trip.start })
        XCTAssertTrue(fixture.phone.contains { $0.timestamp == trip.end })
    }

    func testCalendarDaysStayCompleteAcrossSpringAndAutumnClockChanges() {
        for value in ["2026-03-12T18:00:00Z", "2026-11-04T18:00:00Z"] {
            let fixture = HistoryPreviewFixture(source: .phone, now: ISO8601DateFormatter().date(from: value)!, calendar: calendar)
            XCTAssertEqual(Set(fixture.phone.map { calendar.startOfDay(for: $0.timestamp) }).count, 6)
            XCTAssertTrue(zip(fixture.phone, fixture.phone.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
            let landmarks = HistoryLandmarks(points: fixture.phone, timeline: ReplayTimeline(points: fixture.phone),
                                              places: fixture.places, calendar: calendar)
            XCTAssertEqual(landmarks.daySummaries.summaries(in:
                DateInterval(start: fixture.phone.first!.timestamp, end: fixture.now)).count, 6)
        }
    }

    func testServerProjectionHasFourYearsFramesCalendarDotsAndVisitNames() async throws {
        let session = HistoryPreviewSession(configuration: .init(source: .dawarich, opening: .all), now: now, calendar: calendar)
        await session.prepare()
        defer { session.history.setConsumerActive(false) }
        let history = session.history, fixture = session.fixture
        XCTAssertTrue(session.ready)
        XCTAssertTrue(history.isBrowsing)
        XCTAssertEqual(history.firstServerDay, calendar.date(byAdding: .year, value: -4, to: fixture.now))
        XCTAssertTrue(Set([HistoryRulerFrame.month, .year, .all]).isSubset(of: Set(history.rulerLandmarks.rulerFrames)))
        XCTAssertNotNil(history.rulerFrameRange)
        let summaries = history.daySummaries.summaries(in: DateInterval(start: fixture.server.firstDay!, end: fixture.now))
        XCTAssertGreaterThan(summaries.count, 1_400)
        XCTAssertEqual(summaries.filter { $0.state == .phone }.count, 6)
        XCTAssertTrue(summaries.contains { $0.state == .server })
        XCTAssertTrue(summaries.contains { $0.state == .notDownloaded && ($0.distance ?? 0) > 0 })
        XCTAssertTrue(history.landmarks.stops.contains { $0.nameID?.hasPrefix("dawarich:") == true })
        XCTAssertFalse(history.landmarks.stops.contains { $0.nameID?.hasPrefix("wifi:") == true })
        let missing = try XCTUnwrap(history.serverRuler?.loadingDays.first)
        XCTAssertEqual(missing.label, "Not downloaded")
        let bounds = HistoryGoToCalendar(calendar: calendar, firstDay: history.firstServerDay, now: fixture.now)
        let summary = try XCTUnwrap(summaries.first { $0.day == missing.day })
        let cell = HistoryGoToDay(day: missing.day, summary: summary, selected: missing.day, viewed: nil, bounds: bounds)
        XCTAssertTrue(cell.enabled)
        XCTAssertTrue(cell.notDownloaded)
        XCTAssertGreaterThan(cell.markerSize, 4)
        history.goTo(missing.day.addingTimeInterval(12 * 3_600))
        XCTAssertNil(history.selectedPoint)
        XCTAssertNil(history.renderPose)
    }

    func testDenseTracksStayWithinTheTransientBudgetWithoutBecomingPointDays() throws {
        let fixture = HistoryPreviewFixture(source: .dawarich, now: now, calendar: calendar)
        let repeated = HistoryPreviewFixture(source: .dawarich, now: now.addingTimeInterval(60), calendar: calendar)
        let tracks = fixture.server.tracks
        XCTAssertGreaterThan(tracks.count, 1_400)
        XCTAssertTrue(Set(tracks.keys).isDisjoint(with: fixture.server.points.keys))
        XCTAssertEqual(Set(tracks.keys), Set(repeated.server.tracks.keys))
        let vertices = tracks.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
        XCTAssertGreaterThan(vertices, 200_000)
        XCTAssertLessThanOrEqual(vertices, 250_000)
        for (day, lines) in tracks {
            XCTAssertEqual(lines.count, 4)
            XCTAssertEqual(fixture.server.days.first { $0.day == day }?.state, .notDownloaded)
            let other = try XCTUnwrap(repeated.server.tracks[day])
            for (index, line) in lines.enumerated() {
                XCTAssertEqual(line.count, 40)
                XCTAssertTrue(line.allSatisfy { $0.x.isFinite && $0.y.isFinite })
                XCTAssertEqual(line.map(\.x), other[index].map(\.x))
                XCTAssertEqual(line.map(\.y), other[index].map(\.y))
                if index == 1 {
                    XCTAssertEqual(line.first!.x, lines[0].last!.x)
                    XCTAssertEqual(line.first!.y, lines[0].last!.y)
                } else if index > 1 {
                    XCTAssertFalse(line.first!.x == lines[index - 1].last!.x
                        && line.first!.y == lines[index - 1].last!.y)
                }
            }
            let next = calendar.date(byAdding: .day, value: 1, to: day)!
            if let nextLines = tracks[next] {
                XCTAssertEqual(lines[1].last!.x, nextLines[0].first!.x)
                XCTAssertEqual(lines[1].last!.y, nextLines[0].first!.y)
            }
        }
        XCTAssertEqual(fixture.server.points.count, 6)
        XCTAssertLessThan(fixture.server.points.values.reduce(0) { $0 + $1.count }, 3_000)
    }

    func testEveryOpeningUsesTheProductionFrameAndPhoneBounds() async throws {
        for source in [HistoryPreviewConfiguration.Source.phone, .dawarich] {
            for opening in [HistoryPreviewConfiguration.Opening.goto, .ruler, .month, .year, .all] {
                let session = HistoryPreviewSession(configuration: .init(source: source, opening: opening), now: now, calendar: calendar)
                await session.prepare()
                let history = session.history
                XCTAssertTrue(history.isBrowsing, "\(source) \(opening)")
                let range = try XCTUnwrap(history.rulerFrameRange)
                XCTAssertGreaterThan(range.upperBound, range.lowerBound)
                let start = history.rulerTimestamp(at: Int(range.lowerBound))
                let end = history.rulerTimestamp(at: Int(range.upperBound))
                if source == .dawarich, opening == .year { XCTAssertGreaterThan(end.timeIntervalSince(start), 300 * 86_400) }
                if source == .dawarich, opening == .month { XCTAssertGreaterThan(end.timeIntervalSince(start), 25 * 86_400) }
                if opening == .all || (source == .phone && (opening == .month || opening == .year)) {
                    XCTAssertEqual(range.lowerBound, 0)
                    XCTAssertEqual(range.upperBound, Double(history.rulerPointCount - 1))
                }
                let pointCount = history.points.count
                await session.prepare()
                XCTAssertEqual(history.points.count, pointCount)
                session.history.setConsumerActive(false)
            }
        }
    }

    // How long the download and its projection take depends on the machine's load, so this gives up only once
    // nothing has moved for five seconds, not after a fixed time: a full suite on a busy Mac took a minute.
    private func waitWhileLoading(_ server: HistoryPreviewServerStore, _ model: HistoryPlaybackModel,
                                  until done: () -> Bool) async throws {
        func progress() -> [Int] {
            [server.snapshot.points.values.reduce(0) { $0 + $1.count }, model.serverPublicationRevision,
             Int(model.rulerTime?.timeIntervalSince1970 ?? 0)]
        }
        var last = progress(), idle = 0
        while !done(), idle < 100 {
            try await Task.sleep(nanoseconds: 50_000_000)
            let now = progress()
            idle = now == last ? idle + 1 : 0
            last = now
        }
    }

    func testSlowServerDeliversTheNeedlesDayWindowByWindowAndPlaybackWaitsThenResumes() async throws {
        let session = HistoryPreviewSession(configuration: .init(source: .dawarich, opening: .loading, latency: 0.05),
                                            now: now, calendar: calendar)
        await session.prepare()
        let model = session.history, server = try XCTUnwrap(session.server)
        let day = calendar.date(byAdding: .day, value: -20, to: calendar.startOfDay(for: now))!
        XCTAssertNil(server.snapshot.points[day])
        XCTAssertNil(model.selectedPoint)
        try await waitWhileLoading(server, model) { model.selectedPoint != nil }
        XCTAssertNotNil(model.selectedPoint, "The needle's own hour arrives first and places the marker")
        XCTAssertEqual(model.cameraCenter, model.renderPose?.coordinate)
        try await waitWhileLoading(server, model) { server.snapshot.days.first(where: { $0.day == day })?.state == .loaded }
        XCTAssertEqual(server.snapshot.days.first { $0.day == day }?.state, .loaded)
        XCTAssertFalse(model.awaitingHistory)
    }

    func testPlaybackCrossesHistoryThatArrivedWhileItPlayed() async throws {
        let session = HistoryPreviewSession(configuration: .init(source: .dawarich, opening: .loading, latency: 0.3),
                                            now: now, calendar: calendar)
        await session.prepare()
        let model = session.history
        let server = try XCTUnwrap(session.server)
        try await waitWhileLoading(server, model) { model.selectedPoint != nil }
        let start = try XCTUnwrap(model.selectedPoint?.timestamp)
        model.setRulerStep(1)
        model.playbackRate = 50
        model.togglePlayback()
        // The first window ends half an hour on; the rest arrive during playback and are held until it pauses.
        let beyond = start.addingTimeInterval(2 * 3_600)
        try await waitWhileLoading(server, model) { (model.rulerTime ?? start) >= beyond }
        XCTAssertGreaterThanOrEqual(model.rulerTime ?? start, beyond, "Playback continues into history that arrived while it played")
        model.pause()
    }

    func testStubClientAndStoreReadOnlyMemoryAndKeepUnavailableDaysMissing() async throws {
        PreviewRequestTrap.reset()
        _ = URLProtocol.registerClass(PreviewRequestTrap.self)
        defer { URLProtocol.unregisterClass(PreviewRequestTrap.self) }
        let fixture = HistoryPreviewFixture(source: .dawarich, now: now, calendar: calendar)
        let client = HistoryPreviewClient(details: fixture.serverDetails)
        let store = HistoryPreviewServerStore(fixture: fixture)
        let downloadable = calendar.date(byAdding: .day, value: -15, to: fixture.now)!
        let missing = calendar.date(byAdding: .day, value: -60, to: fixture.now)!
        XCTAssertNotNil(client.points(on: downloadable))
        XCTAssertNil(client.points(on: missing))
        XCTAssertNil(store.snapshot.points[downloadable])
        let downloaded = await store.points(on: downloadable)
        XCTAssertFalse(downloaded.isEmpty)
        XCTAssertEqual(store.snapshot.days.first { $0.day == downloadable }?.state, .loaded)
        for source in [ServerHistoryRequestSource.ruler, .calendar, .calendarMonth, .navigation, .phoneNames] {
            store.requestDays(in: missing...missing, source: source)
            store.requestStopNames(in: missing...missing, source: source)
            store.requestDays(in: nil, source: source)
        }
        store.requestTracks(in: missing...downloadable)
        let unavailable = await store.points(on: missing)
        XCTAssertTrue(unavailable.isEmpty)
        XCTAssertNil(store.snapshot.points[missing])
        XCTAssertEqual(store.snapshot.days.first { $0.day == missing }?.state, .notDownloaded)
        store.cancelPointRequests()
        store.cancelTrackRequests()
        XCTAssertEqual(PreviewRequestTrap.count, 0)
    }

    func testPreviewLeavesArchiveQueueTripLogDefaultsAndCachesUnchanged() async throws {
        let files = try persistentFiles()
        let defaults = UserDefaults.standard.dictionaryRepresentation() as NSDictionary
        let tripDefaults = TripLog.defaults
        let trips = TripLog.trips
        PreviewRequestTrap.reset()
        _ = URLProtocol.registerClass(PreviewRequestTrap.self)
        defer { URLProtocol.unregisterClass(PreviewRequestTrap.self) }
        for source in [HistoryPreviewConfiguration.Source.phone, .dawarich] {
            let session = HistoryPreviewSession(configuration: .init(source: source, opening: .goto), now: now, calendar: calendar)
            await session.prepare()
            _ = HistoryPreviewView(session: session).body
            _ = HistoryRuler(history: session.history, onLive: session.history.returnToLive, metric: true, opensGoTo: true).body
            _ = HistoryGoToView(history: session.history, metric: true).body
            session.history.requestCalendarMonth(calendar.dateInterval(of: .month, for: session.fixture.now)!)
            session.history.requestCalendarDay(session.fixture.phone.first!.timestamp)
            let trip = try XCTUnwrap(session.tripLog.previewTrips.first)
            session.history.showTrip(trip.start...trip.end)
            session.history.closeCalendar()
            session.history.returnToLive()
            session.history.setConsumerActive(false)
        }
        XCTAssertEqual(PreviewRequestTrap.count, 0)
        XCTAssertTrue(TripLog.defaults === tripDefaults)
        XCTAssertEqual(TripLog.trips, trips)
        XCTAssertEqual(UserDefaults.standard.dictionaryRepresentation() as NSDictionary, defaults)
        XCTAssertEqual(try persistentFiles(), files)
    }

    private func signature(_ points: [RecordedLocation]) -> [[Double]] {
        points.map { [Double($0.id), $0.timestamp.timeIntervalSince1970, $0.latitude, $0.longitude] }
    }

    // Read paths directly: GLManager.cacheDatabasePath itself can migrate the real queue.
    private func persistentFiles() throws -> [String: String] {
        let files = FileManager.default
        var roots: [URL] = []
        for directory in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory] {
            if let base = files.urls(for: directory, in: .userDomainMask).first {
                roots += ["Recent Locations", "Server History", "DawarichInsights", "GLLoggerCache.sqlite",
                          "GLLoggerCache.sqlite-wal", "GLLoggerCache.sqlite-shm", "GLLoggerCache.sqlite-journal"]
                    .map { base.appendingPathComponent($0) }
            }
        }
        if let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots += ["trips.sqlite", "trips.sqlite-wal", "trips.sqlite-shm"].map { documents.appendingPathComponent($0) }
        }
        var snapshot: [String: String] = [:]
        for root in roots where files.fileExists(atPath: root.path) {
            let descendants = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? []
            for url in [root] + descendants {
                let attributes = try files.attributesOfItem(atPath: url.path)
                let modified = String(describing: attributes[.modificationDate])
                if attributes[.type] as? FileAttributeType == .typeRegular {
                    snapshot[url.path] = modified + SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
                } else { snapshot[url.path] = modified }
            }
        }
        return snapshot
    }
}

private final class PreviewRequestTrap: URLProtocol {
    private static let lock = NSLock()
    private static var requests = 0
    static var count: Int { lock.lock(); defer { lock.unlock() }; return requests }
    static func reset() { lock.lock(); requests = 0; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests += 1; Self.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
    override func stopLoading() {}
}
#endif

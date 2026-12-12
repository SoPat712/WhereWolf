import XCTest
import MapKit
@testable import WhereWolf

final class ReplayFlightTests: XCTestCase {
    private func coordinate(_ latitude: Double, _ longitude: Double) -> ReplayCoordinate {
        ReplayCoordinate(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }

    private func angle(_ a: ReplayCoordinate, _ b: ReplayCoordinate) -> Double {
        let radians = Double.pi / 180
        let x = cos(a.latitude * radians) * cos(b.latitude * radians) * cos((b.longitude - a.longitude) * radians)
            + sin(a.latitude * radians) * sin(b.latitude * radians)
        return acos(min(1, max(-1, x)))
    }

    // MARK: Great circle

    func testSlerpKeepsEndpointsExactAndPutsTheMidpointOnTheGreatCircle() {
        let start = coordinate(40.6, -73.8), end = coordinate(28.6, 77.1)
        XCTAssertEqual(start.slerped(to: end, fraction: 0), start)
        XCTAssertEqual(start.slerped(to: end, fraction: 1), end)
        XCTAssertEqual(start.slerped(to: end, fraction: -0.5), start)
        XCTAssertEqual(start.slerped(to: end, fraction: 1.5), end)
        let middle = start.slerped(to: end, fraction: 0.5)
        let whole = angle(start, end)
        XCTAssertEqual(angle(start, middle), whole / 2, accuracy: 1e-9)
        XCTAssertEqual(angle(middle, end), whole / 2, accuracy: 1e-9)
        let quarter = start.slerped(to: end, fraction: 0.25)
        XCTAssertEqual(angle(start, quarter) + angle(quarter, end), whole, accuracy: 1e-9, "On the great circle")
        XCTAssertEqual(angle(start, quarter), whole / 4, accuracy: 1e-9, "At the edge's time fraction")
        // This long a flight curves far north of the straight line on the map.
        XCTAssertGreaterThan(middle.latitude, start.interpolated(to: end, fraction: 0.5).latitude + 20)
    }

    func testSlerpCrossesTheAntimeridianTheShortWay() {
        let start = coordinate(10, 170), end = coordinate(-10, -170)
        let middle = start.slerped(to: end, fraction: 0.5)
        XCTAssertEqual(abs(middle.longitude), 180, accuracy: 1e-9)
        XCTAssertEqual(middle.latitude, 0, accuracy: 1e-9)
        for step in 1..<10 {
            let point = start.slerped(to: end, fraction: Double(step) / 10)
            XCTAssertGreaterThanOrEqual(abs(point.longitude), 169.999, "Never back across the whole map")
        }
        let east = coordinate(0, 0).slerpedDirection(to: coordinate(0, 60), fraction: 0.5)
        XCTAssertEqual(east?.dx ?? 0, 1, accuracy: 1e-6)
        XCTAssertEqual(east?.dy ?? 1, 0, accuracy: 1e-6)
        let across = start.slerpedDirection(to: end, fraction: 0.5)
        XCTAssertGreaterThan(across?.dx ?? 0, 0.5, "Eastward over the antimeridian, not westward around the world")
        let same = coordinate(10, 20).slerped(to: coordinate(10, 20), fraction: 0.5)
        XCTAssertEqual(same.latitude, 10, accuracy: 1e-9)
        XCTAssertEqual(same.longitude, 20, accuracy: 1e-9)
    }

    // MARK: Flight edges and loading breaks

    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func points() -> [RecordedLocation] {
        // A drive, a window still to load between fixes 2 and 3, more driving, then a flight between 4 and 5.
        let rows: [(Double, Double, Double)] = [(0, 40, -73.9), (60, 40.001, -73.9), (120, 40.002, -73.9),
                                                (7_200, 40.05, -73.95), (7_260, 40.051, -73.95),
                                                (40_000, 28.6, 77.1), (40_060, 28.601, 77.1)]
        return rows.enumerated().map {
            RecordedLocation(id: Int64($0.offset + 1), timestamp: start.addingTimeInterval($0.element.0),
                             latitude: $0.element.1, longitude: $0.element.2)
        }
    }

    func testAFlightEdgePlaysForSecondsWhileAWindowStillToLoadJumps() {
        let timeline = ReplayTimeline(points: points(), breaks: [3], flights: [5])
        XCTAssertEqual(timeline.duration(segment: 2, rate: 1), 0.2, accuracy: 1e-9, "A window still to load jumps")
        XCTAssertEqual(timeline.duration(segment: 4, rate: 1), ReplayPacing.flightDuration, accuracy: 1e-9)
        XCTAssertEqual(ReplayPacing.flightDuration, 3)
        XCTAssertEqual(timeline.duration(segment: 4, rate: 2), 1.5, accuracy: 1e-9, "Scaled by rate like other segments")
        XCTAssertEqual(timeline.duration(segment: 4, rate: 0.25), 12, accuracy: 1e-9)
        XCTAssertEqual(timeline.distance(from: 3, through: 6), timeline.distance(from: 3, through: 4)
                       + timeline.distance(from: 5, through: 6), accuracy: 1e-6, "The flight adds no ground distance")
        XCTAssertTrue(timeline.stays.isEmpty)
    }

    func testTheRouteBreaksAtBothButTheMarkerFliesOnlyTheFlight() throws {
        let points = points()
        let geometry = ReplayRouteGeometry(points: points, breaks: [3], flightEdges: [5])
        XCTAssertEqual(geometry.breaks, [3, 5], "The line stays broken across the flight")
        XCTAssertEqual(geometry.flightEdges, [5])
        XCTAssertEqual(geometry.flightEdge(at: 4.5), 5)
        XCTAssertNil(geometry.flightEdge(at: 4), "On the ground at the departure fix")
        XCTAssertNil(geometry.flightEdge(at: 5), "Landed")
        XCTAssertNil(geometry.flightEdge(at: 2.5), "A window still to load is not a flight")
        let arc = geometry.flightArc(5, samples: 8)
        XCTAssertEqual(arc.count, 9)
        XCTAssertEqual(arc.first?.latitude, points[4].latitude)
        XCTAssertEqual(arc.last?.longitude, points[5].longitude)
        XCTAssertTrue(geometry.flightArc(3).isEmpty)
        let early = try XCTUnwrap(geometry.direction(at: 4.1)), late = try XCTUnwrap(geometry.direction(at: 4.9))
        let tangent = try XCTUnwrap(ReplayCoordinate(points[4].coordinate)
            .slerpedDirection(to: ReplayCoordinate(points[5].coordinate), fraction: 0.1))
        XCTAssertEqual(early.dx, tangent.dx, accuracy: 1e-9, "The arrow follows the arc's tangent")
        XCTAssertEqual(early.dy, tangent.dy, accuracy: 1e-9)
        XCTAssertLessThan(early.dy, 0, "Heading north out of the west")
        XCTAssertGreaterThan(late.dy, 0, "And south into the east")
        let along = ReplayCoordinate.along(ReplayCoordinate(points[4].coordinate), ReplayCoordinate(points[5].coordinate),
                                           fraction: 0.5, flight: true)
        XCTAssertEqual(along, ReplayCoordinate(points[4].coordinate)
            .slerped(to: ReplayCoordinate(points[5].coordinate), fraction: 0.5))
    }

    func testScrubSmoothingGlidesAlongAFlightButNotAcrossAWindowStillToLoad() {
        let loading: IndexSet = [3]
        XCTAssertTrue(ReplayScrubMotion.glides(from: 4.2, to: 4.8, breaks: loading), "Inside the flight")
        XCTAssertTrue(ReplayScrubMotion.glides(from: 3.5, to: 5.5, breaks: loading), "Across the flight")
        XCTAssertFalse(ReplayScrubMotion.glides(from: 1.5, to: 3.5, breaks: loading))
        XCTAssertFalse(ReplayScrubMotion.glides(from: 3.5, to: 2.5, breaks: loading))
        XCTAssertTrue(ReplayScrubMotion.glides(from: 3, to: 3, breaks: loading))
        XCTAssertFalse(ReplayScrubMotion.glides(from: 4.5, to: 5.5, breaks: [5]), "A flight listed as a break still jumps")
    }

    // MARK: Server history

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }
    private var now: Date { ISO8601DateFormatter().date(from: "2026-11-12T18:00:00Z")! }
    private var day: Date { calendar.startOfDay(for: ISO8601DateFormatter().date(from: "2020-01-01T12:00:00Z")!) }

    private func flightHistory() -> (snapshot: ServerHistorySnapshot, server: [RecordedLocation]) {
        let rows: [(Double, Double, Double)] = [(8 * 3_600, 40.64, -73.78), (8 * 3_600 + 120, 40.641, -73.78),
                                                (15 * 3_600, 51.47, -0.45), (15 * 3_600 + 120, 51.471, -0.45)]
        let server = rows.enumerated().map {
            RecordedLocation(id: -Int64($0.offset + 1), timestamp: day.addingTimeInterval($0.element.0),
                             latitude: $0.element.1, longitude: $0.element.2)
        }
        let flight = DawarichFlight(id: 7, fromCode: "AAA", toCode: "BBB", fromName: nil, toName: nil, airline: nil,
                                    number: nil, departure: day.addingTimeInterval(8 * 3_600 + 1_200),
                                    arrival: day.addingTimeInterval(14 * 3_600 + 2_400),
                                    lines: [[.init(latitude: 40.64, longitude: -73.78), .init(latitude: 51.47, longitude: -0.45)]])
        var snapshot = ServerHistorySnapshot(firstDay: day, days: [.init(day: day, pointCount: 4, distance: 5_500_000,
                                                                         state: .loaded)], calendar: calendar)
        snapshot.points[day] = server.map { ServerHistoryPoint(location: $0) }
        snapshot.stopNames = DawarichStopNames(flights: [flight])
        return (snapshot, server)
    }

    @MainActor private func flightModel() async -> (HistoryPlaybackModel, [RecordedLocation]) {
        let now = now
        let phone = [RecordedLocation(id: 1, timestamp: now.addingTimeInterval(-600), latitude: 40, longitude: -73),
                     RecordedLocation(id: 2, timestamp: now.addingTimeInterval(-30), latitude: 40.001, longitude: -73)]
        let model = HistoryPlaybackModel(pointLoader: { _, done in done(phone) }, payloadLoader: { _, done in done([:]) },
            places: { [] }, clock: { now }, serverHistory: nil, queueLoader: { $0([]) })
        model.setConsumerActive(true)
        let history = flightHistory()
        await withCheckedContinuation { continuation in
            model.applyServerHistory(history.snapshot) { continuation.resume() }
        }
        return (model, history.server)
    }

    @MainActor func testScrubbingIntoAFlightPlacesTheMarkerOnItsGreatCircle() async throws {
        let (model, server) = await flightModel()
        defer { model.setConsumerActive(false) }
        let time = day.addingTimeInterval(11.5 * 3_600)
        model.scrub(to: time)
        let geometry = try XCTUnwrap(model.routeGeometry)
        XCTAssertEqual(geometry.flightEdges, [2])
        XCTAssertTrue(geometry.breaks.contains(2))
        let pose = try XCTUnwrap(model.renderPose)
        let fraction = time.timeIntervalSince(server[1].timestamp) / server[2].timestamp.timeIntervalSince(server[1].timestamp)
        XCTAssertEqual(pose.position, 1 + fraction, accuracy: 1e-9, "No snap to the departure fix")
        let expected = ReplayCoordinate(server[1].coordinate).slerped(to: ReplayCoordinate(server[2].coordinate),
                                                                     fraction: fraction)
        XCTAssertEqual(pose.coordinate.latitude, expected.latitude, accuracy: 1e-9)
        XCTAssertEqual(pose.coordinate.longitude, expected.longitude, accuracy: 1e-9)
        XCTAssertEqual(model.rulerTime, time)
    }

    @MainActor func testPlaybackFliesAFlightEdgeOverThreeSeconds() async throws {
        let (model, server) = await flightModel()
        defer { model.setConsumerActive(false) }
        model.scrub(to: server[1].timestamp)
        XCTAssertEqual(model.selectedIndex, 1)
        model.togglePlayback()
        XCTAssertTrue(model.isPlaying)
        model.advancePlayback(by: 1.5)
        let pose = try XCTUnwrap(model.renderPose)
        XCTAssertEqual(pose.position, 1.5, accuracy: 1e-9)
        let expected = ReplayCoordinate(server[1].coordinate).slerped(to: ReplayCoordinate(server[2].coordinate), fraction: 0.5)
        XCTAssertEqual(pose.coordinate.latitude, expected.latitude, accuracy: 1e-9)
        XCTAssertEqual(pose.coordinate.longitude, expected.longitude, accuracy: 1e-9)
        model.advancePlayback(by: 1.6)
        XCTAssertEqual(model.selectedIndex, 2, "Landed after three seconds")
        model.pause()
    }

    // MARK: Camera

    func testTheCameraFramesAFlightOnceAndFliesBackOnLanding() {
        let flight = Date(timeIntervalSince1970: 1_000), other = Date(timeIntervalSince1970: 2_000)
        var framing = ReplayFlightFraming()
        XCTAssertEqual(framing.update(edge: nil, following: true), .none)
        XCTAssertEqual(framing.update(edge: flight, following: true), .enter(flight))
        for _ in 0..<5 { XCTAssertEqual(framing.update(edge: flight, following: true), .none, "One transition in") }
        XCTAssertEqual(framing.update(edge: nil, following: true), .leave)
        XCTAssertEqual(framing.update(edge: nil, following: true), .none, "One transition out")
        // A fast scrub through two flights retargets once per change, never stacking.
        XCTAssertEqual(framing.update(edge: flight, following: true), .enter(flight))
        XCTAssertEqual(framing.update(edge: other, following: true), .enter(other))
        XCTAssertEqual(framing.update(edge: nil, following: true), .leave)
    }

    func testAFreedCameraOrTheOverviewIsLeftWhereThePersonPutIt() {
        let flight = Date(timeIntervalSince1970: 1_000)
        var framing = ReplayFlightFraming()
        XCTAssertEqual(framing.update(edge: flight, following: false), .none, "A freed camera never frames")
        XCTAssertEqual(framing.update(edge: nil, following: false), .none, "Nor flies back on landing")
        XCTAssertEqual(framing.update(edge: flight, following: true), .enter(flight))
        XCTAssertEqual(framing.update(edge: flight, following: false), .release, "Freed in the air: stays put")
        XCTAssertNil(framing.framed)
        XCTAssertEqual(framing.update(edge: nil, following: false), .none)
        XCTAssertEqual(framing.update(edge: flight, following: true), .enter(flight), "Following again frames the arc")
        framing.decline()
        XCTAssertEqual(framing.update(edge: flight, following: true), .none, "A zoom keeps the rest of that flight on the marker")
        XCTAssertEqual(framing.update(edge: nil, following: true), .none, "Nothing to fly back from")
        XCTAssertEqual(framing.update(edge: flight, following: true), .enter(flight), "The next time in the air frames again")
    }

    // MARK: Tile warming

    func testWarmingRunsOncePerFlightAndAtMostTwoSnapshotsAtATime() {
        let first = Date(timeIntervalSince1970: 1_000), second = Date(timeIntervalSince1970: 2_000)
        var plan = ReplayTileWarmupPlan()
        let started = plan.request(first)
        XCTAssertEqual(started.map(\.part), [.arc, .arrival])
        XCTAssertEqual(plan.running.count, ReplayTileWarmupPlan.maximumRunning)
        XCTAssertEqual(plan.request(first), [], "Once per flight")
        XCTAssertEqual(plan.request(second), [], "Waits for a free slot")
        XCTAssertEqual(plan.running.count, 2)
        XCTAssertEqual(plan.finish(started[0], succeeded: true).map(\.part), [.departure])
        XCTAssertEqual(plan.finish(started[0], succeeded: true), [], "A finished job finishes once")
        XCTAssertFalse(plan.isWarm(first))
        XCTAssertTrue(plan.isWarming(first))
        let next = plan.finish(started[1], succeeded: true)
        XCTAssertEqual(next.map(\.flight), [second])
        XCTAssertEqual(plan.running.count, 2)
        _ = plan.finish(ReplayTileWarmupPlan.Job(flight: first, part: .departure), succeeded: true)
        XCTAssertTrue(plan.isWarm(first))
        XCTAssertEqual(plan.request(first), [], "Still once per launch after warming")
        let cancelled = plan.cancelAll()
        XCTAssertEqual(Set(cancelled.map(\.flight)), [second])
        XCTAssertTrue(plan.running.isEmpty)
        XCTAssertTrue(plan.waiting.isEmpty)
        XCTAssertTrue(plan.isWarm(first), "Cancelling keeps what already warmed")
        XCTAssertEqual(plan.request(first), [])
        XCTAssertEqual(plan.request(second).count, 2, "A cancelled flight may warm again later")
    }

    @MainActor func testTheWarmerKeepsTwoSnapshotsRunningAndCancelsWhenHidden() {
        var started: [MKMapSnapshotter.Options] = []
        let warmer = ReplayTileWarmer(start: { options, _ in started.append(options); return nil })
        let first = Date(timeIntervalSince1970: 1_000), second = Date(timeIntervalSince1970: 2_000)
        let parts = ReplayTileWarmupPlan.Part.allCases.map { ($0, MKMapSnapshotter.Options()) }
        warmer.warm(first, parts: parts)
        warmer.warm(second, parts: parts)
        warmer.warm(first, parts: parts)
        XCTAssertEqual(started.count, 2)
        XCTAssertEqual(warmer.runningCount, 2)
        warmer.finish(.init(flight: first, part: .arc), ok: true)
        XCTAssertEqual(started.count, 3)
        warmer.cancelAll()
        XCTAssertEqual(warmer.runningCount, 0)
        XCTAssertFalse(warmer.hasRequested(second))
        XCTAssertEqual(warmer.state(of: second), ReplayTileWarmer.enabled ? "cold" : "off")
    }

    func testFlightsWarmWhenOnTheRulerOrAFewHoursAheadOfPlayback() {
        let timestamps = (0..<8).map { Date(timeIntervalSince1970: Double($0) * 3_600) }
        let edges: IndexSet = [3, 7]
        XCTAssertEqual(ReplayFlightTiles.due(flightEdges: edges, timestamps: timestamps, window: 0..<3, position: 1,
                                             playing: false), [3], "A departure fix on the ruler")
        XCTAssertEqual(ReplayFlightTiles.due(flightEdges: edges, timestamps: timestamps, window: 0..<2, position: 1,
                                             playing: false), [])
        XCTAssertEqual(ReplayFlightTiles.due(flightEdges: edges, timestamps: timestamps, window: 0..<2, position: 1,
                                             playing: true), [3], "Two hours ahead while playing")
        XCTAssertEqual(ReplayFlightTiles.due(flightEdges: edges, timestamps: timestamps, window: 0..<2, position: 1,
                                             playing: true, lookahead: 1_800), [])
        XCTAssertEqual(ReplayFlightTiles.due(flightEdges: edges, timestamps: timestamps, window: 0..<1, position: 6.5,
                                             playing: false), [7], "The flight the marker is in")
        let bounds = ReplayFlightTiles.bounds([CLLocationCoordinate2D(latitude: 0, longitude: 170),
                                               CLLocationCoordinate2D(latitude: 0, longitude: 180),
                                               CLLocationCoordinate2D(latitude: 0, longitude: -170)])
        XCTAssertEqual(bounds?.width ?? 0, MKMapRect.world.width * 20 / 360, accuracy: 1, "One piece across the antimeridian")
    }
}

import XCTest
import MapKit
import SwiftUI
@testable import WhereWolf

@MainActor
final class ReplayRouteRendererTests: XCTestCase {
    func testShelfIntervalMasksFineAndCoarseRoutesWithoutChangingSourcePositions() {
        let input = dailyRoute(days: 3, count: 5)
        let start = input.calendar.startOfDay(for: input.dates[5])
        let end = input.calendar.date(byAdding: .day, value: 1, to: start)!
        let interval = DateInterval(start: start, end: end)
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids, position: 7.5)
        let display = ReplayRouteDisplay(fine)
        _ = display.setHistoryInterval(interval, dates: input.dates, source: ObjectIdentifier(fine))
        XCTAssertEqual(fine.fullRoute.pointCount, 15)
        XCTAssertEqual(fine.position, 7.5)
        XCTAssertEqual(display.visibleHighlight(0...14), 5...9)
        XCTAssertNil(display.visibleHighlight(0...4))
        for future in [false, true] {
            XCTAssertTrue(fine.layerCoverage(future: future).allSatisfy { $0.start >= 5 && $0.end <= 9 })
        }
        XCTAssertFalse(fine.layerCoverage(future: false).isEmpty)
        let identities = fine.overlays.map(ObjectIdentifier.init)
        XCTAssertTrue(display.setHistoryInterval(interval, dates: input.dates, source: ObjectIdentifier(fine)).isEmpty)
        XCTAssertEqual(identities, fine.overlays.map(ObjectIdentifier.init))
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates,
            tracks: nil, calendar: input.calendar, bucket: 40, highlight: nil)
        _ = display.stage(geometry, position: 7.5)
        XCTAssertNil(display.arrival(on: input.calendar.startOfDay(for: input.dates[0]), position: 7.5))
        let middle = display.arrival(on: start, position: 7.5)
        XCTAssertNotNil(middle)
        let window = builder.build(points: input.points, ids: input.ids, dates: input.dates,
            tracks: nil, calendar: input.calendar, bucket: 40, highlight: nil, interval: interval)
        XCTAssertEqual(window.sourceIndices.first, 5, "The first in-window fix survives simplification without yesterday's join")
        XCTAssertEqual(window.sourceIndices.last, 9)
        XCTAssertEqual(Set(window.days.keys), [start])
        _ = display.stage(window, position: 7.5)
        _ = display.setArrivalDays([start: [5...9]], concealed: [start])
        _ = display.setArrivalDays([start: [5...9]], concealed: [])
        XCTAssertTrue(fine.layerCoverage(future: false).allSatisfy { $0.start >= 5 && $0.end <= 9 },
                      "Finishing an arrival must not reveal other shelf dates")
        _ = display.stage(nil, position: 7.5)
        _ = display.setHistoryInterval(nil, dates: input.dates, source: ObjectIdentifier(fine))
        XCTAssertEqual(display.visibleHighlight(0...14), 0...14)
        XCTAssertTrue(fine.concealed.isEmpty)
    }

    func testShelfIntervalFiltersUntimedServerTracksAndEmptyWindows() {
        let input = dailyRoute(days: 3, count: 3)
        let days = [0, 3, 6].map { input.calendar.startOfDay(for: input.dates[$0]) }
        let tracks = ReplayDayTracks(days: Dictionary(uniqueKeysWithValues: days.enumerated().map {
            ($0.element, [MKMapPoint(x: Double($0.offset) * 1000, y: 1000),
                          MKMapPoint(x: Double($0.offset) * 1000 + 500, y: 2000)])
        }), preferredDays: Set(days))
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates,
            tracks: tracks, calendar: input.calendar, bucket: 40, highlight: nil)
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids)
        let display = ReplayRouteDisplay(fine)
        let interval = DateInterval(start: days[1], end: days[2])
        _ = display.setHistoryInterval(interval, dates: input.dates, source: ObjectIdentifier(fine))
        _ = display.stage(geometry, position: 4)
        XCTAssertNil(display.arrival(on: days[0], position: 4))
        XCTAssertNil(display.arrival(on: days[2], position: 4))
        let visible = display.arrival(on: days[1], position: 4)!
        XCTAssertEqual(visible.ranges, geometry.days[days[1]])
        let after = days[2].addingTimeInterval(2 * 86_400)
        _ = display.setHistoryInterval(DateInterval(start: after, duration: 86_400), dates: input.dates, source: ObjectIdentifier(fine))
        XCTAssertNil(display.arrival(on: days[1], position: 4))
        XCTAssertTrue(fine.layerCoverage(future: true).isEmpty)
        XCTAssertNil(display.visibleHighlight(0...8))
    }

    func testPartialWindowGapsSurviveFineSectionsSimplificationAndHighlight() {
        let input = dailyRoute(days: 1, count: 4)
        let breaks = IndexSet([2])
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids,
                                          position: 1.5, now: 10, breaks: breaks)
        XCTAssertEqual(fine.sections.map { $0.start...$0.end }, [0...1, 2...3])
        XCTAssertEqual(fine.sections[1].prefix, 0)
        for future in [false, true] {
            XCTAssertTrue(fine.layerCoverage(future: future, now: 10).allSatisfy {
                !($0.start < 2 && $0.end >= 2)
            })
        }
        _ = fine.highlight(0...3)
        XCTAssertEqual(fine.highlightOverlays.count, 2)
        var builder = ReplayDayRouteBuilder()
        let coarse = builder.build(points: input.points, ids: input.ids, dates: input.dates, tracks: nil,
                                   calendar: input.calendar, bucket: 40, highlight: nil, breaks: breaks)
        XCTAssertEqual(coarse.spans, [0...1, 2...3])
        XCTAssertEqual(coarse.sourceIndices, [0, 1, 2, 3])
        let presentation = ReplayRoutePresentation(dayGeometry: coarse, position: 1.5, now: 10)
        XCTAssertEqual(presentation.breaks, breaks)
    }

    func testPreferredTrackKeepsWholeDayWhileItsRawNeedleWindowIsPartial() {
        let input = dailyRoute(days: 1, count: 4)
        let day = input.calendar.startOfDay(for: input.dates[0])
        let full = [MKMapPoint(x: 1000, y: 2000), MKMapPoint(x: 2000, y: 3000)]
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates,
            tracks: ReplayDayTracks(days: [day: full], preferredDays: [day]),
            calendar: input.calendar, bucket: 40, highlight: nil)
        XCTAssertEqual(geometry.points.count, 2)
        XCTAssertEqual(geometry.points.last?.x, full.last?.x)
        XCTAssertTrue(geometry.sourceIndices.isEmpty, "Untimed tracks cannot invent point anchors")
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids)
        let display = ReplayRouteDisplay(fine)
        _ = display.stage(geometry, position: 2, now: 10)
        XCTAssertTrue(display.arrival(on: day, position: 2)?.route.isUnmarked == true)
    }

    func testUnknownWindowDoesNotInventAStayOrTravelDistance() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RecordedLocation(id: -1, timestamp: start, latitude: 40, longitude: -73),
            RecordedLocation(id: -2, timestamp: start.addingTimeInterval(3600), latitude: 41, longitude: -73),
            RecordedLocation(id: -3, timestamp: start.addingTimeInterval(3660), latitude: 41, longitude: -73)
        ]
        let timeline = ReplayTimeline(points: points, breaks: IndexSet([1]))
        XCTAssertTrue(timeline.stays.isEmpty)
        XCTAssertEqual(timeline.distance(from: 0, through: 2), 0)
        XCTAssertGreaterThan(timeline.duration(segment: 0, rate: 1), 0)
    }

    func testArrivalsStartWhenGeometryIsReadyAndDoNotRestartForPointOrZoomReplacement() {
        let first = Date(timeIntervalSince1970: 0), second = Date(timeIntervalSince1970: 86_400)
        var schedule = ReplayArrivalSchedule()
        schedule.observe([], active: true, reduceMotion: false)
        schedule.observe([first], active: true, reduceMotion: false)
        XCTAssertEqual(schedule.concealed(at: 10), [first])
        XCTAssertNil(schedule.nextDeadline(after: 10), "A track may still be simplifying off-main")
        schedule.start(first, at: 10)
        schedule.observe([first, second], active: true, reduceMotion: false)
        schedule.start(second, at: 10.3)
        schedule.observe([first, second], active: true, reduceMotion: false)
        schedule.start(first, at: 10.5)
        XCTAssertEqual(schedule.started[first], 10)
        XCTAssertEqual(schedule.concealed(at: 10.81), [second])
        XCTAssertEqual(schedule.nextDeadline(after: 10.81)!, 11.1, accuracy: 0.001)
        XCTAssertEqual(schedule.days, [first, second], "Completed strokes stay covered until their overlays render")
        schedule.finish(first)
        schedule.observe([second], active: true, reduceMotion: false)
        XCTAssertEqual(schedule.days, [second])
    }

    func testArrivalsSkipInitialSnapshotsHiddenScenesAndReduceMotion() {
        let day = Date(timeIntervalSince1970: 0)
        var schedule = ReplayArrivalSchedule()
        schedule.observe([day], active: true, reduceMotion: false)
        XCTAssertTrue(schedule.days.isEmpty)
        schedule.observe([], active: true, reduceMotion: false)
        schedule.observe([day], active: false, reduceMotion: false)
        schedule.observe([day], active: true, reduceMotion: false)
        XCTAssertTrue(schedule.days.isEmpty)
        schedule.observe([], active: true, reduceMotion: false)
        schedule.observe([day], active: true, reduceMotion: false)
        schedule.start(day, at: 10)
        schedule.observe([day], active: true, reduceMotion: true)
        XCTAssertTrue(schedule.concealed(at: 10.1).isEmpty)
        XCTAssertNil(schedule.nextDeadline(after: 10.1))
        schedule.observe([day], active: true, reduceMotion: false)
        XCTAssertTrue(schedule.days.isEmpty)
    }

    func testArrivalMasksOnlyNewSegmentsAndWaitsForRenderAfterUnmasking() {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 4_000), position: 1_500, now: 10)
        let display = ReplayRouteDisplay(route)
        let day = Date(timeIntervalSince1970: 0), hidden = 800...2_400
        _ = display.setArrivalDays([day: [hidden]], concealed: [day], now: 10)
        XCTAssertEqual(route.position, 1_500)
        for future in [false, true] {
            for span in route.layerCoverage(future: future, now: 10) {
                XCTAssertTrue(span.end <= hidden.lowerBound || span.start >= hidden.upperBound)
            }
        }
        // Both boundary sections retain their already visible pieces, using native vector renderers.
        for overlay in route.overlays {
            let line = overlay as! MKPolyline
            for index in 0..<line.pointCount {
                let point = line.points()[index]
                let hiddenPoints = route.fullRoute.points()
                XCTAssertFalse(point.x > hiddenPoints[hidden.lowerBound].x && point.x < hiddenPoints[hidden.upperBound].x)
            }
            XCTAssertTrue(type(of: route.renderer(for: overlay)!) == MKPolylineRenderer.self)
        }
        display.renderingBegan()
        _ = display.setArrivalDays([day: [hidden]], concealed: [], now: 11)
        display.renderingFinished(fullyRendered: true)
        XCTAssertFalse(display.arrivalsRendered, "An in-flight render cannot dismiss the entrance layer")
        route.expireCoverage(now: 20)
        XCTAssertFalse(display.arrivalsRendered, "The ordinary coverage timeout is not a render confirmation")
        display.renderingBegan()
        display.renderingFinished(fullyRendered: true)
        XCTAssertTrue(display.arrivalsRendered)
        XCTAssertEqual(route.position, 1_500)
    }

    func testSimplifiedTrackArrivalKeepsItsSpansAndMasksTheUnmarkedSection() throws {
        let input = dailyRoute(days: 1, count: 30)
        let day = input.calendar.date(byAdding: .day, value: -1, to: input.dates[0])!
        let lines = [Array(input.points[0..<5]), Array(input.points[10..<15])]
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates,
            tracks: ReplayDayTracks(segments: [day: lines]), calendar: input.calendar, bucket: 4, highlight: nil)
        XCTAssertEqual(geometry.days[day]?.count, 2)
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids)
        let display = ReplayRouteDisplay(fine)
        _ = display.setUnmarked(true)
        _ = display.setArrivalDays([:], concealed: [day])
        _ = display.stage(geometry, position: 0)
        let arriving = try XCTUnwrap(display.arrival(on: day, position: 0))
        XCTAssertEqual(arriving.ranges, geometry.days[day])
        XCTAssertEqual(arriving.route.concealed, arriving.ranges)
        XCTAssertEqual(arriving.position, geometry.position(for: 0))
        display.renderingBegan(); display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        XCTAssertTrue(display.isSimplified)
        XCTAssertEqual(display.presentation.concealed, arriving.ranges)
        _ = display.setArrivalDays([:], concealed: [])
        XCTAssertFalse(display.arrivalsRendered)
        display.renderingBegan(); display.renderingFinished(fullyRendered: true)
        XCTAssertTrue(display.arrivalsRendered)
    }

    func testArrivalLayerDrawsForwardWithoutMovingTheCameraAndHonorsReduceMotion() throws {
        let values = coordinates(count: 300)
        let route = ReplayRoutePresentation(coordinates: values, position: 150.5)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        map.region = MKCoordinateRegion(center: values[150], latitudinalMeters: 2_000, longitudinalMeters: 2_000)
        let camera = MapCamera(map.camera)
        let layer = ReplayArrivalLayer()
        layer.update(route: route, ranges: [50...250], position: 150.5,
            coordinate: interpolated(values, at: 150.5), projection: ReplayScreenProjection(map: map, container: map),
            on: map, below: nil)
        let mask = try XCTUnwrap(layer.mask as? CAShapeLayer)
        var first: CGPoint?
        mask.path?.applyWithBlock { element in if first == nil { first = element.pointee.points[0] } }
        let start = map.convert(values[50], toPointTo: map)
        XCTAssertEqual(try XCTUnwrap(first).x, start.x, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(first).y, start.y, accuracy: 0.5)
        layer.reveal(animated: true)
        XCTAssertEqual(mask.animation(forKey: "arrival")?.duration, 0.8)
        layer.reveal(animated: false)
        XCTAssertFalse(layer.isRevealing)
        XCTAssertEqual(mask.strokeEnd, 1)
        XCTAssertEqual(MapCamera(map.camera), camera)
        layer.removeFromSuperlayer()
    }

    func testServerPublicationPreservesOverviewFollowingAndFreedCamerasUntilExplicitNavigation() {
        let values = coordinates(count: 50), start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = values.enumerated().map {
            RecordedLocation(id: Int64($0.offset), timestamp: start.addingTimeInterval(Double($0.offset)),
                latitude: $0.element.latitude, longitude: $0.element.longitude)
        }
        let older = (0..<100).map {
            RecordedLocation(id: -Int64($0 + 1), timestamp: start.addingTimeInterval(Double($0 - 200)),
                latitude: 30 + Double($0) / 100, longitude: -90)
        }
        for mode in 0..<4 {
            var surface = NativeMapSurface(position: .camera(MapCamera(centerCoordinate: values[25], distance: 4_000)),
                mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: points), replayPosition: 25,
                replayActive: true, replayFollowing: mode != 2, replayOverview: mode == 0,
                rulerZoom: mode == 1 ? ReplayRulerHold(pointsPerBar: 5, visibleBars: 20) : nil,
                selected: mode == 3 ? nil : values[25], selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
                onCameraChange: { _, _ in }, onInteraction: {})
            let coordinator = NativeMapSurface.Coordinator(surface)
            let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            coordinator.map = map
            coordinator.update(surface, animated: false)
            coordinator.advanceRulerZoom(at: CACurrentMediaTime() + 5)
            let before = MapCamera(map.camera)
            surface.replayRoute = ReplayRouteGeometry(points: older + points)
            surface.replayPosition += Double(older.count)
            if mode == 3 { surface.selected = older[0].coordinate; surface.replayPosition = 0 }
            surface.replayPublicationRevision += 1
            if mode == 1 { surface.rulerZoom = ReplayRulerHold(pointsPerBar: 12, visibleBars: 20) }
            coordinator.update(surface, animated: true)
            XCTAssertTrue(coordinator.holdsCameraForPublication)
            XCTAssertEqual(MapCamera(map.camera), before, "Mode \(mode)")
            // An unrelated SwiftUI update or a later frame object must not consume the rebased indices as navigation.
            surface.replayFrame = ReplayHistoryFrame(points: older + points, tracks: nil,
                range: older[0].timestamp...points.last!.timestamp, calendar: .current)
            if mode == 1 || mode == 3 { surface.replayOverview = true }
            coordinator.update(surface, animated: false)
            coordinator.advanceRulerZoom(at: CACurrentMediaTime() + 5)
            XCTAssertEqual(MapCamera(map.camera), before)
            surface.replayCameraAction += 1
            coordinator.update(surface, animated: false)
            XCTAssertFalse(coordinator.holdsCameraForPublication)
            NativeMapSurface.dismantleUIView(map, coordinator: coordinator)
        }
    }

    func testAStretchWithoutAMarkerKeepsTheFittedZoom() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = (0..<200).map {
            RecordedLocation(id: Int64($0), timestamp: start.addingTimeInterval(Double($0 * 600)),
                latitude: 45 + Double($0) / 200, longitude: -122)
        }
        var surface = NativeMapSurface(position: .camera(MapCamera(centerCoordinate: points[100].coordinate, distance: 2_000)),
            mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: points), replayPosition: 100,
            replayActive: true, replayFollowing: true, replayFollowDistance: 2_000,
            rulerZoom: ReplayRulerHold(pointsPerBar: 5, visibleBars: 20),
            selected: points[100].coordinate, selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
            onCameraChange: { _, _ in }, onInteraction: {})
        let coordinator = NativeMapSurface.Coordinator(surface)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        coordinator.map = map
        defer { NativeMapSurface.dismantleUIView(map, coordinator: coordinator) }
        coordinator.update(surface, animated: false)
        coordinator.advanceRulerZoom(at: CACurrentMediaTime() + 5)
        let fitted = MapCamera(map.camera)
        XCTAssertGreaterThan(fitted.distance, 10_000)
        surface.selected = nil
        surface.replayPosition = 0
        for _ in 0..<3 {
            coordinator.update(surface, animated: true)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)
            coordinator.advanceRulerZoom(at: CACurrentMediaTime() + 5)
            XCTAssertEqual(MapCamera(map.camera), fitted, "The map zoomed in on the last place instead of waiting")
        }
        surface.rulerZoom = nil
        surface.selected = points[100].coordinate
        surface.replayPosition = 100
        coordinator.update(surface, animated: true)
        coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)
        XCTAssertEqual(map.camera.centerCoordinateDistance, 2_000, accuracy: 20, "Leaving the scale still restores the zoom")
    }

    // The location button asks this on every screen update, also while the map moves.
    func testTheLocationButtonAsksAboutTheShownStretchAndRemembersTheAnswer() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func day(_ id: Int, _ offset: Double, _ latitude: Double, _ longitude: Double) -> [RecordedLocation] {
            (0..<100).map {
                RecordedLocation(id: Int64(id + $0), timestamp: start.addingTimeInterval(offset + Double($0 * 60)),
                    latitude: latitude + Double($0) / 1_000, longitude: longitude)
            }
        }
        let shown = day(0, 0, 48.8, 2.35), today = day(1_000, 86_400 * 900, -33.9, -122.7)
        let frame = try XCTUnwrap(ReplayHistoryFrame(points: shown + today, tracks: nil,
            range: start...start.addingTimeInterval(86_400), calendar: Calendar(identifier: .gregorian)))
        for (name, frame) in [("a day", frame), ("everything loaded", nil)] {
            var surface = NativeMapSurface(position: .camera(MapCamera(centerCoordinate: shown[50].coordinate, distance: 4_000)),
                mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: shown + today), replayPosition: 50,
                replayFrame: frame, replayActive: true, replayFollowing: false,
                selected: shown[50].coordinate, selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
                onCameraChange: { _, _ in }, onInteraction: {})
            let coordinator = NativeMapSurface.Coordinator(surface)
            let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            coordinator.map = map
            map.delegate = coordinator
            defer { NativeMapSurface.dismantleUIView(map, coordinator: coordinator) }
            coordinator.update(surface, animated: false)
            let trail = NativeMapSurface.replayOverviewDistance(on: map), fits = coordinator.overviewFitCount
            XCTAssertEqual(fits, 1, name)
            if frame == nil { XCTAssertNil(trail, "Two sides of the globe fit no camera") }
            else { XCTAssertLessThan(try XCTUnwrap(trail), 100_000, "The day, not every loaded fix") }
            for _ in 0..<20 {
                surface.replayPosition += 1
                coordinator.update(surface, animated: false)
                XCTAssertEqual(NativeMapSurface.replayOverviewDistance(on: map), trail, name)
            }
            XCTAssertEqual(coordinator.overviewFitCount, fits, "Nothing about the stretch changed: \(name)")
        }
    }

    func testHistoryArrivingUnderAWaitingMarkerMovesTheMapToIt() {
        let values = coordinates(count: 50), start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = values.enumerated().map {
            RecordedLocation(id: Int64($0.offset), timestamp: start.addingTimeInterval(Double($0.offset)),
                latitude: $0.element.latitude, longitude: $0.element.longitude)
        }
        let older = (0..<100).map {
            RecordedLocation(id: -Int64($0 + 1), timestamp: start.addingTimeInterval(Double($0 - 200)),
                latitude: 30 + Double($0) / 100, longitude: -90)
        }
        for (name, zoomed, freed, marked) in [("following", false, false, true), ("zoomed", true, false, true),
                                              ("no marker", true, false, false), ("moved by hand", false, true, true)] {
            var surface = NativeMapSurface(position: .camera(MapCamera(centerCoordinate: values[25], distance: 4_000)),
                mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: points), replayPosition: 25,
                replayActive: true, replayWaiting: marked, replayFollowing: !freed,
                rulerZoom: zoomed ? ReplayRulerHold(pointsPerBar: 5, visibleBars: 20) : nil,
                selected: marked ? values[25] : nil, selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
                onCameraChange: { _, _ in }, onInteraction: {})
            let coordinator = NativeMapSurface.Coordinator(surface)
            let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            coordinator.map = map
            coordinator.update(surface, animated: false)
            coordinator.advanceRulerZoom(at: CACurrentMediaTime() + 5)
            let before = MapCamera(map.camera)
            // A neighboring stretch arrives first and leaves the marker waiting.
            surface.replayPublicationRevision += 1
            coordinator.update(surface, animated: true)
            XCTAssertEqual(MapCamera(map.camera), before, name)
            surface.replayRoute = ReplayRouteGeometry(points: older + points)
            surface.replayPosition = 50
            surface.selected = older[50].coordinate
            surface.replayWaiting = false
            surface.replayPublicationRevision += 1
            surface.replayArrival += 1
            coordinator.update(surface, animated: true)
            // The next page can land while the map is still on its way.
            surface.replayPublicationRevision += 1
            coordinator.update(surface, animated: false)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)
            coordinator.advanceRulerZoom(at: CACurrentMediaTime() + 5)
            if freed {
                XCTAssertEqual(MapCamera(map.camera), before, "A map moved by hand stays where it was left")
            } else {
                let marker = map.convert(older[50].coordinate, toPointTo: map), center = NativeMapSurface.visibleCenter(on: map)
                XCTAssertEqual(marker.x, center.x, accuracy: 3, name)
                XCTAssertEqual(marker.y, center.y, accuracy: 3, name)
                if marked {
                    XCTAssertEqual(map.camera.centerCoordinateDistance / before.distance, 1, accuracy: 0.02,
                                   "The first hours to arrive must not set the zoom: \(name)")
                }
            }
            NativeMapSurface.dismantleUIView(map, coordinator: coordinator)
        }
    }

    func testDaySimplificationPreservesEndpointsAndBoundsEveryOriginalPoint() {
        let points = (0..<8_000).map { index in
            MKMapPoint(x: Double(index) * 2, y: sin(Double(index) * 0.017) * 100)
        }
        for tolerance in [0.25, 1, 4, 32] {
            let kept = ReplayRouteDetail.retainedIndices(points, tolerance: tolerance)
            XCTAssertEqual(kept.first, 0)
            XCTAssertEqual(kept.last, points.count - 1)
            XCTAssertLessThan(kept.count, points.count / 2)
            for (first, last) in zip(kept, kept.dropFirst()) {
                let a = points[first], b = points[last]
                let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
                for index in first...last {
                    let p = points[index]
                    let along = length > 0 ? ((p.x - a.x) * dx + (p.y - a.y) * dy) / length : 0
                    let error: Double
                    if along <= 0 { error = hypot(p.x - a.x, p.y - a.y) }
                    else if along >= length { error = hypot(p.x - b.x, p.y - b.y) }
                    else { error = abs((p.x - a.x) * dy - (p.y - a.y) * dx) / length }
                    XCTAssertLessThanOrEqual(error, tolerance + 0.000_001)
                }
            }
        }
        let repeated = Array(repeating: MKMapPoint(x: 1, y: 2), count: 10_000)
        XCTAssertEqual(ReplayRouteDetail.retainedIndices(repeated, tolerance: 1), [0, 9_999])
        XCTAssertTrue(ReplayRouteDetail.retainedIndices([], tolerance: 1).isEmpty)
    }

    func testDayThresholdAndZoomBuckets() {
        for value in [0.0, 300, 3_600, 86_399.999, .nan, .infinity] {
            XCTAssertFalse(ReplayRouteDetail.simplified(secondsPerBar: value))
        }
        for value in [86_400.0, 604_800, 31_536_000] {
            XCTAssertTrue(ReplayRouteDetail.simplified(secondsPerBar: value))
        }
        for scale in stride(from: 0.25, through: 300, by: 0.23) {
            let tolerance = ReplayRouteDetail.tolerance(bucket: ReplayRouteDetail.zoomBucket(mapPointsPerPoint: scale))
            XCTAssertLessThanOrEqual(tolerance, scale)
            XCTAssertGreaterThanOrEqual(tolerance / scale, 1 / sqrt(2))
        }
    }

    func testDayCacheInvalidatesOnlyChangedDaysOnAppendExpiryAndReload() {
        let input = dailyRoute(days: 3, count: 200)
        var builder = ReplayDayRouteBuilder()
        func build(_ range: Range<Int>, _ points: [MKMapPoint]? = nil, bucket: Int = 4) -> ReplayDayGeometry {
            builder.build(points: points ?? Array(input.points[range]), ids: Array(input.ids[range]),
                dates: Array(input.dates[range]), tracks: nil, calendar: input.calendar, bucket: bucket, highlight: nil)
        }
        _ = build(0..<550)
        XCTAssertEqual(builder.simplificationCount, 3)
        _ = build(0..<550)
        XCTAssertEqual(builder.simplificationCount, 3)
        _ = build(0..<600)
        XCTAssertEqual(builder.simplificationCount, 4, "Append rebuilds only the last day")
        let expired = build(250..<600)
        XCTAssertEqual(builder.simplificationCount, 5, "Expiry rebuilds the first partial day; later offsets just rebase")
        XCTAssertEqual(builder.cachedDays.count, 2)
        XCTAssertEqual(expired.sourceIndices.first, 0)
        XCTAssertEqual(expired.sourceIndices.last, 349)
        var changed = Array(input.points[250..<600])
        changed[10].y += 50
        _ = build(250..<600, changed)
        XCTAssertEqual(builder.simplificationCount, 6, "An interior coordinate change cannot hit the old cache")
        _ = build(250..<600, changed, bucket: 6)
        XCTAssertEqual(builder.simplificationCount, 8)
        _ = build(250..<600, changed)
        XCTAssertEqual(builder.simplificationCount, 8, "Previously viewed zoom buckets are reused")
        _ = build(0..<0)
        XCTAssertTrue(builder.cachedDays.isEmpty)
    }

    func testDayGroupingUsesLocalCalendarAcrossDSTAndInvalidatesTimeZone() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let dates = [start, start.addingTimeInterval(24 * 3_600), start.addingTimeInterval(25 * 3_600)]
        let points = [0.0, 1, 2].map { MKMapPoint(x: $0, y: 0) }
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: points, ids: [1, 2, 3], dates: dates, tracks: nil,
            calendar: calendar, bucket: 0, highlight: nil)
        XCTAssertEqual(geometry.spans.count, 2)
        XCTAssertEqual(geometry.spans[0], 0...1, "The fall-back day contains 25 hours")
        let count = builder.simplificationCount
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        _ = builder.build(points: points, ids: [1, 2, 3], dates: dates, tracks: nil,
            calendar: calendar, bucket: 0, highlight: nil)
        XCTAssertGreaterThan(builder.simplificationCount, count)
    }

    func testExternalDayTracksFillOnlyUnloadedDaysAndKeepTheirVertices() {
        let input = dailyRoute(days: 1, count: 200)
        let today = input.calendar.startOfDay(for: input.dates[0])
        let yesterday = input.calendar.date(byAdding: .day, value: -1, to: today)!
        let external = [MKMapPoint(x: 1_000, y: 2_000), MKMapPoint(x: 1_003, y: 2_001), MKMapPoint(x: 1_006, y: 2_000)]
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates,
            tracks: ReplayDayTracks(days: [yesterday: external, today: external]), calendar: input.calendar,
            bucket: 40, highlight: nil)
        XCTAssertEqual(geometry.spans.count, 2)
        XCTAssertEqual(geometry.spans[0], 0...2)
        for index in external.indices {
            XCTAssertEqual(geometry.points[index].x, external[index].x)
            XCTAssertEqual(geometry.points[index].y, external[index].y)
        }
        XCTAssertEqual(geometry.position(for: 0), 3, "The loaded day wins, with no bridge to the external day")
        XCTAssertEqual(geometry.points[3].x, input.points[0].x)
        XCTAssertEqual(builder.simplificationCount, 1)
    }

    func testCoarseOverlaysRespectSegmentAndLengthCapsIncludingJoinTails() {
        var points = (0..<12_000).map { index in
            let x = index < 6_000 ? Double(index) * 70 : 420_000 + Double(index - 6_000) * 500
            return MKMapPoint(x: x, y: Double(index % 2) * 40)
        }
        points.insert(MKMapPoint(x: -1_000_000, y: 0), at: 0)
        let geometry = ReplayDayGeometry(points: points, spans: [0...(points.count - 1)],
            sourceIndices: Array(points.indices), renderedIndices: Array(points.indices))
        let presentation = ReplayRoutePresentation(dayGeometry: geometry, position: 6_000)
        XCTAssertGreaterThan(presentation.sections.count, 10)
        XCTAssertEqual(presentation.sections[0].end, 1)
        for section in presentation.sections {
            for line in [section.polyline, section.future] {
                XCTAssertLessThanOrEqual(line.pointCount - 1, 1_024)
                var length = 0.0
                for index in 1..<line.pointCount {
                    length += hypot(line.points()[index].x - line.points()[index - 1].x,
                                    line.points()[index].y - line.points()[index - 1].y)
                }
                if length > 100_000.000_001 { XCTAssertEqual(line.pointCount, 2, "Isolate an indivisible long jump") }
            }
        }
        let longJump = [MKMapPoint(x: 0, y: 0), MKMapPoint(x: 1, y: 0), MKMapPoint(x: 200_000, y: 0), MKMapPoint(x: 200_001, y: 0)]
        XCTAssertEqual(ReplayRouteDetail.retainedIndices(longJump, tolerance: 10_000), [0, 1, 2, 3])
    }

    func testDetailHandoffWaitsForItsOwnRenderAndRestoresFineOverlayIdentity() {
        let input = dailyRoute(days: 4, count: 1_500)
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids, position: 200, now: 10)
        let originals = fine.sections.map { ObjectIdentifier($0.polyline) }
        let display = ReplayRouteDisplay(fine)
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates, tracks: nil,
            calendar: input.calendar, bucket: 4, highlight: nil)
        display.renderingBegan()
        let staged = display.stage(geometry, position: 200, now: 10)
        XCTAssertTrue(staged.removed.isEmpty, "Outgoing geometry covers the map while the new overlays render")
        display.renderingFinished(fullyRendered: true)
        XCTAssertTrue(display.finishHandoff().isEmpty, "An already-running render cannot confirm the new geometry")
        display.renderingBegan()
        display.renderingFinished(fullyRendered: false)
        XCTAssertTrue(display.finishHandoff().isEmpty)
        display.renderingBegan()
        display.renderingFinished(fullyRendered: true)
        XCTAssertFalse(display.finishHandoff().removed.isEmpty)
        XCTAssertTrue(display.isSimplified)
        XCTAssertTrue(fine.fullRoute.pointCount == input.points.count)
        for source in [0.0, 100.5, 2_999, 3_000.5, 5_999] {
            _ = display.updatePosition(source, now: 20)
            assertCoverage(display.presentation, position: display.position(source), now: 30)
        }
        XCTAssertEqual(fine.position, 200, "Coarse frames do not reconcile the hidden full-detail sections")
        display.renderingBegan()
        _ = display.stage(nil, position: 5_999, now: 30)
        display.renderingFinished(fullyRendered: true)
        XCTAssertTrue(display.finishHandoff().isEmpty, "Reused fine overlays also need a render after reinstallation")
        fine.expireCoverage(now: 40)
        XCTAssertTrue(display.finishHandoff().isEmpty, "Coverage expiry cannot complete a handoff")
        display.renderingBegan()
        display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        XCTAssertFalse(display.isSimplified)
        XCTAssertTrue(display.presentation === fine)
        XCTAssertEqual(fine.sections.map { ObjectIdentifier($0.polyline) }, originals)
    }

    func testCoarseGeometryPreservesOpenedTripAndMarkerMapping() {
        let input = dailyRoute(days: 2, count: 2_000)
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates, tracks: nil,
            calendar: input.calendar, bucket: 12, highlight: 1_900...2_100)
        for index in 1_900...2_100 {
            let rendered = Int(geometry.position(for: Double(index)))
            XCTAssertEqual(geometry.points[rendered].x, input.points[index].x)
            XCTAssertEqual(geometry.points[rendered].y, input.points[index].y)
        }
        let range = geometry.range(for: 1_900...2_100)
        XCTAssertEqual(range.count, 201)
        XCTAssertEqual(geometry.position(for: 1_999.5), geometry.position(for: 1_999) + 0.5)
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids, position: 2_050)
        _ = fine.highlight(1_900...2_100)
        let display = ReplayRouteDisplay(fine)
        _ = display.stage(geometry, position: 2_050)
        display.renderingBegan()
        display.renderingFinished(fullyRendered: true)
        let removed = display.finishHandoff().removed.map { ObjectIdentifier($0) }
        for red in fine.highlightOverlays {
            XCTAssertFalse(removed.contains(ObjectIdentifier(red)))
            XCTAssertEqual(display.renderer(for: red)?.strokeColor, .systemRed)
            XCTAssertEqual(display.renderer(for: red)?.lineWidth, 4)
        }
        XCTAssertEqual(display.range(1_900...2_100), range)
    }

    func testCoarseReloadRebasesTheMarkerWithoutInstallingFullDetail() {
        let input = dailyRoute(days: 3, count: 2_000)
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates, tracks: nil,
            calendar: input.calendar, bucket: 6, highlight: nil)
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids, position: 2_500)
        let display = ReplayRouteDisplay(fine)
        _ = display.stage(geometry, position: 2_500)
        display.renderingBegan()
        display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        let outgoing = display.presentation
        let change = display.reload(coordinates: input.points.dropFirst(1_500).map(\.coordinate),
            ids: Array(input.ids.dropFirst(1_500)), position: 1_000)
        XCTAssertTrue(display.presentation === outgoing)
        XCTAssertEqual(display.position(1_000), geometry.position(for: 2_500))
        XCTAssertEqual(display.position(0), geometry.position(for: 1_500))
        XCTAssertTrue(change.added.isEmpty && change.addedDots.isEmpty)
        XCTAssertEqual(fine.fullRoute.pointCount, 4_500)
        let replacement = builder.build(points: Array(input.points.dropFirst(1_500)), ids: Array(input.ids.dropFirst(1_500)),
            dates: Array(input.dates.dropFirst(1_500)), tracks: nil, calendar: input.calendar, bucket: 6, highlight: nil)
        _ = display.stage(replacement, position: 1_000)
        display.renderingBegan()
        display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        XCTAssertFalse(display.presentation === outgoing)
        XCTAssertEqual(display.position(1_000), replacement.position(for: 1_000))
    }

    func testCoarseLayersEndAtTheExactUnsimplifiedMarkerPose() throws {
        let input = dailyRoute(days: 1, count: 400)
        var builder = ReplayDayRouteBuilder()
        let geometry = builder.build(points: input.points, ids: input.ids, dates: input.dates, tracks: nil,
            calendar: input.calendar, bucket: 6, highlight: nil)
        let source = 150.5, position = geometry.position(for: source)
        let route = ReplayRoutePresentation(dayGeometry: geometry, position: source, now: 10)
        let coordinate = interpolated(input.points.map(\.coordinate), at: source)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        map.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 1_000, longitudinalMeters: 1_000)
        map.layoutIfNeeded()
        let marker = MKAnnotationView()
        map.addSubview(marker)
        let screen = ReplayScreenProjection(map: map, container: map)
        let endpoint = screen.direct(MKMapPoint(coordinate))
        for future in [false, true] {
            let layer = ReplayTrailLayer(future: future)
            layer.update(route: route.fullRoute, position: position, coordinate: coordinate,
                coverage: route.layerCoverage(future: future, now: 20), projection: screen, on: map, below: marker)
            var last: CGPoint?
            try XCTUnwrap(layer.path).applyWithBlock {
                if $0.pointee.type == .addLineToPoint { last = $0.pointee.points[0] }
            }
            XCTAssertEqual(try XCTUnwrap(last).x, endpoint.x, accuracy: 0.000_001)
            XCTAssertEqual(try XCTUnwrap(last).y, endpoint.y, accuracy: 0.000_001)
        }
        assertCoverage(route, position: position, now: 20)
    }

    func testPinchFramesNeverRequestDayGeometryAndSettledFramesRequestOnce() {
        let input = dailyRoute(days: 2, count: 200)
        let points = input.points.indices.map {
            RecordedLocation(id: input.ids[$0], timestamp: input.dates[$0],
                latitude: input.points[$0].coordinate.latitude, longitude: input.points[$0].coordinate.longitude)
        }
        let channel = RulerScaleChannel()
        var surface = NativeMapSurface(position: .camera(MapCamera(centerCoordinate: points[0].coordinate, distance: 10_000)),
            mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: points), replayPosition: 0,
            replayActive: true, replayFollowing: false, rulerScaleChannel: channel,
            selected: points[0].coordinate, selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
            onCameraChange: { _, _ in }, onInteraction: {})
        let coordinator = NativeMapSurface.Coordinator(surface)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        coordinator.map = map
        coordinator.update(surface, animated: false)
        defer { NativeMapSurface.dismantleUIView(map, coordinator: coordinator) }
        XCTAssertEqual(coordinator.replayDetailRequestCount, 0)
        let detents = HistoryRulerCoarseDrag.Detents(tickCount: 10_000, rulerWidth: 350)
        for index in 0..<120 {
            let step = 90 + Double(index) / 10
            channel.send(.init(pointsPerBar: step, detents: detents, width: 350, interval: 1_000))
            surface.rulerZoom = ReplayRulerHold(pointsPerBar: step, visibleBars: 20, interval: 1_000)
            coordinator.update(surface, animated: false)
        }
        XCTAssertEqual(coordinator.replayDetailRequestCount, 0)
        channel.send(nil)
        XCTAssertEqual(coordinator.replayDetailRequestCount, 1)
        for index in 0..<120 {
            surface.replayPosition = Double(index)
            surface.selected = points[index].coordinate
            coordinator.update(surface, animated: false)
        }
        XCTAssertEqual(coordinator.replayDetailRequestCount, 1)
        surface.rulerZoom = ReplayRulerHold(pointsPerBar: 80, visibleBars: 20, interval: 1_000)
        coordinator.update(surface, animated: false)
        XCTAssertEqual(coordinator.replayDetailRequestCount, 1)
    }

    func testRestoringMarkerKeepsUnmarkedLineNowOwnedByPastRoute() throws {
        let values = coordinates(count: 3_500)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = values.enumerated().map { index, coordinate in
            RecordedLocation(id: Int64(index), timestamp: start.addingTimeInterval(Double(index)),
                latitude: coordinate.latitude, longitude: coordinate.longitude)
        }
        var surface = NativeMapSurface(position: .camera(MapCamera(centerCoordinate: values[0], distance: 10_000)),
            mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: points), replayPosition: 0,
            replayActive: true, replayFollowing: false, selected: nil, selectedTitle: "Recorded point",
            scenePhase: .active, pageActive: true, onCameraChange: { _, _ in }, onInteraction: {})
        let coordinator = NativeMapSurface.Coordinator(surface)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        coordinator.map = map
        defer { NativeMapSurface.dismantleUIView(map, coordinator: coordinator) }
        coordinator.update(surface, animated: false)
        let line = try XCTUnwrap(map.overlays.first {
            (coordinator.mapView(map, rendererFor: $0) as? MKPolylineRenderer)?.strokeColor == .systemBlue
        })

        surface.replayPosition = 1_500
        surface.selected = values[1_500]
        coordinator.update(surface, animated: false)
        XCTAssertTrue(map.overlays.contains { $0 === line }, "The old unmarked section is now ordinary past-route coverage")
        coordinator.mapViewWillStartRenderingMap(map)
        coordinator.mapViewDidFinishRenderingMap(map, fullyRendered: true)
        coordinator.alignMarkers(on: map)
        XCTAssertTrue(map.overlays.contains { $0 === line }, "The section must survive after temporary layer coverage ends")

        surface.replayPosition = 0
        surface.selected = nil
        coordinator.update(surface, animated: false)
        XCTAssertTrue(map.overlays.contains { $0 === line })
        surface.selected = values[0]
        coordinator.update(surface, animated: false)
        XCTAssertFalse(map.overlays.contains { $0 === line }, "An active section belongs to the marker layers again")
    }

    private func dailyRoute(days: Int, count: Int) -> (points: [MKMapPoint], ids: [Int64], dates: [Date], calendar: Calendar) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1))!
        let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: -122))
        let points = (0..<(days * count)).map { index in
            MKMapPoint(x: origin.x + Double(index) * 2, y: origin.y + sin(Double(index) * 0.02) * 40)
        }
        let dates = points.indices.map { day.addingTimeInterval(Double($0 / count) * 86_400 + Double($0 % count)) }
        return (points, points.indices.map { Int64($0) }, dates, calendar)
    }

    func testUsesNativeVectorRenderersAndThinnerFutureDashes() throws {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 3_500))
        _ = route.updatePosition(1_500)
        for line in route.sections.map(\.polyline) {
            let renderer = try XCTUnwrap(route.renderer(for: line))
            XCTAssertTrue(type(of: renderer) == MKPolylineRenderer.self)
            XCTAssertFalse(renderer.shouldRasterize)
            XCTAssertEqual(renderer.lineWidth, 2.5)
            XCTAssertEqual(renderer.strokeColor, .systemBlue)
        }
        for line in route.futureSections {
            let renderer = try XCTUnwrap(route.renderer(for: line))
            XCTAssertTrue(type(of: renderer) == MKPolylineRenderer.self)
            XCTAssertFalse(renderer.shouldRasterize)
            XCTAssertEqual(renderer.lineWidth, 1.25)
            XCTAssertEqual(renderer.lineDashPattern, [1, 5])
            XCTAssertEqual(renderer.lineCap, .round)
        }
        XCTAssertNil(route.renderer(for: MKPolyline()))
    }

    func testEveryVertexSurvivesAndSectionsStayStableAcrossLargeScrubs() {
        let values = coordinates(count: 10_000)
        let route = ReplayRoutePresentation(coordinates: values)
        let lines = route.sections.map { ObjectIdentifier($0.polyline) }
        let dots = route.futureSections.map { ObjectIdentifier($0) }
        XCTAssertEqual(route.fullRoute.pointCount, values.count)
        for index in values.indices {
            let point = route.fullRoute.points()[index].coordinate
            XCTAssertEqual(point.latitude, values[index].latitude, accuracy: 0.0000001)
            XCTAssertEqual(point.longitude, values[index].longitude, accuracy: 0.0000001)
        }
        for position in [255.9, 256, 511.999, 512, 9_998.38, 1_100, 0, 9_999] {
            _ = route.updatePosition(position)
            XCTAssertEqual(route.sections.map { ObjectIdentifier($0.polyline) }, lines)
            XCTAssertEqual(route.futureSections.map { ObjectIdentifier($0) }, dots)
            let shown = Set(route.overlays.map { ObjectIdentifier($0) })
            for (index, section) in route.sections.enumerated() {
                XCTAssertEqual(shown.contains(ObjectIdentifier(section.polyline)), index < route.activeIndex)
                XCTAssertEqual(shown.contains(ObjectIdentifier(section.future)), index > route.activeIndex)
                XCTAssertEqual(section.polyline.pointCount, section.end - section.start + section.prefix + 1)
                XCTAssertLessThanOrEqual(section.end - section.start, 1_024)
                for offset in section.prefix..<section.polyline.pointCount {
                    let point = section.polyline.points()[offset]
                    let expected = route.fullRoute.points()[section.start + offset - section.prefix]
                    XCTAssertEqual(point.x, expected.x)
                    XCTAssertEqual(point.y, expected.y)
                }
            }
        }
    }

    func testAppendKeepsUntouchedOverlaysAndChangesOnlyTheTail() {
        let values = coordinates(count: 5_500), ids = (0..<5_500).map { Int64($0 + 40_000) }
        let route = ReplayRoutePresentation(coordinates: Array(values.prefix(4_700)),
            pointIDs: Array(ids.prefix(4_700)), position: 1_500, now: 10)
        let old = route.sections
        let change = route.update(coordinates: values, pointIDs: ids, position: 1_500, now: 11)
        for index in 0..<(old.count - 1) {
            XCTAssertTrue(route.sections[index].polyline === old[index].polyline)
            XCTAssertTrue(route.sections[index].future === old[index].future)
        }
        XCTAssertEqual(change.removed.count, 0)
        XCTAssertEqual(change.removedDots.count, 1)
        XCTAssertTrue(change.removedDots.first === old.last!.future)
        XCTAssertEqual(change.addedDots.count, 2)
        XCTAssertEqual(route.fullRoute.pointCount, values.count)
        assertCoverage(route, position: 1_500, now: 11)
        let untouched = route.fullRoute
        XCTAssertTrue(route.update(coordinates: values, pointIDs: ids, position: 1_501, now: 11).isEmpty)
        XCTAssertTrue(route.fullRoute === untouched, "An identical snapshot keeps the geometry too")
    }

    func testExpiryRemovesOnlyLeadingSectionsAndRebuildsTheFirstPartialSection() {
        let values = coordinates(count: 6_000), ids = (0..<6_000).map { Int64($0 + 100) }
        let route = ReplayRoutePresentation(coordinates: values, pointIDs: ids, position: 3_300, now: 10)
        let old = route.sections, trim = 1_400
        let change = route.update(coordinates: Array(values.dropFirst(trim)), pointIDs: Array(ids.dropFirst(trim)),
                                  position: 3_300 - Double(trim), now: 11)
        XCTAssertEqual(route.sections[0].start, 0)
        XCTAssertEqual(route.sections[0].end, old[1].end - trim)
        XCTAssertEqual(route.sections[0].prefix, 0)
        XCTAssertFalse(route.sections[0].polyline === old[1].polyline)
        for index in 2..<old.count {
            XCTAssertTrue(route.sections[index - 1].polyline === old[index].polyline)
            XCTAssertTrue(route.sections[index - 1].future === old[index].future)
            XCTAssertEqual(route.sections[index - 1].start, old[index].start - trim)
        }
        XCTAssertEqual(change.removed.count, 2)
        XCTAssertEqual(change.added.count, 1)
        XCTAssertTrue(change.removedDots.isEmpty)
        XCTAssertTrue(change.addedDots.isEmpty)
        assertCoverage(route, position: 1_900, now: 11)
    }

    func testAppendAndTrimTogetherKeepStoredBoundariesAndRebaseTheSplit() {
        let values = coordinates(count: 7_000), ids = (0..<7_000).map { Int64($0) }
        let route = ReplayRoutePresentation(coordinates: Array(values.prefix(6_000)),
            pointIDs: Array(ids.prefix(6_000)), position: 3_500.5, now: 10)
        let old = route.sections
        _ = route.update(coordinates: Array(values.dropFirst(1_024)), pointIDs: Array(ids.dropFirst(1_024)),
                         position: 3_500.5 - 1_024, now: 11)
        // The first retained section loses its shared tail; later boundaries keep their records.
        XCTAssertEqual(route.sections[0].start, 0)
        XCTAssertEqual(route.sections[0].prefix, 0)
        XCTAssertTrue(route.sections[0].future === old[1].future, "Dropping only a blue join tail leaves the dots unchanged")
        XCTAssertTrue(route.sections[1].polyline === old[2].polyline)
        XCTAssertTrue(route.sections[2].future === old[3].future)
        assertCoverage(route, position: 2_476.5, now: 11)
    }

    func testChangedSnapshotFallsBackToRebuilding() {
        var values = coordinates(count: 3_500)
        let ids = values.indices.map { Int64($0) }
        let route = ReplayRoutePresentation(coordinates: values, pointIDs: ids, position: 1_500)
        let previous = route.sections
        values[1_700].latitude += 0.001
        let change = route.update(coordinates: values, pointIDs: ids, position: 1_500)
        XCTAssertTrue(zip(previous, route.sections).allSatisfy { $0.0.polyline !== $0.1.polyline })
        XCTAssertEqual(change.removed.count + change.removedDots.count, previous.count - 1)
        XCTAssertEqual(change.added.count + change.addedDots.count, route.sections.count - 1)
    }

    func testOverlaysChangeOnlyAtSectionBoundaries() {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 4_500))
        let originals = route.overlays.map { ObjectIdentifier($0) }
        for position in [1.0, 63.9, 64, 128, 320, 384, 1_023.99, 300, 0] {
            XCTAssertTrue(route.updatePosition(position).isEmpty, "At \(position)")
            XCTAssertEqual(route.overlays.map { ObjectIdentifier($0) }, originals)
        }
        let forward = route.updatePosition(2_100)
        XCTAssertEqual(route.activeIndex, 2)
        XCTAssertEqual(forward.added.count, 2)
        XCTAssertEqual(forward.removedDots.count, 2)
        XCTAssertTrue(forward.added.contains { $0 === route.sections[0].polyline })
        XCTAssertTrue(forward.added.contains { $0 === route.sections[1].polyline })
        XCTAssertTrue(route.updatePosition(2_500).isEmpty)
        let back = route.updatePosition(10)
        XCTAssertEqual(back.removed.count, 2)
        XCTAssertEqual(back.addedDots.count, 2)
        XCTAssertTrue(route.overlays.allSatisfy { route.isDots($0) })
    }

    func testOverlayAndLayerCoveragePartitionTheRouteAcrossJumpsAndReloads() {
        let values = coordinates(count: 7_000), ids = values.indices.map { Int64($0) }
        let route = ReplayRoutePresentation(coordinates: Array(values.prefix(6_000)),
            pointIDs: Array(ids.prefix(6_000)), now: 10)
        var positions = Array(stride(from: 0.0, through: 200, by: 7.5))
        positions += [1_023.99, 1_024, 1_500.5, 5_999, 2_990, 1_200, 30, 4_500, 0, 5_500.75]
        for position in positions {
            _ = route.updatePosition(position, now: 10.5)
            assertCoverage(route, position: position, now: 10.5)
            route.renderingBegan()
            route.renderingFinished(fullyRendered: true)
            assertCoverage(route, position: position, now: 10.6)
        }
        _ = route.update(coordinates: Array(values.dropFirst(1_300)), pointIDs: Array(ids.dropFirst(1_300)),
                         position: 4_200.75, now: 11)
        assertCoverage(route, position: 4_200.75, now: 11)
        assertCoverage(route, position: 4_200.75, now: 14)
    }

    func testNewSectionsStayCoveredUntilTheirRenderOrTimeout() {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 5_000), now: 10)
        route.renderingBegan()
        _ = route.updatePosition(2_100, now: 10.1)
        XCTAssertEqual(route.layerCoverage(future: false, now: 10.2).filter { !$0.marker }.count, 2)
        // This render began before the two blue overlays were added.
        route.renderingFinished(fullyRendered: true)
        XCTAssertEqual(route.layerCoverage(future: false, now: 10.3).filter { !$0.marker }.count, 2)
        route.renderingBegan()
        route.renderingFinished(fullyRendered: false)
        XCTAssertEqual(route.layerCoverage(future: false, now: 10.4).filter { !$0.marker }.count, 2)
        route.renderingFinished(fullyRendered: true)
        XCTAssertEqual(route.layerCoverage(future: false, now: 10.5).count, 1, "The active section stays synchronous")
        _ = route.updatePosition(4_300, now: 11)
        XCTAssertFalse(route.layerCoverage(future: false, now: 12.99).filter { !$0.marker }.isEmpty)
        XCTAssertEqual(route.layerCoverage(future: false, now: 13.01).count, 1)
        XCTAssertTrue(route.layerCoverage(future: false, moving: true, now: 14).allSatisfy(\.marker))
        XCTAssertNil(route.nextCoverageDeadline, "Camera changes never create coverage over native lines")
    }

    func testCameraFramesProjectOnlyTheActiveSectionEvenBeforeNativeRenderingFinishes() {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 20_000), position: 10_500, now: 10)
        XCTAssertGreaterThan(route.layerCoverage(future: false, now: 10).count, 1)
        let originals = route.overlays.map(ObjectIdentifier.init)
        for frame in 0..<120 {
            for future in [false, true] {
                let coverage = route.layerCoverage(future: future, moving: true, now: 10 + Double(frame) / 120)
                XCTAssertEqual(coverage.count, 1)
                XCTAssertTrue(coverage.allSatisfy(\.marker))
                XCTAssertLessThanOrEqual(coverage[0].end - coverage[0].start, 1_024)
            }
        }
        XCTAssertEqual(route.overlays.map(ObjectIdentifier.init), originals)
        XCTAssertFalse(route.readyForHandoff, "Skipping foreground coverage cannot fake a native render")
    }

    func testArrivalBurstAnimatesOnlyTwoDaysNearestTheNeedleAndMotionFinishesThem() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let days = (0..<1_000).map { start.addingTimeInterval(Double($0) * 86_400) }
        var schedule = ReplayArrivalSchedule()
        schedule.observe([], active: true, reduceMotion: false)
        schedule.observe(Set(days), active: true, reduceMotion: false, needle: days[500].addingTimeInterval(3_600))
        XCTAssertEqual(schedule.days, Set([days[500], days[501]]))
        for day in schedule.days { schedule.start(day, at: 10) }
        schedule.observe(Set(days + [start.addingTimeInterval(-86_400)]), active: true, reduceMotion: false, needle: start)
        XCTAssertEqual(schedule.days.count, ReplayArrivalSchedule.maximumConcurrent)
        schedule.finishAll()
        XCTAssertTrue(schedule.concealed(at: 10.1).isEmpty)
        XCTAssertNil(schedule.nextDeadline(after: 10.1))
        schedule.observe(Set(days), active: true, reduceMotion: false, needle: days[500])
        XCTAssertTrue(schedule.days.isEmpty, "Interrupted arrivals appear natively and never restart")
    }

    func testViewportBudgetClipsDistantTracksAndRetainsTheExactSourceData() throws {
        let input = dailyRoute(days: 3, count: 2_000)
        let distant = input.calendar.date(byAdding: .day, value: -1, to: input.dates[0])!
        var viewportBuilder = ReplayViewportRouteBuilder()
        let full = ReplayDayGeometry(points: [MKMapPoint(x: -10_000_000, y: -10_000_000),
            MKMapPoint(x: -9_000_000, y: -9_000_000)] + input.points,
            spans: [0...1, 2...(input.points.count + 1)], sourceIndices: Array(input.points.indices),
            renderedIndices: input.points.indices.map { $0 + 2 }, sourceIDs: input.ids, days: [distant: [0...1]])
        let rect = MKMapRect(x: input.points[0].x - 1_000, y: input.points[0].y - 1_000,
                             width: 100_000, height: 100_000)
        let visible = viewportBuilder.build(full, viewport: ReplayRouteViewport(rect), bucket: -8, focus: 2_000.5)
        XCTAssertLessThanOrEqual(visible.points.count, ReplayRouteDetail.geometryBudget)
        XCTAssertNil(visible.days[distant])
        let prepared = try XCTUnwrap(visible.prepared)
        let installedVertices = prepared.sections.reduce(0) { $0 + max($1.polyline.pointCount, $1.future.pointCount) }
        XCTAssertLessThanOrEqual(installedVertices * 2 + 1_025, ReplayRouteDetail.vertexBudget)
        XCTAssertEqual(full.sourceIDs, input.ids)
        XCTAssertEqual(input.points.count, 6_000)
        XCTAssertGreaterThan(full.points.count, visible.points.count)
        let presentation = ReplayRoutePresentation(dayGeometry: visible, position: 2_000.5)
        for future in [false, true] {
            XCTAssertTrue(presentation.layerCoverage(future: future, moving: true).allSatisfy(\.marker))
        }
    }

    func testCoarsePreparationMergesOnlyConnectedSpansAndReusesPolylinesAcrossBuckets() throws {
        let points = (0..<120).map { MKMapPoint(x: Double($0), y: 0) }
        let full = ReplayDayGeometry(points: points, spans: [0...39, 39...79, 90...119],
            sourceIndices: Array(points.indices), renderedIndices: Array(points.indices),
            sourceIDs: points.indices.map { Int64($0) })
        var builder = ReplayViewportRouteBuilder()
        let viewport = ReplayRouteViewport(MKMapRect(x: -10, y: -10, width: 150, height: 100))
        let first = builder.build(full, viewport: viewport, bucket: 0, focus: 20.5)
        let second = builder.build(full, viewport: viewport, bucket: 1, focus: 20.5)
        let a = try XCTUnwrap(first.prepared), b = try XCTUnwrap(second.prepared)
        XCTAssertEqual(a.sections.count, 2, "Connected day seams merge; the missing stretch stays disconnected")
        XCTAssertEqual(a.sections.map { ObjectIdentifier($0.polyline) }, b.sections.map { ObjectIdentifier($0.polyline) })
        XCTAssertEqual(a.sections.map { ObjectIdentifier($0.future) }, b.sections.map { ObjectIdentifier($0.future) })
        XCTAssertFalse(a.sections[0].polyline === a.sections[0].future, "Colors never share an overlay identity")
        let fine = ReplayRoutePresentation(coordinates: points.map(\.coordinate), pointIDs: full.sourceIDs, position: 20.5)
        let display = ReplayRouteDisplay(fine)
        _ = display.stage(first, position: 20.5)
        display.renderingBegan(); display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        let change = display.stage(second, position: 20.5)
        XCTAssertTrue(change.isEmpty, "Unchanged geometry must not reinstall native overlays")
        XCTAssertTrue(display.finishHandoff().isEmpty)
        XCTAssertFalse(display.isSwitching, "Already rendered, reused overlays need no new render callback")
        XCTAssertEqual(display.fine.fullRoute.pointCount, points.count, "Camera fits and data remain complete")
    }

    func testReplacingIncomingGeometryInheritsTheSharedOverlaysRenderBarrier() throws {
        let points = (0..<120).map { MKMapPoint(x: Double($0), y: 0) }
        let full = ReplayDayGeometry(points: points, spans: [0...79, 90...119],
            sourceIndices: Array(points.indices), renderedIndices: Array(points.indices))
        var builder = ReplayViewportRouteBuilder()
        let viewport = ReplayRouteViewport(MKMapRect(x: -10, y: -10, width: 150, height: 100))
        let geometry = builder.build(full, viewport: viewport, bucket: 0, focus: 20.5)
        let display = ReplayRouteDisplay(ReplayRoutePresentation(coordinates: points.map(\.coordinate), position: 20.5))
        XCTAssertFalse(display.stage(geometry, position: 20.5).isEmpty)
        display.renderingBegan()
        let replacement = builder.build(full, viewport: viewport, bucket: 1, focus: 20.5)
        XCTAssertTrue(display.stage(replacement, position: 20.5).isEmpty, "Retain the already installed shared overlay")
        _ = display.finishHandoff()
        XCTAssertTrue(display.isSwitching, "Installation alone is not a completed render")
        display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        XCTAssertFalse(display.isSwitching, "A render begun after that overlay's installation also covers its new owner")
    }

    func testViewportPadsAtLeastAWholeScreenOnEverySide() {
        for rect in [MKMapRect(x: 1_000_000, y: 2_000_000, width: 30_000, height: 60_000),
                     MKMapRect(x: 123_456.7, y: 98_765.4, width: 1_000, height: 777)] {
            let viewport = ReplayRouteViewport(rect)
            let side = max(rect.width, rect.height)
            XCTAssertLessThanOrEqual(viewport.x, rect.minX - side)
            XCTAssertLessThanOrEqual(viewport.y, rect.minY - side)
            XCTAssertGreaterThanOrEqual(viewport.x + viewport.width, rect.maxX + side)
            XCTAssertGreaterThanOrEqual(viewport.y + viewport.height, rect.maxY + side)
            XCTAssertLessThan(viewport.width, side * 5, "Padding is bounded, so clipping still culls far geometry")
            XCTAssertEqual(viewport, ReplayRouteViewport(rect.offsetBy(dx: 1, dy: 1)), "Tiny pans share a viewport")
        }
    }

    func testViewportBudgetNeverOmitsAPathTheViewportShows() throws {
        var points: [MKMapPoint] = [], spans: [ClosedRange<Int>] = []
        for index in 0..<5_000 {
            let start = points.count
            points += [MKMapPoint(x: 0, y: Double(index)), MKMapPoint(x: 1_000_000, y: Double(index))]
            spans.append(start...(start + 1))
        }
        let full = ReplayDayGeometry(points: points, spans: spans,
            sourceIndices: Array(points.indices), renderedIndices: Array(points.indices))
        var builder = ReplayViewportRouteBuilder()
        let viewport = ReplayRouteViewport(MKMapRect(x: 0, y: 0, width: 1_000_000, height: 10_000))
        let result = builder.build(full, viewport: viewport, bucket: 0, focus: 4_500.5)
        XCTAssertEqual(result.spans.count, 5_000, "Endpoints of every crossing path survive the budget")
        XCTAssertEqual(result.points.count, 10_000)
        XCTAssertGreaterThan(result.points.count, ReplayRouteDetail.geometryBudget, "The budget bounds simplification, not what is shown")
        let sections = try XCTUnwrap(result.prepared).sections
        XCTAssertEqual(sections.reduce(0) { $0 + $1.polyline.pointCount }, 10_000)
        XCTAssertTrue(sections.allSatisfy { $0.end - $0.start <= ReplayRouteDetail.maximumSegments })
        let display = ReplayRouteDisplay(ReplayRoutePresentation(coordinates: points.map(\.coordinate), position: 4_500.5))
        _ = display.stage(result, position: 4_500.5)
        display.renderingBegan(); display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        XCTAssertTrue(display.contains(source: 0), "Every same-day selection stays inside the shown geometry")
        XCTAssertFalse(display.needsMarkerGeometry(source: 0))
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        var dated = full
        dated.days = Dictionary(uniqueKeysWithValues: spans.enumerated().map {
            (day.addingTimeInterval(Double($0.offset) * 86_400), [$0.element])
        })
        let needleDay = day.addingTimeInterval(4_000 * 86_400)
        let withoutPoints = builder.build(dated, viewport: viewport, bucket: 0, focus: 0, focusTime: needleDay, hasMarker: false)
        XCTAssertNotNil(withoutPoints.days[needleDay])
        XCTAssertNotNil(withoutPoints.days[day], "Far days stay on the map; nothing waits for a refocus")
        XCTAssertEqual(withoutPoints.days.count, 5_000)
    }

    func testOverBudgetCurvedPathsKeepNeedleAndHighlightAnchors() throws {
        var points: [MKMapPoint] = [], spans: [ClosedRange<Int>] = []
        for index in 0..<2_000 {
            let start = points.count
            points += (0..<5).map { vertex in
                MKMapPoint(x: Double(vertex) * 100,
                    y: Double(index) * 10 + (vertex == 2 ? 4 : 0))
            }
            spans.append(start...(start + 4))
        }
        let full = ReplayDayGeometry(points: points, spans: spans,
            sourceIndices: Array(points.indices), renderedIndices: Array(points.indices))
        var builder = ReplayViewportRouteBuilder()
        let result = builder.build(full,
            viewport: ReplayRouteViewport(MKMapRect(x: 0, y: 0, width: 500, height: 20_000)),
            bucket: 0, focus: 502.5, highlight: 1_001...1_003)
        XCTAssertEqual(result.spans.count, spans.count)
        XCTAssertEqual(result.points.count, 4_004, "Each path keeps endpoints, plus the four interior anchors")
        for (input, output) in zip(spans, result.spans) {
            XCTAssertEqual(result.points[output.lowerBound].x, points[input.lowerBound].x)
            XCTAssertEqual(result.points[output.lowerBound].y, points[input.lowerBound].y)
            XCTAssertEqual(result.points[output.upperBound].x, points[input.upperBound].x)
            XCTAssertEqual(result.points[output.upperBound].y, points[input.upperBound].y)
        }
        for anchor in [502, 503, 1_001, 1_003] {
            let index = try XCTUnwrap(result.sourceIndices.firstIndex(of: anchor))
            let point = result.points[result.renderedIndices[index]]
            XCTAssertEqual(point.x, points[anchor].x)
            XCTAssertEqual(point.y, points[anchor].y)
        }
    }

    func testReturningToAnEarlierZoomBucketReusesItsDifferentGeometry() throws {
        let points = (0..<256).map { MKMapPoint(x: Double($0), y: sin(Double($0) / 10) * 10) }
        let full = ReplayDayGeometry(points: points, spans: [0...255],
            sourceIndices: Array(points.indices), renderedIndices: Array(points.indices))
        let viewport = ReplayRouteViewport(MKMapRect(x: -10, y: -50, width: 300, height: 100))
        var builder = ReplayViewportRouteBuilder()
        let first = builder.build(full, viewport: viewport, bucket: 0, focus: 120.5)
        let coarse = builder.build(full, viewport: viewport, bucket: 16, focus: 120.5)
        let restored = builder.build(full, viewport: viewport, bucket: 0, focus: 120.5)
        XCTAssertGreaterThan(first.points.count, coarse.points.count)
        let originalLine = try XCTUnwrap(first.prepared?.sections.first?.polyline)
        XCTAssertTrue(originalLine === restored.prepared?.sections.first?.polyline)
    }

    func testViewportSimplificationKeepsExactTripHandoffAnchorsAndNativeRedGeometry() throws {
        let input = dailyRoute(days: 1, count: 1_000)
        let full = ReplayDayGeometry(points: input.points, spans: [0...999],
            sourceIndices: Array(input.points.indices), renderedIndices: Array(input.points.indices), sourceIDs: input.ids)
        var builder = ReplayViewportRouteBuilder()
        let rect = MKMapRect(x: input.points[0].x - 1_000, y: input.points[0].y - 1_000, width: 10_000, height: 10_000)
        let geometry = builder.build(full, viewport: ReplayRouteViewport(rect), bucket: 20, focus: 620.5,
            highlight: 300...470)
        for source in [300, 470] {
            let index = geometry.position(for: Double(source))
            XCTAssertEqual(index, index.rounded())
            XCTAssertEqual(geometry.points[Int(index)].x, input.points[source].x)
            XCTAssertEqual(geometry.points[Int(index)].y, input.points[source].y)
        }
        let fine = ReplayRoutePresentation(coordinates: input.points.map(\.coordinate), pointIDs: input.ids, position: 620.5)
        _ = fine.highlight(300...470)
        let red = try XCTUnwrap(fine.highlightOverlays.first as? MKPolyline)
        XCTAssertEqual(red.pointCount, 171)
        let display = ReplayRouteDisplay(fine)
        _ = display.stage(geometry, position: 620.5)
        display.renderingBegan(); display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        XCTAssertTrue(fine.highlightOverlays.first === red)
        XCTAssertEqual(display.renderer(for: red)?.strokeColor, .systemRed)
        XCTAssertEqual(display.fine.fullRoute.pointCount, 1_000)
    }

    func testViewportRejectsLinesWhoseBoundsTouchButWhoseGeometryMissesAndWrapsTheDateline() {
        let viewport = ReplayRouteViewport(MKMapRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertFalse(viewport.intersects(MKMapPoint(x: -1_000, y: 0), MKMapPoint(x: 0, y: 1_000)))
        XCTAssertTrue(viewport.intersects(MKMapPoint(x: -1_000, y: 0), MKMapPoint(x: 1_000, y: 0)))
        let wrapped = ReplayRouteViewport(MKMapRect(x: MKMapRect.world.width - 100, y: 0, width: 200, height: 100))
        XCTAssertTrue(wrapped.intersects(MKMapPoint(x: 10, y: 10), MKMapPoint(x: 30, y: 20)))
    }

    func testClippedMarkerGapNeverDrawsAnInventedConnectorOrDotsBehindTheNeedle() {
        let points = [0.0, 10, 100, 110].map { MKMapPoint(x: $0, y: 0) }
        let geometry = ReplayDayGeometry(points: points, spans: [0...1, 2...3],
            sourceIndices: [0, 10, 100, 110], renderedIndices: [0, 1, 2, 3])
        let display = ReplayRouteDisplay(ReplayRoutePresentation(coordinates: coordinates(count: 111)))
        _ = display.stage(geometry, position: 5)
        display.renderingBegan(); display.renderingFinished(fullyRendered: true)
        _ = display.finishHandoff()
        _ = display.updatePosition(50)
        let route = display.presentation
        XCTAssertFalse(geometry.contains(source: 50))
        XCTAssertTrue(route.layerCoverage(future: false, moving: true).isEmpty)
        XCTAssertTrue(route.layerCoverage(future: true, moving: true).isEmpty)
        XCTAssertTrue(route.overlays.contains { $0 === route.sections[0].polyline })
        XCTAssertTrue(route.overlays.contains { $0 === route.sections[1].future })
        XCTAssertFalse(route.overlays.contains { $0 === route.sections[0].future })
        _ = display.updatePosition(-1)
        XCTAssertTrue(route.overlays.allSatisfy { route.isDots($0) })
        _ = display.updatePosition(111)
        XCTAssertTrue(route.overlays.allSatisfy { !route.isDots($0) })
        _ = display.updatePosition(105)
        XCTAssertTrue(geometry.contains(source: 105))
        XCTAssertEqual(route.layerCoverage(future: false, moving: true).count, 1)
        XCTAssertEqual(route.layerCoverage(future: true, moving: true).count, 1)
    }

    func testIsolatedPointsAndRealGapsDoNotTriggerRepeatedGeometryBuilds() {
        let points = [MKMapPoint(x: 0, y: 0), MKMapPoint(x: 1_000_000, y: 1_000_000),
                      MKMapPoint(x: 1_000_010, y: 1_000_000), MKMapPoint(x: 2_000_000, y: 2_000_000)]
        let full = ReplayDayGeometry(points: points, spans: [0...0, 1...2, 3...3],
            sourceIndices: [0, 1, 2, 3], renderedIndices: [0, 1, 2, 3])
        let viewport = ReplayRouteViewport(MKMapRect(x: -50, y: -50, width: 100, height: 100))
        var builder = ReplayViewportRouteBuilder()
        let geometry = builder.build(full, viewport: viewport, bucket: 0, focus: 0)
        XCTAssertTrue(geometry.contains(source: 0), "Keep a selected isolated point even though it has no line")
        let display = ReplayRouteDisplay(ReplayRoutePresentation(coordinates: points.map(\.coordinate)))
        _ = display.stage(geometry, position: 0)
        _ = display.finishHandoff()
        XCTAssertFalse(display.needsMarkerGeometry(source: 0))
        XCTAssertFalse(display.needsMarkerGeometry(source: 0.5), "A true day gap has no route geometry to rebuild")
        XCTAssertTrue(display.needsMarkerGeometry(source: 1.5), "An offscreen path remains available for refocusing")
        let isolated = builder.build(full, viewport: viewport, bucket: 0, focus: 3)
        XCTAssertTrue(isolated.contains(source: 3))
        XCTAssertEqual(full.points.count, 4)
    }

    func testMapContactDefersPublicationAndNeverRebuildsOverlaysForCameraFrames() {
        let values = coordinates(count: 5_000), date = Date(timeIntervalSince1970: 1_700_000_000)
        let points = values.enumerated().map {
            RecordedLocation(id: Int64($0.offset), timestamp: date.addingTimeInterval(Double($0.offset)),
                latitude: $0.element.latitude, longitude: $0.element.longitude)
        }
        var surface = NativeMapSurface(position: .camera(MapCamera(centerCoordinate: values[2_000], distance: 4_000)),
            mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: points), replayPosition: 2_000,
            replayActive: true, replayFollowing: false, replayHighlight: 1_000...1_800,
            selected: values[2_000], selectedTitle: "Recorded point",
            scenePhase: .active, pageActive: true, onCameraChange: { _, _ in }, onInteraction: {})
        let coordinator = NativeMapSurface.Coordinator(surface)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        coordinator.map = map
        coordinator.update(surface, animated: false)
        defer { NativeMapSurface.dismantleUIView(map, coordinator: coordinator) }
        coordinator.mapContactChanged(true)
        let installed = map.overlays.map(ObjectIdentifier.init)
        let prefix = (0..<100).map { index in
            RecordedLocation(id: Int64(index - 100), timestamp: date.addingTimeInterval(Double(index - 100)),
                latitude: values[0].latitude, longitude: values[0].longitude)
        }
        surface.replayRoute = ReplayRouteGeometry(points: prefix + points)
        surface.replayPosition += 100
        surface.replayHighlight = 1_100...1_900
        surface.replayPublicationRevision += 1
        for _ in 0..<120 {
            coordinator.update(surface, animated: false)
            coordinator.mapViewDidChangeVisibleRegion(map)
            XCTAssertEqual(map.overlays.map(ObjectIdentifier.init), installed)
#if targetEnvironment(simulator)
            XCTAssertEqual(coordinator.replayAuditValues["nativeRenderedSourcePosition"], 2_000)
            XCTAssertEqual(coordinator.replayAuditValues["nativeHighlightStart"], 1_000)
            XCTAssertEqual(coordinator.replayAuditValues["nativeHighlightEnd"], 1_800)
#endif
        }
        XCTAssertEqual(coordinator.replayDetailRequestCount, 0)
        XCTAssertFalse(coordinator.settleRouteCamera(at: CACurrentMediaTime() + 1), "A held gesture cannot settle")
        coordinator.mapContactChanged(false)
        XCTAssertTrue(coordinator.settleRouteCamera(at: CACurrentMediaTime() + 1))
        XCTAssertNotEqual(map.overlays.map(ObjectIdentifier.init), installed)
#if targetEnvironment(simulator)
        XCTAssertEqual(coordinator.replayAuditValues["nativeDisplayedRoutePoints"], 5_100,
                       "The complete deferred publication replaces the installed route after settle")
        XCTAssertEqual(coordinator.replayAuditValues["nativeRenderedSourcePosition"], 2_100)
        XCTAssertEqual(coordinator.replayAuditValues["nativeHighlightStart"], 1_100)
#endif
    }

    func testForegroundLayersCoverTheEntireActiveSectionAndKeepDotsAnchored() throws {
        let values = coordinates(count: 1_025)
        let route = ReplayRoutePresentation(coordinates: values, now: 10)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        map.region = MKCoordinateRegion(center: values[512], latitudinalMeters: 1_000, longitudinalMeters: 1_000)
        map.layoutIfNeeded()
        let marker = MKAnnotationView()
        map.addSubview(marker)
        let blue = ReplayTrailLayer(), dots = ReplayTrailLayer(future: true)
        for position in [0.0, 100.5, 500, 1_023.75, 1_024] {
            _ = route.updatePosition(position, now: 10)
            let here = interpolated(values, at: position)
            let screen = ReplayScreenProjection(map: map, container: map)
            blue.update(route: route.fullRoute, position: position, coordinate: here,
                coverage: route.layerCoverage(future: false, now: 20), projection: screen, on: map, below: marker)
            dots.update(route: route.fullRoute, position: position, coordinate: here,
                coverage: route.layerCoverage(future: true, now: 20), projection: screen, on: map, below: marker)
            if position > 0 {
                let path = try XCTUnwrap(blue.path)
                let end = map.convert(here, toPointTo: map)
                XCTAssertEqual(path.currentPoint.x, end.x, accuracy: 0.01)
                XCTAssertEqual(path.currentPoint.y, end.y, accuracy: 0.01)
                var count = 0
                path.applyWithBlock { _ in count += 1 }
                XCTAssertEqual(count, Int(position) + 2)
            }
            if position < 1_024 {
                var first: CGPoint?
                dots.path?.applyWithBlock { element in
                    if first == nil { first = element.pointee.points[0] }
                }
                let farEnd = map.convert(values[1_024], toPointTo: map)
                XCTAssertEqual(try XCTUnwrap(first).x, farEnd.x, accuracy: 0.5)
                XCTAssertEqual(try XCTUnwrap(first).y, farEnd.y, accuracy: 0.5)
            } else {
                XCTAssertTrue(dots.path?.isEmpty ?? true)
            }
            XCTAssertEqual(dots.lineDashPattern, [1, 5])
            XCTAssertEqual(dots.lineCap, .round)
            XCTAssertEqual(blue.animationKeys() ?? [], [])
        }
        blue.hide()
        XCTAssertNil(blue.superlayer)
        XCTAssertNil(blue.path)
    }

    func testAnOpenedTripDrawsItsWholeSpanInRedOverTheBlue() throws {
        let values = coordinates(count: 400)
        let route = ReplayRoutePresentation(coordinates: values, now: 10)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        map.region = MKCoordinateRegion(center: values[200], latitudinalMeters: 1_000, longitudinalMeters: 1_000)
        map.layoutIfNeeded()
        let marker = MKAnnotationView()
        map.addSubview(marker)
        let red = ReplayTrailLayer(highlight: true)
        let rect = route.fullRoute.boundingMapRect
        let span = ReplayRoutePresentation.Coverage(start: 120, end: 260, prefix: false, marker: false,
            bounds: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
        let screen = ReplayScreenProjection(map: map, container: map)
        red.update(route: route.fullRoute, position: 300, coordinate: values[300], coverage: [span],
                   projection: screen, on: map, below: marker)
        let path = try XCTUnwrap(red.path)
        var count = 0
        path.applyWithBlock { _ in count += 1 }
        XCTAssertEqual(count, 141, "Every fix of the trip, and none past it toward the marker")
        let end = map.convert(values[260], toPointTo: map)
        XCTAssertEqual(path.currentPoint.x, end.x, accuracy: 0.5)
        XCTAssertEqual(path.currentPoint.y, end.y, accuracy: 0.5)
        XCTAssertEqual(red.lineWidth, ReplayRouteStyle.highlightWidth)
        XCTAssertEqual(red.strokeColor, UIColor.systemRed.resolvedColor(with: map.traitCollection).cgColor)
        XCTAssertNil(red.lineDashPattern)

        // The trip stays hidden while the camera flies there, then draws from its start to its end.
        red.conceal()
        XCTAssertEqual(red.strokeEnd, 0)
        XCTAssertNil(red.animation(forKey: "reveal"))
        red.reveal(animated: true)
        XCTAssertEqual(red.strokeEnd, 1)
        let reveal = try XCTUnwrap(red.animation(forKey: "reveal") as? CABasicAnimation)
        XCTAssertEqual(reveal.keyPath, "strokeEnd")
        XCTAssertEqual(reveal.fromValue as? Double, 0)
        red.reveal(animated: false)
        XCTAssertNil(red.animation(forKey: "reveal"))
        XCTAssertEqual(red.strokeEnd, 1)
    }

    func testAnOpenedTripMovesToRedOverlaysAboveTheBlueOnceRendered() throws {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 5_000), now: 10)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        map.addOverlays(route.overlays, level: .aboveRoads)
        XCTAssertFalse(route.highlightRendered(now: 10))
        let change = route.highlight(1_000...3_500, now: 10)
        XCTAssertTrue(change.removed.isEmpty)
        change.apply(to: map)
        let reds = route.highlightOverlays.compactMap { $0 as? MKPolyline }
        XCTAssertGreaterThan(reds.count, 1)
        var next = 1_000
        for line in reds {
            XCTAssertLessThanOrEqual(line.pointCount - 1, ReplayRoutePresentation.maximumSegments)
            let first = line.points()[0], expected = route.fullRoute.points()[next]
            XCTAssertEqual(first.x, expected.x)
            XCTAssertEqual(first.y, expected.y)
            next += line.pointCount - 1
        }
        XCTAssertEqual(next, 3_500, "Sections join end to start and stop at the trip's last fix")
        let renderer = try XCTUnwrap(route.renderer(for: reds[0]) as? MKPolylineRenderer)
        XCTAssertEqual(renderer.strokeColor, .systemRed)
        XCTAssertEqual(renderer.lineWidth, ReplayRouteStyle.highlightWidth)
        XCTAssertEqual(renderer.lineCap, .round)
        XCTAssertTrue(route.contains(reds[0]))
        XCTAssertTrue(route.highlight(1_000...3_500, now: 10.1).isEmpty, "The same trip keeps its overlays")

        // The layer keeps drawing the trip until MapKit has drawn the red.
        XCTAssertFalse(route.highlightRendered(now: 10.2))
        route.renderingBegan()
        route.renderingFinished(fullyRendered: true)
        XCTAssertTrue(route.highlightRendered(now: 10.3))

        // Blue added later goes beneath the red.
        let ids = Set(reds.map { ObjectIdentifier($0) })
        let moved = route.updatePosition(4_900, now: 11)
        XCTAssertFalse(moved.added.isEmpty)
        moved.apply(to: map)
        let drawn = map.overlays(in: .aboveRoads)
        XCTAssertEqual(Set(drawn.suffix(reds.count).map { ObjectIdentifier($0) }), ids)

        // Another trip replaces the red and waits for its own render, or the timeout.
        route.highlight(200...300, now: 12).apply(to: map)
        XCTAssertTrue(Set(map.overlays.map { ObjectIdentifier($0) }).isDisjoint(with: ids))
        XCTAssertFalse(route.highlightRendered(now: 13.9))
        XCTAssertTrue(route.highlightRendered(now: 14.01))
        route.highlight(nil).apply(to: map)
        XCTAssertTrue(route.highlightOverlays.isEmpty)
        XCTAssertFalse(route.highlightRendered(now: 15))
        XCTAssertEqual(Set(map.overlays.map { ObjectIdentifier($0) }), Set(route.overlays.map { ObjectIdentifier($0) }))
    }

    func testLayersLeaveAnOpenedTripsSegmentsToItsOverlays() throws {
        let values = coordinates(count: 400)
        let route = ReplayRoutePresentation(coordinates: values, now: 10)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        map.region = MKCoordinateRegion(center: values[200], latitudinalMeters: 1_000, longitudinalMeters: 1_000)
        map.layoutIfNeeded()
        let marker = MKAnnotationView()
        map.addSubview(marker)
        let screen = ReplayScreenProjection(map: map, container: map)
        let rect = route.fullRoute.boundingMapRect
        let all = ReplayRoutePresentation.Coverage(start: 0, end: 399, prefix: false, marker: true,
            bounds: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
        // Back-to-back moves collapse into one, so a hidden trip leaves one gap and none of its segments.
        func drawn(_ layer: ReplayTrailLayer) throws -> (gaps: Int, segments: Int) {
            var moves = 0, lines = 0
            try XCTUnwrap(layer.path).applyWithBlock {
                if $0.pointee.type == .moveToPoint { moves += 1 } else if $0.pointee.type == .addLineToPoint { lines += 1 }
            }
            return (moves - 1, lines)
        }
        let blue = ReplayTrailLayer(), dots = ReplayTrailLayer(future: true)
        blue.update(route: route.fullRoute, position: 300.5, coordinate: values[300], coverage: [all],
                    hiding: 100...200, projection: screen, on: map, below: marker)
        XCTAssertEqual(try drawn(blue).gaps, 1)
        XCTAssertEqual(try drawn(blue).segments, 300 + 1 - 100, "Every segment to the marker except the trip's 100")
        dots.update(route: route.fullRoute, position: 50.5, coordinate: values[50], coverage: [all],
                    hiding: 100...200, projection: screen, on: map, below: marker)
        XCTAssertEqual(try drawn(dots).gaps, 1)
        XCTAssertEqual(try drawn(dots).segments, 348 + 1 - 100)
        // With the marker inside the trip, the blue stops at the trip's start and leaves the way to the marker.
        blue.update(route: route.fullRoute, position: 150.5, coordinate: values[150], coverage: [all],
                    hiding: 100...200, projection: screen, on: map, below: marker)
        XCTAssertEqual(try drawn(blue).segments, 100)
        blue.update(route: route.fullRoute, position: 150.5, coordinate: values[150], coverage: [all],
                    projection: screen, on: map, below: marker)
        XCTAssertEqual(try drawn(blue).gaps, 0)
        XCTAssertEqual(try drawn(blue).segments, 151)
    }

    func testProjectionMatchesMapKitWithinHalfAPointAcrossZoomHeadingPitchAndDateline() {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        for longitude in [-122.0, 179.999] {
            let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: longitude))
            let values = (0..<1_025).map { index in
                let world = MKMapRect.world.width
                var x = (origin.x + Double(index - 512) * 6).truncatingRemainder(dividingBy: world)
                if x < 0 { x += world }
                return MKMapPoint(x: x, y: origin.y + sin(Double(index) * 0.02) * 600).coordinate
            }
            let route = ReplayRoutePresentation(coordinates: values)
            for distance in [2_000.0, 60_000] {
                for (heading, pitch) in [(0.0, 0.0), (37, 45), (170, 65)] {
                    map.setCamera(MKMapCamera(lookingAtCenter: origin.coordinate, fromDistance: distance,
                                             pitch: CGFloat(pitch), heading: heading), animated: false)
                    map.layoutIfNeeded()
                    let screen = ReplayScreenProjection(map: map, container: map)
                    let fast = screen.canProject(route.fullRoute, start: 0, end: 1_024)
                    for index in 0..<route.fullRoute.pointCount {
                        let point = route.fullRoute.points()[index]
                        let actual = screen.point(point, fast: fast), expected = screen.direct(point)
                        XCTAssertLessThanOrEqual(hypot(actual.x - expected.x, actual.y - expected.y), 0.5,
                            "distance \(distance), heading \(heading), pitch \(pitch), index \(index)")
                    }
                }
            }
        }
    }

    func testLayerUpdateTimingFor1024PointSection() {
        let values = coordinates(count: 1_025)
        let route = ReplayRoutePresentation(coordinates: values, now: 10)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let marker = MKAnnotationView()
        map.addSubview(marker)
        let blue = ReplayTrailLayer(), dots = ReplayTrailLayer(future: true)
        var durations: [TimeInterval] = [], fastFrames = 0
        for frame in 0..<45 {
            let position = 100.5 + Double(frame) * 19
            _ = route.updatePosition(position, now: 10)
            let here = interpolated(values, at: position)
            map.setCamera(MKMapCamera(lookingAtCenter: values[512], fromDistance: 3_000 + Double(frame) * 20,
                pitch: 40, heading: Double(frame)), animated: false)
            map.layoutIfNeeded()
            let start = CACurrentMediaTime()
            let screen = ReplayScreenProjection(map: map, container: map)
            blue.update(route: route.fullRoute, position: position, coordinate: here,
                coverage: route.layerCoverage(future: false, now: 20), projection: screen, on: map, below: marker)
            dots.update(route: route.fullRoute, position: position, coordinate: here,
                coverage: route.layerCoverage(future: true, now: 20), projection: screen, on: map, below: marker)
            if frame >= 5 { durations.append(CACurrentMediaTime() - start) }
            if screen.canProject(route.fullRoute, start: 0, end: 1_024) { fastFrames += 1 }
        }
        let sorted = durations.sorted(), median = sorted[sorted.count / 2], p95 = sorted[sorted.count * 95 / 100]
        print("Replay route 1024 segments, 402x874, both layers + projection: median \(median * 1_000) ms, p95 \(p95 * 1_000) ms, max \(sorted.last! * 1_000) ms; homography \(fastFrames)/45 frames")
        XCTAssertLessThan(p95, 0.1, "Generous device bound; inspect the logged timings for frame-budget tuning")
        XCTAssertNotNil(blue.path)
        XCTAssertNotNil(dots.path)
    }

    func testFutureDotsStayFineAndSeparatedAcrossZooms() {
        let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: -122))
        let values = [-10_000.0, 0, 10_000].map { MKMapPoint(x: origin.x + $0, y: origin.y).coordinate }
        let route = ReplayRoutePresentation(coordinates: values)
        for scale in [0.02, 1, 4] {
            let renderer = route.renderer(for: route.futureSections[0]) as! MKPolylineRenderer
            let pixels = paint(renderer, centeredAt: origin.coordinate, scale: scale)
            let ink = pixels.filter { $0.a > 40 }
            XCTAssertFalse(ink.isEmpty)
            if let lower = ink.map(\.y).min(), let upper = ink.map(\.y).max() {
                XCTAssertLessThanOrEqual(upper - lower + 1, 3)
            }
            let columns = Set(ink.filter { (20..<108).contains($0.x) }.map(\.x))
            XCTAssertGreaterThan(columns.count, 10)
            XCTAssertLessThan(columns.count, 65)
        }
    }

    func testFlightArcsFollowTheLoadedSpanAndShelfIntervalBeneathTheRoute() throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let values = (0..<10).map { CLLocationCoordinate2D(latitude: 40, longitude: -73 + Double($0) * 0.01) }
        let dates = (0..<10).map { base.addingTimeInterval(Double($0) * 3_600) }
        let fine = ReplayRoutePresentation(coordinates: values, position: 4.5)
        let display = ReplayRouteDisplay(fine)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        map.addOverlays(fine.overlays, level: .aboveRoads)
        // Without a marker the whole route is native blue, so the arcs' order beneath it can be read.
        display.setUnmarked(true).apply(to: map)
        XCTAssertFalse(map.overlays.isEmpty)
        func point(_ latitude: Double, _ longitude: Double) -> DawarichFlight.Coordinate { .init(latitude: latitude, longitude: longitude) }
        func flight(_ id: Int64, _ start: Double?, _ end: Double?, _ lines: [[DawarichFlight.Coordinate]]) -> DawarichFlight {
            .init(id: id, fromCode: "AAA", toCode: "BBB", fromName: nil, toName: nil, airline: nil, number: nil,
                  departure: start.map { base.addingTimeInterval($0) }, arrival: end.map { base.addingTimeInterval($0) }, lines: lines)
        }
        let airports = flight(1, 3_600, 7_200, [[point(20, 10), point(40, 30)]])
        let track = flight(2, 5 * 3_600, 6 * 3_600, [[point(20, 10), point(25, 15), point(30, 20)], [point(31, 21), point(32, 22)]])
        let later = flight(3, 20 * 3_600, 21 * 3_600, [[point(20, 10), point(40, 30)]])
        let dateOnly = flight(4, nil, nil, [[point(20, 10), point(40, 30)]])
        let span = dates[0]...dates[9]
        let installed = display.setFlights([airports, track, later, dateOnly], span: span)
        XCTAssertEqual(installed.addedFlights.count, 3, "Only timed flights inside the loaded span")
        XCTAssertTrue(installed.added.isEmpty && installed.removed.isEmpty && installed.addedDots.isEmpty)
        XCTAssertTrue(installed.addedFlights[0] is MKGeodesicPolyline, "Airports join along a great circle")
        XCTAssertFalse(installed.addedFlights[1] is MKGeodesicPolyline, "A recorded track keeps its points")
        XCTAssertEqual((installed.addedFlights[1] as? MKPolyline)?.pointCount, 3)
        XCTAssertTrue(installed.addedFlights[2] is MKGeodesicPolyline)
        XCTAssertEqual(display.flightOverlays.count, 3)
        XCTAssertTrue(display.overlays.contains { $0 === installed.addedFlights[0] })
        installed.apply(to: map)
        let drawn = map.overlays(in: .aboveRoads)
        let lastFlight = drawn.lastIndex { display.isFlight($0) } ?? .max
        let firstRoute = drawn.firstIndex { !display.isFlight($0) && !fine.isDots($0) } ?? -1
        XCTAssertLessThan(lastFlight, firstRoute, "Arcs stay beneath the blue route")
        let renderer = try XCTUnwrap(display.renderer(for: installed.addedFlights[0]))
        XCTAssertTrue(type(of: renderer) == MKPolylineRenderer.self)
        XCTAssertFalse(renderer.shouldRasterize)
        XCTAssertEqual(renderer.lineWidth, 2.5)
        XCTAssertEqual(renderer.strokeColor, .systemBlue)
        XCTAssertEqual(renderer.lineDashPattern, [6, 5])
        XCTAssertEqual(renderer.lineCap, .round)
        XCTAssertTrue(display.setFlights([airports, track, later, dateOnly], span: span).isEmpty)
        let arc = installed.addedFlights[0]
        let masked = display.setHistoryInterval(DateInterval(start: dates[4], end: dates[8]), dates: dates, source: ObjectIdentifier(fine))
        XCTAssertTrue(masked.removed.contains { $0 === arc }, "The shelf's interval hides arcs outside it")
        XCTAssertTrue(masked.addedFlights.isEmpty)
        XCTAssertEqual(display.flightOverlays.count, 2)
        XCTAssertTrue(display.flightOverlays.allSatisfy { overlay in installed.addedFlights.contains { $0 === overlay } },
                      "Arcs still shown keep their overlays")
        masked.apply(to: map)
        XCTAssertNil(display.renderer(for: arc))
        let cleared = display.setHistoryInterval(nil, dates: dates, source: ObjectIdentifier(fine))
        XCTAssertEqual(cleared.addedFlights.count, 1)
        cleared.apply(to: map)
        let extended = display.setFlights([airports, track, later, dateOnly], span: dates[0]...base.addingTimeInterval(22 * 3_600))
        XCTAssertEqual(extended.addedFlights.count, 1)
        extended.apply(to: map)
        let gone = display.setFlights([], span: span)
        XCTAssertEqual(gone.removed.count, 4)
        gone.apply(to: map)
        XCTAssertTrue(display.flightOverlays.isEmpty)
        XCTAssertFalse(map.overlays.contains { overlay in gone.removed.contains { $0 === overlay } })
        XCTAssertEqual(fine.fullRoute.pointCount, 10, "Flights never touch the recorded route")
    }

    func testSectionChangesNeverLeakOverlaysAndRealMapKeepsDotsBeneathBlue() {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 5_000))
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        map.addOverlays(route.overlays, level: .aboveRoads)
        var shown = Set(route.overlays.map { ObjectIdentifier($0) })
        var positions = Array(stride(from: 0.0, through: 4_999, by: 3.7))
        positions += [4_999, 2_990, 1_500, 1_501, 1_024, 1_023, 0, 4_100, 0, 5, 1_030, 1_024, 4_999, 0]
        for position in positions {
            let change = route.updatePosition(position)
            for overlay in change.added + change.addedDots {
                XCTAssertTrue(shown.insert(ObjectIdentifier(overlay)).inserted, "Added twice at \(position)")
            }
            for overlay in change.removed + change.removedDots {
                XCTAssertNotNil(shown.remove(ObjectIdentifier(overlay)), "Removed but not shown at \(position)")
            }
            XCTAssertEqual(shown, Set(route.overlays.map { ObjectIdentifier($0) }))
            change.apply(to: map)
            let drawn = map.overlays(in: .aboveRoads)
            XCTAssertEqual(Set(drawn.map { ObjectIdentifier($0) }), shown)
            let lastDots = drawn.lastIndex { route.isDots($0) } ?? -1
            let firstRoute = drawn.firstIndex { !route.isDots($0) } ?? .max
            XCTAssertLessThan(lastDots, firstRoute)
        }
    }

    func testInvalidAndOutOfRangePositionsKeepTheTrailValid() {
        let route = ReplayRoutePresentation(coordinates: coordinates(count: 2_500), now: 10)
        _ = route.updatePosition(1_500)
        let shown = route.overlays.map { ObjectIdentifier($0) }
        for invalid in [Double.nan, .infinity, -.infinity] {
            XCTAssertTrue(route.updatePosition(invalid).isEmpty)
            XCTAssertEqual(route.overlays.map { ObjectIdentifier($0) }, shown)
            XCTAssertEqual(route.position, 1_500)
        }
        _ = route.updatePosition(-1)
        XCTAssertEqual(route.position, 0)
        assertCoverage(route, position: 0, now: 20)
        _ = route.updatePosition(10_000)
        XCTAssertEqual(route.position, 2_499)
        assertCoverage(route, position: 2_499, now: 20)
        XCTAssertTrue(route.layerCoverage(future: true, now: 20).isEmpty)
        XCTAssertFalse(route.overlays.contains { route.isDots($0) })
    }

    func testDensePointsRetainEveryVertexAndIsolateLongJumps() {
        let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: -122))
        var values = (0..<12_000).map { MKMapPoint(x: origin.x + Double($0) * 6, y: origin.y).coordinate }
        values.insert(CLLocationCoordinate2D(latitude: 0, longitude: 0), at: 0)
        values.append(CLLocationCoordinate2D(latitude: 0, longitude: 0))
        let route = ReplayRoutePresentation(coordinates: values)
        XCTAssertEqual(route.fullRoute.pointCount, values.count)
        XCTAssertEqual(route.sections.first!.end, 1)
        XCTAssertEqual(route.sections.last!.end - route.sections.last!.start, 1)
        for section in route.sections {
            XCTAssertLessThanOrEqual(section.end - section.start, 1_024)
            for offset in section.prefix..<section.polyline.pointCount {
                let point = section.polyline.points()[offset]
                let expected = route.fullRoute.points()[section.start + offset - section.prefix]
                XCTAssertEqual(point.x, expected.x)
                XCTAssertEqual(point.y, expected.y)
            }
            if section.prefix > 0 {
                let tail = section.polyline.points()[0], start = section.polyline.points()[1]
                XCTAssertLessThanOrEqual(hypot(tail.x - start.x, tail.y - start.y), 100.001)
            }
        }
    }

    func testDatelineAppendTrimAndStationaryRoutesStayFinite() {
        let values = [179.9, -179.9, -179.8, -179.7].map { CLLocationCoordinate2D(latitude: 0, longitude: $0) }
        let route = ReplayRoutePresentation(coordinates: Array(values.prefix(3)), pointIDs: [10, 11, 12])
        XCTAssertLessThan(route.fullRoute.boundingMapRect.width, MKMapRect.world.width / 100)
        _ = route.update(coordinates: Array(values.dropFirst()), pointIDs: [11, 12, 13], position: 0.5)
        XCTAssertLessThan(route.fullRoute.boundingMapRect.width, MKMapRect.world.width / 100)
        for section in route.sections { XCTAssertLessThan(section.polyline.boundingMapRect.width, MKMapRect.world.width / 100) }
        let point = CLLocationCoordinate2D(latitude: 45, longitude: -122)
        for count in [0, 1, 10] {
            let still = ReplayRoutePresentation(coordinates: Array(repeating: point, count: count), now: 10)
            _ = still.updatePosition(2.5)
            for section in still.sections {
                XCTAssertTrue(still.renderer(for: section.polyline).map { type(of: $0) == MKPolylineRenderer.self } ?? false)
            }
            assertCoverage(still, position: min(2.5, Double(max(0, count - 1))), now: 20)
        }
    }

    private struct Interval: Hashable {
        let start: Double
        let end: Double
    }

    private func assertCoverage(_ route: ReplayRoutePresentation, position: Double, now: TimeInterval, line: UInt = #line) {
        // Union coverage counts a pending section once: its layer temporarily shadows the identical
        // native stroke. Shared join tails are deliberately outside the logical segment partition.
        var blue = Set<Interval>(), dots = Set<Interval>()
        let shown = Set(route.overlays.map { ObjectIdentifier($0) })
        for section in route.sections {
            if shown.contains(ObjectIdentifier(section.polyline)) {
                blue.insert(Interval(start: Double(section.start), end: Double(section.end)))
            }
            if shown.contains(ObjectIdentifier(section.future)) {
                XCTAssertGreaterThan(Double(section.start), position, line: line)
                dots.insert(Interval(start: Double(section.start), end: Double(section.end)))
            }
        }
        for span in route.layerCoverage(future: false, now: now) {
            blue.insert(Interval(start: Double(span.start), end: span.marker ? position : Double(span.end)))
        }
        for span in route.layerCoverage(future: true, now: now) {
            let start = span.marker ? position : Double(span.start)
            XCTAssertGreaterThanOrEqual(start, position, line: line)
            dots.insert(Interval(start: start, end: Double(span.end)))
        }
        func partition(_ intervals: Set<Interval>, from start: Double, to end: Double) {
            var cursor = start
            for interval in intervals.sorted(by: { $0.start < $1.start }) where interval.end > interval.start {
                XCTAssertEqual(interval.start, cursor, accuracy: 0.000001, "Gap or duplicate segment at \(position)", line: line)
                cursor = interval.end
            }
            XCTAssertEqual(cursor, end, accuracy: 0.000001, "Missing route at \(position)", line: line)
        }
        partition(blue, from: 0, to: position)
        partition(dots, from: position, to: Double(max(0, route.fullRoute.pointCount - 1)))
    }

    private func interpolated(_ values: [CLLocationCoordinate2D], at position: Double) -> CLLocationCoordinate2D {
        let index = Int(position)
        guard index + 1 < values.count else { return values[index] }
        return ReplayCoordinate(values[index]).interpolated(to: ReplayCoordinate(values[index + 1]), fraction: position - Double(index)).coordinate
    }

    private func coordinates(count: Int) -> [CLLocationCoordinate2D] {
        let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: -122))
        return (0..<count).map { index in
            MKMapPoint(x: origin.x + Double(index) * 2,
                       y: origin.y + sin(Double(index) * 0.2) * 20).coordinate
        }
    }

    private struct Pixel {
        let x: Int
        let y: Int
        let r: UInt8
        let g: UInt8
        let b: UInt8
        let a: UInt8
        var blue: Bool { b > 150 && r < 100 && a > 180 }
    }

    private func paint(_ renderer: MKOverlayPathRenderer, centeredAt coordinate: CLLocationCoordinate2D,
                        scale: Double) -> [Pixel] {
        renderer.createPath()
        let size = 128
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        let endpoint = MKMapPoint(coordinate)
        let center = renderer.point(for: endpoint)
        return bytes.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                    bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
            context.translateBy(x: 64 - center.x * scale, y: 64 - center.y * scale)
            context.scaleBy(x: scale, y: scale)
            renderer.draw(MKMapRect(x: endpoint.x - 64 / scale, y: endpoint.y - 64 / scale,
                                     width: 128 / scale, height: 128 / scale), zoomScale: scale, in: context)
            context.flush()
            let data = raw.bindMemory(to: UInt8.self)
            return (0..<(size * size)).map { index in
                Pixel(x: index % size, y: index / size, r: data[index * 4], g: data[index * 4 + 1],
                      b: data[index * 4 + 2], a: data[index * 4 + 3])
            }
        }
    }
}

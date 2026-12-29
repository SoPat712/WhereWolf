import MapKit
import SwiftUI
import XCTest
@testable import WhereWolf

@MainActor
final class MapChromeTests: XCTestCase {
    func testPublicationWaitsForMapContactButExplicitNavigationUsesItsNewRoute() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            XCTAssertTrue(coordinator.settleRouteCamera(at: CACurrentMediaTime() + 1))
            let previousCount = NativeMapSurface.replayAuditValues(on: map)["nativeDisplayedRoutePoints"]
            let points = (0..<2_000).map { index in
                RecordedLocation(id: Int64(index), timestamp: Date(timeIntervalSince1970: Double(index)),
                    latitude: 45 + Double(index) * 0.00001, longitude: -122)
            }
            coordinator.mapContactChanged(true)
            let pan = HeldPan()
            map.addGestureRecognizer(pan)
            defer { map.removeGestureRecognizer(pan) }
            pan.held = .began
            coordinator.gestureChanged(pan)
            surface.replayFollowing = false
            surface.replayRoute = ReplayRouteGeometry(points: points)
            surface.replayPublicationRevision += 1
            surface.replayPosition = 1_500
            surface.selected = points[1_500].coordinate
            coordinator.update(surface, animated: false)
            XCTAssertEqual(NativeMapSurface.replayAuditValues(on: map)["nativeDisplayedRoutePoints"], previousCount,
                           "A publication cannot exchange route geometry under a finger")
            pan.held = .ended
            coordinator.gestureChanged(pan)
            coordinator.mapContactChanged(false)
            surface.replayOverview = true
            surface.replayCameraAction += 1
            coordinator.update(surface, animated: false)
            XCTAssertEqual(NativeMapSurface.replayAuditValues(on: map)["nativeDisplayedRoutePoints"], 2_000)
            XCTAssertEqual(NativeMapSurface.replayAuditValues(on: map)["nativeSectionStart"], 1_024,
                           "Navigation installs its target before the camera and marker use it")
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 2)
            self.assertTrail([points[0].coordinate, points[1_999].coordinate],
                             inside: NativeMapSurface.replayClearRect(on: map), on: map)
        }
    }

    func testMapGestureLeavesOnlyTheActiveRouteSectionInForeground() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            let first = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
            let points = (0..<5_000).map { index in
                RecordedLocation(id: Int64(index), timestamp: first.addingTimeInterval(Double(index) * 100),
                    latitude: 45 + sin(Double(index) / 100) * 0.0001, longitude: -122 + Double(index) * 0.000001)
            }
            XCTAssertTrue(coordinator.settleRouteCamera(at: CACurrentMediaTime() + 1))
            surface.replayFollowing = false
            surface.replayRoute = ReplayRouteGeometry(points: points)
            surface.replayPosition = 2_200
            surface.selected = points[2_200].coordinate
            surface.replayHighlight = 1_000...1_800
            surface.replayServerDays = Set(points.map { Calendar.current.startOfDay(for: $0.timestamp) })
            coordinator.update(surface, animated: false)
            var foreground: [ReplayTrailLayer] = []
            let deadline = CACurrentMediaTime() + 2
            repeat {
                coordinator.alignMarkers(on: map)
                let marker = map.annotations.compactMap { map.view(for: $0) }.first
                foreground = marker?.superview?.layer.sublayers?.compactMap { $0 as? ReplayTrailLayer } ?? []
                if foreground.contains(where: { $0.lineWidth == ReplayRouteStyle.highlightWidth }) { break }
                try await Task.sleep(for: .milliseconds(10))
            } while CACurrentMediaTime() < deadline
            XCTAssertTrue(foreground.contains { $0.lineWidth == ReplayRouteStyle.highlightWidth }, "Exercise a live opened-trip draw-in")
            coordinator.mapContactChanged(true)
            let installed = map.overlays.map(ObjectIdentifier.init)
            for _ in 0..<120 {
                coordinator.mapViewDidChangeVisibleRegion(map)
                let marker = try XCTUnwrap(map.annotations.compactMap { map.view(for: $0) }.first)
                let layers = marker.superview?.layer.sublayers ?? []
                XCTAssertFalse(layers.contains { $0 is ReplayArrivalLayer })
                let routes = layers.compactMap { $0 as? ReplayTrailLayer }
                XCTAssertFalse(routes.contains { $0.lineWidth == ReplayRouteStyle.highlightWidth })
                XCTAssertTrue(routes.allSatisfy { $0.coveredSections <= 1 })
                XCTAssertEqual(map.overlays.map(ObjectIdentifier.init), installed)
            }
            coordinator.mapContactChanged(false)
            coordinator.stopRouteSettle()
            coordinator.stopReplayArrivals()
        }
    }

    func testOpenedPlaceIsMarkedAndCenteredBesideTheReplayMarker() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            let place = HistoryPinnedPlace(name: "Example Garden", latitude: 45.6, longitude: -122.4)
            surface.place = place
            surface.replayFollowing = false
            surface.replayOverview = false
            surface.position = .camera(MapCamera(centerCoordinate: place.coordinate, distance: 1_200))
            coordinator.update(surface, animated: false)
            let pins = map.annotations.compactMap { $0 as? PlaceAnnotation }
            XCTAssertEqual(pins.map(\.place), [place])
            XCTAssertEqual(map.annotations.filter { $0 is MKPointAnnotation }.count, 1)
            let point = map.convert(place.coordinate, toPointTo: map)
            XCTAssertTrue(NativeMapSurface.replayClearRect(on: map).contains(point))
            let view = try XCTUnwrap(coordinator.mapView(map, viewFor: pins[0]) as? MKMarkerAnnotationView)
            XCTAssertEqual(view.accessibilityLabel, "Example Garden")
            surface.replayPosition += 1
            coordinator.update(surface, animated: false)
            XCTAssertTrue(map.annotations.contains { $0 === pins[0] }, "The replay marker moves without redrawing the pin")
            surface.place = nil
            coordinator.update(surface, animated: false)
            XCTAssertFalse(map.annotations.contains { $0 is PlaceAnnotation })
        }
    }

    func testFollowingAReplayPoseWritesTheCameraWithoutCountingAsRouteMotion() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            let first = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
            let points = (0..<300).map { index in
                RecordedLocation(id: Int64(index), timestamp: first.addingTimeInterval(Double(index) * 100),
                    latitude: 45 + Double(index) * 0.0001, longitude: -122 + Double(index) * 0.0001)
            }
            surface.replayRoute = ReplayRouteGeometry(points: points)
            surface.replayPosition = 10
            surface.selected = points[10].coordinate
            coordinator.update(surface, animated: false)
            XCTAssertTrue(coordinator.settleRouteCamera(at: CACurrentMediaTime() + 1))
            let camera = map.camera.copy() as! MKMapCamera
            camera.centerCoordinate = points[20].coordinate
            map.setCamera(camera, animated: false)
            guard coordinator.isRouteCameraMoving else {
                throw XCTSkip("This map delivers no region callbacks for camera writes off screen")
            }
            XCTAssertTrue(coordinator.settleRouteCamera(at: CACurrentMediaTime() + 1))
            for index in 21..<60 {
                camera.centerCoordinate = points[index].coordinate
                coordinator.writeCamera(camera, on: map)
                XCTAssertFalse(coordinator.isRouteCameraMoving, "Our own camera writes are not motion to settle from")
            }
            coordinator.mapViewDidChangeVisibleRegion(map)
            XCTAssertTrue(coordinator.isRouteCameraMoving, "A region change we did not write still counts")
            coordinator.stopRouteSettle()
            coordinator.stopReplayArrivals()
        }
    }

    func testLegalTouchTargetStaysAboveMapControls() async throws {
        try await withMap { _, _, map in
            @MainActor func findLegalControl(in view: UIView) -> UIView? {
                if view.accessibilityIdentifier == "wherewolf.map.legal" { return view }
                return view.subviews.lazy.compactMap { findLegalControl(in: $0) }.first
            }
            let legal = try XCTUnwrap(findLegalControl(in: map))
            let frame = legal.convert(legal.bounds, to: map)
            XCTAssertTrue(legal.transform.isIdentity)
            XCTAssertGreaterThanOrEqual(frame.width, 44)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            let top = MapChrome.attributionTop(safeTop: map.safeAreaInsets.top)
            XCTAssertGreaterThanOrEqual(frame.minY, 0)
            XCTAssertGreaterThanOrEqual(frame.midY, top)
            XCTAssertLessThanOrEqual(frame.midY, top + MapChrome.attributionHeight / 2)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThan(frame.maxX, map.bounds.midX)
        }
    }

    func testAttributionRisesOnlyWhereTheStatusAreaHasRoom() {
        XCTAssertEqual(MapChrome.attributionTop(safeTop: 62), 48)
        XCTAssertEqual(MapChrome.attributionTop(safeTop: 47), 33)
        XCTAssertEqual(MapChrome.attributionTop(safeTop: 20), 20 + MapChrome.topInset)
    }

    func testTripRouteUsesTheReplayRouteWidth() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.coordinates = [CLLocationCoordinate2D(latitude: 45, longitude: -122),
                                   CLLocationCoordinate2D(latitude: 45.001, longitude: -122)]
            coordinator.update(surface, animated: false)
            // Only the installed trip line gets the plain renderer; removed replay lines do not.
            let line = try XCTUnwrap(map.overlays.compactMap { $0 as? MKPolyline }.first {
                $0.pointCount == 2 && abs($0.coordinate.longitude + 122) < 0.000_001
            })
            let renderer = try XCTUnwrap(coordinator.mapView(map, rendererFor: line) as? MKPolylineRenderer)
            XCTAssertEqual(renderer.lineWidth, ReplayRouteStyle.pastWidth)
        }
    }

    func testZoomStepsHaveFiniteBounds() {
        XCTAssertEqual(MapZoom.distance(from: 2_000, inward: true), 1_000)
        XCTAssertEqual(MapZoom.distance(from: 2_000, inward: false), 4_000)
        XCTAssertEqual(MapZoom.distance(from: 1, inward: true), MapZoom.minimumDistance)
        XCTAssertEqual(MapZoom.distance(from: .greatestFiniteMagnitude, inward: false), MapZoom.maximumDistance)
        for invalid in [0.0, -.infinity, .infinity, .nan] {
            XCTAssertEqual(MapZoom.distance(from: invalid, inward: true), 1_000)
        }
    }

    func testZoomTransitionFinishesQuicklyAtAnyScale() {
        for initial in [100.0, 2_000, 1_000_000, 20_000_000] {
            let from = MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 45, longitude: -122), distance: initial)
            var to = from
            to.distance = MapZoom.distance(from: initial, inward: false)
            let transition = MapCameraTransition(from: from, to: to, start: 100, length: MapZoom.duration)
            XCTAssertEqual(transition.camera(at: 100), from)
            XCTAssertEqual(transition.camera(at: 100 + MapZoom.duration), to)
            let midpoint = transition.camera(at: 100 + MapZoom.duration / 2)
            XCTAssertGreaterThan(midpoint.distance, from.distance)
            XCTAssertLessThan(midpoint.distance, to.distance)
        }
    }

    func testReplayMarkerStaysCenteredWhileZoomingAndMoving() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            map.setCamera(MKMapCamera(lookingAtCenter: surface.selected!, fromDistance: 2_000, pitch: 25, heading: 37), animated: false)
            coordinator.update(surface, animated: false)
            try await Task.sleep(for: .milliseconds(150))
            self.assertCentered(surface.selected!, on: map, tolerance: 2)
            let overlays = map.overlays.map(ObjectIdentifier.init)
            var interactions = 0
            surface.onInteraction = { interactions += 1 }
            coordinator.update(surface, animated: false)

            for inward in [true, false] {
                let start = CACurrentMediaTime()
                let result = try XCTUnwrap(NativeMapSurface.zoom(inward: inward, on: map))
                XCTAssertTrue(result.replayFollowing)
                surface.replayFollowDistance = result.camera.distance
                surface.position = .camera(result.camera)
                for frame in 1...24 {
                    surface.selected = CLLocationCoordinate2D(latitude: 45 + Double(frame) * 0.00001,
                                                              longitude: -122 + Double(frame) * 0.000015)
                    surface.replayPosition = Double(frame) / 24
                    coordinator.update(surface, animated: false)
                    self.assertCentered(surface.selected!, on: map, tolerance: 2)
                    coordinator.advanceCameraTransition(at: start + Double(frame) / 60)
                    map.layoutIfNeeded()
                    self.assertCentered(surface.selected!, on: map, tolerance: 2)
                }
                XCTAssertEqual(map.camera.centerCoordinateDistance, result.camera.distance, accuracy: 1)
                XCTAssertEqual(map.camera.heading, 37, accuracy: 0.1)
                XCTAssertEqual(map.camera.pitch, 25, accuracy: 0.1)
                XCTAssertEqual(map.overlays.map(ObjectIdentifier.init), overlays)
                XCTAssertTrue(coordinator.parent.replayFollowing)
            }
            XCTAssertEqual(interactions, 0)
        }
    }

    func testRapidZoomTapsCompoundTheRequestedDistance() async throws {
        try await withMap { _, coordinator, map in
            let initial = map.camera.centerCoordinateDistance
            let start = CACurrentMediaTime()
            let first = try XCTUnwrap(NativeMapSurface.zoom(inward: true, on: map))
            let second = try XCTUnwrap(NativeMapSurface.zoom(inward: true, on: map))
            let third = try XCTUnwrap(NativeMapSurface.zoom(inward: true, on: map))
            XCTAssertEqual(first.camera.distance, initial / 2, accuracy: 1)
            XCTAssertEqual(second.camera.distance, initial / 4, accuracy: 1)
            XCTAssertEqual(third.camera.distance, initial / 8, accuracy: 1)
            coordinator.advanceCameraTransition(at: start + 1)
            XCTAssertEqual(map.camera.centerCoordinateDistance, third.camera.distance, accuracy: 1)
            self.assertCentered(coordinator.parent.selected!, on: map, tolerance: 2)
        }
    }

    func testZoomingADetachedReplayKeepsItsCameraFree() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayFollowing = false
            let center = CLLocationCoordinate2D(latitude: 45.1, longitude: -122.1)
            surface.position = .camera(MapCamera(centerCoordinate: center, distance: 4_000))
            coordinator.update(surface, animated: false)
            let start = CACurrentMediaTime()
            let result = try XCTUnwrap(NativeMapSurface.zoom(inward: true, on: map))
            XCTAssertFalse(result.replayFollowing)
            coordinator.advanceCameraTransition(at: start + 1)
            XCTAssertEqual(map.camera.centerCoordinate.latitude, center.latitude, accuracy: 0.000001)
            XCTAssertEqual(map.camera.centerCoordinate.longitude, center.longitude, accuracy: 0.000001)
            XCTAssertFalse(coordinator.parent.replayFollowing)
        }
    }

    func testZoomingFromOverviewReturnsToFollowingTheSelectedPoint() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayOverview = true
            coordinator.update(surface, animated: false)
            let start = CACurrentMediaTime()
            let result = try XCTUnwrap(NativeMapSurface.zoom(inward: true, on: map))
            XCTAssertTrue(result.replayFollowing)
            XCTAssertFalse(coordinator.parent.replayOverview)
            coordinator.advanceCameraTransition(at: start + 1)
            map.layoutIfNeeded()
            self.assertCentered(surface.selected!, on: map, tolerance: 2)
        }
    }

    func testOverviewKeepsItsCameraWhenTheDrawerMovesOrPlaybackAdvances() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            let records = (0..<3).map { index in
                RecordedLocation(id: Int64(index), timestamp: Date().addingTimeInterval(Double(index)),
                    latitude: 45 + Double(index) * 0.2, longitude: -122 + Double(index) * 0.2)
            }
            surface.replayRoute = ReplayRouteGeometry(points: records)
            surface.replayOverview = true
            surface.replayFollowing = false
            NativeMapSurface.setDrawerTop(map.bounds.height - 360, on: map)
            coordinator.update(surface, animated: false)
            let camera = MapCamera(map.camera)
            self.assertTrail(surface.replayRoute!.coordinates, inside: NativeMapSurface.replayClearRect(on: map), on: map)
            for bottom in [240.0, 400, 360] {
                NativeMapSurface.setDrawerTop(map.bounds.height - bottom, on: map)
                map.layoutIfNeeded()
                coordinator.viewportChanged(on: map)
                try await Task.sleep(for: .milliseconds(150))
                XCTAssertEqual(MapCamera(map.camera), camera)
                surface.replayPosition = 1.5
                surface.selected = records[1].coordinate
                coordinator.update(surface, animated: false)
                XCTAssertEqual(MapCamera(map.camera), camera)
            }
            map.frame.size.width *= 0.75
            map.layoutIfNeeded()
            coordinator.viewportChanged(on: map)
            self.assertTrail(surface.replayRoute!.coordinates, inside: NativeMapSurface.replayClearRect(on: map), on: map)
        }
    }

    func testOverviewKeepsTheEastEndOfAThinTrailClearOfTheControlColumn() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            let coordinates = self.overviewTrails[0]
            surface.replayRoute = ReplayRouteGeometry(points: self.records(coordinates))
            surface.replayFollowing = false
            surface.replayOverview = true
            coordinator.update(surface, animated: false)
            let clear = NativeMapSurface.replayClearRect(on: map)
            self.assertTrail(coordinates, inside: clear, on: map)
            let east = map.convert(coordinates.last!, toPointTo: map)
            XCTAssertLessThan(east.x, map.bounds.maxX - MapChrome.edge - MapChrome.width)
            XCTAssertEqual((map.convert(coordinates[0], toPointTo: map).x + east.x) / 2,
                           clear.midX, accuracy: 1)
        }
    }

    func testProjectedOverviewFitsTrailShapesAtSeveralHeadingsAndPitches() async throws {
        try await withMap { _, _, map in
            let clear = MapChrome.replayClearRect(in: map.bounds, safeArea: map.safeAreaInsets,
                                                 drawerTop: map.bounds.height - 300)
            let reference = self.overviewReference(on: map)
            for heading in [0.0, 37, 90, 161, 270] {
                for pitch in [0.0, 35, 60] {
                    for trail in self.overviewTrails {
                        map.setCamera(MKMapCamera(lookingAtCenter: trail[0], fromDistance: 2_000,
                                                  pitch: pitch, heading: heading), animated: false)
                        let requested = MapCamera(map.camera)
                        let fit = try XCTUnwrap(ReplayOverviewFit.camera(for: trail, on: map, clearRect: clear),
                                               "heading \(heading), pitch \(pitch), count \(trail.count)")
                        map.setCamera(MKMapCamera(fit), animated: false)
                        self.assertTrail(trail, inside: clear, on: map)
                        self.assertOverviewCamera(on: map, requested: requested, reference: reference)
                        XCTAssertEqual(Double(map.camera.pitch), fit.pitch, accuracy: 0.01)
                        let bounds = try XCTUnwrap(ReplayOverviewFit.projectedBounds(trail.map { map.convert($0, toPointTo: map) }))
                        XCTAssertEqual(bounds.midX, clear.midX, accuracy: 1)
                        XCTAssertEqual(bounds.midY, clear.midY, accuracy: 1)
                    }
                }
            }
        }
    }

    func testTheOutlineOfALongTrailFitsAllOfIt() async throws {
        let trail = (0..<20_000).map { index -> CLLocationCoordinate2D in
            let step = Double(index)
            return .init(latitude: 45.5 + 0.2 * sin(step * 0.011) * cos(step * 0.0007),
                         longitude: -122.6 + 0.3 * cos(step * 0.013) * sin(step * 0.0009 + 1))
        }
        let outline = ReplayOverviewFit.outline(trail)
        XCTAssertLessThan(outline.count, 400)
        XCTAssertGreaterThan(outline.count, 3)
        XCTAssertEqual(ReplayOverviewFit.outline(Array(trail.prefix(32))).count, 32, "A short trail needs no outline")
        XCTAssertFalse(ReplayOverviewFit.outline(Array(repeating: trail[0], count: 100)).isEmpty, "A day at one place")
        try await withMap { _, _, map in
            let clear = MapChrome.replayClearRect(in: map.bounds, safeArea: map.safeAreaInsets,
                                                 drawerTop: map.bounds.height - 300)
            for (heading, pitch) in [(0.0, 0.0), (37, 35), (161, 0), (270, 60)] {
                map.setCamera(MKMapCamera(lookingAtCenter: trail[0], fromDistance: 2_000, pitch: pitch, heading: heading),
                              animated: false)
                let fit = try XCTUnwrap(ReplayOverviewFit.camera(for: trail, on: map, clearRect: clear))
                map.setCamera(MKMapCamera(fit), animated: false)
                self.assertTrail(trail, inside: clear, on: map)
            }
        }
    }

    func testProjectedOverviewSupportsTabletAndLandscapeViewports() throws {
        for size in [CGSize(width: 874, height: 402), CGSize(width: 768, height: 1024),
                     CGSize(width: 1024, height: 768)] {
            let map = MKMapView(frame: CGRect(origin: .zero, size: size))
            map.insetsLayoutMarginsFromSafeArea = false
            map.layoutMargins = .zero
            let safe = UIEdgeInsets(top: 24, left: 44, bottom: 34, right: 44)
            let clear = MapChrome.replayClearRect(in: map.bounds, safeArea: safe,
                                                 drawerTop: map.bounds.height - 150)
            for heading in [0.0, 73, 180] {
                for trail in self.overviewTrails {
                    map.setCamera(MKMapCamera(lookingAtCenter: trail[0], fromDistance: 2_000,
                                              pitch: 55, heading: heading), animated: false)
                    let fit = try XCTUnwrap(ReplayOverviewFit.camera(for: trail, on: map, clearRect: clear))
                    map.setCamera(MKMapCamera(fit), animated: false)
                    self.assertTrail(trail, inside: clear, on: map)
                }
            }
        }
    }

    func testOverviewTransitionPreservesRotationAndRestoresTheFollowingZoom() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            let coordinates = self.overviewTrails[0]
            surface.replayRoute = ReplayRouteGeometry(points: self.records(coordinates))
            surface.selected = coordinates[0]
            surface.replayFollowDistance = 1_300
            map.setCamera(MKMapCamera(lookingAtCenter: coordinates[0], fromDistance: 1_300,
                                      pitch: 40, heading: 53), animated: false)
            coordinator.update(surface, animated: false)
            let requested = MapCamera(map.camera)
            let reference = self.overviewReference(on: map)
            surface.replayOverview = true
            surface.replayFollowing = false
            surface.replayCameraAction += 1
            coordinator.update(surface, animated: true)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 2)
            self.assertTrail(coordinates, inside: NativeMapSurface.replayClearRect(on: map), on: map)
            self.assertOverviewCamera(on: map, requested: requested, reference: reference)
            surface.replayOverview = false
            surface.replayFollowing = true
            surface.replayCameraAction += 1
            surface.selected = coordinates[1]
            coordinator.update(surface, animated: true)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 2)
            XCTAssertEqual(map.camera.centerCoordinateDistance, 1_300, accuracy: 1)
            self.assertCentered(coordinates[1], on: map, tolerance: 2)
        }
    }

    func testOpenedTripFlightFitsTheTripAndCarriesTheMarker() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            let coordinates = self.overviewTrails[0]
            surface.replayRoute = ReplayRouteGeometry(points: self.records(coordinates))
            surface.selected = coordinates[0]
            coordinator.update(surface, animated: false)
            let marker = try XCTUnwrap(map.annotations.compactMap { $0 as? MKPointAnnotation }.first)
            // As in the app, an opened trip still follows the replay while its overview fits only the trip.
            surface.replayOverview = true
            surface.replayHighlight = 5...8
            surface.replayFitRange = 5...8
            surface.replayPosition = 5
            surface.selected = coordinates[5]
            surface.replayCameraAction += 1
            coordinator.update(surface, animated: true)
            XCTAssertEqual(marker.coordinate.longitude, coordinates[0].longitude, accuracy: 1e-9)
            let start = CACurrentMediaTime()
            coordinator.advanceCameraTransition(at: start)
            coordinator.advanceCameraTransition(at: start + 0.3)
            XCTAssertGreaterThan(marker.coordinate.longitude, coordinates[0].longitude + 1e-6)
            XCTAssertLessThan(marker.coordinate.longitude, coordinates[5].longitude - 1e-6)
            coordinator.advanceCameraTransition(at: start + 5)
            XCTAssertEqual(marker.coordinate.longitude, coordinates[5].longitude, accuracy: 1e-9)
            let clear = NativeMapSurface.replayClearRect(on: map)
            self.assertTrail(Array(coordinates[5...8]), inside: clear, on: map)
            XCTAssertFalse(clear.contains(map.convert(coordinates[0], toPointTo: map)))
        }
    }

    func testReplayClearRectFollowsChromeSafeAreasCreditAndDrawer() {
        let bounds = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safe = UIEdgeInsets(top: 24, left: 44, bottom: 34, right: 44)
        let clear = MapChrome.replayClearRect(in: bounds, safeArea: safe, drawerTop: 500, statusHeight: 80)
        XCTAssertEqual(clear.minX, safe.left + MapChrome.edge + MapChrome.attributionGap)
        XCTAssertEqual(clear.maxX, bounds.maxX - safe.right - MapChrome.edge - MapChrome.width - MapChrome.attributionGap)
        XCTAssertEqual(clear.minY, safe.top + MapChrome.topInset + 80 + MapChrome.attributionGap)
        XCTAssertEqual(clear.maxY, 500 - MapChrome.attributionGap)
        let credit = MapChrome.replayClearRect(in: bounds, safeArea: safe, drawerTop: nil)
        XCTAssertEqual(credit.minY, MapChrome.attributionTop(safeTop: safe.top)
                       + MapChrome.attributionHeight + MapChrome.attributionGap)
        XCTAssertEqual(credit.maxY, bounds.maxY - safe.bottom - MapChrome.attributionGap)
    }

    func testOverviewRejectsAnUnavailableViewport() {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        XCTAssertNil(ReplayOverviewFit.camera(for: [], on: map, clearRect: map.bounds))
        XCTAssertNil(ReplayOverviewFit.camera(for: overviewTrails[0], on: map, clearRect: .zero))
        XCTAssertNil(ReplayOverviewFit.projectedBounds([CGPoint(x: CGFloat.infinity, y: 0)]))
    }

    func testAHiddenMapDoesNotStartZooming() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.pageActive = false
            coordinator.update(surface, animated: false)
            XCTAssertNil(NativeMapSurface.zoom(inward: true, on: map))
        }
    }

    func testMapContactDefersCameraCorrectionsAndPreservesTapAndZoomIntent() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayRoute = nil
            surface.replayActive = false
            surface.selected = nil
            surface.position = .userLocation(fallback: .automatic)
            coordinator.update(surface, animated: false)
            coordinator.stopLiveMotion()
            let location = FixedUserLocation(coordinate: CLLocationCoordinate2D(latitude: 45, longitude: -122))
            coordinator.mapView(map, didUpdate: location)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)
            self.assertCentered(location.location!.coordinate, on: map, tolerance: 2)

            coordinator.mapContactChanged(true)
            let camera = MapCamera(map.camera)
            NativeMapSurface.setDrawerTop(map.bounds.height - 340, on: map)
            map.layoutIfNeeded()
            coordinator.update(surface, animated: false)
            XCTAssertEqual(MapCamera(map.camera), camera)
            let held = map.convert(location.location!.coordinate, toPointTo: map)
            XCTAssertGreaterThan(abs(held.y - NativeMapSurface.visibleCenter(on: map).y), 20)

            coordinator.mapContactChanged(false)
            self.assertCentered(location.location!.coordinate, on: map, tolerance: 2)
            XCTAssertTrue(coordinator.parent.position.followsUserLocation)
            XCTAssertEqual(map.camera.centerCoordinateDistance, camera.distance, accuracy: 1)

            let start = CACurrentMediaTime()
            let zoom = try XCTUnwrap(NativeMapSurface.zoom(inward: true, on: map))
            let initialDistance = map.camera.centerCoordinateDistance
            coordinator.mapContactChanged(true, at: start + 0.05)
            coordinator.advanceCameraTransition(at: start + 10)
            XCTAssertEqual(map.camera.centerCoordinateDistance, initialDistance, accuracy: 1)
            coordinator.mapContactChanged(false, at: start + 10.05)
            coordinator.advanceCameraTransition(at: start + 10.1)
            XCTAssertLessThan(map.camera.centerCoordinateDistance, initialDistance)
            XCTAssertGreaterThan(map.camera.centerCoordinateDistance, zoom.camera.distance)
            coordinator.advanceCameraTransition(at: start + 11)
            XCTAssertEqual(map.camera.centerCoordinateDistance, zoom.camera.distance, accuracy: 1)
            self.assertCentered(location.location!.coordinate, on: map, tolerance: 2)
        }
    }

    func testLiveRecenterReappliesAnUnchangedFollowRequest() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayRoute = nil
            surface.replayActive = false
            surface.selected = nil
            surface.position = .userLocation(fallback: .automatic)
            coordinator.update(surface, animated: false)
            coordinator.stopLiveMotion()
            let location = FixedUserLocation(coordinate: CLLocationCoordinate2D(latitude: 45, longitude: -122))
            coordinator.mapView(map, didUpdate: location)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)
            self.assertCentered(location.location!.coordinate, on: map, tolerance: 2)

            let displaced = map.camera.copy() as! MKMapCamera
            displaced.centerCoordinate.latitude += 0.002
            map.setCamera(displaced, animated: false)
            let point = map.convert(location.location!.coordinate, toPointTo: map)
            XCTAssertGreaterThan(abs(point.y - NativeMapSurface.visibleCenter(on: map).y), 20)
            let distance = map.camera.centerCoordinateDistance

            surface.recenterAction += 1
            coordinator.update(surface, animated: false)
            XCTAssertEqual(map.convert(location.location!.coordinate, toPointTo: map).y, point.y, accuracy: 1)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)
            self.assertCentered(location.location!.coordinate, on: map, tolerance: 2)
            XCTAssertEqual(map.camera.centerCoordinateDistance, distance, accuracy: 1)
            XCTAssertTrue(coordinator.parent.position.followsUserLocation)
        }
    }

    func testReplayReloadKeepsUntouchedOverlaysAndRebasedPose() async throws {
        try await withMap { surface, coordinator, map in
            let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: -122))
            let records = (0..<6_500).map { index in
                let point = MKMapPoint(x: origin.x + Double(index) * 4, y: origin.y).coordinate
                return RecordedLocation(id: Int64(index + 1), timestamp: Date(timeIntervalSince1970: Double(index)),
                                        latitude: point.latitude, longitude: point.longitude)
            }
            var surface = surface
            surface.replayRoute = ReplayRouteGeometry(points: Array(records.prefix(6_000)))
            surface.replayPosition = 3_300.5
            surface.selected = ReplayCoordinate(records[3_300].coordinate)
                .interpolated(to: ReplayCoordinate(records[3_301].coordinate), fraction: 0.5).coordinate
            coordinator.update(surface, animated: false)
            let old = map.overlays.compactMap { $0 as? MKPolyline }
            XCTAssertEqual(old.count, 5)
            surface.replayRoute = ReplayRouteGeometry(points: Array(records.dropFirst(1_400)))
            surface.replayPosition -= 1_400
            coordinator.update(surface, animated: false)
            let next = map.overlays.compactMap { $0 as? MKPolyline }
            XCTAssertEqual(next.count, 5)
            let kept = old.filter { previous in next.contains { $0 === previous } }
            XCTAssertEqual(kept.count, 2, "Keep the completed middle section and untouched future section")
            for removed in old where !next.contains(where: { $0 === removed }) {
                XCTAssertTrue(type(of: coordinator.mapView(map, rendererFor: removed)) == MKOverlayRenderer.self)
            }
            let displayed = try XCTUnwrap(NativeMapSurface.displayedTrailCoordinate(on: map))
            XCTAssertEqual(displayed.latitude, surface.selected!.latitude, accuracy: 0.0000001)
            XCTAssertEqual(displayed.longitude, surface.selected!.longitude, accuracy: 0.0000001)
            XCTAssertEqual(NativeMapSurface.replayAuditValues(on: map)["nativeSectionStart"], 1_672)
        }
    }

    func testNativeTrailAndMarkerStayTogetherDuringFastReplayAndZoom() async throws {
        try await withMap { surface, coordinator, map in
            let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: -122))
            let records = (0..<2_000).map { index in
                let coordinate = MKMapPoint(x: origin.x + Double(index) * 4,
                    y: origin.y + sin(Double(index) * 0.03) * 80).coordinate
                return RecordedLocation(id: Int64(index + 1), timestamp: Date().addingTimeInterval(Double(index) * 5),
                    latitude: coordinate.latitude, longitude: coordinate.longitude)
            }
            var surface = surface
            surface.replayRoute = ReplayRouteGeometry(points: records)
            surface.replayAccuracy = 20
            map.setCamera(MKMapCamera(lookingAtCenter: records[0].coordinate,
                fromDistance: 2_000, pitch: 25, heading: 37), animated: false)
            for rate in [25.0, 50] {
                let model = HistoryPlaybackModel(pointLoader: { after, completion in completion(records.filter { $0.id > after }) },
                    payloadLoader: { _, completion in completion([:]) })
                model.setConsumerActive(true)
                model.reload()
                XCTAssertEqual(model.points.count, records.count)
                model.select(950)
                model.playbackRate = rate
                model.togglePlayback()
                defer { model.pause() }
                for frame in 0..<120 {
                    model.advancePlayback(by: 1.0 / 60)
                    let pose = try XCTUnwrap(model.renderPose)
                    surface.replayPosition = pose.position
                    surface.selected = pose.coordinate.coordinate
                    coordinator.update(surface, animated: false)
                    let lines = map.overlays.compactMap { $0 as? MKPolyline }
                    XCTAssertTrue(lines.allSatisfy { line in
                        map.renderer(for: line).map { type(of: $0) == MKPolylineRenderer.self } ?? false
                    })
                    // The active section is synchronous; only complete sections belong to MapKit.
                    let activeStart = Int(pose.position) / 1_024 * 1_024
                    XCTAssertEqual(NativeMapSurface.replayAuditValues(on: map)["nativeSectionStart"], Double(activeStart))
                    let endpoint = MKMapPoint(try XCTUnwrap(NativeMapSurface.displayedTrailCoordinate(on: map)))
                    let expected = MKMapPoint(pose.coordinate.coordinate)
                    XCTAssertEqual(endpoint.x, expected.x, accuracy: 0.001)
                    XCTAssertEqual(endpoint.y, expected.y, accuracy: 0.001)
                    let marker = try XCTUnwrap(map.annotations.compactMap { map.view(for: $0) }.first)
                    let tail = try XCTUnwrap(marker.superview?.layer.sublayers?.compactMap { $0 as? ReplayTrailLayer }.first(where: { !$0.showsFuture }))
                    let path = try XCTUnwrap(tail.path)
                    let projected = map.convert(pose.coordinate.coordinate, toPointTo: marker.superview)
                    XCTAssertEqual(path.currentPoint.x + tail.frame.minX, projected.x, accuracy: 0.01)
                    XCTAssertEqual(path.currentPoint.y + tail.frame.minY, projected.y, accuracy: 0.01)
                    XCTAssertEqual(tail.animationKeys() ?? [], [])
                    var vertices = 0
                    path.applyWithBlock { _ in vertices += 1 }
                    XCTAssertLessThanOrEqual(vertices, records.count + 6, "Includes sections awaiting MapKit's render confirmation")
                    self.assertCentered(pose.coordinate.coordinate, on: map, tolerance: 2)
                    if frame == 30 || frame == 60 {
                        let result = try XCTUnwrap(NativeMapSurface.zoom(inward: frame == 30, on: map))
                        surface.replayFollowDistance = result.camera.distance
                        surface.position = .camera(result.camera)
                        coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 1)
                    }
                }
            }
            let marker = try XCTUnwrap(map.annotations.compactMap { map.view(for: $0) }.first)
            let halo = try XCTUnwrap(marker.superview?.layer.sublayers?.compactMap { $0 as? ReplayAccuracyLayer }.first)
            let bounds = try XCTUnwrap(halo.path?.boundingBoxOfPath)
            let center = map.convert(surface.selected!, toPointTo: marker.superview)
            XCTAssertEqual(bounds.midX, center.x, accuracy: 1)
            XCTAssertEqual(bounds.midY, center.y, accuracy: 1)
            surface.replayAccuracy = nil
            coordinator.update(surface, animated: false)
            XCTAssertNil(halo.superlayer)
            let tail = try XCTUnwrap(marker.superview?.layer.sublayers?.compactMap { $0 as? ReplayTrailLayer }.first(where: { !$0.showsFuture }))
            surface.scenePhase = .background
            coordinator.update(surface, animated: false)
            XCTAssertNil(tail.superlayer)
            XCTAssertNil(tail.path)
        }
    }

    func testCompassTurnsTheMapNorthAndKeepsTheZoom() async throws {
        XCTAssertFalse(NativeMapSurface.isRotated(heading: 0.5))
        XCTAssertFalse(NativeMapSurface.isRotated(heading: 359.5))
        XCTAssertTrue(NativeMapSurface.isRotated(heading: 90))
        XCTAssertTrue(NativeMapSurface.isRotated(heading: -30))
        try await withMap { surface, coordinator, map in
            map.setCamera(MKMapCamera(lookingAtCenter: surface.selected!, fromDistance: 3_000, pitch: 0, heading: 90), animated: false)
            let distance = map.camera.centerCoordinateDistance
            let result = try XCTUnwrap(NativeMapSurface.faceNorth(on: map))
            XCTAssertEqual(result.camera.heading, 0)
            XCTAssertEqual(result.camera.distance, distance, accuracy: 1)
            XCTAssertTrue(result.replayFollowing)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 1)
            XCTAssertEqual(remainder(map.camera.heading, 360), 0, accuracy: 0.5)
            XCTAssertEqual(map.camera.centerCoordinateDistance, distance, accuracy: distance * 0.01)
        }
    }

    func testCompassTakesItsTapInsteadOfTheMap() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let map = MKMapView()
        var taps = 0
        let host = FullScreenMapHost(rootView: AnyView(ZStack(alignment: .topTrailing) {
            MapViewHolder(map: map).ignoresSafeArea()
            MapCompassControl(readMap: { map }, action: { taps += 1 })
                .frame(width: MapChrome.width, height: MapChrome.width)
                .padding(.top, 200)
                .padding(.trailing, MapChrome.edge)
        }))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        @MainActor func findCompass(in view: UIView) -> UIControl? {
            if view.accessibilityIdentifier == "wherewolf.map.compass" { return view as? UIControl }
            return view.subviews.lazy.compactMap { findCompass(in: $0) }.first
        }
        let compass = try XCTUnwrap(findCompass(in: host.view))
        let center = compass.convert(CGPoint(x: compass.bounds.midX, y: compass.bounds.midY), to: host.view)
        let hit = try XCTUnwrap(host.view.hitTest(center, with: nil))
        XCTAssertTrue(hit.isDescendant(of: compass), "\(hit)")
        compass.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, 1)
        let elsewhere = try XCTUnwrap(host.view.hitTest(CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY), with: nil))
        XCTAssertTrue(elsewhere.isDescendant(of: map), "\(elsewhere)")
    }

    func testPhotoCardTakesTouchesOnlyInsideItsShape() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let map = MKMapView()
        var opened = 0, closed = 0
        let photo = DawarichInsights.Photo(id: "card", source: "immich", localDateTime: "2025-07-04T12:00:00",
            capturedAt: "2025-07-04T12:00:00Z", city: "Example Garden", country: nil, type: "image", orientation: .landscape)
        // A library without a source never loads, so the card keeps the shape its orientation promises.
        let pin = try XCTUnwrap(HistoryPinnedPhoto(photos: [photo], index: 0, library: InsightsPhotoLibrary()))
        let host = FullScreenMapHost(rootView: AnyView(ZStack(alignment: .topLeading) {
            MapViewHolder(map: map).ignoresSafeArea()
            MapPhotoCard(pin: pin, onOpen: { _ in opened += 1 }, onClose: { closed += 1 })
                .frame(width: MapChrome.photoCardSide, height: MapChrome.photoCardSide)
                .padding(.top, 200)
                .padding(.leading, MapChrome.edge)
        }))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        @MainActor func findCard(in view: UIView) -> MapPhotoCardView? {
            if let card = view as? MapPhotoCardView { return card }
            return view.subviews.lazy.compactMap { findCard(in: $0) }.first
        }
        var found: MapPhotoCardView?
        for _ in 0..<100 where found == nil {
            host.view.layoutIfNeeded()
            found = findCard(in: host.view)
            if found == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let view = try XCTUnwrap(found)
        view.layoutIfNeeded()
        let size = MapChrome.photoCardSize(aspect: 4.0 / 3)
        XCTAssertEqual(view.card.frame, CGRect(origin: .zero, size: size))
        XCTAssertLessThan(size.height, view.bounds.height)
        XCTAssertEqual(view.accessibilityIdentifier, MapPhotoCardView.identifier)
        XCTAssertEqual(view.card.accessibilityLabel, photo.accessibilityLabel)
        func hit(_ point: CGPoint) throws -> UIView {
            try XCTUnwrap(host.view.hitTest(view.convert(point, to: host.view), with: nil))
        }
        XCTAssertTrue(try hit(CGPoint(x: 20, y: size.height - 12)) === view.card)
        view.card.sendActions(for: .touchUpInside)
        XCTAssertEqual(opened, 1)
        XCTAssertTrue(try hit(CGPoint(x: size.width - 12, y: 14)) === view.closeButton)
        XCTAssertGreaterThanOrEqual(min(view.closeButton.frame.width, view.closeButton.frame.height), 44)
        view.closeButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(closed, 1)
        XCTAssertTrue(try hit(CGPoint(x: 20, y: size.height + 10)).isDescendant(of: map),
                      "The box below a landscape card belongs to the map")
        XCTAssertTrue(try hit(CGPoint(x: 1, y: 1)).isDescendant(of: map), "So does the rounded corner")
        XCTAssertTrue(try XCTUnwrap(host.view.hitTest(CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY), with: nil))
            .isDescendant(of: map))
    }

    func testShowMyLocationFliesThereInsteadOfJumping() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayRoute = nil
            surface.replayActive = false
            surface.selected = nil
            coordinator.update(surface, animated: false)
            let live = CLLocationCoordinate2D(latitude: 45.5152, longitude: -122.6784)
            coordinator.receiveLiveLocation(CLLocation(latitude: live.latitude, longitude: live.longitude), on: map)
            map.setCamera(MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: 40, longitude: -100),
                                      fromDistance: 2_000, pitch: 0, heading: 0), animated: false)
            surface.position = .userLocation(fallback: .automatic)
            surface.recenterAction += 1
            coordinator.update(surface, animated: false)
            let start = CACurrentMediaTime()
            XCTAssertEqual(map.camera.centerCoordinate.longitude, -100, accuracy: 0.01)
            coordinator.advanceCameraTransition(at: start + 0.9)
            XCTAssertGreaterThan(map.camera.centerCoordinateDistance, 50_000)
            let middle = map.camera.centerCoordinate.longitude
            XCTAssertTrue(middle < -100.5 && middle > -122, "\(middle)")
            coordinator.advanceCameraTransition(at: start + 5)
            XCTAssertEqual(map.camera.centerCoordinateDistance, 2_000, accuracy: 20)
            self.assertCentered(live, on: map, tolerance: 2)
        }
    }

    func testADragStopsFollowingAtOnceAndCommitsWhenTheFingerLifts() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayRoute = nil
            surface.replayActive = false
            surface.selected = nil
            surface.position = .userLocation(fallback: .automatic)
            var interactions = 0
            var committed: MapCamera?
            surface.onInteraction = { interactions += 1 }
            surface.onCameraChange = { camera, byUser in if byUser { committed = camera } }
            coordinator.update(surface, animated: false)
            let live = CLLocationCoordinate2D(latitude: 45.5152, longitude: -122.6784)
            coordinator.receiveLiveLocation(CLLocation(latitude: live.latitude, longitude: live.longitude), on: map)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)

            let pan = HeldPan()
            map.addGestureRecognizer(pan)
            defer { map.removeGestureRecognizer(pan) }
            pan.held = .began
            coordinator.gestureChanged(pan)
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(interactions, 1)

            // MapKit reports this region while the finger is down, and nothing once it lifts.
            let moved = map.camera.copy() as! MKMapCamera
            moved.centerCoordinate.latitude += 0.01
            map.setCamera(moved, animated: false)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertNil(committed)
            pan.held = .ended
            coordinator.gestureChanged(pan)
            try await Task.sleep(for: .milliseconds(300))
            let camera = try XCTUnwrap(committed)
            XCTAssertEqual(camera.centerCoordinate.latitude, moved.centerCoordinate.latitude, accuracy: 1e-6)
            XCTAssertFalse(coordinator.parent.position.followsUserLocation)
        }
    }

    func testHeadingModeTurnsTheMapAroundTheDotAndReturnsNorth() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.trackingEnabled = true
            surface.replayRoute = nil
            surface.replayActive = false
            surface.selected = nil
            surface.position = .userLocation(fallback: .automatic)
            coordinator.update(surface, animated: false)
            let live = CLLocationCoordinate2D(latitude: 45.5152, longitude: -122.6784)
            coordinator.receiveLiveLocation(CLLocation(latitude: live.latitude, longitude: live.longitude), on: map)
            coordinator.advanceCameraTransition(at: CACurrentMediaTime() + 5)
            self.assertCentered(live, on: map, tolerance: 2)

            surface.position = .userLocation(followsHeading: true, fallback: .automatic)
            coordinator.update(surface, animated: false)
            let start = CACurrentMediaTime()
            coordinator.receiveDeviceHeading(90, at: start)
            for frame in 1...120 {
                coordinator.advanceMapHeading(at: start + Double(frame) / 60)
                self.assertCentered(live, on: map, tolerance: 2)
                if frame == 6 {
                    XCTAssertTrue(map.camera.heading > 5 && map.camera.heading < 85, "\(map.camera.heading)")
                }
            }
            XCTAssertEqual(map.camera.heading, 90, accuracy: 0.5)
            XCTAssertEqual(map.camera.centerCoordinateDistance, 2_000, accuracy: 20)

            surface.position = .userLocation(fallback: .automatic)
            coordinator.update(surface, animated: false)
            let turn = CACurrentMediaTime()
            coordinator.advanceCameraTransition(at: turn + MapZoom.duration / 2)
            XCTAssertTrue(map.camera.heading > 5 && map.camera.heading < 85, "\(map.camera.heading)")
            self.assertCentered(live, on: map, tolerance: 2)
            coordinator.advanceCameraTransition(at: turn + 1)
            XCTAssertEqual(remainder(map.camera.heading, 360), 0, accuracy: 0.5)
            self.assertCentered(live, on: map, tolerance: 2)
            coordinator.receiveDeviceHeading(180)
            XCTAssertEqual(remainder(map.camera.heading, 360), 0, accuracy: 0.5)
        }
    }

    func testBeamCompassLifecycleIsIndependentOfCameraFollowing() async throws {
        let source = StubDeviceHeadingSource()
        let heading = LiveHeadingController(available: { true }, makeSource: { source })
        try await withMap(liveHeading: heading) { surface, coordinator, map in
            var live = surface
            live.replayRoute = nil
            live.replayActive = false
            live.selected = nil
            live.trackingEnabled = true
            coordinator.update(live, animated: false)
            XCTAssertEqual(source.starts, 1)
            let camera = map.camera.copy() as! MKMapCamera
            source.onHeading?(DeviceHeadingReading(trueHeading: 90, magneticHeading: 80, accuracy: 5))
            XCTAssertEqual(map.camera.heading, camera.heading, accuracy: 0.001)
            XCTAssertEqual(map.userTrackingMode, .none)

            live.position = .userLocation(followsHeading: true, fallback: .automatic)
            coordinator.update(live, animated: false)
            XCTAssertEqual(source.starts, 1)
            live.position = .userLocation(fallback: .automatic)
            coordinator.update(live, animated: false)
            XCTAssertEqual(source.stops, 0)

            for gate in 0..<6 {
                var hidden = live
                switch gate {
                case 0: hidden.trackingEnabled = false
                case 1: hidden.scenePhase = .inactive
                case 2: hidden.scenePhase = .background
                case 3: hidden.pageActive = false
                case 4: hidden.replayActive = true
                default: hidden.replayRoute = surface.replayRoute
                }
                let callback = source.onHeading
                let stops = source.stops
                coordinator.update(hidden, animated: false)
                XCTAssertEqual(source.stops, stops + 1, "gate \(gate)")
                XCTAssertNil(heading.reading)
                callback?(DeviceHeadingReading(trueHeading: 180, magneticHeading: 170, accuracy: 5))
                XCTAssertNil(heading.reading)
                coordinator.update(live, animated: false)
                XCTAssertNotNil(source.onHeading)
            }
        }
    }

    func testBeamProjectsCameraChangesImmediatelyAndReduceMotionJumps() async throws {
        let source = StubDeviceHeadingSource()
        let heading = LiveHeadingController(available: { true }, makeSource: { source }, reduceMotion: { true })
        try await withMap(liveHeading: heading) { surface, coordinator, map in
            var live = surface
            live.replayRoute = nil
            live.replayActive = false
            live.selected = nil
            live.trackingEnabled = true
            coordinator.update(live, animated: false)
            let coordinate = CLLocationCoordinate2D(latitude: 45, longitude: -122)
            let marker = MKUserLocationView(annotation: nil, reuseIdentifier: nil)
            marker.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
            marker.center = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
            map.addSubview(marker)
            defer { marker.removeFromSuperview(); heading.onNeedsDisplay = nil }
            heading.onNeedsDisplay = { [weak heading, weak map, weak marker] in
                guard let map, let marker else { return }
                heading?.render(coordinate: coordinate, on: map, marker: marker)
            }
            for degrees in [359.0, 1, 90, 270] {
                source.onHeading?(DeviceHeadingReading(trueHeading: degrees, magneticHeading: 0, accuracy: 5))
                let beam = try XCTUnwrap(marker.layer.sublayers?.compactMap { $0 as? LiveHeadingBeamLayer }.first)
                let expected = MapHeadingProjection.angle(heading: degrees * .pi / 180, coordinate: coordinate, on: map)
                XCTAssertEqual(remainder(atan2(beam.transform.m12, beam.transform.m11) - expected, 2 * .pi),
                               0, accuracy: 0.000001)
            }
            for cameraHeading in [0.0, 37, 90, 270] {
                map.setCamera(MKMapCamera(lookingAtCenter: coordinate, fromDistance: 2_000,
                                         pitch: 35, heading: cameraHeading), animated: false)
                heading.render(coordinate: coordinate, on: map, marker: marker)
                let beam = try XCTUnwrap(marker.layer.sublayers?.compactMap { $0 as? LiveHeadingBeamLayer }.first)
                let expected = MapHeadingProjection.angle(heading: 270 * .pi / 180, coordinate: coordinate, on: map)
                XCTAssertEqual(remainder(atan2(beam.transform.m12, beam.transform.m11) - expected, 2 * .pi),
                               0, accuracy: 0.000001)
                XCTAssertEqual(beam.animationKeys() ?? [], [])
            }
            source.onHeading?(nil)
            XCTAssertFalse(marker.layer.sublayers?.contains { $0 is LiveHeadingBeamLayer } ?? false)
        }
    }

    func testInactiveSceneKeepsMapMarkersUntilBackground() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayPosition = 1.5
            let coordinates = surface.replayRoute!.coordinates
            surface.selected = ReplayCoordinate(coordinates[1]).interpolated(to: ReplayCoordinate(coordinates[2]), fraction: 0.5).coordinate
            coordinator.update(surface, animated: false)
            let marker = try XCTUnwrap(map.annotations.compactMap { map.view(for: $0) }.first)
            let tail = try XCTUnwrap(marker.superview?.layer.sublayers?.compactMap { $0 as? ReplayTrailLayer }.first(where: { !$0.showsFuture }))
            surface.scenePhase = .inactive
            coordinator.update(surface, animated: false)
            XCTAssertNotNil(tail.superlayer)
            XCTAssertNotNil(tail.path)

            surface.replayRoute = nil
            surface.replayActive = false
            surface.selected = nil
            surface.scenePhase = .active
            coordinator.update(surface, animated: false)
            XCTAssertTrue(map.showsUserLocation)
            surface.scenePhase = .inactive
            coordinator.update(surface, animated: false)
            XCTAssertTrue(map.showsUserLocation)
            surface.scenePhase = .background
            coordinator.update(surface, animated: false)
            XCTAssertFalse(map.showsUserLocation)
            surface.scenePhase = .inactive
            coordinator.update(surface, animated: false)
            XCTAssertTrue(map.showsUserLocation)
        }
    }

    func testReplayProgressDoesNotInheritUIKitCameraAnimations() async throws {
        try await withMap { surface, coordinator, map in
            var surface = surface
            surface.replayPosition = 1.5
            let coordinates = surface.replayRoute!.coordinates
            surface.selected = ReplayCoordinate(coordinates[1]).interpolated(to: ReplayCoordinate(coordinates[2]), fraction: 0.5).coordinate
            UIView.animate(withDuration: 1) { coordinator.update(surface, animated: false) }
            let marker = try XCTUnwrap(map.annotations.compactMap { map.view(for: $0) }.first)
            let tail = try XCTUnwrap(marker.superview?.layer.sublayers?.compactMap { $0 as? ReplayTrailLayer }.first(where: { !$0.showsFuture }))
            XCTAssertEqual(tail.animationKeys() ?? [], [])
            let projected = map.convert(surface.selected!, toPointTo: marker.superview)
            XCTAssertEqual(tail.path!.currentPoint.x + tail.frame.minX, projected.x, accuracy: 0.01)
            XCTAssertEqual(tail.path!.currentPoint.y + tail.frame.minY, projected.y, accuracy: 0.01)
        }
    }

    private var overviewTrails: [[CLLocationCoordinate2D]] {
        let center = CLLocationCoordinate2D(latitude: 45, longitude: -122)
        return [
            (-4...4).map { CLLocationCoordinate2D(latitude: 45, longitude: -122 + Double($0) * 0.04) },
            (-4...4).map { CLLocationCoordinate2D(latitude: 45 + Double($0) * 0.04, longitude: -122) },
            [CLLocationCoordinate2D(latitude: 44.9, longitude: -122.1),
             CLLocationCoordinate2D(latitude: 45.07, longitude: -122.03),
             CLLocationCoordinate2D(latitude: 45.02, longitude: -121.85),
             CLLocationCoordinate2D(latitude: 44.92, longitude: -121.95)],
            [center],
            [center, CLLocationCoordinate2D(latitude: 45.00001, longitude: -121.99999)]
        ]
    }

    private func records(_ coordinates: [CLLocationCoordinate2D]) -> [RecordedLocation] {
        coordinates.enumerated().map {
            RecordedLocation(id: Int64($0.offset), timestamp: Date(timeIntervalSince1970: Double($0.offset)),
                             latitude: $0.element.latitude, longitude: $0.element.longitude)
        }
    }

    private func assertTrail(_ coordinates: [CLLocationCoordinate2D], inside clear: CGRect, on map: MKMapView,
                             file: StaticString = #filePath, line: UInt = #line) {
        for coordinate in coordinates {
            let point = map.convert(coordinate, toPointTo: map)
            XCTAssertTrue(clear.contains(point), "Route point \(point) is outside \(clear), camera \(map.camera)",
                          file: file, line: line)
        }
    }

    private func overviewReference(on map: MKMapView) -> MKMapView {
        let reference = MKMapView(frame: CGRect(origin: .zero, size: map.bounds.size))
        reference.insetsLayoutMarginsFromSafeArea = false
        reference.layoutMargins = .zero
        reference.mapType = map.mapType
        reference.layoutIfNeeded()
        return reference
    }

    private func assertOverviewCamera(on map: MKMapView, requested: MapCamera, reference: MKMapView,
                                      file: StaticString = #filePath, line: UInt = #line) {
        var expected = MapCamera(map.camera)
        expected.heading = requested.heading
        expected.pitch = requested.pitch
        // Ask MapKit independently at the final center and distance; its pitch limit varies with zoom.
        reference.setCamera(MKMapCamera(expected), animated: false)
        XCTAssertEqual(remainder(map.camera.heading - requested.heading, 360), 0, accuracy: 0.01,
                       file: file, line: line)
        XCTAssertEqual(map.camera.pitch, reference.camera.pitch, accuracy: 0.01, file: file, line: line)
    }

    private func assertCentered(_ coordinate: CLLocationCoordinate2D, on map: MKMapView,
                                tolerance: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        let actual = map.convert(coordinate, toPointTo: map)
        let expected = NativeMapSurface.visibleCenter(on: map)
        XCTAssertEqual(actual.x, expected.x, accuracy: tolerance, file: file, line: line)
        XCTAssertEqual(actual.y, expected.y, accuracy: tolerance, file: file, line: line)
    }

    private func withMap(liveHeading: LiveHeadingController? = nil,
                         _ work: (NativeMapSurface, NativeMapSurface.Coordinator, MKMapView) async throws -> Void) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let coordinates = [
            CLLocationCoordinate2D(latitude: 45, longitude: -122),
            CLLocationCoordinate2D(latitude: 45.001, longitude: -121.999),
            CLLocationCoordinate2D(latitude: 45.002, longitude: -121.997)
        ]
        let points = coordinates.enumerated().map {
            RecordedLocation(id: Int64($0.offset), timestamp: Date(timeIntervalSince1970: Double($0.offset)),
                             latitude: $0.element.latitude, longitude: $0.element.longitude)
        }
        let surface = NativeMapSurface(
            position: .camera(MapCamera(centerCoordinate: coordinates[0], distance: 2_000)),
            mapType: .standard, coordinates: [], replayRoute: ReplayRouteGeometry(points: points),
            replayPosition: 0, replayActive: true, replayFollowing: true, replayFollowDistance: 2_000,
            selected: coordinates[0], selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
            onCameraChange: { _, _ in }, onInteraction: {})
        let coordinator = NativeMapSurface.Coordinator(surface, liveHeading: liveHeading ?? LiveHeadingController())
        let map = surface.makeMap(coordinator: coordinator)
        map.frame = host.view.bounds
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(map)
        NativeMapSurface.setDrawerTop(map.bounds.height - 240, on: map)
        map.setNeedsLayout()
        map.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        defer {
            coordinator.stopCameraTransition()
            coordinator.stopRouteSettle()
            coordinator.stopReplayArrivals()
            coordinator.stopReplayHeading()
            coordinator.stopReplayCoverageExpiry()
            coordinator.stopLiveMotion()
            coordinator.stopHeadingMode()
            map.delegate = nil
            window.isHidden = true
            previous?.makeKey()
        }
        try await work(surface, coordinator, map)
    }
}

@MainActor
final class MapReleaseTests: XCTestCase {
    func testReleasedMapIsFreedAndReturnsWithItsCamera() async throws {
        let center = CLLocationCoordinate2D(latitude: 45.5, longitude: -122.6)
        try await check(position: .camera(MapCamera(centerCoordinate: center, distance: 3_000)), center: center)
    }

    // Following has no saved camera of its own; a new map would otherwise start at the launch zoom.
    func testReleasedMapKeepsZoomAndRotationWhileFollowing() async throws {
        try await check(position: .userLocation(fallback: .automatic),
                        center: CLLocationCoordinate2D(latitude: 45.5, longitude: -122.6))
    }

    // MapKit keeps the tiles of every place it has shown, so a memory warning swaps the map while the app is open.
    func testMemoryWarningReplacesTheMapAndKeepsItsCamera() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        try await settle { scene.activationState == .foregroundActive }
        let previous = scene.windows.first(where: \.isKeyWindow)
        let center = CLLocationCoordinate2D(latitude: 45.5, longitude: -122.6)
        let host = FullScreenMapHost(rootView: AnyView(NativeMapSurface(
            position: .camera(MapCamera(centerCoordinate: center, distance: 3_000)), mapType: .standard, coordinates: [],
            replayPosition: 0, selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
            onCameraChange: { _, _ in }, onInteraction: {}, previewOffline: true)))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        host.view.layoutIfNeeded()
        try await settle { host.currentMap() != nil }
        weak var old = host.currentMap()
        let distance = try XCTUnwrap(old?.camera.centerCoordinateDistance)
        XCTAssertEqual(host.freshMemory, 0, "Scrolling right after launch must not count as what the app normally uses")

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
        XCTAssertEqual(host.view.subviews.count, 2, "A picture of the old map covers the new one while it draws")
        try await settle { old == nil }
        XCTAssertNil(old)
        do {
            let map = try XCTUnwrap(host.currentMap())
            XCTAssertEqual(map.camera.centerCoordinateDistance, distance, accuracy: distance * 0.01)
            XCTAssertEqual(map.camera.centerCoordinate.latitude, center.latitude, accuracy: 0.0005)
        }

        _ = host.view.hitTest(CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY), with: nil)
        try await settle { host.view.subviews.count == 1 }
        XCTAssertEqual(host.view.subviews.count, 1, "A touch shows the map at once")
        XCTAssertGreaterThan(host.freshMemory, 0)

        for swap in 1...5 {
            weak var last = host.currentMap()
            host.refreshMap()
            try await settle { last == nil }
            XCTAssertNil(last, "Swap \(swap) kept the old map")
            _ = host.view.hitTest(CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY), with: nil)
            try await settle { host.view.subviews.count == 1 }
        }
    }

    // New points can leave a day's map at an older zoom until the next move; a swap must not be that move.
    func testReplacedMapKeepsTheFramingOnScreenInsteadOfFittingAgain() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        try await settle { scene.activationState == .foregroundActive }
        let previous = scene.windows.first(where: \.isKeyWindow)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = (0..<200).map {
            RecordedLocation(id: Int64($0), timestamp: start.addingTimeInterval(Double($0 * 600)),
                             latitude: 45 + Double($0) / 200, longitude: -122)
        }
        let host = FullScreenMapHost(rootView: AnyView(NativeMapSurface(
            position: .camera(MapCamera(centerCoordinate: points[100].coordinate, distance: 2_000)), mapType: .standard,
            coordinates: [], replayRoute: ReplayRouteGeometry(points: points), replayPosition: 100, replayActive: true,
            replayFollowing: true, replayFollowDistance: 2_000, rulerZoom: ReplayRulerHold(pointsPerBar: 5, visibleBars: 20),
            selected: points[100].coordinate, selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
            onCameraChange: { _, _ in }, onInteraction: {}, previewOffline: true)))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        host.view.layoutIfNeeded()
        try await settle { host.currentMap().map { $0.camera.centerCoordinateDistance > 10_000 && NativeMapSurface.stillness(of: $0) != nil } == true }
        weak var old = host.currentMap()
        let shown: CLLocationDistance = 400_000
        do {
            let camera = try XCTUnwrap(old?.camera.copy() as? MKMapCamera)
            camera.centerCoordinateDistance = shown
            old?.setCamera(camera, animated: false)
        }

        host.refreshMap()
        for _ in 0..<15 {
            let map = try XCTUnwrap(host.currentMap())
            XCTAssertFalse(map === old)
            XCTAssertEqual(map.camera.centerCoordinateDistance, shown, accuracy: shown * 0.02)
            XCTAssertEqual(map.camera.centerCoordinate.latitude, points[100].coordinate.latitude, accuracy: 0.02)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func testOnlyAMapThatHasGrownIsReplaced() {
        XCTAssertTrue(FullScreenMapHost.needsFreshMap(used: 900, fresh: 0), "The first map after launch")
        XCTAssertFalse(FullScreenMapHost.needsFreshMap(used: 499, fresh: 250))
        XCTAssertTrue(FullScreenMapHost.needsFreshMap(used: 500, fresh: 250))
        XCTAssertFalse(FullScreenMapHost.needsFreshMap(used: 650, fresh: 480), "The rest of the app holds the memory")
        XCTAssertTrue(FullScreenMapHost.needsFreshMap(used: 680, fresh: 480))
    }

    private func check(position: MapCameraPosition, center: CLLocationCoordinate2D) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        // Run first after launch, the scene's own activation would bring the released map back halfway through.
        try await settle { scene.activationState == .foregroundActive }
        XCTAssertEqual(scene.activationState, .foregroundActive)
        let previous = scene.windows.first(where: \.isKeyWindow)
        func root(_ type: MKMapType) -> AnyView {
            AnyView(NativeMapSurface(position: position, mapType: type, coordinates: [], replayPosition: 0,
                                     selectedTitle: "Recorded point", scenePhase: .active, pageActive: true,
                                     onCameraChange: { _, _ in }, onInteraction: {}, previewOffline: true))
        }
        let host = FullScreenMapHost(rootView: root(.standard))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        host.view.layoutIfNeeded()
        try await settle { host.currentMap() != nil }
        weak var released: MKMapView?
        let distance = 5_200.0, heading = position.followsUserLocation ? 40.0 : 0
        do {
            let map = try XCTUnwrap(host.currentMap())
            released = map
            if position.followsUserLocation {
                map.setCamera(MKMapCamera(lookingAtCenter: center, fromDistance: distance, pitch: 0, heading: heading),
                              animated: false)
            }
        }
        let shown = try XCTUnwrap(released?.camera.centerCoordinateDistance)
        let shownCenter = try XCTUnwrap(released?.camera.centerCoordinate)

        host.releaseMap()
        host.releaseMap()
        try await settle { released == nil }
        XCTAssertNil(released)
        host.rootView = root(.mutedStandard)
        XCTAssertNil(host.currentMap(), "An update in the background must not build a map")

        NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: scene)
        XCTAssertNil(host.currentMap(), "MapKit never draws a map built before the app enters the foreground")
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await settle { host.currentMap() != nil }
        let map = try XCTUnwrap(host.currentMap())
        XCTAssertEqual(map.mapType, .mutedStandard)
        XCTAssertEqual(map.camera.centerCoordinateDistance, shown, accuracy: shown * 0.01)
        XCTAssertEqual(map.camera.centerCoordinate.latitude, shownCenter.latitude, accuracy: 0.0005)
        XCTAssertEqual(map.camera.centerCoordinate.longitude, shownCenter.longitude, accuracy: 0.0005)
        XCTAssertEqual(map.camera.heading, heading, accuracy: 0.5)
        XCTAssertNil(NativeMapSurface.resume)
    }

    private func settle(_ ready: () -> Bool) async throws {
        for _ in 0..<60 where !ready() { try await Task.sleep(for: .milliseconds(50)) }
    }
}

private final class FixedUserLocation: MKUserLocation {
    private let fix: CLLocation
    override var location: CLLocation? { fix }

    init(coordinate: CLLocationCoordinate2D) {
        fix = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        super.init()
    }
}

private struct MapViewHolder: UIViewRepresentable {
    let map: MKMapView
    func makeUIView(context: Context) -> MKMapView { map }
    func updateUIView(_ map: MKMapView, context: Context) {}
}

private final class HeldPan: UIPanGestureRecognizer {
    var held: UIGestureRecognizer.State = .possible
    override var state: UIGestureRecognizer.State {
        get { held }
        set { held = newValue }
    }
}

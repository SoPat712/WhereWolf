import CoreLocation
import XCTest
@testable import WhereWolf

final class TripEndPromptTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_000_000)

    private func fix(_ meters: Double, at seconds: TimeInterval, accuracy: Double = 10) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: 45 + meters / 111_195, longitude: -122), altitude: 0,
                   horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: origin.addingTimeInterval(seconds))
    }

    private func stopTime(_ result: StopDetector.Result) -> TimeInterval? {
        guard case .stopped(let location) = result else { return nil }
        return location.timestamp.timeIntervalSince(origin)
    }

    func testStopNeedsFiveMinutesInPlaceWithStationaryMotion() {
        var detector = StopDetector()
        func update(_ meters: Double, at seconds: TimeInterval, stationary: Bool = true) -> StopDetector.Result {
            detector.update(location: fix(meters, at: seconds), now: origin.addingTimeInterval(seconds),
                            hasMotion: true, stationary: stationary, inVehicle: false)
        }
        XCTAssertEqual(update(0, at: 0, stationary: false), .none)
        XCTAssertEqual(update(40, at: 120, stationary: false), .none)
        XCTAssertEqual(update(60, at: 299), .none)
        XCTAssertEqual(stopTime(update(70, at: 300)), 0)
        XCTAssertEqual(update(70, at: 400), .none, "One prompt per stop")
        XCTAssertEqual(update(500, at: 500), .movedOn)
        XCTAssertNil(stopTime(update(510, at: 700)))
        XCTAssertEqual(stopTime(update(520, at: 800)), 500)
    }

    func testTrafficAndMissingStationaryReadingsAreNotStops() {
        var detector = StopDetector()
        _ = detector.update(location: fix(0, at: 0), now: origin, hasMotion: true, stationary: true, inVehicle: true)
        XCTAssertEqual(detector.update(location: fix(10, at: 600), now: origin.addingTimeInterval(600),
                                       hasMotion: true, stationary: true, inVehicle: true), .none)
        detector.reset()
        _ = detector.update(location: fix(0, at: 0), now: origin, hasMotion: true, stationary: false, inVehicle: false)
        XCTAssertEqual(detector.update(location: fix(10, at: 600), now: origin.addingTimeInterval(600),
                                       hasMotion: true, stationary: false, inVehicle: false), .none)
    }

    func testWithoutMotionTheStopWaitsTenMinutesAndIgnoresCoarseFixes() {
        var detector = StopDetector()
        _ = detector.update(location: fix(0, at: 0), now: origin, hasMotion: false, stationary: false, inVehicle: false)
        XCTAssertEqual(detector.update(location: fix(900, at: 300, accuracy: 500), now: origin.addingTimeInterval(300),
                                       hasMotion: false, stationary: false, inVehicle: false), .none)
        XCTAssertEqual(detector.update(location: fix(20, at: 599), now: origin.addingTimeInterval(599),
                                       hasMotion: false, stationary: false, inVehicle: false), .none)
        XCTAssertEqual(stopTime(detector.update(location: nil, now: origin.addingTimeInterval(600), hasMotion: false,
                                                stationary: false, inVehicle: false)), nil)
        XCTAssertEqual(stopTime(detector.update(location: fix(20, at: 600), now: origin.addingTimeInterval(600),
                                                hasMotion: false, stationary: false, inVehicle: false)), 0)
    }

    func testPromptCarriesTheTripAndStop() {
        let info = TripEndPrompt.userInfo(tripStart: origin, stoppedAt: fix(100, at: 900, accuracy: 12))
        XCTAssertEqual(info[GLEndTripPromptTripStartKey], origin.timeIntervalSince1970)
        XCTAssertEqual(info[GLEndTripPromptStoppedAtKey], origin.timeIntervalSince1970 + 900)
        XCTAssertEqual(info[GLEndTripPromptLatitudeKey] ?? 0, 45 + 100 / 111_195, accuracy: 0.0000001)
        XCTAssertEqual(info[GLEndTripPromptAccuracyKey], 12)
    }
}

final class WifiPlaceAlertTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_000_000)
    private let home = WifiPlace(name: "Home", latitude: 45, longitude: -122, networks: ["Invented Home"])
    private let work = WifiPlace(name: "Work", latitude: 45.05, longitude: -122, networks: ["Invented Work"])

    private func fix(_ meters: Double, at seconds: TimeInterval, accuracy: Double = 10) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: 45 + meters / 111_195, longitude: -122), altitude: 0,
                   horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: origin.addingTimeInterval(seconds))
    }

    func testArrivalNeedsTheNetworkAndComesOnce() {
        var presence = WifiPlacePresence(state: .away)
        XCTAssertEqual(presence.update(places: [home, work], location: fix(20, at: 0), network: nil), [])
        XCTAssertEqual(presence.update(places: [home, work], location: fix(20, at: 5), network: "Invented Café"), [])
        XCTAssertEqual(presence.update(places: [home, work], location: fix(2_000, at: 8), network: "Invented Home"), [])
        XCTAssertEqual(presence.update(places: [home, work], location: fix(20, at: 10), network: "Invented Home"),
                       [.arrived(home, origin.addingTimeInterval(10))])
        XCTAssertEqual(presence.update(places: [home, work], location: fix(20, at: 20), network: "Invented Home"), [])
    }

    func testFirstAnswerIsSilent() {
        var there = WifiPlacePresence()
        XCTAssertEqual(there.update(places: [home], location: fix(0, at: 0), network: nil), [])
        XCTAssertEqual(there.state, .unknown, "Beside the pin without a network name proves neither")
        XCTAssertEqual(there.update(places: [home], location: fix(0, at: 5), network: "Invented Home"), [])
        XCTAssertEqual(there.state, .at(home.id))
        var elsewhere = WifiPlacePresence()
        XCTAssertEqual(elsewhere.update(places: [home], location: fix(5_000, at: 0), network: nil), [])
        XCTAssertEqual(elsewhere.state, .away)
    }

    func testLeavingGoesByDistanceNotWifi() {
        var presence = WifiPlacePresence(state: .at(home.id))
        XCTAssertEqual(presence.update(places: [home], location: fix(50, at: 0), network: nil), [])
        XCTAssertEqual(presence.update(places: [home], location: fix(50, at: 60), network: "Invented Guest"), [])
        XCTAssertEqual(presence.update(places: [home], location: fix(900, at: 100), network: nil), [], "One stray fix")
        XCTAssertEqual(presence.update(places: [home], location: fix(50, at: 110), network: nil), [])
        XCTAssertEqual(presence.update(places: [home], location: fix(2_000, at: 150, accuracy: 3_000), network: nil), [])
        XCTAssertEqual(presence.update(places: [home], location: fix(900, at: 200), network: nil), [])
        XCTAssertEqual(presence.update(places: [home], location: fix(1_200, at: 215), network: nil), [])
        XCTAssertEqual(presence.update(places: [home], location: fix(1_500, at: 231), network: nil),
                       [.left(home, origin.addingTimeInterval(200))])
        XCTAssertEqual(presence.update(places: [home], location: fix(3_000, at: 300), network: nil), [])
    }

    func testGoingStraightToAnotherPlaceReportsBoth() {
        var presence = WifiPlacePresence(state: .at(home.id))
        let events = presence.update(places: [home, work], location: fix(5_560, at: 900), network: "Invented Work")
        XCTAssertEqual(events, [.left(home, origin.addingTimeInterval(900)), .arrived(work, origin.addingTimeInterval(900))])
        XCTAssertEqual(presence.state, .at(work.id))
    }

    func testPlacesSharingANetworkDoNotTradeAlerts() {
        var next = home
        next.id = UUID().uuidString
        next.latitude = 45 + 200 / 111_195
        var presence = WifiPlacePresence(state: .at(home.id))
        for (index, meters) in [20.0, 180, 60, 210].enumerated() {
            XCTAssertEqual(presence.update(places: [home, next], location: fix(meters, at: Double(index) * 60), network: "Invented Home"), [])
        }
    }

    func testDeletedPlaceStartsOverSilently() {
        var presence = WifiPlacePresence(state: .at(UUID().uuidString))
        XCTAssertEqual(presence.update(places: [home], location: fix(0, at: 0), network: "Invented Home"), [])
        XCTAssertEqual(presence.state, .at(home.id))
    }

    func testOnlyChosenAlertsBecomeNotifications() {
        var place = home
        XCTAssertNil(WifiPlaceAlerts.request(for: .arrived(place, origin)))
        XCTAssertNil(WifiPlaceAlerts.request(for: .left(place, origin)))
        place.alertsOnArrival = true
        XCTAssertEqual(WifiPlaceAlerts.request(for: .arrived(place, origin))?.content.title, "Arrived at Home")
        XCTAssertNil(WifiPlaceAlerts.request(for: .left(place, origin)))
        place.alertsOnArrival = false
        place.alertsOnLeaving = true
        XCTAssertNil(WifiPlaceAlerts.request(for: .arrived(place, origin)))
        XCTAssertEqual(WifiPlaceAlerts.request(for: .left(place, origin))?.content.title, "Left Home")
    }

    func testAlertChoicesSaveAndOlderPlacesStayUnchanged() throws {
        XCTAssertNil(home.dictionary["alertsOnArrival"])
        XCTAssertNil(home.dictionary["alertsOnLeaving"])
        for (arrival, leaving) in [(false, false), (true, false), (false, true), (true, true)] {
            var place = home
            place.alertsOnArrival = arrival
            place.alertsOnLeaving = leaving
            let restored = try XCTUnwrap(WifiPlace(place.dictionary))
            XCTAssertEqual(restored.alertsOnArrival, arrival)
            XCTAssertEqual(restored.alertsOnLeaving, leaving)
        }
    }
}

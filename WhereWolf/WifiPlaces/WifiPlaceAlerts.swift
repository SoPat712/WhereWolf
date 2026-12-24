import CoreLocation
import Foundation
import Network
import UserNotifications

// Decides when the phone arrives at a Wi-Fi Place or leaves it. Joining one of the place's networks near its pin is an
// arrival; only distance ends a stay, since phones drop Wi-Fi or change networks without going anywhere.
struct WifiPlacePresence: Equatable {
    // One stray fix must not end a stay, so a later fix has to agree.
    static let leaveConfirmation: TimeInterval = 30

    enum State: Equatable {
        case unknown, away, at(String)
    }

    enum Event: Equatable {
        case arrived(WifiPlace, Date)
        case left(WifiPlace, Date)
    }

    private(set) var state: State
    private var outsideSince: Date?

    init(state: State = .unknown) { self.state = state }

    // From an unknown state the first answer is adopted without an event: the phone may have been there for hours.
    mutating func update(places: [WifiPlace], location: CLLocation, network: String?) -> [Event] {
        guard CLLocationCoordinate2DIsValid(location.coordinate), location.horizontalAccuracy >= 0 else { return [] }
        let time = location.timestamp
        let match = places.filter { place in network.map(place.networks.contains) == true && Self.contains(place, location) }
            .min { Self.distance($0, location) < Self.distance($1, location) }

        guard case .at(let id) = state, let current = places.first(where: { $0.id == id }) else {
            let wasAway = state == .away
            outsideSince = nil
            if let match {
                state = .at(match.id)
                return wasAway ? [.arrived(match, time)] : []
            }
            if places.allSatisfy({ Self.isOutside($0, location) }) { state = .away }
            else if !wasAway { state = .unknown }
            return []
        }

        let onOwnNetwork = network.map(current.networks.contains) == true
        if let match, match.id != id, !(onOwnNetwork && Self.contains(current, location)) {
            let left = outsideSince ?? time
            state = .at(match.id)
            outsideSince = nil
            return [.left(current, left), .arrived(match, time)]
        }
        if Self.contains(current, location) { outsideSince = nil; return [] }
        guard Self.isOutside(current, location) else { return [] }
        guard let since = outsideSince else { outsideSince = time; return [] }
        guard time.timeIntervalSince(since) >= Self.leaveConfirmation else { return [] }
        state = .away
        outsideSince = nil
        return [.left(current, since)]
    }

    private static func distance(_ place: WifiPlace, _ location: CLLocation) -> CLLocationDistance {
        location.distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude))
    }

    private static func contains(_ place: WifiPlace, _ location: CLLocation) -> Bool {
        distance(place, location) <= GLWifiPlaceMatchDistance + min(location.horizontalAccuracy, 200)
    }

    // A fix good to a few kilometers can sit far from a place the phone never left.
    private static func isOutside(_ place: WifiPlace, _ location: CLLocation) -> Bool {
        distance(place, location) > GLWifiPlaceMatchDistance + location.horizontalAccuracy
    }
}

@objc(GLWifiPlaceAlerts) final class WifiPlaceAlerts: NSObject {
    @objc static let shared = WifiPlaceAlerts()

    static let stateKey = "WifiPlacePresence"
    private static let maximumFixAge: TimeInterval = 20
    // Wi-Fi often joins after the phone has stopped and its fixes have too.
    private static let maximumFixAgeOnJoin: TimeInterval = 300

    private lazy var presence = WifiPlacePresence(state: Self.storedState)
    private var monitor: NWPathMonitor?
    private var hadWifi = false

    // Called at launch, including launches for a location in the background.
    @objc func start() {
        guard monitor == nil else { return }
        for key in [GLWifiPlacesDefaultsName, GLTrackingStateDefaultsName, GLTripStartTimeDefaultsName] {
            UserDefaults.standard.addObserver(self, forKeyPath: key, options: [], context: nil)
        }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in self?.wifiChanged(connected: path.status == .satisfied) }
        monitor.start(queue: .main)
        self.monitor = monitor
    }

    // Edited places and time without recording leave the last answer in doubt, so the next fix starts over without an alert.
    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [self] in
            if keyPath == GLWifiPlacesDefaultsName || !recording { reset() }
        }
    }

    // GLManager passes the newest fix of every batch, whether or not any filter or the place lets it be saved.
    @objc func update(location: CLLocation?, network: String?) {
        update(location: location, network: network, maximumAge: Self.maximumFixAge)
    }

    private func update(location: CLLocation?, network: String?, maximumAge: TimeInterval) {
        guard recording, let location, abs(location.timestamp.timeIntervalSinceNow) <= maximumAge else { return }
        let places = (GLManager.shared().wifiPlaces ?? []).compactMap(WifiPlace.init)
        guard !places.isEmpty else { return }
        let before = presence.state
        let events = presence.update(places: places, location: location, network: network)
        if presence.state != before { store() }
        for request in events.compactMap(Self.request) {
            GLNotificationQueue().async { UNUserNotificationCenter.current().add(request) }
        }
    }

    private func wifiChanged(connected: Bool) {
        defer { hadWifi = connected }
        guard connected, !hadWifi, recording else { return }
        GLManager.refreshCurrentWifiNetwork { network in
            DispatchQueue.main.async { [self] in
                let manager: GLManager = GLManager.shared()
                update(location: manager.lastReceivedLocation, network: network?["SSID"] as? String,
                       maximumAge: Self.maximumFixAgeOnJoin)
            }
        }
    }

    private var recording: Bool {
        let manager: GLManager = GLManager.shared()
        return UserDefaults.standard.bool(forKey: GLTrackingStateDefaultsName) || manager.tripInProgress()
    }

    static func request(for event: WifiPlacePresence.Event) -> UNNotificationRequest? {
        let content = UNMutableNotificationContent()
        content.sound = .default
        switch event {
        case .arrived(let place, let time):
            guard place.alertsOnArrival else { return nil }
            content.title = "Arrived at \(place.name)"
            content.body = "You got there at \(time.formatted(date: .omitted, time: .shortened))."
            return UNNotificationRequest(identifier: "WifiPlaceArrived-\(place.id)", content: content, trigger: nil)
        case .left(let place, let time):
            guard place.alertsOnLeaving else { return nil }
            content.title = "Left \(place.name)"
            content.body = "You left at about \(time.formatted(date: .omitted, time: .shortened))."
            return UNNotificationRequest(identifier: "WifiPlaceLeft-\(place.id)", content: content, trigger: nil)
        }
    }

    private func reset() {
        presence = WifiPlacePresence()
        store()
    }

    // Kept across launches: iOS often relaunches the app for the very fix that shows a place was left.
    private func store() {
        switch presence.state {
        case .unknown: UserDefaults.standard.removeObject(forKey: Self.stateKey)
        case .away: UserDefaults.standard.set("", forKey: Self.stateKey)
        case .at(let id): UserDefaults.standard.set(id, forKey: Self.stateKey)
        }
    }

    private static var storedState: WifiPlacePresence.State {
        guard let id = UserDefaults.standard.string(forKey: stateKey) else { return .unknown }
        return id.isEmpty ? .away : .at(id)
    }
}

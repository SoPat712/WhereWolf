import ActivityKit
import MapKit
import UIKit

@MainActor
@objc final class TripLiveActivityController: NSObject {
    @objc static let shared = TripLiveActivityController()

    private struct Trip {
        var start: Date
        var mode: String
        var distance: Double
        var speed: Double
    }

    private var trip: Trip?
    @objc var tripStats: TripStatsAccumulator?
    private var endingTripStart: Date?
    private var currentActivity: Activity<TripActivityAttributes>?
    private var activityObserver: Task<Void, Never>?
    private(set) var endingActivities = false
    private var finalContent: ActivityContent<TripActivityAttributes.ContentState>?
    private var lastUpdate = Date.distantPast
    private var forceUpdate = false
    private var requestPending = false
    private var recoveryAttempted = false
    private var startAlertPending = false
    private var announcementHold = Date.distantPast
    private var heldUpdate: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?
    private var revision = 0
    private var updateTask: Task<Void, Never>?
    private lazy var mapController: TripActivityMapController = {
        let controller = TripActivityMapController()
        controller.onChange = { [weak self] in self?.refresh(force: true) }
        return controller
    }()
    private var newDataObserver: NSObjectProtocol?
    private var uploadObservers: [NSObjectProtocol] = []
    private var delayedUploadUpdate: Task<Void, Never>?
    private var lastFixAtlasPrepare = Date.distantPast

    override init() {
        super.init()
        // A cold launch has no fix yet when the scene activates, and fixes reach this controller only during trips,
        // so fixes while the app is open keep the saved maps around the current location.
        newDataObserver = NotificationCenter.default.addObserver(forName: Notification.Name(GLNewDataNotification),
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.trip == nil, UIApplication.shared.applicationState == .active,
                      Date().timeIntervalSince(self.lastFixAtlasPrepare) >= 60 else { return }
                self.lastFixAtlasPrepare = Date()
                self.prepareMapAtlas()
            }
        }
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.alertForForegroundStart() }
        }
        for name in [GLNewDataNotification, GLSendingStartedNotification, GLSendingFinishedNotification,
                     GLUserSendFeedbackChangedNotification] {
            uploadObservers.append(NotificationCenter.default.addObserver(forName: Notification.Name(name),
                object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.uploadChanged(immediate: name == GLUserSendFeedbackChangedNotification
                        && GLManager.shared().userSendFeedback != nil)
                }
            })
        }
    }

    private func uploadChanged(immediate: Bool) {
        guard trip != nil else { return }
        let delay = max(0, 15 - Date().timeIntervalSince(lastUpdate))
        if immediate || delay == 0 {
            delayedUploadUpdate?.cancel()
            delayedUploadUpdate = nil
            refresh(force: immediate)
        } else if delayedUploadUpdate == nil {
            delayedUploadUpdate = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self else { return }
                delayedUploadUpdate = nil
                uploadChanged(immediate: false)
            }
        }
    }

    func tripEndQuestionChanged() {
        guard trip != nil else { return }
        // Whoever is asked has the card in front of them, so there is no announcement left to protect.
        heldUpdate?.cancel()
        heldUpdate = nil
        announcementHold = .distantPast
        refresh(force: true)
    }

    // The intent has to outlast the update, or iOS may suspend the app before the card changes.
    func showTripEndQuestion() async {
        tripEndQuestionChanged()
        await updateTask?.value
    }

    // The Island never expands over its own app, so a trip started in WhereWolf announces itself on leaving.
    private func alertForForegroundStart() {
        guard startAlertPending else { return }
        startAlertPending = false
        guard let trip, let currentActivity, currentActivity.activityState == .active,
              TripLiveActivityRequestPolicy.announcesStart(tripStart: trip.start, now: Date()) else { return }
        let next = content(mode: trip.mode, distance: trip.distance, speed: trip.speed)
        lastUpdate = Date()
        announcementHold = Date().addingTimeInterval(TripLiveActivityRequestPolicy.announcementHold)
        Task { await Self.announce(currentActivity, content: next) }
    }

    private static func announce(_ activity: Activity<TripActivityAttributes>,
                                 content: ActivityContent<TripActivityAttributes.ContentState>) async {
        // A missing custom sound can fall back to the system sound. Omit the alert in that case.
        guard Bundle.main.url(forResource: TripLiveActivityRequestPolicy.silentSoundName, withExtension: nil) != nil else { return }
        await activity.update(content, alertConfiguration: AlertConfiguration(
            title: "Trip started", body: "WhereWolf is recording your trip.",
            sound: .named(TripLiveActivityRequestPolicy.silentSoundName)))
    }

    private enum IntentOperation { case start, end }
    private struct IntentRequest {
        let id: UUID
        let operation: IntentOperation
        var allowance: TripLiveActivityRequestPolicy.IntentAllowance?
        let completion: CheckedContinuation<Void, Never>
    }
    private var intentRequest: IntentRequest?
    private var intentTimeout: Task<Void, Never>?

    // Only LiveActivityIntent.perform() may lend background-start permission to the reconciler.
    func requestFromIntent(tripStart: Date?) async {
        guard let tripStart, trip?.start == tripStart, !Task.isCancelled else { return }
        await requestFromIntent(tripStart: tripStart, operation: .start)
    }

    func restoreTrackingFromIntent(tripStart: Date?) async {
        guard let tripStart, !Task.isCancelled,
              trip?.start == tripStart || (trip == nil && endingTripStart == tripStart) else { return }
        await requestFromIntent(tripStart: tripStart, operation: .end)
    }

    var trackingRestoreIntent: TripLiveActivityRequestPolicy.IntentAllowance? {
        guard intentRequest?.operation == .end, !GLManager.shared().tripInProgress() else { return nil }
        return intentRequest?.allowance
    }

    private func requestFromIntent(tripStart: Date, operation: IntentOperation) async {
        let id = UUID()
        let timeout = operation == .end ? TripLiveActivityRequestPolicy.intentEndTimeout : TripLiveActivityRequestPolicy.intentTimeout
        await withTaskCancellationHandler {
            await withCheckedContinuation { completion in
                guard !Task.isCancelled else { completion.resume(); return }
                if let previous = intentRequest { finishIntentRequest(id: previous.id) }
                intentRequest = IntentRequest(id: id, operation: operation,
                    allowance: .init(tripStart: tripStart, now: ProcessInfo.processInfo.systemUptime, timeout: timeout),
                    completion: completion)
                intentTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    self?.finishIntentRequest(id: id)
                }
                refresh(force: true)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishIntentRequest(id: id) }
        }
    }

    private func finishIntentRequest(id: UUID) {
        guard let request = intentRequest, request.id == id else { return }
        intentRequest = nil
        intentTimeout?.cancel()
        intentTimeout = nil
        request.completion.resume()
    }

    @objc(startTripAt:mode:distance:speed:)
    func startTrip(at start: Date, mode: String, distance: Double, speed: Double) {
        sync(tripStart: start, mode: mode, distance: distance, speed: speed)
    }

    @objc(updateWithMode:distance:speed:force:)
    func update(mode: String, distance: Double, speed: Double, force: Bool) {
        guard trip != nil else { return }
        trip?.mode = mode
        trip?.distance = distance
        trip?.speed = speed
        if let currentActivity, currentActivity.activityState == .active || currentActivity.activityState == .stale,
           mapController.needsInitialSnapshot { updateMap() }
        guard force || (currentActivity != nil && Date().timeIntervalSince(lastUpdate) >= 15) else { return }
        refresh(force: force)
    }

    @objc(endTripWithMode:distance:speed:)
    func endTrip(mode: String, distance: Double, speed: Double) {
        TripEndQuestion.shared.clear()
        heldUpdate?.cancel()
        heldUpdate = nil
        announcementHold = .distantPast
        delayedUploadUpdate?.cancel()
        delayedUploadUpdate = nil
        endingTripStart = trip?.start
        finalContent = content(mode: mode, distance: distance, speed: speed)
        mapController.reset()
        trip = nil
        tripStats = nil
        refresh(force: true)
    }

    @objc(syncWithTripStart:mode:distance:speed:)
    func sync(tripStart: Date?, mode: String, distance: Double, speed: Double) {
        if trip?.start != tripStart {
            mapController.reset()
            WhereWolfBackgroundRuntime.shared.restoredAfterAudio(.trip)
            startAlertPending = tripStart.map { TripLiveActivityRequestPolicy.announcesStart(tripStart: $0, now: Date()) } ?? false
        }
        if let previous = trip?.start, tripStart == nil { endingTripStart = previous }
        if tripStart != nil { endingTripStart = nil }
        trip = tripStart.map { Trip(start: $0, mode: mode, distance: distance, speed: speed) }
        prepareMapAtlas()
        finalContent = nil
        requestPending = trip != nil
        recoveryAttempted = false
        refresh(force: true)
    }

    private func refresh(force: Bool) {
        forceUpdate = forceUpdate || force
        revision += 1
        guard updateTask == nil else { return }
        updateTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let current = revision
                let intentID = intentRequest?.id
                await updateActivity()
                if current == revision {
                    if let intentID, intentRequest?.operation == .start || (trip == nil && !GLManager.shared().tripInProgress()) {
                        finishIntentRequest(id: intentID)
                    }
                    break
                }
            }
            updateTask = nil
        }
    }

    private func updateActivity() async {
        let runtime = WhereWolfBackgroundRuntime.shared
        defer { runtime.tripActivityChanged() }
        let activities = Activity<TripActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        let action = runtime.audioAction(for: .trip, eligible: trip != nil && runtime.hideTripWhileAudioPlays,
                                         hasActivity: !activities.isEmpty)
        guard let trip else {
            mapController.reset()
            let current = revision
            await runtime.prepareForTripActivityEnd(tripStart: endingTripStart)
            defer { runtime.finishTripActivityEnd() }
            guard revision == current, self.trip == nil else { return }
            await endActivities(content: finalContent)
            return
        }
        let manager = GLManager.shared()!
        guard manager.tripLiveActivityEnabled && manager.trackingEnabled else {
            mapController.reset()
            await endActivities(content: nil)
            return
        }
        if action == .hide {
            mapController.reset()
            if !activities.isEmpty || currentActivity != nil { await endActivities(content: nil) }
            return
        }
        if action == .waitForForeground { mapController.reset(); return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            mapController.reset()
            await endActivities(content: nil)
            return
        }
        let current = revision
        let existing = activities.first { abs($0.attributes.tripStart.timeIntervalSince(trip.start)) < 1 }
        let obsolete = activities.filter { $0.id != existing?.id }
        if !obsolete.isEmpty { await endActivities(obsolete, content: nil) }
        guard revision == current else { return }
        if let existing {
            observe(existing)
            updateMap()
        } else {
            activityObserver?.cancel()
            activityObserver = nil
            currentActivity = nil
            mapController.reset()
        }
        if let existing {
            // Location callbacks can arrive every second; the elapsed-time display ticks on its own.
            guard forceUpdate || Date().timeIntervalSince(lastUpdate) >= 15 else { return }
            // An ordinary update collapses the Island's expanded start announcement, so it waits.
            let hold = announcementHold.timeIntervalSinceNow
            if hold > 0 {
                if heldUpdate == nil {
                    heldUpdate = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(hold)) } catch { return }
                        self?.heldUpdate = nil
                        self?.refresh(force: true)
                    }
                }
                return
            }
            let nextContent = content(mode: trip.mode, distance: trip.distance, speed: trip.speed)
            forceUpdate = false
            lastUpdate = Date()
            await existing.update(nextContent)
            return
        }
        let decision = TripLiveActivityRequestPolicy.decision(tripStart: trip.start,
            enabled: manager.tripLiveActivityEnabled && manager.trackingEnabled,
            authorized: ActivityAuthorizationInfo().areActivitiesEnabled, requestPending: requestPending,
            isActive: UIApplication.shared.applicationState == .active, audioAction: action,
            intentStart: intentRequest?.operation == .start ? intentRequest?.allowance : nil,
            now: ProcessInfo.processInfo.systemUptime)
        guard decision != .deferRequest else { return }
        let nextContent = content(mode: trip.mode, distance: trip.distance, speed: trip.speed)
        if intentRequest?.operation == .start { intentRequest?.allowance = nil }
        requestPending = false
        forceUpdate = false
        if action == .restore { runtime.willRestoreAfterAudio(.trip) }
        do {
            let activity = try Activity.request(attributes: TripActivityAttributes(tripStart: trip.start),
                                                content: nextContent, pushType: nil)
            observe(activity)
            updateMap()
            lastUpdate = Date()
            runtime.restoredAfterAudio(.trip)
            if decision == .requestAndAlert {
                startAlertPending = false
                announcementHold = Date().addingTimeInterval(TripLiveActivityRequestPolicy.announcementHold)
                await Self.announce(activity, content: nextContent)
            }
        } catch {
            FieldLog.event("activity.failed", ["kind": "trip", "domain": (error as NSError).domain,
                                               "code": (error as NSError).code, "restore": action == .restore])
            if action == .restore { runtime.restoreAfterAudioFailed() }
            if action != .restore { NSLog("Couldn't start the trip Live Activity: %@", error.localizedDescription) }
        }
    }

    private func updateMap() {
        let manager = GLManager.shared()!
        prepareMapAtlas()
        mapController.update(points: tripStats?.routeMapPoints ?? [], fallbackAnchor: mapAnchor,
                             enabled: manager.tripLiveActivityEnabled && manager.trackingEnabled,
                             showsOnLockScreen: TripActivityMapSettings.showsOnLockScreen())
    }

    private var mapAnchor: MKMapPoint? {
        if let point = tripStats?.routeMapPoints.last { return point }
        guard let location = GLManager.shared().lastLocation,
              location.horizontalAccuracy.isFinite, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
        return MKMapPoint(location.coordinate)
    }

    private func prepareMapAtlas() {
        let manager = GLManager.shared()!
        mapController.prepareAtlas(anchor: mapAnchor, tripLiveActivityEnabled: manager.tripLiveActivityEnabled,
                                   trackingEnabled: manager.trackingEnabled)
    }

    private func content(mode: String, distance: Double, speed: Double) -> ActivityContent<TripActivityAttributes.ContentState> {
        let distance = distance.isFinite ? max(distance, 0) : 0
        let duration = trip.map { Date().timeIntervalSince($0.start) } ?? 0
        let topSpeed = tripStats?.topSpeed
        let climb = tripStats?.climb
        let state = TripActivityState(mode: mode, distance: distance,
            speed: speed.isFinite ? max(speed, 0) : 0,
            topSpeed: topSpeed?.isFinite == true ? topSpeed : nil,
            climb: climb?.isFinite == true ? climb : nil,
            averageSpeed: duration >= 1 ? distance / duration : nil, route: tripStats?.routeSketch(),
            map: mapController.map(for: tripStats?.routeMapPoints ?? []) {
                tripStats?.routeSketch(in: $0) ?? TripRouteSketch(points: [])
            }, queuedCount: max(0, Int(GLManager.shared().currentPointsInQueue)),
            sendFeedback: GLManager.shared().userSendFeedback.flatMap(ActivitySendFeedback.init(rawValue:)),
            askingToEndUntil: TripEndQuestion.shared.until())
        return ActivityContent(state: state, staleDate: nil, relevanceScore: TripLiveActivityRequestPolicy.relevanceScore)
    }

    private func endActivities(_ activities: [Activity<TripActivityAttributes>]? = nil,
                               content: ActivityContent<TripActivityAttributes.ContentState>?) async {
        activityObserver?.cancel()
        activityObserver = nil
        currentActivity = nil
        // Reconcile without the outgoing support before ActivityKit's asynchronous end.
        endingActivities = true
        GLManager.shared().updateLocationEngine()
        defer {
            endingActivities = false
            GLManager.shared().updateLocationEngine()
        }
        // An ended activity must leave immediately rather than keep a running trip timer on the Lock Screen.
        for activity in activities ?? Activity<TripActivityAttributes>.activities {
            await activity.end(content, dismissalPolicy: .immediate)
        }
    }

    private func observe(_ activity: Activity<TripActivityAttributes>) {
        guard currentActivity?.id != activity.id else { return }
        currentActivity = activity
        GLManager.shared().updateLocationEngine()
        WhereWolfBackgroundRuntime.shared.tripActivityChanged()
        activityObserver?.cancel()
        activityObserver = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled, let self, self.currentActivity?.id == activity.id else { return }
                GLManager.shared().updateLocationEngine()
                WhereWolfBackgroundRuntime.shared.tripActivityChanged()
                if state == .ended || state == .dismissed {
                    self.mapController.reset()
                    self.currentActivity = nil
                    // Recover an unexpected system end once; a dismissal belongs to the user.
                    // Background requests still wait for foreground or an intent allowance.
                    if state == .ended, self.trip != nil, !self.recoveryAttempted {
                        self.recoveryAttempted = true
                        self.requestPending = true
                        self.refresh(force: true)
                    }
                    return
                }
            }
        }
    }
}

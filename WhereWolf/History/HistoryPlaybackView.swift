import SwiftUI
import MapKit
import UIKit

@Observable
@MainActor
final class HistoryPlaybackModel {
    private(set) var points: [RecordedLocation] = [] {
        didSet { serverRulerPointsRevision = nil; if !publishingServerResult { clampRulerStep() } }
    }
    // Phone reads advance independently; downloaded points and their geometry publish as one projection.
    @ObservationIgnored private var phonePoints: [RecordedLocation] = [] {
        didSet { if !addingPhonePoints { invalidateServerProjection() } }
    }
    // New fixes let a build in flight publish and join the next one. Discarding it for each fix kept downloaded days
    // off the ruler and map for up to 30 seconds at a time while moving.
    @ObservationIgnored private var addingPhonePoints = false
    @ObservationIgnored private var serverRulerPointsRevision: Int?
    private(set) var landmarks = HistoryLandmarks(points: [], timeline: ReplayTimeline(points: []), places: [])
    private(set) var serverRuler: ServerHistoryRuler?
    private(set) var serverRulerLandmarks: HistoryLandmarks?
    private(set) var replayDayTracks: ReplayDayTracks?
    private(set) var replayFrame: ReplayHistoryFrame?
    private(set) var serverRouteDays: Set<Date> = []
    private(set) var serverPublicationRevision = 0
    private(set) var cameraIntentRevision = 0
    @ObservationIgnored private var publishingServerResult = false
    @ObservationIgnored private var requestedCameraCenter: ReplayCoordinate?
    @ObservationIgnored private var serverSnapshotRevision = 0
    // What `points` was built from. The newest snapshot can hold days the build in flight has not placed yet.
    @ObservationIgnored private var projectedSnapshot = ServerHistorySnapshot()
    @ObservationIgnored private var publishedServerSnapshotRevision = 0
    @ObservationIgnored private var replayFrameGeneration = 0
    private(set) var combinedDaySummaries: CombinedHistoryDaySummaryProvider?
    @ObservationIgnored private let serverHistory: (any ServerHistorySource)?
    @ObservationIgnored private var serverObserver: NSObjectProtocol?
    @ObservationIgnored private var namesObserver: NSObjectProtocol?
    @ObservationIgnored private var serverSnapshot = ServerHistorySnapshot()
    @ObservationIgnored private var pendingServerResult: ServerResult?
    @ObservationIgnored private var serverGeneration = 0
    @ObservationIgnored private var serverRequestWork: DispatchWorkItem?
    @ObservationIgnored private var serverDemand: ServerHistoryDemand?
    @ObservationIgnored private var lastServerNeedle: Date?
    // Which way a finger or playback last moved the timeline; it outlives the release, so loading keeps going that way.
    @ObservationIgnored private var travelDirection = 0
    @ObservationIgnored private let serverDayRequester: ((ClosedRange<Date>?, ServerHistoryRequestSource) -> Void)?
    @ObservationIgnored private var pendingPlay = false
    @ObservationIgnored private var queuedPoints: [ServerHistoryPoint] = []
    @ObservationIgnored private var queueLoading = false
    @ObservationIgnored private var lastQueueLoad = Date.distantPast
    @ObservationIgnored private let queueLoader: (@escaping ([ServerHistoryPoint]) -> Void) -> Void
    @ObservationIgnored private var serverPayloads: [Int64: RecordedPayload] = [:]
    @ObservationIgnored private var serverBuildOperation: BlockOperation?
    @ObservationIgnored private var queuedServerRebuild: [() -> Void]?
    @ObservationIgnored private let serverProjectionQueue: OperationQueue
    private static let serverBuildQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "me.joshpatra.WhereWolf.server-ruler"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private struct ServerResult {
        let points: [RecordedLocation]
        let landmarks: HistoryLandmarks
        let timeline: ReplayTimeline
        let geometry: ReplayRouteGeometry
        let liveGeometry: LiveRulerGeometry
        let ruler: ServerHistoryRuler?
        let rulerLandmarks: HistoryLandmarks?
        let payloads: [Int64: RecordedPayload]
        let summaries: CombinedHistoryDaySummaryProvider?
        let tracks: ReplayDayTracks?
        let routeDays: Set<Date>
        let snapshotRevision: Int
        let snapshot: ServerHistorySnapshot
        let stopNames: DawarichStopNames
    }
    private(set) var selectedIndex: Int?
    private(set) var payload: RecordedPayload?
    private(set) var isPlaying = false { didSet { FieldLog.setFlag("playing", on: isPlaying) } }
    // Playback moves these four every frame. Those frames tell SwiftUI only when the point or the ruler's minute
    // changes, or playback stops; the map and ruler follow every frame through `poseChannel`.
    private(set) var playbackTime: TimeInterval? {
        get { access(keyPath: \.playbackTime); return storedPlaybackTime }
        set { publish(\.playbackTime) { storedPlaybackTime = newValue } }
    }
    private(set) var renderPose: ReplayPose? {
        get { access(keyPath: \.renderPose); return storedRenderPose }
        set {
            publish(\.renderPose) {
                updateScrubPresentation(to: newValue)
                storedRenderPose = newValue
                if !publishingServerResult { requestedCameraCenter = newValue?.coordinate }
            }
            if !holdingPose {
                heldFix = nil
                if awaitingHistory { awaitingHistory = false }
            }
        }
    }
    // The needle is inside history still to arrive: the marker holds the last fix shown and pulses.
    private(set) var awaitingHistory = false
    @ObservationIgnored private var heldFix: (time: Date, coordinate: ReplayCoordinate)?
    @ObservationIgnored private var holdingPose = false
    private(set) var rulerTime: Date? {
        get { access(keyPath: \.rulerTime); return storedRulerTime }
        set {
            let minute = { (date: Date?) in date.map { Int($0.timeIntervalSince1970 / 60) } }
            if minute(newValue) == minute(storedRulerTime) {
                publish(\.rulerTime) { storedRulerTime = newValue }
            } else {
                withMutation(keyPath: \.rulerTime) { storedRulerTime = newValue }
            }
        }
    }
    private(set) var rulerPosition: Double?
    private(set) var rulerInteractionRevision = 0
    private(set) var rulerStopRevision = 0
    private(set) var isRulerInteracting = false
    private(set) var rulerHold: ReplayRulerHold?
    private(set) var rulerHoldCancelled = false
    private(set) var rulerStep = 1.0
    private(set) var rulerFrameRange: ClosedRange<Double>?
    private(set) var rulerFrameRevision = 0
    private(set) var rulerNavigationRevision = 0
    // The shelf folds and unfolds only after gestures, settles and flights end; the drawer springs to the new height.
    private(set) var rulerShelfShown = false
    // The crumbs and shelf stay folded away at Live, leaving the plain ruler, until the ruler leaves it.
    private(set) var rulerChromeShown = false
    private(set) var mapHistoryInterval: DateInterval?
    // Dawarich flights with departure and arrival times, drawn as dashed arcs over the replay route.
    private(set) var flights: [DawarichFlight] = []
    // Edges the route line breaks across: server windows still to load, and flights.
    @ObservationIgnored private var routeBreaks = IndexSet()
    // Of those, windows still to load have no geometry, so the marker jumps them. It flies the flights' great circles.
    @ObservationIgnored private var loadingBreaks = IndexSet()
    @ObservationIgnored private var flightEdges = IndexSet()
    // The trip opened from the Trip tab, highlighted on the map and ruler until returning to Live.
    private(set) var highlightedTrip: ClosedRange<Date>?
    // The photo opened from Insights, shown as a card on the Tracker map until Live, a trip or other navigation.
    private(set) var pinnedPhoto: HistoryPinnedPhoto?
    // The place opened from Insights, marked on the map for as long.
    private(set) var pinnedPlace: HistoryPinnedPlace?
    // The map stays on that place until the needle is moved or played.
    var holdsPlace: Bool { navigationRequest?.place != nil }
    // Live from history first rolls the marker up the recorded track to now when the stretch reads well: the map
    // fits it, then the marker runs it and shrinks into the live dot. Presentation only, observed per phase.
    struct RollUp: Equatable {
        enum Phase: Equatable { case fitting, rolling, landing }
        let id: Int
        let plan: ReplayRollUp
        let live: ReplayCoordinate?
        var phase: Phase
    }
    enum RollUpEvent: Equatable { case rendered(Int), unrendered(Int), landed(Int) }
    private(set) var rollUp: RollUp?
    // Asks the view for the normal Live return when a roll gives way to it.
    private(set) var rollUpLiveRequest = 0
    @ObservationIgnored private var rollUpLink: CADisplayLink?
    @ObservationIgnored private var rollUpStart: CFTimeInterval?
    @ObservationIgnored private var rollUpWatchdog: DispatchWorkItem?
    @ObservationIgnored private var rollUpCount = 0
    private(set) var navigationRequest: HistoryNavigationRequest?
    // Observed: the map shows a loading capsule while a requested moment's history is still arriving.
    private(set) var navigationPending = false
    /// Counts opened trips whose route is in. `navigationPending` can turn on and off between two view updates.
    private(set) var tripArrivals = 0
    @ObservationIgnored private var navigationWaitsForServer = false
    @ObservationIgnored private var applyingNavigation = false
    @ObservationIgnored let rulerScaleChannel = RulerScaleChannel()
    private var rulerWidth: CGFloat = 350
    private(set) var consumerActive = false
    private(set) var retentionRevision = 0
    var isBrowsing = false
    var playbackRate = 1.0

    var rulerDetents: HistoryRulerCoarseDrag.Detents {
        .init(tickCount: rulerPointCount == 0 ? 48 : rulerPointCount, rulerWidth: rulerWidth)
    }

    var rulerZoom: ReplayRulerHold? {
        guard rulerStep > 1 || rulerFrameRange != nil else { return nil }
        let hold = rulerDetents.zoom(step: rulerStep, width: rulerWidth, axis: rulerLandmarks.rulerAxis,
                                    frameRange: rulerFrameRange, interval: rulerInterval)
        return mapRulerHold(hold)
    }

    private func mapRulerHold(_ hold: ReplayRulerHold) -> ReplayRulerHold {
        var hold = hold
        hold.serverRuler = matchingServerRuler
        if serverRuler != nil, hold.axis == nil {
            hold.axis = rulerLandmarks.rulerAxis
            hold.interval = rulerInterval
        }
        return hold
    }

    func sendRulerScaleFrame(_ frame: RulerScaleChannel.Frame?) {
        var frame = frame
        frame?.serverRuler = matchingServerRuler
        rulerScaleChannel.send(frame)
        requestServerDays()
    }

    func setMapHistoryInterval(_ interval: DateInterval?) {
        guard mapHistoryInterval != interval else { return }
        mapHistoryInterval = interval
    }

    func setRulerShelf(_ shown: Bool) {
        guard shown != rulerShelfShown else { return }
        rulerShelfShown = shown
    }

    func setRulerChrome(_ shown: Bool) {
        guard shown != rulerChromeShown else { return }
        rulerChromeShown = shown
    }

    func setRulerWidth(_ width: CGFloat) {
        guard width > 0, width != rulerWidth else { return }
        rulerWidth = width
        clampRulerStep()
    }

    func setRulerStep(_ step: Double, snapping: Bool = true) {
        let step = snapping ? rulerDetents.nearestStep(to: step) : min(rulerDetents.steps[0], max(1, step))
        rulerFrameRange = nil
        guard rulerStep != step else { return }
        stopRollUp()
        cameraIntentRevision &+= 1
        rulerStep = step
        refreshReplayFrame()
        requestServerDays()
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: rulerScaleLabel.buttonAccessibility)
        }
    }

    private func clampRulerStep() {
        let step = min(rulerDetents.steps[0], max(1, rulerStep))
        if step != rulerStep { setRulerStep(step, snapping: false) }
    }

    func fitRuler(_ stretch: HistoryRulerStretch) {
        guard rulerPointCount > 0 else { return }
        var stretch = stretch
        if stretch.frame == .all { stretch.range = 0...Double(rulerPointCount - 1) }
        else if let time = stretch.timeRange {
            stretch.range = HistoryRulerFraming.index(at: time.lowerBound, pointCount: rulerPointCount,
                timestampAt: { self.rulerTimestamp(at: $0) })...HistoryRulerFraming.index(at: time.upperBound,
                pointCount: rulerPointCount, timestampAt: { self.rulerTimestamp(at: $0) })
        }
        let fit = HistoryRulerFraming.fit(stretch, axis: rulerLandmarks.rulerAxis, detents: rulerDetents,
                                         width: rulerWidth, pointCount: rulerPointCount, interval: rulerInterval)
        beginRulerInteraction()
        scrub(rulerPosition: fit.position, liveEdge: clock())
        travelDirection = 0
        rulerFrameRange = fit.stretch.range
        rulerStep = fit.step
        endRulerInteraction(cancelled: false)
        rulerFrameRevision &+= 1
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement,
                                 argument: "\(stretch.title), \(rulerScaleLabel.buttonAccessibility)")
        }
    }

    // A crumb sets the scale of its frame around the needle and leaves the needle where it is, at Live too:
    // the frame's length takes 92% of the ruler, or the share of it that history reaches. Centering the
    // frame as a fit does moved the needle to its middle, so the month's crumb turned Week 4 into Week 2,
    // and fitting the part of a week recorded so far showed a single day under the week's crumb. All takes
    // twice the needle's longer side of history, so the far end reaches the ruler's edge.
    func zoomRuler(to stretch: HistoryRulerStretch) {
        stopRollUp()
        guard rulerPointCount > 1, let frame = stretch.frame else {
            fitRuler(stretch)
            return
        }
        let first = rulerTimestamp(at: 0), last = rulerTimestamp(at: rulerPointCount - 1)
        let needle = isBrowsing ? min(last, max(first, rulerTime ?? last)) : last
        let whole = frame == .all ? first...last : stretch.timeRange ?? first...last
        let length = frame == .all ? 2 * max(needle.timeIntervalSince(first), last.timeIntervalSince(needle))
            : whole.upperBound.timeIntervalSince(whole.lowerBound)
        let lower = max(first, needle.addingTimeInterval(-length / 2)), upper = min(last, needle.addingTimeInterval(length / 2))
        guard length > 0, upper > lower else {
            fitRuler(stretch)
            return
        }
        func index(_ time: Date) -> Double {
            HistoryRulerFraming.index(at: time, pointCount: rulerPointCount, timestampAt: { self.rulerTimestamp(at: $0) })
        }
        var around = stretch
        around.range = index(lower)...index(upper)
        let fit = HistoryRulerFraming.fit(around, axis: rulerLandmarks.rulerAxis, detents: rulerDetents, width: rulerWidth,
                                         pointCount: rulerPointCount, interval: rulerInterval,
                                         fill: 0.92 * upper.timeIntervalSince(lower) / length)
        cameraIntentRevision &+= 1
        rulerStep = fit.step
        // The map still fits the frame's own route, as a fit does.
        rulerFrameRange = index(max(first, whole.lowerBound))...index(min(last, whole.upperBound))
        refreshReplayFrame()
        requestServerDays()
        rulerFrameRevision &+= 1
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement,
                                 argument: "\(stretch.title), \(rulerScaleLabel.buttonAccessibility)")
        }
    }

    var rulerScaleLabel: HistoryRulerCoarseDrag.ScaleLabel {
        HistoryRulerCoarseDrag.scaleLabel(pointsPerTick: rulerStep, pointCount: rulerPointCount,
            timestampAt: { self.rulerTimestamp(at: $0) }, emptyInterval: retentionInterval / 48)
    }

    var rulerScaleMenu: [HistoryRulerCoarseDrag.MenuEntry] {
        rulerDetents.menuEntries(interval: rulerInterval ?? retentionInterval / 48, current: rulerStep)
    }

    private var rulerInterval: TimeInterval? {
        HistoryRulerCoarseDrag.estimatedInterval(pointCount: rulerPointCount,
            timestampAt: { self.rulerTimestamp(at: $0) }, emptyInterval: retentionInterval / 48)
    }

    var retentionInterval: TimeInterval {
        _ = retentionRevision
        let value = retentionDurationProvider()
        let minimum = TimeInterval(HistoryRetention.minimumHours) * 60 * 60
        let maximum = TimeInterval(HistoryRetention.maximumHours) * 60 * 60
        return value.isFinite ? min(maximum, max(minimum, value)) : HistoryRetention.duration
    }

    private var playbackFraction: Double {
        get { access(keyPath: \.playbackFraction); return storedPlaybackFraction }
        set { publish(\.playbackFraction) { storedPlaybackFraction = newValue } }
    }
    @ObservationIgnored let poseChannel = ReplayPoseChannel()
    @ObservationIgnored private var scrubPose: ReplayPose?
    @ObservationIgnored private var scrubMotion: ReplayScrubMotion?
    @ObservationIgnored private var scrubLink: CADisplayLink?
    @ObservationIgnored private var scrubRevision = -1
    @ObservationIgnored private var quietFrames = false
    @ObservationIgnored private var storedPlaybackTime: TimeInterval?
    @ObservationIgnored private var storedRenderPose: ReplayPose?
    @ObservationIgnored private var storedRulerTime: Date?
    @ObservationIgnored private var storedPlaybackFraction = 0.0
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var lastAdvance = 0.0
    @ObservationIgnored private var lastLoadedID: Int64 = 0
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private var needsFullSnapshot = false
    @ObservationIgnored private var expiring = false
    @ObservationIgnored private var lastExpiration = Date.distantPast
    @ObservationIgnored private let pointLoader: (Int64, @escaping ([RecordedLocation]) -> Void) -> Void
    @ObservationIgnored private let payloadLoader: ([Int64], @escaping ([Int64: RecordedPayload]) -> Void) -> Void
    @ObservationIgnored private let placesProvider: () -> [WifiPlace]
    @ObservationIgnored private let landmarkBuilder: HistoryLandmarks.Builder
    @ObservationIgnored private let landmarkClock: () -> TimeInterval
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var landmarkGeneration = 0
    @ObservationIgnored private var landmarkPointsRevision = 0
    @ObservationIgnored private var pendingLandmarks: (generation: Int, revision: Int, value: HistoryLandmarks)?
    @ObservationIgnored private var pendingNamedLandmarks: (generation: Int, revision: Int, value: HistoryLandmarks, ruler: HistoryLandmarks?)?
    @ObservationIgnored private var lastLandmarkBuild: TimeInterval?
    @ObservationIgnored private var needsLandmarkRebuild = false
    @ObservationIgnored private var scheduledLandmarkRebuild: DispatchWorkItem?
    @ObservationIgnored private var landmarkPlaces: [WifiPlace] = []
    @ObservationIgnored private var landmarkCalendar: Calendar?
    @ObservationIgnored private var landmarkLocale: Locale?
    @ObservationIgnored private let retentionDurationProvider: () -> TimeInterval
    @ObservationIgnored private var payloadCache: [Int64: RecordedPayload] = [:]
    @ObservationIgnored private var payloadLoading = false
    @ObservationIgnored private var needsPayloadReload = false
    @ObservationIgnored private var lastPrefetchIndex: Int?
    private var pointsRevision = 0
    private var payloadRevision = 0
    @ObservationIgnored private var routeCache: (revision: Int, geometry: ReplayRouteGeometry)?
    @ObservationIgnored private var liveRulerCache: (revision: Int, geometry: LiveRulerGeometry)?
    @ObservationIgnored private var timelineCache: (revision: Int, count: Int, timeline: ReplayTimeline)?

    init(pointLoader: @escaping (Int64, @escaping ([RecordedLocation]) -> Void) -> Void = {
        RecentLocationHistory.shared.load(after: $0, completion: $1)
    }, payloadLoader: @escaping ([Int64], @escaping ([Int64: RecordedPayload]) -> Void) -> Void = {
        RecentLocationHistory.shared.loadPayloads(ids: $0, completion: $1)
    }, retentionDuration: @escaping () -> TimeInterval = { HistoryRetention.duration },
         places: @escaping () -> [WifiPlace] = { (GLManager.shared().wifiPlaces ?? []).compactMap(WifiPlace.init) },
         landmarkBuilder: @escaping HistoryLandmarks.Builder = HistoryLandmarks.build,
         landmarkClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         clock: @escaping () -> Date = Date.init, serverHistory: (any ServerHistorySource)? = nil,
         queueLoader: @escaping (@escaping ([ServerHistoryPoint]) -> Void) -> Void = ServerHistoryMerge.loadQueue,
         serverDayRequester: ((ClosedRange<Date>?, ServerHistoryRequestSource) -> Void)? = nil,
         serverProjectionQueue: OperationQueue? = nil) {
        self.pointLoader = pointLoader
        self.payloadLoader = payloadLoader
        self.retentionDurationProvider = retentionDuration
        self.placesProvider = places
        self.landmarkBuilder = landmarkBuilder
        self.landmarkClock = landmarkClock
        self.clock = clock
        self.queueLoader = queueLoader
        self.serverHistory = serverHistory
        self.serverDayRequester = serverDayRequester
        self.serverProjectionQueue = serverProjectionQueue ?? Self.serverBuildQueue
        if let serverHistory {
            serverObserver = NotificationCenter.default.addObserver(forName: .serverHistoryChanged,
                object: serverHistory, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyServerHistory(serverHistory.snapshot) }
            }
            namesObserver = NotificationCenter.default.addObserver(forName: .serverHistoryNamesChanged,
                object: serverHistory, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyStopNames(serverHistory.snapshot.stopNames) }
            }
        }
    }

    deinit {
        if let serverObserver { NotificationCenter.default.removeObserver(serverObserver) }
        if let namesObserver { NotificationCenter.default.removeObserver(namesObserver) }
    }

    var firstServerDay: Date? { _ = pointsRevision; return serverSnapshot.firstDay }
    var rulerPointCount: Int { serverRuler?.count ?? points.count }
    var rulerLandmarks: HistoryLandmarks { serverRulerLandmarks ?? landmarks }
    var rulerSecondsPerBar: TimeInterval { (rulerInterval ?? retentionInterval / 48) * rulerStep }
    var hasServerHistory: Bool { serverRuler != nil }
    private var usesServerProjection: Bool { serverSnapshot.firstDay != nil || serverRuler != nil }
    private var matchingServerRuler: ServerHistoryRuler? {
        serverRulerPointsRevision == pointsRevision ? serverRuler : nil
    }
    var daySummaries: any HistoryDaySummaryProvider {
        if let combinedDaySummaries { return combinedDaySummaries }
        return landmarks.daySummaries
    }

    private func requestDays(_ range: ClosedRange<Date>?, source: ServerHistoryRequestSource,
                             needle: Date? = nil, resolution: ServerHistoryResolution = .points) {
        if let serverDayRequester { serverDayRequester(range, source) }
        else { serverHistory?.request(range.map {
            .init(range: $0, needle: needle ?? $0.lowerBound, resolution: resolution)
        }, source: source) }
    }

    // The level the ruler draws decides what the server is asked for: raw points at the points and stops
    // levels, day summaries and tracks at day cells, only the day index at month and year cells.
    var serverResolution: ServerHistoryResolution {
        let step: Double, width: CGFloat, interval: TimeInterval
        if let frame = rulerScaleChannel.frame {
            step = frame.pointsPerBar; width = frame.width; interval = frame.interval ?? rulerInterval ?? retentionInterval / 48
        } else {
            step = rulerStep; width = rulerWidth; interval = rulerInterval ?? retentionInterval / 48
        }
        let spacing = HistoryRulerCoarseDrag.scale(step: step, coarsest: rulerDetents.steps[0]).spacing
        let pixels = HistoryRulerLevels.pixelsPerDay(secondsPerBar: interval * step, spacing: spacing)
        let level = HistoryRulerLevels.continuousLevel(pixelsPerDay: pixels, width: width, span: rulerLandmarks.historySpan)
        return .init(level: HistoryRulerLevel(rawValue: min(4, max(0, Int(level)))) ?? .points)
    }

    func requestCalendarDay(_ date: Date) {
        requestDays(serverRange(in: date...date), source: .calendar)
        serverHistory?.requestStopNames(in: date...date, source: .calendar)
    }

    func requestCalendarMonth(_ interval: DateInterval) {
        requestDays(serverRange(in: interval.start...interval.end.addingTimeInterval(-0.001)), source: .calendarMonth,
                    needle: interval.start.addingTimeInterval(interval.duration / 2), resolution: .index)
    }

    func closeCalendar() {
        requestDays(nil, source: .calendar)
        requestDays(nil, source: .calendarMonth)
    }

    private func serverRange(in range: ClosedRange<Date>) -> ClosedRange<Date>? {
        guard let first = firstServerDay else { return nil }
        let boundary = serverRuler?.phoneStart ?? points.first(where: { $0.id >= 0 })?.timestamp
            ?? clock().addingTimeInterval(-retentionInterval)
        let start = max(first, range.lowerBound)
        let end = min(boundary.addingTimeInterval(-0.001), range.upperBound)
        return start <= end ? start...end : nil
    }

    func rulerTimestamp(at index: Int) -> Date { serverRuler?.timestamp(at: index) ?? points[index].timestamp }

    func serverDaySummary(on day: Date) -> ServerHistoryDay? {
        _ = pointsRevision
        let day = serverSnapshot.calendar.startOfDay(for: day)
        let index = HistoryLandmarks.lowerBound(serverSnapshot.days.count) { serverSnapshot.days[$0].day >= day }
        return index < serverSnapshot.days.count && serverSnapshot.days[index].day == day ? serverSnapshot.days[index] : nil
    }

    func serverPoints(on day: Date) async -> [RecordedLocation] {
        guard let serverHistory else {
            return serverSnapshot.points[serverSnapshot.calendar.startOfDay(for: day)]?.map(\.location) ?? []
        }
        return await serverHistory.points(on: day)
    }

    var rulerPlaybackPosition: Double {
        if let rulerPosition { return rulerPosition }
        guard isBrowsing else { return 0 }
        if let serverRuler {
            let index = (awaitingHistory ? nil : renderPose).flatMap { pose in
                matchingServerRuler.map { $0.index(forSourcePosition: pose.position) }
            } ?? rulerTime.map { serverRuler.index(at: $0) } ?? 0
            return Double(serverRuler.count) - index
        }
        return Double(points.count) - playbackIndex
    }

    var rulerHighlightedRange: ClosedRange<Int>? {
        guard let serverRuler, let trip = highlightedTrip else { return highlightedRange }
        return Int(serverRuler.index(at: trip.lowerBound))...Int(serverRuler.index(at: trip.upperBound))
    }

    func applyServerHistory(_ snapshot: ServerHistorySnapshot, completion: (() -> Void)? = nil) {
        if serverSnapshot.firstDay == nil, snapshot.firstDay != nil, navigationRequest != nil { navigationPending = true }
        let changedSource = serverSnapshot.firstDay != nil || snapshot.firstDay != nil || serverRuler != nil
        serverSnapshot = snapshot
        serverSnapshotRevision &+= 1
        if flights != snapshot.stopNames.flights { flights = snapshot.stopNames.flights }
        if consumerActive { requestPhoneStopNames() }
        guard changedSource, consumerActive else { completion?(); return }
        if snapshot.firstDay == nil { cancelRollUp(); interruptRuler(); stopPlayback(); pendingPlay = false }
        reloadQueuedHistory()
        // Pages arrive faster than a long history projects. Restarting the build for each one showed nothing
        // until the download stopped, so the build in flight publishes and the newest snapshot follows it.
        if serverBuildOperation != nil, serverRuler != nil, snapshot.firstDay != nil {
            queuedServerRebuild = (queuedServerRebuild ?? []) + (completion.map { [$0] } ?? [])
            return
        }
        rebuildServerProjection(completion: completion)
    }

    private func reloadQueuedHistory() {
        guard serverSnapshot.firstDay != nil, !queueLoading, clock().timeIntervalSince(lastQueueLoad) >= 30 else { return }
        queueLoading = true
        lastQueueLoad = clock()
        queueLoader { [weak self] points in
            guard let self else { return }
            self.queueLoading = false
            self.queuedPoints = points
            if self.serverSnapshot.firstDay != nil { self.rebuildServerProjection() }
        }
    }

    private func invalidateServerProjection() {
        serverGeneration &+= 1
        pendingServerResult = nil
        serverBuildOperation?.cancel()
    }

    private func rebuildServerProjection(completion: (() -> Void)? = nil) {
        invalidateServerProjection()
        scheduledLandmarkRebuild?.cancel(); scheduledLandmarkRebuild = nil
        needsLandmarkRebuild = false
        landmarkGeneration &+= 1
        pendingLandmarks = nil
        let generation = serverGeneration
        let phone = phonePoints
        let snapshot = serverSnapshot
        let snapshotRevision = serverSnapshotRevision
        let queued = queuedPoints
        let places = placesProvider()
        let now = clock(), cutoff = clock().addingTimeInterval(-retentionInterval)
        let calendar = snapshot.calendar, locale = Locale.current
        landmarkPlaces = places; landmarkCalendar = Calendar.current; landmarkLocale = locale
        lastLandmarkBuild = landmarkClock()
        let operation = BlockOperation()
        serverBuildOperation = operation
        operation.completionBlock = { [weak self, weak operation] in
            DispatchQueue.main.async {
                completion?()
                guard let self, let operation, self.serverBuildOperation === operation else { return }
                self.serverBuildOperation = nil
                guard let waiting = self.queuedServerRebuild else { return }
                self.queuedServerRebuild = nil
                self.rebuildServerProjection { waiting.forEach { $0() } }
            }
        }
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let server = snapshot.points.values.flatMap { $0 }
            let merged = snapshot.firstDay == nil ? phone : ServerHistoryMerge.points(phone: phone,
                server: server.map(\.location), queued: queued.map(\.location), retentionStart: cutoff)
            let detailDays = Set(merged.map { calendar.startOfDay(for: $0.timestamp) })
            let ruler = snapshot.firstDay.map { _ in ServerHistoryRuler(points: merged,
                phoneStart: phone.first?.timestamp ?? cutoff, snapshot: snapshot, now: now) }
            let loading = ruler?.routeBreaks ?? IndexSet()
            // A window still to load wins over a flight: without both fixes' surroundings there is nothing to fly.
            let flown = HistoryFlightMatcher(snapshot.stopNames.flights).breaks(merged.map(\.timestamp)).subtracting(loading)
            let breaks = loading.union(flown)
            let timeline = ReplayTimeline(points: merged, breaks: loading, flights: flown)
            guard !operation.isCancelled else { return }
            let landmarks = HistoryLandmarks(points: merged, timeline: timeline, places: places,
                calendar: calendar, locale: locale, timeDetailDays: snapshot.firstDay == nil ? nil : detailDays,
                stopNames: snapshot.stopNames)
            let rulerLandmarks = ruler.map { HistoryLandmarks(points: merged, timeline: timeline, places: places,
                calendar: calendar, locale: locale, ruler: $0, stopNames: snapshot.stopNames) }
            let local = ServerHistoryMerge.points(phone: phone, server: [], queued: queued.map(\.location), retentionStart: cutoff)
            let phoneLandmarks = HistoryLandmarks(points: local, timeline: ReplayTimeline(points: local), places: places,
                                                  calendar: calendar, locale: locale)
            let summaries = snapshot.firstDay.map { _ in CombinedHistoryDaySummaryProvider(phone: phoneLandmarks.daySummaries,
                phoneWindow: DateInterval(start: phone.first?.timestamp ?? cutoff, end: now), snapshot: snapshot) }
            let phoneDay = calendar.startOfDay(for: phone.first?.timestamp ?? cutoff)
            let complete = Set(snapshot.days.filter { $0.state == .loaded }.map(\.day))
            let tracks = snapshot.tracks.filter { $0.key < phoneDay && !complete.contains($0.key) }
            guard !operation.isCancelled else { return }
            let payloads = Dictionary((server + queued).compactMap { point in point.payload.map { (point.location.id, $0) } },
                uniquingKeysWith: { _, new in new })
            let result = ServerResult(points: merged, landmarks: landmarks, timeline: timeline,
                geometry: ReplayRouteGeometry(points: merged, stays: timeline.stays, breaks: breaks, flightEdges: flown),
                liveGeometry: LiveRulerGeometry(points: merged), ruler: ruler,
                rulerLandmarks: rulerLandmarks, payloads: payloads, summaries: summaries,
                tracks: snapshot.firstDay == nil ? nil : ReplayDayTracks(segments: tracks, preferredDays: Set(tracks.keys)),
                routeDays: snapshot.firstDay == nil ? [] : Set(tracks.keys).union(snapshot.points.compactMap {
                    $0.key < phoneDay && !$0.value.isEmpty ? $0.key : nil
                }), snapshotRevision: snapshotRevision, snapshot: snapshot, stopNames: snapshot.stopNames)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.serverGeneration else { return }
                // New points shift the indices a roll runs along, so it gives way to the normal Live return.
                if self.rollUp != nil, self.consumerActive, !self.isRulerInteracting {
                    if result.points.count == self.points.count, result.points.first?.id == self.points.first?.id,
                       result.points.last?.id == self.points.last?.id {
                        self.pendingServerResult = result
                        return
                    }
                    self.cancelRollUp()
                }
                if self.isRulerInteracting || self.isPlaying || !self.consumerActive { self.pendingServerResult = result }
                else { self.publishServerResult(result) }
            }
        }
        serverProjectionQueue.addOperation(operation)
    }

    private func publishServerResult(_ result: ServerResult) {
        publishingServerResult = true
        let placed = storedRenderPose != nil && !awaitingHistory
        let time = rulerTime
        let seconds = rulerSecondsPerBar
        let wasFine = rulerStep == 1
        let oldRange = rulerFrameRange.flatMap { range -> ClosedRange<Date>? in
            guard let serverRuler, let start = serverRuler.time(at: range.lowerBound),
                  let end = serverRuler.time(at: range.upperBound) else { return nil }
            return start...end
        }
        serverRuler = result.ruler
        serverRulerLandmarks = result.rulerLandmarks
        combinedDaySummaries = result.summaries
        replayDayTracks = result.tracks
        serverRouteDays = result.routeDays
        points = result.points
        projectedSnapshot = result.snapshot
        landmarks = result.landmarks
        serverPayloads = result.payloads
        pointsRevision &+= 1
        landmarkPointsRevision = pointsRevision
        timelineCache = (pointsRevision, points.count, result.timeline)
        routeCache = (pointsRevision, result.geometry)
        routeBreaks = result.geometry.breaks
        flightEdges = result.geometry.flightEdges
        loadingBreaks = routeBreaks.subtracting(flightEdges)
        liveRulerCache = (pointsRevision, result.liveGeometry)
        serverRulerPointsRevision = pointsRevision
        if result.stopNames != serverSnapshot.stopNames { rebuildStopNameLandmarks() }
        lastPrefetchIndex = nil
        selectedIndex = nil
        if points.isEmpty { renderPose = nil; payload = nil }
        if let time, isBrowsing {
            if let ruler = result.ruler {
                rulerPosition = Double(ruler.count) - ruler.index(at: time)
                selectServerTime(time)
            } else if !points.isEmpty {
                selectNearest(to: time); rulerPosition = nil; rulerTime = selectedPoint?.timestamp
            }
        }
        if !wasFine, let interval = rulerInterval, interval > 0 {
            rulerStep = min(rulerDetents.steps[0], max(1, seconds / interval))
        }
        if let oldRange, let ruler = result.ruler {
            rulerFrameRange = ruler.index(at: oldRange.lowerBound)...ruler.index(at: oldRange.upperBound)
        }
        if result.snapshotRevision != publishedServerSnapshotRevision {
            serverPublicationRevision &+= 1
            publishedServerSnapshotRevision = result.snapshotRevision
        }
        publishingServerResult = false
        // A publication keeps the camera where a placed marker left it, but history arriving under a waiting
        // needle is where the marker now is: the map sat on the old place until the ruler was nudged.
        if !placed, !awaitingHistory, let pose = storedRenderPose { requestedCameraCenter = pose.coordinate }
        if navigationPending { _ = applyNavigationRequest() }
        // Keep bounds ready for the next explicit fit; the publication revision keeps this data-only.
        refreshReplayFrame()
        if pendingPlay, selectedPoint != nil {
            pendingPlay = false
            togglePlayback()
        } else { requestServerDays() }
    }

    private func selectServerTime(_ time: Date, rulerIndex: Double? = nil) {
        guard let serverRuler else { return }
        rulerTime = time
        let nearest = HistoryRulerFraming.index(at: time, pointCount: points.count,
                                               timestampAt: { self.points[$0].timestamp })
        let exact = !points.isEmpty && points[Int(nearest)].timestamp == time ? nearest : nil
        let source = rulerIndex.flatMap { matchingServerRuler?.sourcePosition(at: $0) } ?? exact
        let day = serverSnapshot.calendar.startOfDay(for: time)
        let emptyDay = time < serverRuler.phoneStart && serverSnapshot.contains(time)
            && serverSnapshot.points[day]?.isEmpty == true
        if emptyDay && source == nil {
            selectedIndex = nil; renderPose = nil; payload = nil; playbackTime = nil; pendingPlay = false
            return
        }
        if (source == nil && serverRuler.loadingDay(at: serverRuler.index(at: time)) != nil) || points.isEmpty {
            holdPose()
            return
        }
        var position = source ?? HistoryRulerFraming.index(at: time, pointCount: points.count,
                                                          timestampAt: { self.points[$0].timestamp })
        let flying = flightEdges.contains(Int(position) + 1) && position > floor(position)
        if time < serverRuler.phoneStart, source == nil, !flying {
            guard let window = serverSnapshot.coverage(on: day).first(where: { $0.contains(time) }) else { return }
            let first = HistoryLandmarks.lowerBound(points.count) { points[$0].timestamp >= window.start }
            let end = HistoryLandmarks.lowerBound(points.count) { points[$0].timestamp >= window.end }
            guard first < end else { selectedIndex = nil; renderPose = nil; payload = nil; playbackTime = nil; return }
            position = min(Double(end - 1), max(Double(first), position))
        }
        if loadingBreaks.contains(Int(position) + 1) { position = floor(position) }
        showPlaybackPosition(index: Int(position), fraction: position - floor(position))
        rulerTime = time
    }

    // Dropping the pose here removed the marker and left the map nothing to follow whenever playback or a
    // scrub outran the download. The fix is kept by its time, since arriving points shift every index.
    private func holdPose() {
        if heldFix == nil, !publishingServerResult, let pose = storedRenderPose, points.indices.contains(Int(pose.position)) {
            heldFix = (points[Int(pose.position)].timestamp, pose.coordinate)
        }
        selectedIndex = nil; payload = nil; playbackTime = nil
        guard let heldFix, !points.isEmpty, serverResolution == .points else {
            renderPose = nil
            return
        }
        let index = max(0, HistoryLandmarks.lowerBound(points.count) { points[$0].timestamp > heldFix.time } - 1)
        holdingPose = true
        renderPose = ReplayPose(position: Double(index), coordinate: heldFix.coordinate)
        holdingPose = false
        if !awaitingHistory { awaitingHistory = true }
    }

    private func requestServerDays() {
        guard consumerActive, let ruler = serverRuler, !ruler.timestamps.isEmpty else { return }
        let index = rulerPointCount > 0 ? Double(rulerPointCount) - rulerPlaybackPosition : 0
        let frame = rulerScaleChannel.frame, step = frame?.pointsPerBar ?? rulerStep
        let mapping = (frame?.axis ?? rulerLandmarks.rulerAxis).mapping(pointsPerBar: step,
            pointCount: rulerPointCount, interval: frame?.interval)
        let half = step * Double((frame?.width ?? rulerWidth) / 12) / 2
        let center = mapping.coordinate(at: index)
        guard let start = ruler.time(at: mapping.index(at: center - half)),
              let end = ruler.time(at: mapping.index(at: center + half)), let time = ruler.time(at: index) else { return }
        let needle = rulerTime ?? time
        let moving = isRulerInteracting || isPlaying || frame != nil
        let delta = lastServerNeedle.map { needle.timeIntervalSince($0) } ?? 0
        if isPlaying { travelDirection = 1 }
        else if isRulerInteracting, delta != 0 { travelDirection = delta > 0 ? 1 : -1 }
        lastServerNeedle = needle
        serverDemand = serverRange(in: start...end).map {
            .init(range: $0, needle: needle, resolution: serverResolution, direction: travelDirection, moving: moving)
        }
        // Ruler frames only replace this mailbox. The scheduler runs off the frame
        // path, at most once per 150 ms while moving, and immediately after settling.
        if !moving {
            serverRequestWork?.cancel(); serverRequestWork = nil
            if let requester = serverDayRequester { requester(serverDemand?.range, .ruler) }
            else { serverHistory?.request(serverDemand, source: .ruler) }
            requestPhoneStopNames()
            return
        }
        guard serverRequestWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.serverRequestWork = nil
            guard self.consumerActive else { return }
            if let requester = self.serverDayRequester { requester(self.serverDemand?.range, .ruler) }
            else { self.serverHistory?.request(self.serverDemand, source: .ruler) }
            self.requestPhoneStopNames()
        }
        serverRequestWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    // Only a chosen frame (a crumb, a cell, Go To) fits the map to a whole stretch. Letting go of a drag keeps the
    // zoom the drag had: fitting the visible ruler there threw the map out to the week or month on every release.
    private func refreshReplayFrame() {
        replayFrameGeneration &+= 1
        guard !isRulerInteracting, isBrowsing, let ruler = serverRuler, let range = rulerFrameRange else {
            replayFrame = nil
            return
        }
        guard let first = ruler.time(at: range.lowerBound), let last = ruler.time(at: range.upperBound) else { return }
        let generation = replayFrameGeneration, points = points, tracks = replayDayTracks, calendar = serverSnapshot.calendar
        serverProjectionQueue.addOperation { [weak self] in
            let frame = ReplayHistoryFrame(points: points, tracks: tracks, range: first...last, calendar: calendar)
            DispatchQueue.main.async {
                guard let self, self.replayFrameGeneration == generation, !self.isRulerInteracting else { return }
                self.replayFrame = frame
            }
        }
    }

    var selectedPoint: RecordedLocation? {
        guard let selectedIndex, points.indices.contains(selectedIndex) else { return nil }
        return points[selectedIndex]
    }

    var playbackCoordinate: ReplayCoordinate? { renderPose?.coordinate }

    var cameraCenter: ReplayCoordinate? { _ = renderPose; return requestedCameraCenter }

    var mapPose: ReplayPose? { _ = renderPose; return scrubPose ?? renderPose }
    var mapAccuracy: CLLocationAccuracy? { accuracy(for: mapPose) }
    var playbackAccuracy: CLLocationAccuracy? { accuracy(for: renderPose) }

    private func accuracy(for pose: ReplayPose?) -> CLLocationAccuracy? {
        _ = payloadRevision
        guard let pose, !points.isEmpty else { return nil }
        let index = min(points.count - 1, max(0, Int(pose.position)))
        func accuracy(at index: Int) -> Double? {
            guard points.indices.contains(index),
                  let value = (payloadCache[points[index].id] ?? serverPayloads[points[index].id])?.accuracy,
                  value.isFinite, value >= 0 else { return nil }
            return value
        }
        guard let current = accuracy(at: index) else { return nil }
        guard let next = accuracy(at: index + 1) else { return current }
        let fraction = min(1, max(0, pose.position - Double(index)))
        return current + (next - current) * fraction
    }

    var liveRulerGeometry: LiveRulerGeometry {
        if let liveRulerCache, liveRulerCache.revision == pointsRevision {
            return liveRulerCache.geometry
        }
        let geometry = LiveRulerGeometry(points: points)
        liveRulerCache = (pointsRevision, geometry)
        return geometry
    }

    var routeGeometry: ReplayRouteGeometry? {
        guard isBrowsing, selectedIndex != nil || serverRuler != nil else { return nil }
        if let routeCache, routeCache.revision == pointsRevision {
            return routeCache.geometry
        }
        let geometry = ReplayRouteGeometry(points: points, stays: timeline.stays)
        routeCache = (pointsRevision, geometry)
        return geometry
    }

    private var timeline: ReplayTimeline {
        if let timelineCache, timelineCache.revision == pointsRevision, timelineCache.count == points.count {
            return timelineCache.timeline
        }
        let timeline = ReplayTimeline(points: points)
        timelineCache = (pointsRevision, points.count, timeline)
        return timeline
    }

    var replayStatus: ReplayStatus? {
        _ = payloadRevision
        guard isBrowsing, let index = selectedIndex, let point = selectedPoint else { return nil }
        let timeline = timeline
        let activity: ReplayActivity
        if let stay = timeline.stay(containing: index) {
            activity = .stayed(stay.span)
        } else {
            activity = ReplayActivity.resolved(recorded: (payloadCache[point.id] ?? serverPayloads[point.id])?.motion ?? [],
                                               inferred: timeline.inferredActivity(at: index))
        }
        // Playback can outrun payload reads, so nearby readings hold the value steady.
        let altitudes = points[max(0, index - 24)...index].compactMap { (payloadCache[$0.id] ?? serverPayloads[$0.id])?.altitude }
        return ReplayStatus(activity: activity,
                            minute: Int(point.timestamp.timeIntervalSince1970 / 60),
                            altitude: altitudes.last,
                            altitudeTrend: ReplayStatus.trend(altitudes),
                            legDistance: timeline.legDistance(at: index),
                            stop: landmarks.stop(containing: Double(index), pointCount: points.count))
    }

    var playbackIndex: Double {
        if serverRuler != nil { return renderPose?.position ?? Double(selectedIndex ?? 0) }
        if let rulerPosition { return min(Double(max(0, points.count - 1)), max(0, Double(points.count) - rulerPosition)) }
        guard let selectedIndex else { return 0 }
        return Double(selectedIndex) + playbackFraction
    }

    func setConsumerActive(_ active: Bool) {
        guard active != consumerActive else { return }
        consumerActive = active
        if active {
            if let serverHistory { applyServerHistory(serverHistory.snapshot) }
            reload()
        } else {
            serverRequestWork?.cancel(); serverRequestWork = nil; serverDemand = nil; lastServerNeedle = nil
            serverHistory?.cancelPointRequests()
            serverHistory?.cancelTrackRequests()
            cancelRollUp()

            scheduledLandmarkRebuild?.cancel()
            scheduledLandmarkRebuild = nil
            interruptRuler()
            pause()
        }
    }

    func reload() {
        guard consumerActive else {
            needsReload = true
            return
        }
        guard !isRulerInteracting, !isPlaying, rollUp == nil else {
            needsReload = true
            return
        }
        if loading {
            needsReload = true
            return
        }
        reloadQueuedHistory()
        let fullSnapshot = needsFullSnapshot
        needsFullSnapshot = false
        needsReload = false
        loading = true
        pointLoader(fullSnapshot ? 0 : lastLoadedID) { [weak self] incoming in
            guard let self else { return }
            guard self.consumerActive else {
                self.loading = false
                self.needsReload = true
                self.needsFullSnapshot = self.needsFullSnapshot || fullSnapshot
                return
            }
            guard !self.isRulerInteracting, !self.isPlaying, self.rollUp == nil else {
                self.loading = false
                self.needsReload = true
                self.needsFullSnapshot = self.needsFullSnapshot || fullSnapshot
                return
            }
            // Expiry shifts every index, so landmarks rebuild at once, but only after the new points are in.
            let expired = self.expireOldPoints(force: false, rebuildingLandmarks: false)
            let selectedID = self.selectedPoint?.id
            let cutoff = self.clock().addingTimeInterval(-self.retentionInterval)
            let ordered = self.unique(incoming.filter { $0.timestamp >= cutoff })
            self.lastLoadedID = max(self.lastLoadedID, incoming.map(\.id).max() ?? 0)
            if self.usesServerProjection {
                if fullSnapshot { self.phonePoints = self.unique(ordered + self.phonePoints) }
                else if !ordered.isEmpty {
                    self.addingPhonePoints = true
                    self.phonePoints = self.merging(ordered, into: self.phonePoints)
                    self.addingPhonePoints = false
                }
            } else {
                if fullSnapshot {
                    self.points = self.unique(ordered + self.points)
                    self.lastPrefetchIndex = nil
                    if let selectedID { self.selectedIndex = self.points.firstIndex { $0.id == selectedID } }
                    else { self.selectedIndex = nil }
                    let retained = Set(self.points.map(\.id))
                    self.payloadCache = self.payloadCache.filter { retained.contains($0.key) }
                    if self.selectedIndex == nil { self.payload = nil }
                    else { self.loadSelectedPayload() }
                } else {
                    self.appendIncremental(ordered, selectedID: selectedID)
                }
                if fullSnapshot || !ordered.isEmpty {
                    self.phonePoints = self.points
                    self.pointsRevision &+= 1
                    self.rebasePlaybackPosition()
                    if fullSnapshot, self.rulerPosition != nil, !self.awaitingHistory, let pose = self.renderPose {
                        self.rulerPosition = Double(self.points.count) - pose.position
                    }
                }
                if self.isBrowsing && self.selectedIndex == nil && !self.points.isEmpty && !self.navigationPending {
                    self.selectNearest(to: self.rulerTime ?? self.points.last!.timestamp)
                }
            }
            let places = self.placesProvider()
            self.requestPhoneStopNames()
            let contextChanged = places != self.landmarkPlaces
                || self.landmarkCalendar != Calendar.current || self.landmarkLocale != Locale.current
            if fullSnapshot || !ordered.isEmpty || contextChanged || expired {
                self.rebuildLandmarks(places: places, promptly: fullSnapshot || contextChanged || expired || self.points.isEmpty)
            }
            self.prefetchPayloads(around: self.selectedIndex ?? max(0, self.points.count - 1))
            self.loading = false
            self.flushDeferredReload()
        }
    }

    private func rebuildLandmarks(places: [WifiPlace]? = nil, promptly: Bool = true) {
        needsLandmarkRebuild = true
        let now = landmarkClock()
        if !promptly, let lastLandmarkBuild {
            let delay = lastLandmarkBuild + 30 - now
            if delay > 0 {
                if scheduledLandmarkRebuild == nil, consumerActive {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.scheduledLandmarkRebuild = nil
                        self.flushLandmarkRebuild()
                    }
                    scheduledLandmarkRebuild = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
                return
            }
        }
        scheduledLandmarkRebuild?.cancel()
        scheduledLandmarkRebuild = nil
        needsLandmarkRebuild = false
        lastLandmarkBuild = now
        if usesServerProjection { rebuildServerProjection(); return }
        if serverSnapshot.stopNames != DawarichStopNames() { rebuildStopNameLandmarks(preservingAxis: false); return }
        let places = places ?? placesProvider()
        let calendar = Calendar.current
        let locale = Locale.current
        landmarkPlaces = places
        landmarkCalendar = calendar
        landmarkLocale = locale
        landmarkGeneration &+= 1
        pendingLandmarks = nil
        let generation = landmarkGeneration
        let revision = pointsRevision
        // Value copies and an immutable timeline belong to this generation even if points change.
        let points = points
        let timeline = timeline
        landmarkBuilder(points, timeline, places, calendar, locale) { [weak self] result in
            guard let self, self.landmarkGeneration == generation else { return }
            if self.isRulerInteracting { self.pendingLandmarks = (generation, revision, result) }
            else {
                self.landmarks = result
                self.landmarkPointsRevision = revision
                if self.navigationPending { self.applyNavigationRequest() }
            }
        }
    }

    private func publishPendingLandmarks() {
        publishNamedLandmarks()
        guard let pendingLandmarks else { return }
        self.pendingLandmarks = nil
        if pendingLandmarks.generation == landmarkGeneration {
            landmarks = pendingLandmarks.value
            landmarkPointsRevision = pendingLandmarks.revision
            if navigationPending { applyNavigationRequest() }
        }
    }

    func applyStopNames(_ names: DawarichStopNames, completion: (() -> Void)? = nil) {
        guard serverSnapshot.stopNames != names else { completion?(); return }
        serverSnapshot.stopNames = names
        let flightsChanged = flights != names.flights
        if flightsChanged { flights = names.flights }
        guard consumerActive else { needsLandmarkRebuild = true; completion?(); return }
        // Flights also break the route and playback across them, which only the full projection builds.
        if flightsChanged, serverSnapshot.firstDay != nil { applyServerHistory(serverSnapshot, completion: completion); return }
        rebuildStopNameLandmarks(completion: completion)
    }

    private func requestPhoneStopNames() {
        guard !hasServerHistory || serverResolution == .points else {
            serverHistory?.requestStopNames(in: nil, source: .phoneNames)
            return
        }
        guard let first = phonePoints.first, let last = phonePoints.last else { return }
        serverHistory?.requestStopNames(in: first.timestamp...last.timestamp, source: .phoneNames)
    }

    private func rebuildStopNameLandmarks(preservingAxis: Bool = true, completion: (() -> Void)? = nil) {
        landmarkGeneration &+= 1
        pendingLandmarks = nil; pendingNamedLandmarks = nil
        let generation = landmarkGeneration, revision = pointsRevision
        let points = points, timeline = timeline, places = placesProvider(), ruler = serverRuler
        let reuseAxis = preservingAxis && landmarkPointsRevision == revision
        let axis = reuseAxis ? landmarks.rulerAxis : nil
        let rulerAxis = reuseAxis ? serverRulerLandmarks?.rulerAxis : nil
        let names = serverSnapshot.stopNames, calendar = serverSnapshot.calendar, locale = Locale.current
        landmarkPlaces = places; landmarkCalendar = Calendar.current; landmarkLocale = locale
        serverProjectionQueue.addOperation { [weak self] in
            let value = HistoryLandmarks(points: points, timeline: timeline, places: places,
                calendar: calendar, locale: locale,
                timeDetailDays: ruler == nil ? nil : Set(points.map { calendar.startOfDay(for: $0.timestamp) }),
                stopNames: names, axis: axis)
            let rulerValue = ruler.map { HistoryLandmarks(points: points, timeline: timeline, places: places,
                calendar: calendar, locale: locale, ruler: $0, stopNames: names, axis: rulerAxis) }
            DispatchQueue.main.async {
                defer { completion?() }
                guard let self, self.landmarkGeneration == generation, self.pointsRevision == revision else { return }
                self.pendingNamedLandmarks = (generation, revision, value, rulerValue)
                self.publishNamedLandmarks()
            }
        }
    }

    private func publishNamedLandmarks() {
        guard consumerActive, !isRulerInteracting, !isPlaying, let pending = pendingNamedLandmarks else { return }
        pendingNamedLandmarks = nil
        guard pending.generation == landmarkGeneration, pending.revision == pointsRevision else { return }
        // Names replace presentation caches only: no selection, camera, point revision or scale writes.
        landmarks = pending.value
        serverRulerLandmarks = pending.ruler
        landmarkPointsRevision = pending.revision
        if navigationPending { applyNavigationRequest() }
    }

    // Go To lists every stretch, so opening it does not wait for the coalesced build.
    func refreshLandmarks() {
        guard needsLandmarkRebuild, consumerActive, !isRulerInteracting, !isPlaying, !loading, !expiring else { return }
        rebuildLandmarks()
    }

    private func flushLandmarkRebuild() {
        guard needsLandmarkRebuild, consumerActive, !isRulerInteracting, !isPlaying, !loading, !expiring else { return }
        rebuildLandmarks(promptly: false)
    }

    private func unique(_ incoming: [RecordedLocation]) -> [RecordedLocation] {
        var seen = Set<Int64>()
        var result: [RecordedLocation] = []
        result.reserveCapacity(incoming.count)
        for point in incoming where seen.insert(point.id).inserted { result.append(point) }
        return result.sorted(by: Self.precedes)
    }

    private func appendIncremental(_ incoming: [RecordedLocation], selectedID: Int64?) {
        guard !incoming.isEmpty else { return }
        if points.isEmpty {
            interruptRuler()
            points = incoming
            return
        }
        guard let first = incoming.first, let last = points.last, Self.precedes(first, last) else {
            points.append(contentsOf: incoming)
            if let position = rulerPosition { rulerPosition = position + Double(incoming.count) }
            return
        }
        points = merging(incoming, into: points)
        interruptRuler()
        if let selectedID { self.selectedIndex = points.firstIndex { $0.id == selectedID } }
    }

    private func merging(_ incoming: [RecordedLocation], into points: [RecordedLocation]) -> [RecordedLocation] {
        guard let first = incoming.first, let last = points.last else { return points + incoming }
        guard Self.precedes(first, last) else { return points + incoming }
        var merged: [RecordedLocation] = []
        merged.reserveCapacity(points.count + incoming.count)
        var i = 0
        var j = 0
        while i < points.count && j < incoming.count {
            if Self.precedes(incoming[j], points[i]) {
                merged.append(incoming[j]); j += 1
            } else {
                merged.append(points[i]); i += 1
            }
        }
        merged.append(contentsOf: points[i...])
        merged.append(contentsOf: incoming[j...])
        return merged
    }

    private func flushDeferredReload() {
        guard consumerActive, !isRulerInteracting, !isPlaying, rollUp == nil, !loading, !expiring else { return }
        publishNamedLandmarks()
        if let result = pendingServerResult { pendingServerResult = nil; publishServerResult(result) }
        if needsReload || needsFullSnapshot {
            needsReload = false
            reload()
        } else {
            flushLandmarkRebuild()
        }
    }

    private static func precedes(_ lhs: RecordedLocation, _ rhs: RecordedLocation) -> Bool {
        lhs.timestamp == rhs.timestamp ? lhs.id < rhs.id : lhs.timestamp < rhs.timestamp
    }

    func retentionDidChange() {
        retentionRevision &+= 1
        needsFullSnapshot = true
        needsReload = true
        expireOldPoints(force: true)
        flushDeferredReload()
    }

    func expireOldPoints() {
        // Expiry shifts every index; a roll lasts two seconds, and the next minute's check catches up.
        guard rollUp == nil else { return }
        expireOldPoints(force: false)
    }

    @discardableResult
    private func expireOldPoints(force: Bool, rebuildingLandmarks: Bool = true) -> Bool {
        guard force || consumerActive else { return false }
        let now = clock()
        guard force || now.timeIntervalSince(lastExpiration) >= 60 else { return false }
        lastExpiration = now
        expiring = true
        defer {
            expiring = false
            flushDeferredReload()
        }
        let cutoff = now.addingTimeInterval(-retentionInterval)
        guard let first = phonePoints.first, first.timestamp < cutoff else { return false }
        phonePoints.removeAll { $0.timestamp < cutoff }
        if usesServerProjection {
            if rebuildingLandmarks { rebuildLandmarks() }
            return true
        }
        let selectedID = selectedPoint?.id
        let previousIndex = selectedIndex
        let previousCount = points.count
        points.removeAll { $0.id >= 0 && $0.timestamp < cutoff }
        guard points.count != previousCount else { return false }
        pointsRevision &+= 1
        if rebuildingLandmarks { rebuildLandmarks() }
        lastPrefetchIndex = nil
        let retained = Set(points.map(\.id))
        payloadCache = payloadCache.filter { retained.contains($0.key) }
        interruptRuler()
        if let playbackTime, let first = points.first,
           playbackTime < first.timestamp.timeIntervalSince1970 {
            pause()
            self.playbackTime = nil
            playbackFraction = 0
        }
        if let selectedID, let previousIndex {
            if let matchingIndex = points.firstIndex(where: { $0.id == selectedID }) {
                self.selectedIndex = matchingIndex
            } else {
                self.selectedIndex = points.isEmpty ? nil : min(previousIndex, points.count - 1)
                rulerTime = selectedPoint?.timestamp
                playbackFraction = 0
                playbackTime = nil
                pause()
            }
            loadSelectedPayload()
        }
        if points.isEmpty {
            pause()
            playbackTime = nil
            playbackFraction = 0
            renderPose = nil
        } else if !isPlaying, let selectedPoint {
            if playbackTime != nil {
                rebasePlaybackPosition()
            } else {
                let coordinate = ReplayCoordinate(selectedPoint.coordinate)
                renderPose = ReplayPose(position: Double(selectedIndex ?? 0), coordinate: coordinate)
            }
        }
        return true
    }

    func scrub(to time: Date) {
        if !publishingServerResult { cameraIntentRevision &+= 1 }
        cancelNavigationRequest()
        if let ruler = serverRuler {
            interruptRuler(); pause(); isBrowsing = true
            rulerPosition = Double(ruler.count) - ruler.index(at: time)
            selectServerTime(time); requestServerDays()
            return
        }
        interruptRuler()
        let wasBrowsing = isBrowsing
        pause()
        playbackTime = nil
        playbackFraction = 0
        if !isBrowsing { isBrowsing = true }
        rulerTime = time
        guard !points.isEmpty else {
            if !wasBrowsing { reload() }
            return
        }
        selectNearest(to: time)
    }

    func scrub(pointAt index: Int) {
        if !isBrowsing { isBrowsing = true }
        select(index)
    }

    func beginRulerInteraction() {
        stopRollUp()
        cameraIntentRevision &+= 1
        cancelNavigationRequest()
        rulerFrameRange = nil
        replayFrameGeneration &+= 1
        replayFrame = nil
        if !isRulerInteracting { isRulerInteracting = true }
        stopPlayback()
        requestServerDays()
    }

    func navigateRuler(to position: Double, liveEdge: Date) {
        travelDirection = 0
        scrub(rulerPosition: position, liveEdge: liveEdge)
        // Navigation asks the camera to fly directly to its destination, not chase a scrub pose.
        stopScrubPresentation(sendFinal: false)
        rulerNavigationRevision &+= 1
    }

    func setRulerHold(_ hold: ReplayRulerHold) {
        rulerHoldCancelled = false
        let hold = mapRulerHold(hold)
        if rulerHold != hold { rulerHold = hold }
    }

    func endRulerInteraction(cancelled: Bool = true) {
        if cancelled { stopScrubPresentation() }
        let wasHolding = rulerHold != nil
        rulerHoldCancelled = cancelled
        rulerHold = nil
        if isRulerInteracting { isRulerInteracting = false }
        publishPendingLandmarks()
        if let result = pendingServerResult { pendingServerResult = nil; publishServerResult(result) }
        refreshReplayFrame()
        requestServerDays()
        if wasHolding { loadSelectedPayload() }
        flushDeferredReload()
    }

    // A tap on a drawer control stops a coasting ruler where it is, as a touch on any scrolling view does, so
    // what the control opens can resize the drawer at once rather than when the momentum runs out.
    func stopRuler() {
        guard isRulerInteracting, rulerHold == nil else { return }
        // Its own counter: the ruler's frames hand the interaction revision straight back, so a change there can
        // be taken up by a scroll frame before the ruler is configured and lost.
        rulerStopRevision &+= 1
        endRulerInteraction(cancelled: false)
    }

    func endRulerInteraction(at position: Double, onLive: () -> Void) {
        if position <= 0 { onLive() }
        endRulerInteraction(cancelled: false)
    }

    func scrub(rulerPosition position: Double, liveEdge: Date) {
        // A drag held against the Live edge has not left Live.
        if position <= 0, !isBrowsing { return }
        if let ruler = serverRuler {
            stopPlayback(); isBrowsing = true
            let bounded = min(Double(ruler.count), max(0, position))
            rulerPosition = bounded
            let index = Double(ruler.count) - bounded
            if let time = ruler.time(at: index) { selectServerTime(time, rulerIndex: index) }
            requestServerDays()
            return
        }
        pause()
        if !isBrowsing { isBrowsing = true }
        let position = min(Double(points.isEmpty ? 48 : points.count), max(0, position))
        rulerPosition = position
        guard !points.isEmpty else {
            rulerTime = liveEdge.addingTimeInterval(-retentionInterval * position / 48)
            return
        }
        let fractionalIndex = min(Double(points.count - 1), max(0, Double(points.count) - position))
        let index = Int(floor(fractionalIndex))
        let fraction = fractionalIndex - Double(index)
        showPlaybackPosition(index: index, fraction: fraction)
        if position < 1 {
            rulerTime = liveEdge.addingTimeInterval(points[index].timestamp.timeIntervalSince(liveEdge) * position)
        }
    }

    private func rebasePlaybackPosition() {
        guard let selectedIndex, points.indices.contains(selectedIndex) else { return }
        guard let playbackTime else {
            renderPose = ReplayPose(position: Double(selectedIndex),
                                    coordinate: ReplayCoordinate(points[selectedIndex].coordinate))
            return
        }
        if points.indices.contains(selectedIndex + 1),
           points[selectedIndex].timestamp.timeIntervalSince1970 == playbackTime,
           points[selectedIndex + 1].timestamp == points[selectedIndex].timestamp {
            showPlaybackPosition(index: selectedIndex, fraction: playbackFraction)
            return
        }
        let index = index(at: playbackTime)
        let duration = points.indices.contains(index + 1)
            ? points[index + 1].timestamp.timeIntervalSince(points[index].timestamp) : 0
        let fraction = duration > 0
            ? min(1, max(0, (playbackTime - points[index].timestamp.timeIntervalSince1970) / duration)) : 0
        showPlaybackPosition(index: index, fraction: fraction)
    }

    private func showPlaybackPosition(index: Int, fraction: Double) {
        playbackFraction = fraction
        setSelection(index)
        let point = points[index]
        let start = ReplayCoordinate(point.coordinate)
        let target: ReplayCoordinate
        let current: TimeInterval
        if points.indices.contains(index + 1) {
            current = point.timestamp.timeIntervalSince1970
                + points[index + 1].timestamp.timeIntervalSince(point.timestamp) * fraction
            if isPlaying, let stay = timeline.stay(during: index) {
                // Thousands of wandering fixes pass in a second or two; glide so the pin and camera hold steady.
                let progress = (Double(index - stay.start) + fraction) / Double(stay.end - stay.start)
                target = ReplayCoordinate(points[stay.start].coordinate)
                    .interpolated(to: ReplayCoordinate(points[stay.end].coordinate), fraction: progress)
            } else {
                target = .along(start, ReplayCoordinate(points[index + 1].coordinate), fraction: fraction,
                                flight: flightEdges.contains(index + 1))
            }
        } else {
            current = point.timestamp.timeIntervalSince1970
            target = start
        }
        playbackTime = current
        rulerTime = Date(timeIntervalSince1970: current)
        renderPose = ReplayPose(position: Double(index) + fraction, coordinate: target)
        if index == points.count - 1 { pause() }
    }

    private func interruptRuler() {
        stopRollUp()
        stopScrubPresentation()
        rulerFrameRange = nil
        replayFrameGeneration &+= 1
        replayFrame = nil
        rulerInteractionRevision &+= 1
        rulerHoldCancelled = true
        rulerHold = nil
        isRulerInteracting = false
        publishPendingLandmarks()
        rulerPosition = nil
    }

    func returnToLive() {
        cancelNavigationRequest()
        interruptRuler()
        pause()
        highlightedTrip = nil
        pinnedPhoto = nil
        pinnedPlace = nil
        pendingPlay = false
        rulerStep = 1
        travelDirection = 0
        isBrowsing = false
        selectedIndex = nil
        payload = nil
        playbackTime = nil
        playbackFraction = 0
        renderPose = nil
        rulerTime = nil
        requestServerDays()
    }

    // The stretch a roll up to Live would run from the needle, or nil when Live should return as it always has.
    func rollUpPlan(reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
                    voiceOver: Bool = UIAccessibility.isVoiceOverRunning) -> ReplayRollUp? {
        guard isBrowsing, consumerActive, !navigationPending, !awaitingHistory, rulerHold == nil,
              let pose = storedRenderPose else { return nil }
        return ReplayRollUp.plan(points: points, from: pose.position, timeline: timeline, breaks: routeBreaks,
                                 phoneStart: serverRuler?.phoneStart, reduceMotion: reduceMotion, voiceOver: voiceOver)
    }

    // Starts a roll when the stretch qualifies and `fits` accepts its fixes and the live location on the map. The
    // map then fits them and reports through `receiveRollUp`; the marker stays at the needle until it does.
    @discardableResult
    func beginRollUp(live: ReplayCoordinate?, reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
                     voiceOver: Bool = UIAccessibility.isVoiceOverRunning,
                     fits: ([CLLocationCoordinate2D]) -> Bool = { _ in true }) -> Bool {
        stopRollUp()
        guard let plan = rollUpPlan(reduceMotion: reduceMotion, voiceOver: voiceOver) else { return false }
        guard fits(points[plan.range].map(\.coordinate) + (live.map { [$0.coordinate] } ?? [])) else { return false }
        stopPlayback()
        pendingPlay = false
        interruptRuler()
        rollUpCount &+= 1
        rollUp = RollUp(id: rollUpCount, plan: plan, live: live, phase: .fitting)
        // The fit's flight lasts at most two seconds, then the render wait; a map that never reports gives way.
        watchRollUp(for: 3.5)
        return true
    }

    func receiveRollUp(_ event: RollUpEvent) {
        guard var roll = rollUp else { return }
        switch event {
        case .rendered(let id):
            guard roll.id == id, roll.phase == .fitting else { return }
            guard consumerActive, !UIAccessibility.isReduceMotionEnabled else { cancelRollUp(); return }
            rollUpWatchdog?.cancel()
            rollUpWatchdog = nil
            roll.phase = .rolling
            rollUp = roll
            startRollUpLink()
        case .unrendered(let id):
            guard roll.id == id, roll.phase == .fitting else { return }
            cancelRollUp()
        case .landed(let id):
            guard roll.id == id, roll.phase == .landing else { return }
            cancelRollUp()
        }
    }

    // Stops a roll where the marker is, leaving the needle there to browse from.
    func stopRollUp() {
        rollUpWatchdog?.cancel()
        rollUpWatchdog = nil
        guard rollUp != nil else { return }
        stopRollUpLink()
        rollUp = nil
        // Reloads and publications waited for the roll; they follow it.
        DispatchQueue.main.async { [weak self] in self?.flushDeferredReload() }
    }

    // Gives way to the normal Live return.
    private func cancelRollUp() {
        guard rollUp != nil else { return }
        stopRollUp()
        rollUpLiveRequest &+= 1
    }

    private func watchRollUp(for seconds: TimeInterval) {
        rollUpWatchdog?.cancel()
        guard let id = rollUp?.id else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.rollUp?.id == id else { return }
            self.cancelRollUp()
        }
        rollUpWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func startRollUpLink() {
        stopRollUpLink()
        let target = HistoryRollUpFrameTarget(model: self)
        let link = CADisplayLink(target: target, selector: #selector(HistoryRollUpFrameTarget.frame(_:)))
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.screen
        let maximum = Float(screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        rollUpLink = link
    }

    private func stopRollUpLink() {
        rollUpStart = nil
        guard let rollUpLink else { return }
        rollUpLink.invalidate()
        self.rollUpLink = nil
        // SwiftUI may not have seen the last frames.
        withMutation(keyPath: \.playbackTime) {}
        withMutation(keyPath: \.renderPose) {}
        withMutation(keyPath: \.rulerTime) {}
        withMutation(keyPath: \.playbackFraction) {}
    }

    // Each frame takes playback's path: the map and ruler follow `poseChannel`, and SwiftUI hears only of a new
    // point or minute. The clock starts on the first frame.
    func advanceRollUpFrame(at timestamp: CFTimeInterval) {
        guard var roll = rollUp, roll.phase == .rolling else { stopRollUpLink(); return }
        guard consumerActive, roll.plan.end == points.count - 1, !UIAccessibility.isReduceMotionEnabled else {
            cancelRollUp()
            return
        }
        let start = rollUpStart ?? timestamp
        rollUpStart = start
        let elapsed = timestamp - start
        let position = roll.plan.position(at: elapsed)
        let index = min(points.count - 1, max(0, Int(floor(position))))
        quietFrames = true
        showPlaybackPosition(index: index, fraction: position - Double(index))
        quietFrames = false
        if let storedRenderPose { poseChannel.send(.init(pose: storedRenderPose, accuracy: playbackAccuracy)) }
        guard elapsed >= roll.plan.duration else { return }
        stopRollUpLink()
        roll.phase = .landing
        rollUp = roll
        // The map shrinks the marker into the live dot and reports; without it, Live follows anyway.
        watchRollUp(for: ReplayRollUp.shrinkDuration + 1)
    }

    func select(_ index: Int) {
        if !publishingServerResult { cameraIntentRevision &+= 1 }
        cancelNavigationRequest()
        interruptRuler()
        pause()
        playbackTime = nil
        playbackFraction = 0
        setSelection(index)
        if let selectedPoint {
            rulerTime = selectedPoint.timestamp
            let coordinate = ReplayCoordinate(selectedPoint.coordinate)
            renderPose = ReplayPose(position: Double(selectedIndex ?? 0), coordinate: coordinate)
        }
        if serverRuler != nil { requestServerDays() }
    }

    func stopBoundary(_ direction: Int) -> HistoryStopBoundary? {
        landmarks.boundary(from: selectedIndex == nil ? Double(points.count) : playbackIndex,
                           direction: direction, pointCount: points.count)
    }

    func jumpToStop(_ direction: Int) {
        guard let target = stopBoundary(direction) else { return }
        scrub(pointAt: target.index)
    }

    func goTo(_ time: Date) {
        stopRollUp()
        if let ruler = serverRuler {
            if time >= ruler.phoneStart, let index = landmarks.nearestPoint(to: time, pointCount: points.count) {
                scrub(pointAt: index)
            } else if let window = serverSnapshot.coverage(on: serverSnapshot.calendar.startOfDay(for: time))
                .first(where: { $0.contains(time) }),
                      let index = landmarks.nearestPoint(to: time, pointCount: points.count) {
                let first = HistoryLandmarks.lowerBound(points.count) { points[$0].timestamp >= window.start }
                let end = HistoryLandmarks.lowerBound(points.count) { points[$0].timestamp >= window.end }
                if first < end { scrub(pointAt: min(end - 1, max(first, index))) }
                else { scrub(to: time) }
            } else { scrub(to: time) }
            return
        }
        if serverSnapshot.firstDay != nil {
            isBrowsing = true; rulerTime = time; selectedIndex = nil; renderPose = nil
            return
        }
        guard let index = landmarks.nearestPoint(to: time, pointCount: points.count) else { return }
        scrub(pointAt: index)
    }

    func navigate(to request: HistoryNavigationRequest, waitForServer: Bool = false) {
        stopRollUp()
        cancelNavigationRequest()
        navigationRequest = request
        navigationPending = true
        navigationWaitsForServer = waitForServer
        highlightedTrip = request.trip
        pinnedPhoto = request.photo
        pinnedPlace = request.place
        pause()
        if !applyNavigationRequest() { reload() }
    }

    @discardableResult func applyNavigationRequest() -> Bool {
        guard let request = navigationRequest else { return false }
        applyingNavigation = true
        defer { applyingNavigation = false }
        let range = request.trip ?? request.interval.map { $0.start...$0.end.addingTimeInterval(-0.001) } ?? request.date...request.date
        let phoneStart = points.first(where: { $0.id >= 0 })?.timestamp ?? clock().addingTimeInterval(-retentionInterval)
        if navigationWaitsForServer, firstServerDay == nil, range.lowerBound < phoneStart {
            isBrowsing = true
            rulerTime = request.date
            selectedIndex = nil; renderPose = nil; payload = nil
            return false
        }
        if let remote = serverRange(in: range) {
            let resolution = request.trip != nil ? .points
                : ServerHistoryResolution(visibleSeconds: remote.upperBound.timeIntervalSince(remote.lowerBound))
            requestDays(remote, source: .navigation, needle: request.date, resolution: resolution)
            let calendar = serverSnapshot.calendar
            var day = calendar.startOfDay(for: remote.lowerBound)
            let last = calendar.startOfDay(for: remote.upperBound)
            var ready = true
            while day <= last {
                if resolution == .points {
                    let summary = serverDaySummary(on: day)
                    let empty = summary?.hasSummary == true && summary?.pointCount == 0
                    // A trip fits the map to its whole route, so every part of it has to be here first.
                    let covered = request.trip == nil ? projectedSnapshot.contains(request.date)
                        : projectedSnapshot.covers(remote, on: day)
                    if !covered, !empty { ready = false }
                } else {
                    let summary = serverDaySummary(on: day)
                    if summary?.hasSummary != true { ready = false }
                    else if resolution == .days, summary?.pointCount != 0,
                            !(summary?.state == .loaded && serverSnapshot.points[day] != nil),
                            serverSnapshot.tracks[day] == nil { ready = false }
                }
                day = calendar.date(byAdding: .day, value: 1, to: day)!
            }
            if !ready || serverRuler == nil {
                navigationPending = true
                isBrowsing = true
                rulerTime = request.date
                rulerPosition = serverRuler.map { Double($0.count) - $0.index(at: request.date) }
                selectedIndex = nil; renderPose = nil; payload = nil
                return false
            }
        }
        guard (!points.isEmpty || (request.interval != nil && serverRuler != nil)),
              landmarks.timestamps.count == points.count else { return false }
        navigationPending = false
        requestDays(nil, source: .navigation)
        if let interval = request.interval {
            fitRuler(HistoryRulerStretch(range: 0...0, title: request.date.formatted(.dateTime.month(.wide).year()),
                                        timeRange: interval.start...interval.end.addingTimeInterval(-0.001), frame: .month))
        } else {
            if serverRange(in: request.date...request.date) != nil { setRulerStep(1) }
            goTo(request.date)
        }
        if request.trip != nil { tripArrivals &+= 1 }
        return true
    }

    private func cancelNavigationRequest() {
        guard !applyingNavigation, navigationRequest != nil || navigationPending else { return }
        navigationRequest = nil
        navigationPending = false
        navigationWaitsForServer = false
        requestDays(nil, source: .navigation)
    }

    func unpinPhoto() { pinnedPhoto = nil }
    func releasePlace() { if holdsPlace { cancelNavigationRequest() } }

    /// The oldest moment a trip can open at: the phone's history, or the server's when it reaches further back.
    var replayableSince: Date? {
        guard let first = landmarks.timestamps.first else { return nil }
        return min(first, firstServerDay ?? first)
    }

    func tripNeedsServer(_ trip: ClosedRange<Date>) -> Bool {
        guard firstServerDay != nil else { return false }
        return trip.lowerBound < (phonePoints.first?.timestamp ?? clock().addingTimeInterval(-retentionInterval))
    }

    func showTrip(_ trip: ClosedRange<Date>) {
        cancelNavigationRequest()
        pinnedPhoto = nil
        pinnedPlace = nil
        highlightedTrip = trip
        goTo(trip.lowerBound)
    }

    // Points stay in time order, so the trip's fixes are one run found by its start and end.
    var highlightedRange: ClosedRange<Int>? {
        guard let trip = highlightedTrip else { return nil }
        func first(after date: Date, inclusive: Bool) -> Int {
            var lower = 0, upper = points.count
            while lower < upper {
                let middle = (lower + upper) / 2
                let before = inclusive ? points[middle].timestamp < date : points[middle].timestamp <= date
                if before { lower = middle + 1 } else { upper = middle }
            }
            return lower
        }
        let start = first(after: trip.lowerBound, inclusive: true)
        let end = first(after: trip.upperBound, inclusive: false) - 1
        return start <= end ? start...end : nil
    }

    // What the map fits for an opened trip. A trip with no fix of its own, such as one that never moved, fits the
    // fix nearest its start rather than the whole history.
    var highlightedFitRange: ClosedRange<Int>? {
        if let range = highlightedRange { return range }
        guard let trip = highlightedTrip,
              let index = landmarks.nearestPoint(to: trip.lowerBound, pointCount: points.count) else { return nil }
        return index...index
    }

    /// The first fix of the local day holding the newest one, or of the day before when the newest day holds
    /// only that fix, so there is something to play.
    nonisolated static func replayRestartIndex(count: Int, calendar: Calendar = .current,
                                               timestamp: (Int) -> Date) -> Int {
        guard count > 1 else { return 0 }
        let last = count - 1
        func firstIndex(atOrAfter date: Date) -> Int {
            var low = 0, high = last
            while low < high {
                let mid = (low + high) / 2
                if timestamp(mid) < date { low = mid + 1 } else { high = mid }
            }
            return low
        }
        let index = firstIndex(atOrAfter: calendar.startOfDay(for: timestamp(last)))
        guard index >= last else { return index }
        return min(firstIndex(atOrAfter: calendar.startOfDay(for: timestamp(last - 1))), last - 1)
    }

    func togglePlayback() {
        stopRollUp()
        if serverRuler != nil, !isPlaying {
            if serverResolution != .points { setRulerStep(1) }
            requestServerDays()
            if selectedPoint == nil, isBrowsing { pendingPlay = true; return }
        }
        interruptRuler()
        if isPlaying {
            pause()
            return
        }
        guard consumerActive, points.count > 1 else { return }
        if !isBrowsing { isBrowsing = true }
        if selectedIndex == nil || selectedIndex == points.count - 1 {
            // Playing again from the end starts that day over: the oldest stored fix could be a week back.
            let points = points
            let start = Self.replayRestartIndex(count: points.count) { points[$0].timestamp }
            playbackTime = nil
            playbackFraction = 0
            setSelection(start)
            rulerTime = points[start].timestamp
            renderPose = ReplayPose(position: Double(start), coordinate: ReplayCoordinate(points[start].coordinate))
        }
        guard let selectedPoint else { return }
        if playbackTime == nil { playbackTime = selectedPoint.timestamp.timeIntervalSince1970 }
        let coordinate = ReplayCoordinate(selectedPoint.coordinate)
        if renderPose == nil {
            renderPose = ReplayPose(position: Double(selectedIndex ?? 0) + playbackFraction, coordinate: coordinate)
        }
        isPlaying = true
        lastAdvance = 0
        startDisplayLink()
    }

    private func stopPlayback() {
        guard isPlaying || displayLink != nil else { return }
        quietFrames = false
        displayLink?.invalidate()
        displayLink = nil
        isPlaying = false
        // SwiftUI may not have seen the last frames.
        withMutation(keyPath: \.playbackTime) {}
        withMutation(keyPath: \.renderPose) {}
        withMutation(keyPath: \.rulerTime) {}
        withMutation(keyPath: \.playbackFraction) {}
    }

    private func publish<Value>(_ keyPath: KeyPath<HistoryPlaybackModel, Value>, _ change: () -> Void) {
        if quietFrames { change() } else { withMutation(keyPath: keyPath, change) }
    }

    func pause() {
        stopPlayback()
        flushDeferredReload()
    }

    private func updateScrubPresentation(to pose: ReplayPose?) {
        guard consumerActive, isRulerInteracting, !isPlaying, !UIAccessibility.isReduceMotionEnabled,
              let pose, let previous = scrubPose ?? storedRenderPose,
              scrubMotion == nil || scrubRevision == pointsRevision else {
            stopScrubPresentation(sendFinal: false)
            return
        }
        if !ReplayScrubMotion.glides(from: previous.position, to: pose.position, breaks: loadingBreaks) {
            stopScrubPresentation(sendFinal: false)
            return
        }
        guard previous.position != pose.position else { return }
        let now = CACurrentMediaTime()
        if scrubMotion == nil { scrubMotion = ReplayScrubMotion(position: previous.position, at: now) }
        scrubMotion?.retarget(pose.position, at: now)
        scrubPose = previous
        scrubRevision = pointsRevision
        guard scrubLink == nil else { return }
        let target = HistoryScrubFrameTarget(model: self)
        let link = CADisplayLink(target: target, selector: #selector(HistoryScrubFrameTarget.frame(_:)))
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.screen
        let maximum = Float(screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        scrubLink = link
    }

    func advanceScrubFrame(at timestamp: CFTimeInterval) {
        guard consumerActive, !UIAccessibility.isReduceMotionEnabled, scrubRevision == pointsRevision,
              var motion = scrubMotion, !points.isEmpty else {
            stopScrubPresentation()
            return
        }
        motion.advance(at: timestamp)
        scrubMotion = motion
        let index = min(points.count - 1, max(0, Int(motion.position)))
        let next = min(points.count - 1, index + 1)
        let start = ReplayCoordinate(points[index].coordinate)
        let end = ReplayCoordinate(points[next].coordinate)
        let pose = ReplayPose(position: motion.position,
                              coordinate: .along(start, end, fraction: motion.position - Double(index),
                                                 flight: flightEdges.contains(index + 1)))
        scrubPose = pose
        poseChannel.send(.init(pose: pose, accuracy: accuracy(for: pose), updatesRuler: false))
        if motion.settled { stopScrubPresentation() }
    }

    private func stopScrubPresentation(sendFinal: Bool = true) {
        let wasMoving = scrubMotion != nil
        scrubLink?.invalidate()
        scrubLink = nil
        scrubMotion = nil
        scrubPose = nil
        if sendFinal, wasMoving, let storedRenderPose {
            poseChannel.send(.init(pose: storedRenderPose, accuracy: playbackAccuracy, updatesRuler: false))
        }
    }

    private func startDisplayLink() {
        let target = HistoryPlaybackFrameTarget(model: self)
        let link = CADisplayLink(target: target, selector: #selector(HistoryPlaybackFrameTarget.frame(_:)))
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.screen
        let maximum = Float(screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    fileprivate func advancePlaybackFrame(at timestamp: CFTimeInterval) {
        guard isPlaying else { return }
        defer { lastAdvance = timestamp }
        guard lastAdvance > 0 else { return }
        quietFrames = true
        // Resume from a dropped frame instead of jumping through an unseen portion of the trip.
        advancePlayback(by: min(0.1, max(0, timestamp - lastAdvance)))
        quietFrames = false
        if isPlaying, let storedRenderPose {
            poseChannel.send(ReplayPoseChannel.Frame(pose: storedRenderPose, accuracy: playbackAccuracy))
        }
    }

    func advancePlayback(by elapsed: TimeInterval) {
        guard isPlaying, consumerActive, elapsed.isFinite, elapsed >= 0,
              var index = selectedIndex, points.indices.contains(index) else { return }
        var fraction = playbackFraction
        var remaining = elapsed
        let timeline = timeline
        while points.indices.contains(index + 1) {
            if let ruler = serverRuler {
                let current = ruler.index(at: points[index].timestamp)
                let next = ruler.index(at: points[index + 1].timestamp)
                let missing = HistoryLandmarks.lowerBound(ruler.loadingDays.count) {
                    ruler.loadingDays[$0].range.upperBound > current
                }
                if missing < ruler.loadingDays.count, ruler.loadingDays[missing].range.lowerBound < next {
                    stopPlayback()
                    let time = ruler.loadingDays[missing].startedAt ?? ruler.loadingDays[missing].day
                    rulerPosition = Double(ruler.count) - ruler.index(at: time)
                    selectServerTime(time)
                    pendingPlay = true
                    // History that arrived during playback was held back from it. Left held, playback sat at
                    // this edge until the ruler was nudged.
                    if let result = pendingServerResult { pendingServerResult = nil; publishServerResult(result) }
                    else { requestServerDays() }
                    return
                }
            }
            let duration = timeline.duration(segment: index, rate: playbackRate)
            let available = duration * (1 - fraction)
            if remaining < available {
                fraction += remaining / duration
                break
            }
            remaining -= available
            index += 1
            fraction = 0
        }
        showPlaybackPosition(index: index, fraction: fraction)
        if serverRuler != nil { requestServerDays() }
    }

    private func index(at timestamp: TimeInterval) -> Int {
        var lower = 0
        var upper = points.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if points[middle].timestamp.timeIntervalSince1970 <= timestamp {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return max(0, lower - 1)
    }

    private func selectNearest(to time: Date) {
        let previous = index(at: time.timeIntervalSince1970)
        let next = min(previous + 1, points.count - 1)
        let previousDistance = abs(points[previous].timestamp.timeIntervalSince(time))
        let nextDistance = abs(points[next].timestamp.timeIntervalSince(time))
        setSelection(nextDistance < previousDistance ? next : previous)
        if let selectedPoint {
            let coordinate = ReplayCoordinate(selectedPoint.coordinate)
            renderPose = ReplayPose(position: Double(selectedIndex ?? 0), coordinate: coordinate)
        }
    }

    private func setSelection(_ index: Int) {
        guard !points.isEmpty else { return }
        let clamped = min(points.count - 1, max(0, index))
        guard selectedIndex != clamped else { return }
        selectedIndex = clamped
        loadSelectedPayload()
    }

    private func loadSelectedPayload() {
        guard let selectedIndex, let id = selectedPoint?.id else {
            payload = nil
            return
        }
        let cached = payloadCache[id] ?? serverPayloads[id]
        if payload != cached { payload = cached }
        prefetchPayloads(around: selectedIndex)
    }

    private func prefetchPayloads(around index: Int) {
        guard consumerActive, rulerHold == nil, points.indices.contains(index) else { return }
        if payloadCache[points[index].id] != nil, let lastPrefetchIndex, abs(index - lastPrefetchIndex) < 24 { return }
        guard !payloadLoading else {
            needsPayloadReload = true
            return
        }
        let lower = max(0, index - 48)
        let upper = min(points.count, index + 49)
        let ids = points[lower..<upper].map(\.id).filter { $0 >= 0 && payloadCache[$0] == nil }
        lastPrefetchIndex = index
        guard !ids.isEmpty else { return }
        payloadLoading = true
        payloadLoader(ids) { [weak self] values in
            guard let self else { return }
            self.payloadLoading = false
            guard self.consumerActive else {
                self.needsPayloadReload = false
                return
            }
            self.payloadCache.merge(values) { _, incoming in incoming }
            if !values.isEmpty { self.payloadRevision &+= 1 }
            if self.payloadCache.count > 256 {
                let center = self.selectedIndex ?? self.points.count - 1
                let end = min(self.points.count, center + 129)
                let start = max(0, end - 256)
                let keep = Set(self.points[start..<end].map(\.id))
                self.payloadCache = self.payloadCache.filter { keep.contains($0.key) }
            }
            if let id = self.selectedPoint?.id, let value = self.payloadCache[id], self.payload != value {
                self.payload = value
            }
            if self.needsPayloadReload {
                self.needsPayloadReload = false
                self.prefetchPayloads(around: self.selectedIndex ?? max(0, self.points.count - 1))
            }
        }
    }
}

@MainActor
private final class HistoryScrubFrameTarget: NSObject {
    weak var model: HistoryPlaybackModel?
    init(model: HistoryPlaybackModel) { self.model = model }
    @objc func frame(_ link: CADisplayLink) {
        guard let model else { link.invalidate(); return }
        model.advanceScrubFrame(at: link.timestamp)
    }
}

@MainActor
private final class HistoryRollUpFrameTarget: NSObject {
    weak var model: HistoryPlaybackModel?
    init(model: HistoryPlaybackModel) { self.model = model }
    @objc func frame(_ link: CADisplayLink) {
        guard let model else { link.invalidate(); return }
        model.advanceRollUpFrame(at: link.timestamp)
    }
}

@MainActor
private final class HistoryPlaybackFrameTarget: NSObject {
    private weak var model: HistoryPlaybackModel?

    init(model: HistoryPlaybackModel) { self.model = model }

    @objc func frame(_ link: CADisplayLink) {
        guard let model else { link.invalidate(); return }
        model.advancePlaybackFrame(at: link.timestamp)
    }
}

struct HistoryPlaybackView: View {
    var history: HistoryPlaybackModel
    @State private var bridge = GLManagerBridge.shared
    @State private var showingRecord = false
    @State private var showingDetails: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var detailIconSize: CGFloat = 18

    init(history: HistoryPlaybackModel, showingDetails: Bool = false) {
        self.history = history
        _showingDetails = State(initialValue: showingDetails)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if history.points.isEmpty {
                Label("No recent locations", systemImage: "location.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                playbackControls.padding(.horizontal, 16)
                if showingDetails { pointDetails.drawerCard() }
            }
        }
        .sheet(isPresented: $showingRecord) { recordSheet }
    }

    private var playbackControls: some View {
        HStack(spacing: 8) {
            Button { history.jumpToStop(-1) } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: dynamicTypeSize.isAccessibilitySize ? 20 : 15, weight: .semibold))
                    .frame(width: DrawerMetrics.controlContent, height: DrawerMetrics.controlContent)
                    .contentShape(Rectangle())
            }
            .glassButtonStyle()
            .buttonBorderShape(.circle)
            .disabled(history.stopBoundary(-1) == nil)
            .accessibilityLabel(history.stopBoundary(-1).map { "Previous stop, \($0.accessibility)" } ?? "Previous stop")

            Button { history.togglePlayback() } label: {
                Image(systemName: history.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: DrawerMetrics.controlContent, height: DrawerMetrics.controlContent)
            }
            .glassButtonStyle(prominent: true, tint: .blue)
            .buttonBorderShape(.circle)
            .disabled(history.points.count < 2 && !history.hasServerHistory)
            .accessibilityLabel(history.isPlaying ? "Pause" : "Play")

            Button { history.jumpToStop(1) } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: dynamicTypeSize.isAccessibilitySize ? 20 : 15, weight: .semibold))
                    .frame(width: DrawerMetrics.controlContent, height: DrawerMetrics.controlContent)
                    .contentShape(Rectangle())
            }
            .glassButtonStyle()
            .buttonBorderShape(.circle)
            .disabled(history.stopBoundary(1) == nil)
            .accessibilityLabel(history.stopBoundary(1).map { "Next stop, \($0.accessibility)" } ?? "Next stop")

            Menu {
                ForEach(ReplayPacing.rates, id: \.self) { rate in
                    Button("\(ReplayPacing.label(for: rate)) replay speed") {
                        history.playbackRate = rate
                    }
                }
            } label: {
                Text(ReplayPacing.label(for: history.playbackRate))
                    .font((dynamicTypeSize.isAccessibilitySize ? Font.system(size: 17, weight: .semibold)
                           : Font.subheadline.weight(.semibold)).monospacedDigit())
                    .frame(minWidth: 40, minHeight: DrawerMetrics.controlContent)
            }
            .glassButtonStyle()
            .accessibilityLabel("Playback speed")
            .accessibilityValue("\(ReplayPacing.label(for: history.playbackRate)) replay speed")
            Spacer(minLength: 0)
            DrawerDetailsButton(expanded: $showingDetails, subject: "point", willToggle: history.stopRuler)
        }
        .controlSize(.small)
        .frame(minHeight: 44)
    }

    private var pointDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            pointTimestamp
            if let point = history.selectedPoint {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Location", systemImage: "location.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.7f\n%.7f", point.latitude, point.longitude))
                            .font(.caption.monospacedDigit())
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    detail("Location", value: String(format: "%.7f, %.7f", point.latitude, point.longitude),
                           symbol: "location.fill")
                }
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 10) { metricDetails }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                        GridItem(.flexible(), alignment: .leading)],
                              alignment: .leading, spacing: 10) {
                        metricDetails
                    }
                }
                detail("Device", value: history.payload.map { $0.device ?? "Not in record" } ?? "—", symbol: "iphone")
                Button {
                    history.pause()
                    showingRecord = true
                } label: {
                    HStack {
                        Label("View upload record", systemImage: "curlybraces")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .font(.footnote.weight(.medium))
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .disabled(history.payload == nil)
            }
        }
    }

    private var pointTimestamp: some View {
        Text(history.selectedPoint?.timestamp.formatted(date: .abbreviated, time: .standard) ?? "")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var metricDetails: some View {
        detail("Accuracy", value: history.payload?.accuracy.map { String(format: "±%.0f m", $0) } ?? "—",
               symbol: "scope")
        detail("Speed", value: history.payload?.speed.map {
            ReplayStatus.speedText($0, metric: bridge.speedUnit == "KM/H")
        } ?? "—",
               symbol: "speedometer")
        detail("Altitude", value: history.payload?.altitude.map { String(format: "%.1f m", $0) } ?? "—",
               symbol: "mountain.2")
        detail("Battery", value: history.payload?.battery ?? "—", symbol: "battery.100")
    }

    private func detail(_ title: String, value: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? detailIconSize * 1.35 : detailIconSize,
                       height: detailIconSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(value)
                    .font(.caption.monospacedDigit())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recordSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("This is the record prepared for the upload queue. Delivery may still be pending.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(history.payload?.json ?? "")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle(history.payload?.format ?? "Upload record")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingRecord = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// The ruler panel's glass. While the shelf folds the drawer holds the panel's contents still and its top
// edge follows the drawer's top, so the edge starts where it was and eases back as the drawer arrives.
private struct HistoryRulerPanelShape: Shape {
    var top: CGFloat
    var animatableData: CGFloat {
        get { top }
        set { top = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var rect = rect
        rect.origin.y += top
        rect.size.height = max(44, rect.height - top)
        return Path(roundedRect: rect, cornerRadius: DrawerMetrics.cardRadius, style: .continuous)
    }
}

struct HistoryRuler: View {
    var history: HistoryPlaybackModel
    var onLive: () -> Void
    var metric: Bool? = nil
    var opensGoTo = false
    var trips: [ClosedRange<Date>] = []
    // The Live chip alone may roll up to Live; a drag or fling to the Live edge returns as `onLive` does.
    var onLiveButton: (() -> Void)? = nil

    @State private var liveEdge = Date()
    @State private var interactionPointCount = 0
    @State private var showingGoTo = false
    @State private var openedInitialGoTo = false
    @State private var panelTop: CGFloat = 0
    // Follows `isBrowsing` a transaction later: the rows above the ruler change its height in the same update,
    // and an animation there would slide this row across the layout the drawer is holding still.
    @State private var historyChips = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    static let rowHeight: CGFloat = 28

    private var tickCount: Int { history.rulerPointCount == 0 ? 48 : history.rulerPointCount }

    private var position: Double {
        if history.hasServerHistory { return history.rulerPlaybackPosition }
        if let position = history.rulerPosition { return position }
        guard history.isBrowsing else { return 0 }
        if history.points.isEmpty {
            guard let time = history.rulerTime else { return 0 }
            return min(48, max(0, liveEdge.timeIntervalSince(time) / history.retentionInterval * 48))
        }
        return Double(history.points.count) - history.playbackIndex
    }

    private var value: String {
        position > 0 && history.isBrowsing
            ? (history.rulerTime ?? Date()).formatted(date: .abbreviated, time: .shortened)
            : "Live"
    }

    // The chip's time leaves out the year while it is this one, so it never truncates beside the scale.
    private var chipTime: String {
        let time = history.rulerTime ?? Date()
        let format = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        return time.formatted(Calendar.current.isDate(time, equalTo: Date(), toGranularity: .year) ? format : format.year())
    }

    private func scaleMenu(compact: Bool) -> some View {
        let label = history.rulerScaleLabel.buttonText
        let text = compact ? label.replacingOccurrences(of: " per bar", with: "") : label
        return Menu {
            Section("One bar covers") {
                ForEach(history.rulerScaleMenu) { entry in
                    Button {
                        history.setRulerStep(entry.step, snapping: false)
                    } label: {
                        if entry.selected { Label(entry.title, systemImage: "checkmark") }
                        else { Text(entry.title) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(text).monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .drawerChip()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(history.rulerScaleLabel.buttonAccessibility)
    }

    private var rulerHeight: CGFloat {
        HistoryRulerContainer.height(shelf: history.rulerShelfShown, chrome: history.rulerChromeShown)
    }

    private func bottomRow(compactScale: Bool) -> some View {
        HStack(spacing: 8) {
            if history.isBrowsing && position > 0 {
                Button {
                    history.pause()
                    showingGoTo = true
                } label: {
                    HStack(spacing: 4) {
                        Text(chipTime).monospacedDigit()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(DrawerChipButtonStyle())
                .accessibilityLabel("Go To")
                .accessibilityValue(value)
                .disabled(history.rulerPointCount == 0)
            } else {
                HStack(spacing: 5) {
                    Circle().fill(.blue).frame(width: 6, height: 6)
                    Text(value)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.blue)
                // In line with the text of the crumb above.
                .padding(.leading, 10)
                .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            // Live shows the plain ruler; the scale and the way back arrive with history.
            if historyChips {
                scaleMenu(compact: compactScale).transition(.opacity)
                Button(action: onLiveButton ?? onLive) {
                    HStack(spacing: 4) {
                        Image(systemName: "location.fill").font(.system(size: 10, weight: .semibold))
                        Text("Live")
                    }
                }
                .buttonStyle(DrawerChipButtonStyle(tint: .blue))
                .accessibilityLabel("Return to Live")
                .transition(.opacity)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HistoryRulerSurface(position: position, tickCount: tickCount,
                                step: history.rulerStep, detents: history.rulerDetents,
                                revision: history.rulerInteractionRevision, stopRevision: history.rulerStopRevision,
                                active: history.consumerActive && scenePhase == .active,
                                reduceMotion: reduceMotion, value: value,
                                points: history.points, landmarks: history.rulerLandmarks, retentionInterval: history.retentionInterval,
                                onBegin: {
                liveEdge = Date()
                interactionPointCount = history.rulerPointCount
                history.beginRulerInteraction()
                return liveEdge
            }, onMove: { position in
                let appended = history.rulerPointCount - interactionPointCount
                history.scrub(rulerPosition: position + Double(appended), liveEdge: liveEdge)
                return history.rulerInteractionRevision
            }, onEnd: { position in
                history.endRulerInteraction(at: position, onLive: onLive)
            }, onCancel: {
                if history.isRulerInteracting { history.endRulerInteraction() }
            }, onHold: { hold in
                history.setRulerHold(hold)
            }, onScale: { step in
                history.setRulerStep(step, snapping: false)
            }, onContinuousScale: { frame in
                history.sendRulerScaleFrame(frame)
            }, onAdjust: { direction in
                let target = min(tickCount, max(0, Int(position.rounded()) + direction))
                if target == 0 { onLive() }
                else if history.hasServerHistory {
                    history.scrub(rulerPosition: Double(target), liveEdge: liveEdge)
                } else if history.points.isEmpty {
                    history.scrub(to: liveEdge.addingTimeInterval(-history.retentionInterval * Double(target) / 48))
                } else {
                    history.scrub(pointAt: history.points.count - target)
                }
            }, highlight: history.rulerHighlightedRange, poseChannel: history.poseChannel,
               showsCrumbs: true, shelfShown: history.rulerShelfShown, onShelf: { history.setRulerShelf($0) },
               chromeShown: history.rulerChromeShown, onChrome: { history.setRulerChrome($0) },
               onShelfInterval: { history.setMapHistoryInterval($0) },
               onNavigate: { position in
                   history.navigateRuler(to: position, liveEdge: liveEdge)
                   return history.rulerInteractionRevision
               },
               trips: trips, metric: metric ?? (Locale.current.measurementSystem == .metric),
               onFit: { history.fitRuler($0) }, onCrumb: { history.zoomRuler(to: $0) }, rulerTimeline: history.serverRuler,
               rulerSourcePositions: history.serverRuler?.sourcePositions, loadedServerDays: history.serverRouteDays)
            .frame(height: rulerHeight)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { history.setRulerWidth($0) }
            // The scale's "per bar" gives way before any chip is squeezed.
            ViewThatFits(in: .horizontal) {
                bottomRow(compactScale: false)
                bottomRow(compactScale: true)
            }
            .frame(height: Self.rowHeight)
            // Compact chrome: the chips keep their height, so their type stops growing with them.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        // A card like the drawer's others, not glass on glass: the drawer is the one glass layer.
        .background(Color.drawerCard, in: HistoryRulerPanelShape(top: panelTop))
        .onChange(of: rulerHeight) { old, new in
            guard !reduceMotion, history.consumerActive, scenePhase == .active else { return }
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) { panelTop = new - old }
            // The drawer's content spring starts on the next turn of the run loop too. This curve stays within
            // about a point of it all the way, so the card keeps its gap under the drawer's top; a curve with an
            // end keeps it from redrawing through a spring's tail.
            DispatchQueue.main.async {
                withAnimation(.timingCurve(0.2, 0.1, 0.2, 1, duration: 0.24)) { panelTop = 0 }
            }
        }
        .padding(.horizontal, 16)
        .onChange(of: history.isBrowsing, initial: true) { _, browsing in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { historyChips = browsing }
        }
        .onAppear {
            liveEdge = Date()
            if opensGoTo, !openedInitialGoTo {
                openedInitialGoTo = true
                showingGoTo = true
            }
        }
        .sheet(isPresented: $showingGoTo) {
            HistoryGoToView(history: history,
                onSelectDay: history.requestCalendarDay, onMonthChange: history.requestCalendarMonth, metric: metric)
                .onDisappear { history.closeCalendar() }
        }
    }
}

enum HistoryRulerCoarseDrag {
    struct Detents {
        // Ordered from whole-history coverage toward point-by-point precision.
        let steps: [Double]

        init(tickCount: Int, rulerWidth: CGFloat) {
            let width = max(1, Double(rulerWidth))
            let coarsest = Double(tickCount) * 12 <= width ? 1
                : HistoryRulerCoarseDrag.niceStep(Double(max(1, tickCount)) * 18 / width)
            var steps = [1.0]
            var magnitude = 1.0
            while steps.last! < coarsest {
                for multiplier in [2.0, 5, 10] where steps.last! < coarsest {
                    steps.append(multiplier * magnitude)
                }
                magnitude *= 10
            }
            self.steps = Array(steps.reversed())
        }

        func nearestStep(to target: Double) -> Double {
            steps[index(nearest: target)]
        }

        func index(nearest target: Double) -> Int {
            let value = log(min(steps[0], max(1, target)))
            return steps.indices.min { abs(log(steps[$0]) - value) < abs(log(steps[$1]) - value) }!
        }

        func bracket(at value: Double) -> Bracket {
            let value = min(steps[0], max(1, value))
            if steps.contains(value) { return Bracket(lower: value, upper: value, t: 0) }
            let upperIndex = steps.lastIndex { $0 > value }!
            let lower = steps[upperIndex + 1], upper = steps[upperIndex]
            return Bracket(lower: lower, upper: upper, t: log(value / lower) / log(upper / lower))
        }

        func settleTarget(at value: Double, velocity: Double = 0, pinchScale: Double = 1) -> Int {
            let nearest = index(nearest: value)
            let projection = velocity.isFinite && pinchScale.isFinite && pinchScale > 0
                ? 0.12 * velocity / pinchScale : 0
            let projected = exp(min(log(steps[0]), max(0, log(value) - projection)))
            return min(steps.count - 1, min(nearest + 1, max(nearest - 1, index(nearest: projected))))
        }

        func zoom(step: Double, width: CGFloat, axis: HistoryRulerAxis? = nil,
                  frameRange: ClosedRange<Double>? = nil, interval: TimeInterval? = nil,
                  serverRuler: ServerHistoryRuler? = nil) -> ReplayRulerHold {
            let scale = HistoryRulerCoarseDrag.scale(step: step, coarsest: steps[0])
            return ReplayRulerHold(pointsPerBar: step, visibleBars: Double(width / scale.spacing),
                coarseness: HistoryRulerCoarseDrag.coarseness(step: step, coarsest: steps[0]),
                axis: axis, frameRange: frameRange, interval: interval, serverRuler: serverRuler)
        }

        func scale(at index: Int) -> Scale {
            HistoryRulerCoarseDrag.scale(step: steps[min(steps.count - 1, max(0, index))], coarsest: steps[0])
        }

        func menuEntries(interval: TimeInterval, current: Double) -> [MenuEntry] {
            let durations: [(String, Double)] = [
                ("1 minute", 60 / interval), ("5 minutes", 300 / interval), ("15 minutes", 900 / interval),
                ("1 hour", 3_600 / interval), ("6 hours", 21_600 / interval), ("1 day", 86_400 / interval),
                ("1 week", 604_800 / interval), ("1 month", 2_629_800 / interval)
            ]
            // A choice lands where its title says: one bar covers that duration by the chip's estimate, a scale
            // between the ladder's detents as a frame fit's is. A duration past whole history is left out, since
            // it would only read as whole history; one finer than a point joins Every point. Entries that would
            // share a detent show once.
            let targets: [(String, Double)] = [("Every point", 1)] + durations.filter { $0.1 <= steps[0] }
                + [("Whole history", steps[0])]
            var seen = Set<Double>()
            var entries: [MenuEntry] = targets.compactMap { title, target in
                guard seen.insert(nearestStep(to: target)).inserted else { return nil }
                return MenuEntry(title: title, step: min(steps[0], max(1, target)), selected: false)
            }
            if let selected = entries.indices.min(by: {
                abs(log(entries[$0].step / max(1, current))) < abs(log(entries[$1].step / max(1, current)))
            }) { entries[selected].selected = true }
            return entries
        }
    }

    struct Bracket {
        let lower: Double
        let upper: Double
        let t: Double

        var alphas: (lower: Double, upper: Double) {
            guard lower != upper else { return (1, 0) }
            let blend = min(1, max(0, (t - 0.25) / 0.5))
            let eased = blend * blend * (3 - 2 * blend)
            return (1 - eased, eased)
        }

        func distance(lower from: Double, upper to: Double) -> Double {
            if t == 0 { return from }
            if t == 1 { return to }
            return exp(log(max(1, from)) + log(max(1, to) / max(1, from)) * t)
        }

        struct Bar {
            let position: Double
            var alpha: Double
            var majorAlpha: Double
        }

        func bars(in range: ClosedRange<Double>) -> [Bar] {
            var bars: [Double: Bar] = [:]
            let alphas = alphas
            for (step, alpha) in [(lower, alphas.lower), (upper, alphas.upper)] where alpha > 0 {
                let first = Int(ceil(max(0, range.lowerBound) / step))
                let last = Int(floor(range.upperBound / step))
                guard first <= last else { continue }
                for tick in first...last {
                    let position = Double(tick) * step
                    let major = tick.isMultiple(of: 5)
                    var bar = bars[position] ?? Bar(position: position, alpha: 0, majorAlpha: 0)
                    bar.alpha = max(bar.alpha, alpha)
                    if major { bar.majorAlpha = max(bar.majorAlpha, alpha) }
                    bars[position] = bar
                }
            }
            return bars.values.sorted { $0.position < $1.position }
        }
    }

    struct ScaleEase {
        let from: Double
        let to: Double
        let start: Double
        static let duration = 0.22

        func progress(at time: Double) -> Double { min(1, max(0, (time - start) / Self.duration)) }

        func value(at time: Double) -> Double {
            let progress = progress(at: time)
            if progress == 0 { return from }
            if progress == 1 { return to }
            let eased = 1 - pow(1 - progress, 3)
            return exp(log(from) + log(to / from) * eased)
        }
    }

    static func continuous(start: Double, pinchScale: Double, coarsest: Double) -> Double {
        guard pinchScale.isFinite, pinchScale > 0 else { return start }
        let direct = start / pinchScale
        if direct >= 1 && direct <= coarsest { return direct }
        let value = log(max(Double.leastNormalMagnitude, start)) - log(pinchScale)
        let boundary = min(log(coarsest), max(0, value))
        return exp(boundary + (value - boundary) * 0.35)
    }

    struct MenuEntry: Identifiable, Equatable {
        var title: String
        var step: Double
        var selected: Bool
        var id: Double { step }
    }

    struct Hold {
        private var lastX: CGFloat

        init(at location: CGPoint) { lastX = location.x }

        mutating func translation(to location: CGPoint) -> CGFloat {
            defer { lastX = location.x }
            return location.x - lastX
        }
    }

    struct Scale: Equatable {
        var pointsPerTick: Double = 1
        var spacing: CGFloat = 12
        var minorHeight: CGFloat = 12
        var majorHeight: CGFloat = 17
        var lineWidth: CGFloat = 1
        var bottom: CGFloat = 21

        func screenOffset(of tick: Double, at position: Double) -> CGFloat {
            CGFloat((position - tick) / pointsPerTick) * spacing
        }

        func contentOffset(at position: Double, tickCount: Int) -> CGFloat {
            CGFloat((Double(tickCount) - position) / pointsPerTick) * spacing
        }

        func position(at contentOffset: CGFloat, tickCount: Int) -> Double {
            Double((self.contentOffset(at: 0, tickCount: tickCount) - contentOffset) / spacing) * pointsPerTick
        }
    }

    struct ScaleLabel: Equatable {
        var text: String
        var accessibility: String
        var everyPoint = false

        var buttonText: String {
            everyPoint ? "Every point" : text.replacingOccurrences(of: "1 bar ", with: "")
                .replacingOccurrences(of: "= ", with: "") + " per bar"
        }

        var buttonAccessibility: String {
            everyPoint ? "Ruler scale, every point"
                : "Ruler scale, " + accessibility.replacingOccurrences(of: "1 bar ", with: "")
                    .replacingOccurrences(of: "equals ", with: "") + " per bar"
        }
    }

    static func niceStep(_ value: Double) -> Double {
        guard value.isFinite, value > 1 else { return 1 }
        let magnitude = pow(10, floor(log10(value)))
        return [1.0, 2, 5, 10].map { $0 * magnitude }.first { $0 >= value }!
    }

    static func coarseness(step: Double, coarsest: Double) -> Double {
        guard coarsest > 1 else { return 0 }
        return min(1, max(0, log(max(1, step)) / log(coarsest)))
    }

    static func scale(step: Double, coarsest: Double) -> Scale {
        let coarseness = CGFloat(coarseness(step: step, coarsest: coarsest))
        return Scale(pointsPerTick: step, spacing: 12 + 6 * coarseness,
                     minorHeight: 12 + 8 * coarseness, majorHeight: 17 + 7 * coarseness,
                     lineWidth: 1 + 0.6 * coarseness, bottom: 21 + 5 * coarseness)
    }

    static func position(after current: Double, translation: CGFloat, tickCount: Int,
                         scale: Scale) -> Double {
        let maximum = max(0, Double(tickCount))
        let delta = Double(translation / scale.spacing) * scale.pointsPerTick
        return min(maximum, max(0, current + delta))
    }

    static func time(at position: Double, pointCount: Int, timestampAt: (Int) -> Date,
                     liveEdge: Date, retentionInterval: TimeInterval) -> Date {
        if position <= 0 { return liveEdge }
        guard pointCount > 0 else {
            return liveEdge.addingTimeInterval(-retentionInterval * position / 48)
        }
        if position < 1 {
            return liveEdge.addingTimeInterval(timestampAt(pointCount - 1).timeIntervalSince(liveEdge) * position)
        }
        let index = min(Double(pointCount - 1), max(0, Double(pointCount) - position))
        let lower = Int(floor(index))
        let start = timestampAt(lower)
        guard lower + 1 < pointCount else { return start }
        return start.addingTimeInterval(timestampAt(lower + 1).timeIntervalSince(start) * (index - Double(lower)))
    }

    // A long stop can have so few fixes that the needle hides it. Its band widens with its length, from
    // 6 points at 5 minutes to 22 from an hour, but only halfway toward a neighbor, so stops never overlap.
    static func stopBand(left: CGFloat, right: CGFloat, duration: TimeInterval, previousRight: CGFloat?,
                         nextLeft: CGFloat?) -> ClosedRange<CGFloat> {
        let length = min(1, max(0, log(max(1, duration) / 300) / log(12)))
        let grow = max(0, (6 + 16 * CGFloat(length) - (right - left)) / 2)
        let lower = max(left - grow, previousRight.map { ($0 + left) / 2 } ?? -.infinity)
        let upper = min(right + grow, nextLeft.map { (right + $0) / 2 } ?? .infinity)
        return lower...max(lower, upper)
    }

    // The axis is normalized to the point count, so this estimate also names blended slices. It stays
    // independent of the needle; only at pure time does every bar cover exactly the estimate.
    static func estimatedInterval(pointCount: Int, timestampAt: (Int) -> Date,
                                  emptyInterval: TimeInterval) -> TimeInterval? {
        guard pointCount > 0 else { return emptyInterval }
        guard pointCount > 1 else { return nil }
        let interval = timestampAt(pointCount - 1).timeIntervalSince(timestampAt(0)) / Double(pointCount - 1)
        return interval.isFinite && interval > 0 ? interval : nil
    }

    static func scaleLabel(pointsPerTick: Double, pointCount: Int, timestampAt: (Int) -> Date,
                           emptyInterval: TimeInterval) -> ScaleLabel {
        if pointCount > 0 && pointsPerTick == 1 {
            return ScaleLabel(text: "1 bar = 1 point", accessibility: "1 bar equals 1 point", everyPoint: true)
        }
        guard let interval = estimatedInterval(pointCount: pointCount, timestampAt: timestampAt,
                                              emptyInterval: emptyInterval) else {
            let points = String(format: "%.0f", pointsPerTick)
            return ScaleLabel(text: "1 bar = \(points) points", accessibility: "1 bar equals \(points) points")
        }
        // A menu choice sets the scale from this estimate; rounding keeps its exact hour from reading 60 min.
        let duration = (interval * pointsPerTick * 1_000).rounded() / 1_000
        guard duration >= 1 else {
            return ScaleLabel(text: "1 bar ≈ <1 s", accessibility: "1 bar about less than 1 second", everyPoint: pointsPerTick == 1)
        }
        let units: [(seconds: Double, short: String, long: String)] = [
            (86_400, "d", "day"), (3_600, "h", "hour"), (60, "min", "minute"), (1, "s", "second")
        ]
        let unit = units.first { duration >= $0.seconds }!
        let amount = duration / unit.seconds
        let rounding = pow(10, floor(log10(amount)) - 1)
        let rounded = (amount / rounding).rounded() * rounding
        let number = rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(format: "%.1f", rounded)
        let spokenUnit = unit.long + (rounded == 1 ? "" : "s")
        return ScaleLabel(text: "1 bar ≈ \(number) \(unit.short)", accessibility: "1 bar about \(number) \(spokenUnit)",
                          everyPoint: pointsPerTick == 1)
    }
}

struct HistoryRulerSurface: UIViewRepresentable {
    var position: Double
    var tickCount: Int
    var step: Double
    var detents: HistoryRulerCoarseDrag.Detents
    var revision: Int
    var stopRevision = 0
    var active: Bool
    var reduceMotion: Bool
    var value: String
    var points: [RecordedLocation]
    var landmarks: HistoryLandmarks
    var retentionInterval: TimeInterval
    var onBegin: () -> Date
    var onMove: (Double) -> Int
    var onEnd: (Double) -> Void
    var onCancel: () -> Void
    var onHold: (ReplayRulerHold) -> Void
    var onScale: (Double) -> Void
    var onContinuousScale: (RulerScaleChannel.Frame?) -> Void
    var onAdjust: (Int) -> Void
    var highlight: ClosedRange<Int>? = nil
    var poseChannel: ReplayPoseChannel? = nil
    var showsCrumbs = false
    var shelfShown = false
    var onShelf: (Bool) -> Void = { _ in }
    var chromeShown = true
    var onChrome: (Bool) -> Void = { _ in }
    var onShelfInterval: (DateInterval?) -> Void = { _ in }
    var onNavigate: ((Double) -> Int)? = nil
    var trips: [ClosedRange<Date>] = []
    var metric = true
    var onFit: (HistoryRulerStretch) -> Void = { _ in }
    // A crumb zooms around the needle instead of centering its frame; without one it fits like the rest.
    var onCrumb: ((HistoryRulerStretch) -> Void)?
    var rulerTimeline: ServerHistoryRuler? = nil
    var rulerSourcePositions: [Int]? = nil
    var loadedServerDays: Set<Date> = []
    var rulerPointCount: Int { rulerTimeline?.count ?? points.count }
    func timestamp(at index: Int) -> Date { rulerTimeline?.timestamp(at: index) ?? points[index].timestamp }

    func makeUIView(context: Context) -> HistoryRulerContainer {
        HistoryRulerContainer()
    }

    func updateUIView(_ view: HistoryRulerContainer, context: Context) {
        view.configure(self)
    }

    static func dismantleUIView(_ view: HistoryRulerContainer, coordinator: ()) {
        view.cancelMotion()
        view.attachPoseChannel(nil)
    }
}

private final class HistoryRulerScrollView: UIScrollView {
    var onAdjust: ((Int) -> Void)?

    override func accessibilityIncrement() { onAdjust?(1) }
    override func accessibilityDecrement() { onAdjust?(-1) }
}

private final class HistoryRulerTicks: UIView {
    static let laneHeight: CGFloat = 22
    static let rulerHeight: CGFloat = 62
    private var knownServerDays: Set<Date>?
    private var fadingDays: Set<Date> = []
    private var fadeStart: TimeInterval = 0
    private var fadeLayers: [CAShapeLayer] = []
    private var fadeWork: DispatchWorkItem?
    static let arrivalFadeDuration: TimeInterval = 0.22

    func prepareArrivals(_ days: Set<Date>, active: Bool, reduceMotion: Bool) {
        let added = knownServerDays.map { days.subtracting($0) } ?? []
        knownServerDays = days
        guard active, !reduceMotion else { finishArrivalFade(); return }
        guard !added.isEmpty else { return }
        fadingDays.formUnion(added)
        fadeStart = CACurrentMediaTime()
        fadeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finishArrivalFade() }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.arrivalFadeDuration, execute: work)
    }

    private func finishArrivalFade() {
        fadeWork?.cancel(); fadeWork = nil
        guard !fadingDays.isEmpty || !fadeLayers.isEmpty else { return }
        fadingDays.removeAll()
        fadeLayers.forEach { $0.removeFromSuperlayer() }; fadeLayers.removeAll()
        setNeedsDisplay()
    }
    var tickCount = 0
    var pointCount = 0
    var position: Double = 0
    var scale = HistoryRulerCoarseDrag.Scale()
    var detents = HistoryRulerCoarseDrag.Detents(tickCount: 1, rulerWidth: 350)
    var snappedStop: Int?
    var highlight: ClosedRange<Int>?
    var interval: TimeInterval?
    var levels = HistoryRulerLevels()
    var drawTime: TimeInterval = 0
    var trips: [ClosedRange<Date>] = []
    var metric = true
    var now = Date()
    var mapping: HistoryRulerAxis.Mapping {
        landmarks?.rulerAxis.mapping(pointsPerBar: scale.pointsPerTick, pointCount: tickCount, interval: interval)
            ?? .init(pointCount: tickCount)
    }
    private(set) var hitTargets: [HistoryRulerHitTarget] = []
    var onHitTargetsChanged: (() -> Void)?
    var landmarks: HistoryLandmarks? {
        didSet {
            guard oldValue !== landmarks else { return }
            widths.removeAll(keepingCapacity: true)
            symbols.removeAll(keepingCapacity: true)
            labelLevel = nil
        }
    }
    private let font = UIFont.systemFont(ofSize: 10, weight: .medium)
    private let cellFont = UIFont.systemFont(ofSize: 11, weight: .semibold)
    private let smallFont = UIFont.systemFont(ofSize: 9, weight: .medium)
    private let yearFont = UIFont.systemFont(ofSize: 13, weight: .bold)
    private var widths: [String: CGFloat] = [:]
    private var symbols: [Int: UIImage] = [:]
    private var labelLevel: Int?

    @discardableResult
    private func measure(_ text: String, font: UIFont? = nil) -> CGFloat {
        let font = font ?? self.font
        let key = font === self.font ? text : "\(font.pointSize)|\(text)"
        if let width = widths[key] { return width }
        if widths.count >= 256 { widths.removeAll(keepingCapacity: true) }
        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        widths[key] = width
        return width
    }

    private lazy var cloudSymbol = UIImage(systemName: "icloud",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))?
        .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
    private lazy var flightSymbol = UIImage(systemName: "airplane",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))?
        .withTintColor(.systemBlue, renderingMode: .alwaysOriginal)

    private func symbol(for stop: HistoryStop) -> UIImage? {
        if let cached = symbols[stop.id] { return cached }
        let image = UIImage(systemName: stop.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))?
            .withTintColor(WifiPlace.ink(for: stop.color), renderingMode: .alwaysOriginal)
        if symbols.count >= 128 { symbols.removeAll(keepingCapacity: true) }
        symbols[stop.id] = image
        return image
    }

    private func x(at index: Double) -> CGFloat {
        let index = min(Double(max(0, pointCount - 1)), max(0, index))
        return bounds.midX + scale.screenOffset(of: Double(tickCount) - mapping.coordinate(at: index),
                                                at: mapping.reverseCoordinate(at: position))
    }

    private func x(at index: Int) -> CGFloat { x(at: Double(index)) }

    private func stretch(_ range: ClosedRange<Int>, title: String) -> HistoryRulerStretch {
        let timeRange: ClosedRange<Date>? = landmarks.map {
            $0.rulerTimestamp(at: range.lowerBound)...$0.rulerTimestamp(at: range.upperBound)
        }
        return .init(range: Double(range.lowerBound)...Double(range.upperBound), title: title, timeRange: timeRange)
    }

    private func stretch(_ stop: HistoryStop) -> HistoryRulerStretch {
        .init(range: Double(stop.id)...Double(stop.end), title: stop.title,
              timeRange: stop.arrival.addingTimeInterval(-1_200)...stop.departure.addingTimeInterval(1_200))
    }

    private func stretch(_ cell: HistoryPeriodCell, frame: HistoryRulerFrame) -> HistoryRulerStretch {
        .init(range: cell.range, title: frame.rawValue, timeRange: cell.start...cell.end, frame: frame)
    }

    var firstFixVisible: Bool { pointCount > 0 && x(at: 0) >= -10 && x(at: 0) <= bounds.width + 10 }
    var liveEdgeVisible: Bool { pointCount > 0 && x(at: pointCount - 1) <= bounds.width }

    private var surfaceTop: CGFloat { Self.laneHeight }
    private var surfaceBottom: CGFloat { bounds.height - 2 }

    struct Window {
        let range: ClosedRange<Double>
        let barRange: ClosedRange<Double>
        let axisPosition: Double
    }

    private func window() -> Window {
        let mapping = mapping
        let selected = mapping.coordinate(at: Double(tickCount) - position)
        let halfWindow = Double((bounds.width / 2 + 100) / scale.spacing) * scale.pointsPerTick
        let maximum = Double(max(0, tickCount - 1))
        let lower = min(maximum, max(0, mapping.index(at: selected - halfWindow)))
        let range = lower...min(maximum, max(lower, mapping.index(at: selected + halfWindow)))
        let axisPosition = mapping.reverseCoordinate(at: position)
        let firstBar = min(Double(tickCount), max(0, axisPosition - halfWindow))
        let barRange = firstBar...min(Double(tickCount), max(firstBar, axisPosition + halfWindow))
        return Window(range: range, barRange: barRange, axisPosition: axisPosition)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        var targets: [HistoryRulerHitTarget] = []
        guard pointCount > 0, let landmarks else {
            drawEmpty(context: context)
            if hitTargets != targets { hitTargets = targets; onHitTargetsChanged?() }
            return
        }
        let window = window()
        var arrivingBars: [(CGPath, UIColor)] = []
        for layer in levels.layers(now: drawTime) {
            context.saveGState()
            context.setAlpha(CGFloat(layer.alpha))
            switch layer.level {
            case .points:
                drawPoints(window, landmarks: landmarks, context: context, labels: layer.labels, targets: &targets, arriving: &arrivingBars)
            case .stops:
                drawStops(window, landmarks: landmarks, context: context, labels: layer.labels, targets: &targets)
            case .days:
                drawDays(window, landmarks: landmarks, context: context, labels: layer.labels, targets: &targets)
            case .months:
                drawPeriods(landmarks.monthCells, frame: .month, window: window, landmarks: landmarks, context: context,
                            labels: layer.labels, targets: &targets)
            case .years:
                drawPeriods(landmarks.yearCells, frame: .year, window: window, landmarks: landmarks, context: context,
                            labels: layer.labels, targets: &targets)
            }
            context.restoreGState()
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fadeLayers.forEach { $0.removeFromSuperlayer() }; fadeLayers.removeAll(keepingCapacity: true)
        for (path, color) in arrivingBars {
            let line = CAShapeLayer()
            line.frame = bounds; line.path = path; line.fillColor = nil
            line.strokeColor = color.resolvedColor(with: traitCollection).cgColor
            line.lineWidth = scale.lineWidth; line.contentsScale = traitCollection.displayScale
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0; fade.toValue = 1; fade.duration = Self.arrivalFadeDuration
            fade.beginTime = line.convertTime(fadeStart, from: nil)
            layer.addSublayer(line); line.add(fade, forKey: "arrival")
            fadeLayers.append(line)
        }
        CATransaction.commit()
        if hitTargets != targets { hitTargets = targets; onHitTargetsChanged?() }
        let center = bounds.width / 2
        context.setShadow(offset: .zero, blur: 3, color: UIColor.systemBlue.withAlphaComponent(0.35).cgColor)
        UIColor.systemBlue.setFill()
        UIBezierPath(roundedRect: CGRect(x: center - 2, y: surfaceTop - 5, width: 4, height: surfaceBottom - surfaceTop + 3),
                     cornerRadius: 2).fill()
    }

    // MARK: Points

    private func drawPoints(_ window: Window, landmarks: HistoryLandmarks, context: CGContext, labels: Bool,
                            targets: inout [HistoryRulerHitTarget], arriving: inout [(CGPath, UIColor)]) {
        let center = bounds.width / 2
        let mapping = mapping
        let range = window.range
        let top = surfaceTop + 2, height = surfaceBottom - surfaceTop - 4
        if let trip = highlight, trip.lowerBound <= Int(range.upperBound), trip.upperBound >= Int(range.lowerBound) {
            let left = max(-8, x(at: trip.lowerBound) - 3), right = min(bounds.width + 8, x(at: trip.upperBound) + 3)
            if right - left >= 1 {
                UIColor.systemRed.withAlphaComponent(0.3).setFill()
                UIBezierPath(roundedRect: CGRect(x: left, y: top, width: right - left, height: height),
                             cornerRadius: min(7, (right - left) / 2)).fill()
                targets.append(.init(frame: CGRect(x: left, y: top, width: right - left, height: height),
                    stretch: stretch(trip, title: "trip"), priority: 2))
            }
        }
        let coarseDays = landmarks.isServerRuler && (interval ?? 0) * scale.pointsPerTick >= 86_400
        let visibleStops: ArraySlice<HistoryStop> = !coarseDays ? landmarks.visibleStops(in: range) : []
        let stops = landmarks.stops
        // A slim band under the ticks marks each stop's span; the capsule above names it.
        for index in visibleStops.indices {
            let stop = stops[index]
            let band = HistoryRulerCoarseDrag.stopBand(left: x(at: stop.id) - 3, right: x(at: stop.end) + 3,
                duration: stop.departure.timeIntervalSince(stop.arrival),
                previousRight: index > 0 ? x(at: stops[index - 1].end) + 3 : nil,
                nextLeft: index + 1 < stops.count ? x(at: stops[index + 1].id) - 3 : nil)
            let left = max(-8, band.lowerBound), right = min(bounds.width + 8, band.upperBound)
            guard right - left >= 1 else { continue }
            UIColor(WifiPlace.tint(for: stop.color)).withAlphaComponent(snappedStop == stop.id ? 1 : 0.85).setFill()
            UIBezierPath(roundedRect: CGRect(x: left, y: surfaceBottom - 4, width: right - left, height: 3), cornerRadius: 1.5).fill()
        }
        let visibleGaps = landmarks.visibleGaps(in: range)
        for gap in visibleGaps where gap.index < pointCount {
            let left = x(at: gap.index - 1), right = x(at: gap.index)
            let width = max(4, right - left)
            (gap.flight == nil ? UIColor.systemRed : .systemBlue).withAlphaComponent(0.22).setFill()
            let frame = CGRect(x: (left + right - width) / 2, y: top, width: width, height: height)
            UIBezierPath(roundedRect: frame, cornerRadius: 4).fill()
            targets.append(.init(frame: frame, stretch: stretch((gap.index - 1)...gap.index, title: gap.title), priority: 3))
        }
        let baseline = Self.laneHeight + scale.bottom
        for bar in detents.bracket(at: scale.pointsPerTick).bars(in: window.barRange) {
            let x = center + scale.screenOffset(of: bar.position, at: window.axisPosition)
            let index = mapping.index(at: Double(tickCount) - bar.position)
            let day = landmarks.loadingDay(at: index)
            let loading = coarseDays && day?.pointCount != nil ? nil : day
            let color: UIColor = loading != nil ? .tertiaryLabel : .label
            let minorAlpha = loading != nil ? 0.12 : 0.25
            let alpha = max(minorAlpha * bar.alpha, 2 * minorAlpha * bar.majorAlpha)
            let major = CGFloat(bar.majorAlpha / bar.alpha)
            let tickHeight = scale.minorHeight + (scale.majorHeight - scale.minorHeight) * major
            if !fadingDays.isEmpty, abs(x - center) > 3 {
                let point = min(pointCount - 1, max(0, Int(index)))
                if fadingDays.contains(Calendar.current.startOfDay(for: landmarks.rulerTimestamp(at: point))) {
                    let path = CGMutablePath()
                    path.move(to: CGPoint(x: x, y: baseline - tickHeight))
                    path.addLine(to: CGPoint(x: x, y: baseline))
                    arriving.append((path, color.withAlphaComponent(CGFloat(alpha))))
                    continue
                }
            }
            context.setStrokeColor(color.withAlphaComponent(CGFloat(alpha)).cgColor)
            context.setLineWidth(scale.lineWidth)
            context.move(to: CGPoint(x: x, y: baseline - tickHeight))
            context.addLine(to: CGPoint(x: x, y: baseline))
            context.strokePath()
        }
        guard labels else { return }
        drawLabels(in: range, stops: visibleStops, gaps: visibleGaps, capsules: true, landmarks: landmarks, context: context, targets: &targets)
    }

    // MARK: Stops

    private func drawStops(_ window: Window, landmarks: HistoryLandmarks, context: CGContext, labels: Bool,
                           targets: inout [HistoryRulerHitTarget]) {
        let range = window.range
        let top = surfaceTop + 2, height = surfaceBottom - surfaceTop - 4
        let middle = surfaceTop + (surfaceBottom - surfaceTop) / 2
        if let trip = highlight, trip.lowerBound <= Int(range.upperBound), trip.upperBound >= Int(range.lowerBound) {
            let left = max(-8, x(at: trip.lowerBound) - 3), right = min(bounds.width + 8, x(at: trip.upperBound) + 3)
            if right - left >= 1 {
                UIColor.systemRed.withAlphaComponent(0.2).setFill()
                UIBezierPath(roundedRect: CGRect(x: left, y: top, width: right - left, height: height), cornerRadius: 7).fill()
                targets.append(.init(frame: CGRect(x: left, y: top, width: right - left, height: height),
                    stretch: stretch(trip, title: "trip"), priority: 2))
            }
        }
        // The travel line runs from the first fix to the newest, not across the empty ruler beyond them.
        let lineLeft = max(0, x(at: 0)), lineRight = min(bounds.width, x(at: max(0, pointCount - 1)))
        if lineRight > lineLeft {
            UIColor.systemBlue.withAlphaComponent(0.45).setFill()
            UIBezierPath(rect: CGRect(x: lineLeft, y: middle - 1, width: lineRight - lineLeft, height: 2)).fill()
        }
        for day in landmarks.visibleLoadingDays(in: range) {
            let left = max(-8, x(at: day.range.lowerBound)), right = min(bounds.width + 8, x(at: day.range.upperBound))
            guard right - left >= 1 else { continue }
            UIColor.tertiarySystemFill.setFill()
            UIBezierPath(roundedRect: CGRect(x: left, y: middle - 10, width: right - left, height: 20), cornerRadius: 4).fill()
        }
        let visibleGaps = landmarks.visibleGaps(in: range)
        for gap in visibleGaps where gap.index < pointCount {
            let left = x(at: gap.index - 1), right = x(at: gap.index)
            let width = max(3, right - left)
            (gap.flight == nil ? UIColor.systemRed : .systemBlue).withAlphaComponent(0.25).setFill()
            let frame = CGRect(x: (left + right - width) / 2, y: middle - 12, width: width, height: 24)
            UIBezierPath(roundedRect: frame, cornerRadius: 2).fill()
            targets.append(.init(frame: frame, stretch: stretch((gap.index - 1)...gap.index, title: gap.title), priority: 3))
        }
        let coarseDays = landmarks.isServerRuler && (interval ?? 0) * scale.pointsPerTick >= 86_400
        var previousRight = -CGFloat.infinity
        let capsuleHeight: CGFloat = 28
        for stop in (coarseDays ? [] : landmarks.visibleStops(in: range)) where stop.departure.timeIntervalSince(stop.arrival) >= 300 {
            var left = x(at: stop.id), right = x(at: stop.end)
            if right - left < 24 { let middleX = (left + right) / 2; left = middleX - 12; right = middleX + 12 }
            if left < previousRight + 2 { left = previousRight + 2 }
            guard right - left >= 12, right >= -8, left <= bounds.width + 8 else { continue }
            previousRight = right
            let frame = CGRect(x: left, y: middle - capsuleHeight / 2, width: right - left, height: capsuleHeight)
            let color = UIColor(WifiPlace.tint(for: stop.color))
            let known = stop.name != nil || landmarks.loadingDay(at: Double(stop.id)) == nil
            let path = UIBezierPath(roundedRect: frame, cornerRadius: 10)
            // The travel line stops at a stay instead of striking through its name.
            context.saveGState()
            path.addClip()
            context.clear(frame.intersection(bounds.insetBy(dx: -12, dy: 0)))
            context.restoreGState()
            color.withAlphaComponent(snappedStop == stop.id ? 0.6 : known ? 0.22 : 0.1).setFill()
            path.fill()
            color.withAlphaComponent(0.5).setStroke()
            path.lineWidth = 1
            path.stroke()
            let width = measure(stop.title, font: cellFont)
            // The name stays on screen while the capsule's visible part has room for it: a stay that began before
            // the ruler's left edge, such as a night at home, otherwise showed as an unnamed slab. Measured on the
            // whole capsule, a short visible end pushed the symbol past the edge.
            let visible = frame.intersection(CGRect(x: 0, y: frame.minY, width: bounds.width, height: frame.height))
            if visible.width >= width + 30 {
                let x = min(max(frame.minX + 8, 8), frame.maxX - width - 22)
                symbol(for: stop)?.draw(in: CGRect(x: x, y: frame.midY - 5.5, width: 11, height: 11))
                (stop.title as NSString).draw(at: CGPoint(x: x + 15, y: frame.midY - cellFont.lineHeight / 2),
                                              withAttributes: [.font: cellFont, .foregroundColor: WifiPlace.ink(for: stop.color)])
            } else if visible.width >= frame.width - 0.5 {
                symbol(for: stop)?.draw(in: CGRect(x: frame.midX - 5.5, y: frame.midY - 5.5, width: 11, height: 11))
            } else if visible.width >= 15 {
                let x = min(max(frame.midX - 5.5, visible.minX + 2), visible.maxX - 13)
                symbol(for: stop)?.draw(in: CGRect(x: x, y: frame.midY - 5.5, width: 11, height: 11))
            }
            targets.append(.init(frame: frame, stretch: stretch(stop), priority: 1))
        }
        guard labels else { return }
        drawLabels(in: range, stops: [], gaps: visibleGaps, capsules: false, landmarks: landmarks, context: context, targets: &targets)
    }

    // MARK: Days

    private func drawDays(_ window: Window, landmarks: HistoryLandmarks, context: CGContext, labels: Bool,
                          targets: inout [HistoryRulerHitTarget]) {
        let cells = landmarks.visibleDayCells(in: window.range)
        // Cells reach up into the label lane; the lane keeps its top 16 points for month and week labels.
        let top = Self.laneHeight - 4, bottom = surfaceBottom - 2, height = bottom - top
        let farthest = cells.map(\.distance).max() ?? 0
        var monthLabels: [(x: CGFloat, text: String, stretch: HistoryRulerStretch?)] = []
        var weekLabels: [(x: CGFloat, text: String)] = []
        let calendar = Calendar.current
        for cell in cells {
            let left = x(at: cell.range.lowerBound) + 1, right = x(at: cell.range.upperBound) - 1
            let width = right - left
            guard right >= -5, left <= bounds.width + 5, width >= 2 else { continue }
            let frame = CGRect(x: left, y: top, width: width, height: height)
            let inTrip = trips.contains { $0.lowerBound < cell.day.addingTimeInterval(86_400) && $0.upperBound > cell.day }
            (inTrip ? UIColor.systemRed.withAlphaComponent(0.12) : UIColor.label.withAlphaComponent(0.05)).setFill()
            UIBezierPath(roundedRect: frame, cornerRadius: min(6, width / 2)).fill()
            if cell.state != .loaded {
                let border = UIBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), cornerRadius: min(6, width / 2))
                border.setLineDash([3, 3], count: 2, phase: 0)
                border.lineWidth = 1
                UIColor.quaternaryLabel.setStroke()
                border.stroke()
            }
            let share = HistoryRulerCells.share(distance: cell.distance, farthest: farthest, floor: 20_000)
            let barHeight = max(1.5, (height - 26) * CGFloat(share))
            (cell.hasGap ? UIColor.systemRed.withAlphaComponent(0.7) : UIColor.systemBlue.withAlphaComponent(0.8)).setFill()
            UIBezierPath(roundedRect: CGRect(x: left + width * 0.3, y: bottom - 10 - barHeight, width: width * 0.4, height: barHeight),
                         cornerRadius: 2).fill()
            if let night = cell.night {
                UIColor(WifiPlace.tint(for: night.color)).withAlphaComponent(0.9).setFill()
                UIBezierPath(roundedRect: CGRect(x: left + 3, y: bottom - 7, width: max(0, width - 6), height: 4), cornerRadius: 2).fill()
            }
            let weekday = calendar.component(.weekday, from: cell.day)
            let letter = String(calendar.shortWeekdaySymbols[weekday - 1].prefix(1))
            let number = String(calendar.component(.day, from: cell.day))
            let muted = weekday == 1 || weekday == 7
            // A cell cut by an edge keeps its name inside the visible part, or shows none: centered on the whole
            // cell, the edge cut it to a lone digit.
            let shownLeft = max(left, 0), shownRight = min(right, bounds.width)
            func centered(_ content: CGFloat) -> CGFloat? {
                if shownLeft == left && shownRight == right { return frame.midX - content / 2 }
                guard shownRight - shownLeft >= content + 4 else { return nil }
                return min(max(frame.midX - content / 2, shownLeft + 2), shownRight - content - 2)
            }
            if width >= 22 {
                let letterWidth = measure(letter, font: cellFont), numberWidth = measure(number, font: smallFont)
                if let start = centered(letterWidth + 3 + numberWidth) {
                    (letter as NSString).draw(at: CGPoint(x: start, y: top + 2),
                        withAttributes: [.font: cellFont, .foregroundColor: muted ? UIColor.secondaryLabel : UIColor.label])
                    (number as NSString).draw(at: CGPoint(x: start + letterWidth + 3, y: top + 3.5),
                        withAttributes: [.font: smallFont, .foregroundColor: UIColor.secondaryLabel])
                }
            } else if width >= 10 {
                let letterWidth = measure(letter, font: smallFont)
                if let start = centered(letterWidth) {
                    (letter as NSString).draw(at: CGPoint(x: start, y: top + 3),
                        withAttributes: [.font: smallFont, .foregroundColor: UIColor.secondaryLabel])
                }
            }
            if width >= 26 {
                var dot = left + 5
                for color in cell.visited.prefix(4) {
                    UIColor(WifiPlace.tint(for: color)).setFill()
                    UIBezierPath(ovalIn: CGRect(x: dot - 2.2, y: bottom - 13 - 2.2, width: 4.4, height: 4.4)).fill()
                    dot += 6
                }
            }
            targets.append(.init(frame: frame, stretch: landmarks.stretch(frame: .day, at: cell.day.addingTimeInterval(43_200))
                ?? .init(range: cell.range, title: "Day", timeRange: cell.day...cell.day.addingTimeInterval(86_400), frame: .day), priority: 1))
            let monthStart = calendar.component(.day, from: cell.day) == 1
            if monthStart || cell.day == cells.first?.day && calendar.component(.day, from: cell.day) <= 3 {
                let text = calendar.component(.month, from: cell.day) == 1 || cells.first?.day == cell.day
                    ? monthText(cell.day, year: true) : monthText(cell.day, year: false)
                monthLabels.append((x(at: cell.range.lowerBound), text, landmarks.stretch(frame: .month, at: cell.day)))
            }
            if weekday == calendar.firstWeekday { weekLabels.append((x(at: cell.range.lowerBound), monthDayText(cell.day))) }
        }
        guard labels else { return }
        var labelsOut: [(text: String, color: UIColor, stretch: HistoryRulerStretch?)] = []
        var candidates: [HistoryRulerLabelLayout.Candidate] = []
        // As in the other levels, a label whose start has just passed the left edge holds there, and one that
        // would run past the right edge is left out; drawn where it fell, the edge cut "Dec 13" to ")ec 13".
        func placed(_ x: CGFloat, _ text: String) -> CGRect? {
            let width = measure(text), start = x + 3
            guard start + width > 0, max(0, start) + width <= bounds.width + 0.5 else { return nil }
            return CGRect(x: max(0, start), y: 0, width: width, height: 16)
        }
        for label in monthLabels {
            guard let frame = placed(label.x, label.text) else { continue }
            if label.x >= 0 {
                context.setStrokeColor(UIColor.label.withAlphaComponent(0.5).cgColor)
                context.setLineWidth(1)
                context.move(to: CGPoint(x: label.x, y: 0)); context.addLine(to: CGPoint(x: label.x, y: Self.laneHeight)); context.strokePath()
            }
            candidates.append(.init(id: labelsOut.count, priority: .month, frame: frame))
            labelsOut.append((label.text, .label, label.stretch))
        }
        for label in weekLabels {
            guard let frame = placed(label.x, label.text) else { continue }
            candidates.append(.init(id: labelsOut.count, priority: .day, frame: frame))
            labelsOut.append((label.text, .secondaryLabel, nil))
        }
        for placement in HistoryRulerLabelLayout.resolve(candidates) {
            let label = labelsOut[placement.id]
            if let stretch = label.stretch { targets.append(.init(frame: placement.frame, stretch: stretch, priority: 0)) }
            (label.text as NSString).draw(in: placement.frame.offsetBy(dx: 0, dy: 3), withAttributes: [.font: font, .foregroundColor: label.color])
        }
    }

    // MARK: Months and years

    private func drawPeriods(_ allCells: [HistoryPeriodCell], frame periodFrame: HistoryRulerFrame, window: Window,
                             landmarks: HistoryLandmarks, context: CGContext, labels: Bool, targets: inout [HistoryRulerHitTarget]) {
        let cells = landmarks.visiblePeriodCells(allCells, in: window.range)
        let top = Self.laneHeight - 4, bottom = surfaceBottom - 2, height = bottom - top
        let farthest = cells.map(\.distance).max() ?? 0
        let calendar = Calendar.current
        let titleFont = periodFrame == .year ? yearFont : cellFont
        for cell in cells {
            let left = x(at: cell.range.lowerBound) + 1, right = x(at: cell.range.upperBound) - 1
            let width = right - left
            guard right >= -5, left <= bounds.width + 5, width >= 2 else { continue }
            let frame = CGRect(x: left, y: top, width: width, height: height)
            UIColor.label.withAlphaComponent(0.05).setFill()
            UIBezierPath(roundedRect: frame, cornerRadius: min(8, width / 2)).fill()
            let tripCount = trips.filter { $0.lowerBound < cell.end && $0.upperBound > cell.start }.count
            if periodFrame == .month {
                let share = HistoryRulerCells.share(distance: cell.distance, farthest: farthest, floor: 80_000)
                let barHeight = max(1.5, (height - 20) * CGFloat(share))
                let barWidth = max(2, min(6, width * 0.18))
                UIColor.systemBlue.withAlphaComponent(0.75).setFill()
                UIBezierPath(roundedRect: CGRect(x: right - 4 - barWidth, y: bottom - 9 - barHeight, width: barWidth, height: barHeight),
                             cornerRadius: 1.5).fill()
            }
            // Nights: where each day ended, as a band along the bottom.
            for day in landmarks.dayCells[cell.days] {
                guard let night = day.night else { continue }
                let a = x(at: day.range.lowerBound), b = x(at: day.range.upperBound)
                guard b >= -2, a <= bounds.width + 2 else { continue }
                UIColor(WifiPlace.tint(for: night.color)).withAlphaComponent(0.9).setFill()
                UIBezierPath(rect: CGRect(x: a, y: bottom - 6, width: max(0.5, b - a), height: 4)).fill()
            }
            context.saveGState()
            context.clip(to: CGRect(x: max(left, 0), y: top, width: min(right, bounds.width) - max(left, 0), height: height))
            let textX = max(left + 6, 6)
            let room = min(right, bounds.width) - textX - (periodFrame == .month ? 12 : 4)
            let title = periodFrame == .year ? String(calendar.component(.year, from: cell.start)) : monthText(cell.start, year: false)
            let titleWidth = measure(title, font: titleFont)
            if labels || periodFrame == .year {
                if titleWidth <= room {
                    (title as NSString).draw(at: CGPoint(x: textX, y: top + 4), withAttributes: [.font: titleFont, .foregroundColor: UIColor.label])
                } else if periodFrame == .month, width >= 13, left >= 0, right <= bounds.width {
                    let initial = String(title.prefix(1))
                    (initial as NSString).draw(at: CGPoint(x: frame.midX - measure(initial, font: cellFont) / 2, y: top + 4),
                                               withAttributes: [.font: cellFont, .foregroundColor: UIColor.label])
                }
                let distance = ReplayStatus.distanceText(cell.distance, metric: metric)
                let detail = periodFrame == .year
                    ? distance + (tripCount > 0 ? " · \(tripCount) trip\(tripCount == 1 ? "" : "s")" : "")
                    : distance
                let detailY = periodFrame == .year ? top + 20 : top + 17
                if titleWidth <= room, measure(detail, font: smallFont) <= room {
                    (detail as NSString).draw(at: CGPoint(x: textX, y: detailY), withAttributes: [.font: smallFont, .foregroundColor: UIColor.secondaryLabel])
                } else if periodFrame == .year, titleWidth <= room, tripCount > 0 {
                    let short = tripCount == 1 ? "1 trip" : "\(tripCount) trips"
                    if measure(short, font: smallFont) <= room {
                        (short as NSString).draw(at: CGPoint(x: textX, y: detailY), withAttributes: [.font: smallFont, .foregroundColor: UIColor.secondaryLabel])
                    }
                }
            }
            if periodFrame == .month, tripCount > 0, width >= 40 {
                let chip = "\(tripCount) trip\(tripCount == 1 ? "" : "s")"
                let chipWidth = min(width - 12, measure(chip, font: smallFont) + 10)
                let chipFrame = CGRect(x: left + 6, y: bottom - 22, width: chipWidth, height: 12)
                UIColor.systemRed.withAlphaComponent(0.18).setFill()
                UIBezierPath(roundedRect: chipFrame, cornerRadius: 6).fill()
                (chip as NSString).draw(in: chipFrame.insetBy(dx: 5, dy: 0).offsetBy(dx: 0, dy: 0.5),
                                        withAttributes: [.font: smallFont, .foregroundColor: UIColor.systemRed])
            }
            context.restoreGState()
            targets.append(.init(frame: frame, stretch: stretch(cell, frame: periodFrame), priority: 1))
        }
        for move in landmarks.homeMoves {
            let x = x(at: move.index)
            guard x >= 0, x <= bounds.width else { continue }
            UIColor.label.setFill()
            UIBezierPath(roundedRect: CGRect(x: x - 1, y: bottom - 12, width: 2, height: 12), cornerRadius: 1).fill()
            if labels, periodFrame == .year {
                ("moved" as NSString).draw(at: CGPoint(x: x + 4, y: bottom - 22), withAttributes: [.font: smallFont, .foregroundColor: UIColor.secondaryLabel])
            }
        }
        guard labels, periodFrame == .month else { return }
        var seen = Set<Int>()
        var lastLabelEnd = -CGFloat.infinity
        for cell in cells {
            let year = calendar.component(.year, from: cell.start)
            guard seen.insert(year).inserted, let interval = calendar.dateInterval(of: .year, for: cell.start) else { continue }
            let x = x(at: landmarks.yearCells.first { $0.start == interval.start }?.range.lowerBound ?? cell.range.lowerBound)
            guard x >= -20, x <= bounds.width + 20 else { continue }
            context.setStrokeColor(UIColor.label.withAlphaComponent(0.5).cgColor)
            context.setLineWidth(1)
            context.move(to: CGPoint(x: x, y: 0)); context.addLine(to: CGPoint(x: x, y: 16)); context.strokePath()
            let text = String(year)
            let width = measure(text)
            // A sliver of a year before the next divider drops its own label rather than the next year's.
            let nextStart = landmarks.yearCells.first { $0.start > interval.start }.map { self.x(at: $0.range.lowerBound) } ?? bounds.width
            // A year that began just past the left edge holds its label there instead of drawing it cut.
            let start = max(0, x + 3)
            guard start >= lastLabelEnd + 6, start + width <= min(bounds.width, nextStart - 4) else { continue }
            lastLabelEnd = start + width
            (text as NSString).draw(at: CGPoint(x: start, y: 2), withAttributes: [.font: font, .foregroundColor: UIColor.label])
        }
    }

    // MARK: Empty

    private func drawEmpty(context: CGContext) {
        let center = bounds.width / 2
        let baseline = surfaceBottom - 4
        UIColor.label.withAlphaComponent(0.12).setStroke()
        context.setLineWidth(1)
        var x = center
        while x > 0 {
            context.move(to: CGPoint(x: x, y: baseline - 10)); context.addLine(to: CGPoint(x: x, y: baseline)); context.strokePath()
            x -= scale.spacing
        }
        let title = "No history yet", subtitle = "Points appear here as WhereWolf records them"
        let titleFont = UIFont.systemFont(ofSize: 13, weight: .semibold), subtitleFont = UIFont.systemFont(ofSize: 11)
        (title as NSString).draw(at: CGPoint(x: center - measure(title, font: titleFont) / 2, y: 6),
                                 withAttributes: [.font: titleFont, .foregroundColor: UIColor.label])
        (subtitle as NSString).draw(at: CGPoint(x: center - measure(subtitle, font: subtitleFont) / 2, y: 24),
                                    withAttributes: [.font: subtitleFont, .foregroundColor: UIColor.secondaryLabel])
    }

    // MARK: Labels

    private var monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM")
        return formatter
    }()
    private var monthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM yyyy")
        return formatter
    }()
    private var monthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()
    private var startedTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()
    private var startedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter
    }()
    private func monthText(_ date: Date, year: Bool) -> String { (year ? monthYearFormatter : monthFormatter).string(from: date) }
    private func monthDayText(_ date: Date) -> String { monthDayFormatter.string(from: date) }

    private func drawLabels(in range: ClosedRange<Double>, stops: ArraySlice<HistoryStop>, gaps: ArraySlice<HistoryGap>, capsules: Bool,
                            landmarks: HistoryLandmarks, context: CGContext, targets: inout [HistoryRulerHitTarget]) {
        struct Label {
            let text: String
            let symbol: UIImage?
            let color: UIColor
            let ink: UIColor
            let hairline: CGFloat?
            let stretch: HistoryRulerStretch?
            let capsule: Bool
        }
        var labels: [Label] = []
        var candidates: [HistoryRulerLabelLayout.Candidate] = []
        func add(_ text: String, at x: CGFloat, priority: HistoryRulerLabelLayout.Priority,
                 symbol: UIImage? = nil, symbolAt symbolX: CGFloat? = nil, color: UIColor = .secondaryLabel, ink: UIColor? = nil,
                 hairline: CGFloat? = nil, stretch: HistoryRulerStretch? = nil, capsule: Bool = false,
                 sticky: Bool = false) {
            let padding: CGFloat = capsule ? 12 : 0
            let width = measure(text) + (symbol == nil ? 0 : 14) + padding
            var frame = CGRect(x: x, y: 0, width: width, height: capsule ? 18 : 16)
            // No label draws cut by an edge: a day, month or year whose start has just passed the left edge
            // keeps naming its period there until it has scrolled out of sight; any other label is left out.
            if sticky, frame.minX < 0, frame.maxX > 0 { frame.origin.x = 0 }
            guard frame.minX >= -0.5, frame.maxX <= bounds.width + 0.5 else { return }
            candidates.append(.init(id: labels.count, priority: priority, frame: frame,
                symbolFrame: symbol.map { _ in CGRect(x: symbolX ?? x, y: 0, width: capsule ? 22 : 14, height: capsule ? 18 : 16) },
                capsule: capsule))
            labels.append(Label(text: text, symbol: symbol, color: color, ink: ink ?? color, hairline: hairline,
                                stretch: stretch, capsule: capsule))
        }
        let markRange = mapping.weight > 0 ? range.lowerBound...min(Double(pointCount), range.upperBound + 1) : range
        func spacedMarks(_ marks: [HistoryTimeMark]) -> ArraySlice<HistoryTimeMark> {
            let visible = HistoryLandmarks.visibleMarks(marks, in: markRange)
            var result: [HistoryTimeMark] = []
            var index = visible.startIndex
            while index < visible.endIndex {
                let mark = visible[index]
                result.append(mark)
                let nextX = x(at: landmarks.markPosition(mark, mapping: mapping)) + 60
                let start = index + 1
                index = start + HistoryLandmarks.lowerBound(visible.endIndex - start) {
                    x(at: landmarks.markPosition(visible[start + $0], mapping: mapping)) >= nextX
                }
            }
            return result[...]
        }
        for (marks, priority, frame) in [(landmarks.years, HistoryRulerLabelLayout.Priority.year, HistoryRulerFrame.year),
                                          (landmarks.months, .month, .month)] {
            for mark in spacedMarks(marks) {
                let x = x(at: landmarks.markPosition(mark, mapping: mapping))
                add(landmarks.text(for: mark), at: x + 3, priority: priority, color: .label, hairline: x,
                    stretch: landmarks.stretch(frame: frame, at: mark.time), sticky: true)
            }
        }
        let visibleDays = Array(HistoryLandmarks.visibleMarks(landmarks.days, in: markRange))
        let visibleDayXs = visibleDays.map { x(at: landmarks.markPosition($0, mapping: mapping)) }
        let kept = HistoryRulerDayLines.merged(visibleDayXs)
        let days = kept.map { visibleDays[$0] }, dayXs = kept.map { visibleDayXs[$0] }
        let dayNames = HistoryRulerDayLines.names(xs: dayXs, full: days.map { measure(landmarks.text(for: $0)) },
            letter: days.map { measure(landmarks.letter(for: $0)) }, ranks: days.map(landmarks.weekdayRank))
        for index in days.indices {
            let gap = min(index > 0 ? dayXs[index] - dayXs[index - 1] : .infinity,
                          index + 1 < days.count ? dayXs[index + 1] - dayXs[index] : .infinity)
            let color = UIColor.separator.cgColor
            context.setStrokeColor(color.copy(alpha: color.alpha * HistoryRulerDayLines.opacity(gap: gap)) ?? color)
            context.setLineWidth(0.5)
            context.move(to: CGPoint(x: dayXs[index], y: 0))
            context.addLine(to: CGPoint(x: dayXs[index], y: bounds.height))
            context.strokePath()
        }
        // The day held at the left edge comes last, so it gives way to the next one instead of hiding it.
        for index in days.indices.filter({ dayXs[$0] + 3 >= 0 }) + days.indices.filter({ dayXs[$0] + 3 < 0 })
        where dayNames[index] != .none {
            // Use the boundary's actual date even while its fine-scale label sits at the next fix.
            add(dayNames[index] == .full ? landmarks.text(for: days[index]) : landmarks.letter(for: days[index]),
                at: dayXs[index] + 3, priority: .day,
                stretch: landmarks.stretch(frame: .day, at: days[index].time), sticky: true)
        }
        if firstFixVisible {
            let startX = x(at: 0)
            UIColor.systemGreen.setFill()
            UIBezierPath(ovalIn: CGRect(x: startX - 3, y: surfaceBottom - 9, width: 6, height: 6)).fill()
            let first = landmarks.rulerTimestamp(at: 0)
            let today = Calendar.current.isDate(first, inSameDayAs: now)
            add("Started " + (today ? startedTimeFormatter : startedDateFormatter).string(from: first), at: startX + 4,
                priority: .started, color: .systemGreen)
        }
        // A stop capsule centers on its span even when the span is narrower than the text; a collision keeps the symbol.
        for stop in stops {
            let left = max(0, x(at: stop.id)), right = min(bounds.width, x(at: stop.end))
            guard right >= left else { continue }
            let width = measure(stop.label) + 14 + (capsules ? 12 : 0)
            let start = max(0, min(bounds.width - width, (left + right - width) / 2))
            let symbolWidth: CGFloat = capsules ? 22 : 14
            add(stop.label, at: start, priority: .stop, symbol: symbol(for: stop),
                symbolAt: max(0, min(bounds.width - symbolWidth, (left + right) / 2 - symbolWidth / 2)),
                color: UIColor(WifiPlace.tint(for: stop.color)), ink: WifiPlace.ink(for: stop.color),
                stretch: capsules ? stretch(stop) : nil, capsule: capsules)
        }
        for gap in gaps where gap.index < pointCount {
            let center = (x(at: gap.index - 1) + x(at: gap.index)) / 2
            let symbol = gap.flight == nil ? nil : flightSymbol
            let width = measure(gap.label) + (symbol == nil ? 0 : 14)
            let start = max(0, min(bounds.width - width, center - width / 2))
            add(gap.label, at: start, priority: .gap, symbol: symbol, symbolAt: start,
                color: gap.flight == nil ? .systemRed : .systemBlue,
                stretch: stretch((gap.index - 1)...gap.index, title: gap.title))
        }
        let loadingDays: ArraySlice<HistoryLoadingDay> = (interval ?? 0) * scale.pointsPerTick < 86_400
            ? landmarks.visibleLoadingDays(in: range) : []
        for day in loadingDays {
            let left = max(0, x(at: day.range.lowerBound)), right = min(bounds.width, x(at: day.range.upperBound))
            guard right - left > 70 else { continue }
            let symbol = day.isOnServer ? cloudSymbol : nil
            let width = measure(day.label) + (symbol == nil ? 0 : 14)
            if right - left > width + 12 {
                let start = (left + right - width) / 2
                add(day.label, at: start, priority: .loading, symbol: symbol, symbolAt: start,
                    color: day.isOnServer ? .secondaryLabel : .tertiaryLabel)
            }
        }
        let proposed = landmarks.timeLevel(in: markRange, pointsPerBar: scale.pointsPerTick,
                                           spacing: Double(scale.spacing), mapping: mapping)
        // Require a little extra room before restoring a finer label interval.
        if let previous = labelLevel, proposed < previous {
            let finer = landmarks.timeLevel(in: markRange, pointsPerBar: scale.pointsPerTick * 1.08,
                                            spacing: Double(scale.spacing), mapping: mapping)
            if finer < previous { labelLevel = finer }
        } else { labelLevel = proposed }
        let level = labelLevel ?? proposed
        // Midnight is the day's own line. Where the coarsest times crowd, noon wins, and a time whose text would
        // cross into the next day is left out, so a pinch adds and removes times without trading one for another.
        let midnights = Set(visibleDays.map(\.time))
        let times = HistoryLandmarks.visibleMarks(landmarks.timeMarks[level], in: markRange)
            .filter { !midnights.contains($0.time) }
        let coarsestTimes = level == landmarks.timeMarks.count - 1
        var timeXs: [CGFloat] = []
        for mark in coarsestTimes ? times.filter(landmarks.isNoon) + times.filter({ !landmarks.isNoon($0) }) : times {
            let x = x(at: landmarks.markPosition(mark, mapping: mapping))
            guard !timeXs.contains(where: { abs($0 - x) < 60 }) else { continue }
            let text = landmarks.text(for: mark)
            let next = HistoryLandmarks.lowerBound(dayXs.count) { dayXs[$0] > x }
            guard next == dayXs.count || dayXs[next] - x >= measure(text) + 6 else { continue }
            timeXs.append(x)
            add(text, at: x + 3, priority: .time, hairline: x)
        }
        for placement in HistoryRulerLabelLayout.resolve(candidates) {
            let label = labels[placement.id]
            if let stretch = label.stretch {
                targets.append(.init(frame: placement.frame, stretch: stretch, priority: 0))
            }
            if let x = label.hairline {
                context.setStrokeColor(UIColor.tertiaryLabel.cgColor)
                context.setLineWidth(0.5)
                context.move(to: CGPoint(x: x, y: 13))
                context.addLine(to: CGPoint(x: x, y: Self.laneHeight + 2))
                context.strokePath()
            }
            var frame = placement.frame
            if label.capsule {
                let path = UIBezierPath(roundedRect: CGRect(x: frame.minX, y: 2, width: frame.width, height: 18), cornerRadius: 9)
                label.color.withAlphaComponent(0.2).setFill()
                path.fill()
                label.color.withAlphaComponent(0.45).setStroke()
                path.lineWidth = 1
                path.stroke()
                frame.origin.x += placement.symbolOnly ? 4 : 6
                frame.size.width = max(0, frame.width - 12)
            }
            if let symbol = label.symbol {
                symbol.draw(in: CGRect(x: frame.minX, y: label.capsule ? 5.5 : 2, width: 11, height: 11))
                frame.origin.x += 14
                frame.size.width = max(0, frame.width - 14)
            }
            if !placement.symbolOnly {
                (label.text as NSString).draw(in: frame.offsetBy(dx: 0, dy: label.capsule ? 4 : 0),
                                              withAttributes: [.font: font, .foregroundColor: label.ink])
            }
        }
    }
}

// The shelf is the one time-linear surface: the frame around the view, with the places strip and a window.
// Its marks are drawn once per frame, interval and history; the window and needle are views that only move.
final class HistoryShelfView: UIView {
    static let height: CGFloat = 44
    static let gap: CGFloat = 8
    static let travel = height + gap
    // The step chevrons flank the track; time begins six points inside it, clear of its rounded ends.
    static let trackInset: CGFloat = 36
    static let stripInset: CGFloat = 42
    static let minimumWindow: CGFloat = 12
    static let transitionDuration = 0.3
    var frame_: HistoryRulerFrame = .day
    var interval = DateInterval(start: Date(), duration: 86_400)
    var visible: ClosedRange<Date>?
    var needle = Date()
    var presentedWindow: ClosedRange<CGFloat>?
    var presentedNeedle: CGFloat?
    var landmarks: HistoryLandmarks?
    var trips: [ClosedRange<Date>] = []
    var reduceMotion = false
    // A flight already carries the window from where it was shown, so only the marks move under it.
    var windowRidesTransition = true
    var canStepBack = true { didSet { if canStepBack != oldValue { back.isEnabled = canStepBack; updateStepActions() } } }
    var canStepForward = true { didSet { if canStepForward != oldValue { forward.isEnabled = canStepForward; updateStepActions() } } }
    var onScrubBegin: ((Date) -> Void)?
    var onScrub: ((Date) -> Void)?
    var onScrubEnd: ((Bool) -> Void)?
    var onTap: ((Date) -> Void)?
    var onStep: ((Int) -> Void)?
    var onNudge: ((Int) -> Void)?
    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private let clip = UIView()
    private var plate = HistoryShelfPlate()
    private var outgoing = HistoryShelfPlate()
    private let windowHost = UIView()
    private let windowView = UIView()
    private let needleView = UIView()
    private lazy var back = stepButton(-1)
    private lazy var forward = stepButton(1)
    private var animator: UIViewPropertyAnimator?
    private var shown: HistoryShelfPlate.Spec?
    private var scrubbing = false
    private var grabOffset: CGFloat = 0
    private var touching = false { didSet { if touching != oldValue { updatePressed() } } }
    private(set) var transitions = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        // Time runs left to right in every locale, like the ruler.
        semanticContentAttribute = .forceLeftToRight
        clip.backgroundColor = .quaternarySystemFill
        clip.layer.cornerRadius = 12
        clip.layer.cornerCurve = .continuous
        clip.clipsToBounds = true
        clip.isUserInteractionEnabled = false
        addSubview(clip)
        for view in [outgoing.bands, outgoing.marks, plate.bands, plate.marks, windowHost] {
            view.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
            clip.addSubview(view)
        }
        outgoing.isHidden = true
        windowView.layer.cornerRadius = 9
        windowView.layer.cornerCurve = .continuous
        windowView.layer.borderWidth = 1.5
        needleView.layer.cornerRadius = 1
        needleView.backgroundColor = .systemBlue
        windowHost.addSubview(windowView)
        windowHost.addSubview(needleView)
        addSubview(back)
        addSubview(forward)
        pan.addTarget(self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        tap.addTarget(self, action: #selector(tapped(_:)))
        addGestureRecognizer(pan)
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = "History shelf"
        accessibilityHint = "Shows the frame around the ruler in plain time. Swipe up or down to move through it."
        updatePressed()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (shelf: HistoryShelfView, _) in
            shelf.updatePressed()
            shelf.update()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var track: CGRect { CGRect(x: Self.trackInset, y: 0, width: max(1, bounds.width - Self.trackInset * 2), height: bounds.height) }
    private var strip: CGRect { CGRect(x: Self.stripInset, y: 0, width: max(1, bounds.width - Self.stripInset * 2), height: bounds.height) }
    var stripFrame: CGRect { strip }
    var trackFrame: CGRect { track }

    // The frame ends where the next begins, so its last second is the latest a finger reaches: an end
    // that belonged to the next frame paged the shelf under a finger resting on the edge.
    func time(at x: CGFloat) -> Date {
        let fraction = min(1, max(0, (x - strip.minX) / strip.width))
        return interval.start.addingTimeInterval(min(max(0, interval.duration - 1), interval.duration * fraction))
    }

    func windowBounds(visible: ClosedRange<Date>, interval: DateInterval, needle: Date) -> ClosedRange<CGFloat> {
        func fraction(_ time: Date) -> CGFloat {
            min(1, max(0, CGFloat(time.timeIntervalSince(interval.start) / max(1, interval.duration))))
        }
        let left = fraction(visible.lowerBound), right = fraction(visible.upperBound)
        if (right - left) * strip.width < Self.minimumWindow {
            let half = min(0.5, Self.minimumWindow / 2 / strip.width)
            let center = min(1 - half, max(half, fraction(needle)))
            return (center - half)...(center + half)
        }
        return left...right
    }

    var windowBounds: ClosedRange<CGFloat>? {
        presentedWindow ?? visible.map { windowBounds(visible: $0, interval: interval, needle: needle) }
    }

    var needleFraction: CGFloat {
        presentedNeedle ?? min(1, max(0, CGFloat(needle.timeIntervalSince(interval.start) / max(1, interval.duration))))
    }

    // The times a scrub ticks at: the marks drawn for this frame.
    var tickTimes: [Date] { shown?.ticks ?? [] }
    var windowFrame: CGRect { windowView.frame.offsetBy(dx: track.minX, dy: 0) }
    var needleX: CGFloat { strip.minX + needleFraction * strip.width }
    var needleFrame: CGRect { needleView.frame.offsetBy(dx: track.minX, dy: 0) }
    var isTransitioning: Bool { animator != nil }
    var stepTargets: [CGRect] { [back.frame, forward.frame] }

    private func stepButton(_ direction: Int) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.image = UIImage(systemName: direction < 0 ? "chevron.left" : "chevron.right",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        style.baseForegroundColor = .secondaryLabel
        // The symbol sits in the middle of the column beside the track; the target reaches 44 points,
        // eight of them over the track's end.
        let spare = 44 - Self.trackInset
        style.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: direction < 0 ? 0 : spare, bottom: 0, trailing: direction < 0 ? spare : 0)
        let button = UIButton(configuration: style)
        button.isAccessibilityElement = false
        button.configurationUpdateHandler = { [weak self] button in
            let pressed = button.isHighlighted && button.isEnabled
            let change = {
                button.alpha = !button.isEnabled ? 0.3 : pressed ? 0.5 : 1
                button.transform = pressed ? CGAffineTransform(scaleX: 0.86, y: 0.86) : .identity
            }
            if self?.reduceMotion != false || button.window == nil { change() }
            else { UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change) }
        }
        button.addAction(UIAction { [weak self] _ in self?.onStep?(direction) }, for: .touchUpInside)
        return button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clip.frame = track
        for view in [outgoing.bands, outgoing.marks, plate.bands, plate.marks, windowHost] {
            view.bounds = clip.bounds
            view.center = CGPoint(x: 0, y: clip.bounds.midY)
        }
        back.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        back.center = CGPoint(x: 22, y: bounds.midY)
        forward.bounds = back.bounds
        forward.center = CGPoint(x: bounds.width - 22, y: bounds.midY)
        update()
    }

    // Redraws the marks only when what they show changes; otherwise only the window and needle move.
    func update() {
        guard bounds.width > Self.stripInset * 2 else { return }
        var spec = HistoryShelfPlate.Spec(frame: frame_, interval: interval, landmarks: landmarks, trips: trips,
            size: clip.bounds.size, strip: strip.offsetBy(dx: -track.minX, dy: 0), calendar: .current, locale: .current,
            style: traitCollection.userInterfaceStyle, contrast: traitCollection.accessibilityContrast,
            scale: max(1, traitCollection.displayScale))
        // Where the window and needle are on screen before a change of frame moves them.
        var zoomedFrom: (window: CGRect, needle: CGRect)?
        if spec != shown {
            spec.buildMarks()
            let previous = shown
            shown = spec
            let moved = previous.map { $0.frame != spec.frame || $0.interval != spec.interval } ?? false
            if moved, let previous, previous.size == spec.size, !reduceMotion, window != nil, !isHidden, alpha > 0 {
                let presented = (windowView.layer.presentation()?.frame ?? windowView.frame,
                                 needleView.layer.presentation()?.frame ?? needleView.frame)
                let slides = transition(from: previous, to: spec)
                if !slides, windowRidesTransition, !windowView.isHidden { zoomedFrom = presented }
            } else {
                finishTransition()
                plate.show(spec)
            }
            updateStepActions()
        }
        layoutWindow()
        // A zoom moves the window's edges with the times they mark, at its own border width. Scaling it
        // with the marks stretched the needle into a slab for the length of the transition.
        if let zoomedFrom, let animator, !windowView.isHidden {
            let window = windowView.frame, needle = needleView.frame
            UIView.performWithoutAnimation {
                windowView.frame = zoomedFrom.window
                needleView.frame = zoomedFrom.needle
            }
            animator.addAnimations { [self] in
                windowView.frame = window
                needleView.frame = needle
            }
        }
    }

    private func layoutWindow() {
        guard let window = windowBounds else {
            windowView.isHidden = true
            needleView.isHidden = true
            return
        }
        windowView.isHidden = false
        needleView.isHidden = false
        let origin = strip.minX - track.minX
        let left = origin + window.lowerBound * strip.width, right = origin + window.upperBound * strip.width
        let frame = CGRect(x: left, y: 3, width: right - left, height: bounds.height - 6)
        if windowView.frame != frame { windowView.frame = frame }
        let needle = CGRect(x: origin + needleFraction * strip.width - 1, y: 6, width: 2, height: bounds.height - 12)
        if needleView.frame != needle { needleView.frame = needle }
    }

    private func updatePressed() {
        let blue = UIColor.systemBlue.resolvedColor(with: traitCollection)
        let change = { [self] in
            windowView.backgroundColor = blue.withAlphaComponent(touching ? 0.28 : 0.14)
            windowView.layer.borderColor = blue.cgColor
            needleView.backgroundColor = blue
        }
        if reduceMotion || window == nil { change() }
        else { UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change) }
    }

    // MARK: - Frame transitions

    // Maps the strip's own span onto `left...right` of it; the strip starts `origin` inside the track.
    private static func placement(_ left: CGFloat, _ right: CGFloat, origin: CGFloat, width: CGFloat) -> CGAffineTransform {
        let scale = right - left
        return CGAffineTransform(a: scale, b: 0, c: 0, d: 1, tx: origin * (1 - scale) + left * width, ty: 0)
    }

    // The old frame moves to where it lies on the new one's time axis while the new one arrives from the
    // matching place, so a step slides by a frame and a change of frame zooms about the time they share.
    // Returns whether the change is a slide between frames of one length.
    @discardableResult
    private func transition(from previous: HistoryShelfPlate.Spec, to spec: HistoryShelfPlate.Spec) -> Bool {
        let width = strip.width, origin = strip.minX - track.minX
        let length = max(1, spec.interval.duration)
        let left = CGFloat(previous.interval.start.timeIntervalSince(spec.interval.start) / length)
        let right = CGFloat(previous.interval.end.timeIntervalSince(spec.interval.start) / length)
        let span = right - left
        // A retarget starts from what is on screen.
        let presented = (plate.bands.layer.presentation() ?? plate.bands.layer).affineTransform()
        let presentedAlpha = CGFloat((plate.bands.layer.presentation() ?? plate.bands.layer).opacity)
        animator?.stopAnimation(true)
        animator = nil
        swap(&plate, &outgoing)
        plate.show(spec)
        plate.isHidden = false
        outgoing.isHidden = false
        clip.bringSubviewToFront(plate.bands)
        clip.bringSubviewToFront(plate.marks)
        clip.bringSubviewToFront(windowHost)
        let shownLeft = (presented.tx - origin * (1 - presented.a)) / max(1, width), shownRight = shownLeft + presented.a
        let slides = abs(span - 1) < 0.01
        // Far or very unequal frames have no shared stretch worth following; they crossfade.
        let coherent = span > 1 / 12 && span < 12 && left > -3 && right < 4
        outgoing.bands.transform = presented
        outgoing.marks.transform = slides ? CGAffineTransform(translationX: presented.tx, y: 0) : .identity
        outgoing.alpha = presentedAlpha
        if coherent {
            let scale = (shownRight - shownLeft) / span
            let start = Self.placement(shownLeft - left * scale, shownLeft - left * scale + scale, origin: origin, width: width)
            plate.bands.transform = start
            plate.marks.transform = slides ? CGAffineTransform(translationX: start.tx, y: 0) : .identity
            plate.alpha = slides ? 1 : 0
            if windowRidesTransition, slides { windowHost.transform = start }
        } else {
            plate.bands.transform = .identity
            plate.marks.transform = .identity
            plate.alpha = 0
        }
        transitions += 1
        let animator = UIViewPropertyAnimator(duration: Self.transitionDuration,
            timingParameters: UICubicTimingParameters(controlPoint1: CGPoint(x: 0.2, y: 0.8), controlPoint2: CGPoint(x: 0.2, y: 1)))
        animator.addAnimations { [self] in
            if coherent {
                outgoing.bands.transform = Self.placement(left, right, origin: origin, width: width)
                if slides { outgoing.marks.transform = CGAffineTransform(translationX: left * width, y: 0) }
            }
            outgoing.alpha = slides && coherent ? 1 : 0
            plate.bands.transform = .identity
            plate.marks.transform = .identity
            plate.alpha = 1
            windowHost.transform = .identity
        }
        animator.addCompletion { [weak self] _ in
            guard let self, self.animator === animator else { return }
            self.finishTransition()
        }
        self.animator = animator
        animator.startAnimation()
        return slides && coherent
    }

    func finishTransition() {
        animator?.stopAnimation(true)
        animator = nil
        outgoing.isHidden = true
        outgoing.alpha = 1
        for view in [outgoing.bands, outgoing.marks, plate.bands, plate.marks, windowHost] { view.transform = .identity }
        plate.alpha = 1
        plate.isHidden = false
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        touching = true
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if !scrubbing { touching = false }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        if !scrubbing { touching = false }
    }

    // A vertical drag belongs to the drawer.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === pan else { return super.gestureRecognizerShouldBegin(recognizer) }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) >= abs(velocity.y)
    }

    // A drag that starts on the window carries it from where it is; one that starts elsewhere brings the
    // needle to the finger.
    func grabOffset(forTouchAt x: CGFloat) -> CGFloat {
        let window = windowFrame
        let reach = max(0, 44 - window.width) / 2
        return x >= window.minX - reach && x <= window.maxX + reach ? needleX - x : 0
    }

    // A fling off either end of the strip steps a frame that way. A release never glides on: inertia
    // here carried the needle past where the finger left it.
    func stepAfterScrub(endingAt x: CGFloat, velocity: CGFloat) -> Int {
        if x > strip.maxX, velocity > 500, canStepForward { return 1 }
        if x < strip.minX, velocity < -500, canStepBack { return -1 }
        return 0
    }

    func beginScrub(at x: CGFloat) {
        scrubbing = true
        touching = true
        grabOffset = grabOffset(forTouchAt: x)
        onScrubBegin?(time(at: x + grabOffset))
    }

    private func finishScrub(cancelled: Bool) {
        scrubbing = false
        touching = false
        onScrubEnd?(cancelled)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let x = pan.location(in: self).x
        switch pan.state {
        case .began:
            beginScrub(at: x - pan.translation(in: self).x)
            onScrub?(time(at: x + grabOffset))
        case .changed:
            guard scrubbing else { return }
            onScrub?(time(at: x + grabOffset))
        case .ended:
            guard scrubbing else { return }
            finishScrub(cancelled: false)
            let step = stepAfterScrub(endingAt: x, velocity: pan.velocity(in: self).x)
            if step != 0 { onStep?(step) }
        case .cancelled, .failed:
            guard scrubbing else { return }
            finishScrub(cancelled: true)
        default: break
        }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended else { return }
        let point = tap.location(in: self)
        guard point.x >= strip.minX, point.x <= strip.maxX, !back.frame.contains(point), !forward.frame.contains(point) else { return }
        onTap?(time(at: point.x))
    }

    // MARK: - Accessibility

    override var accessibilityValue: String? {
        get {
            let name = frame_ == .all ? "all history" : "this \(frame_.rawValue.lowercased())"
            return "\(needle.formatted(date: .abbreviated, time: .shortened)), in \(name)"
        }
        set {}
    }

    override func accessibilityIncrement() { onNudge?(1) }
    override func accessibilityDecrement() { onNudge?(-1) }

    private func updateStepActions() {
        guard frame_ != .all else { accessibilityCustomActions = nil; return }
        let name = frame_.rawValue.lowercased()
        var actions: [UIAccessibilityCustomAction] = []
        if canStepBack {
            actions.append(UIAccessibilityCustomAction(name: "Previous \(name)") { [weak self] _ in self?.onStep?(-1); return true })
        }
        if canStepForward {
            actions.append(UIAccessibilityCustomAction(name: "Next \(name)") { [weak self] _ in self?.onStep?(1); return true })
        }
        accessibilityCustomActions = actions
    }
}

enum HistoryShelfLane {
    static let tripLimit = 8

    struct Band: Equatable {
        var left: CGFloat
        var right: CGFloat
        let color: String
        // The place, so two gray places side by side stay two bands; empty for a stop without a name.
        var place = ""
    }

    // Bands butt against each other in time order with a hairline between places and never overlap: a short
    // one keeps a visible minimum, neighbors of one place under a point apart join, a move too short to draw
    // (under `close`) closes to the hairline, and a band squeezed under `keep` by a longer neighbor is left
    // out. As separate pills they overlapped and read as beads at a week's scale.
    static func placed(_ bands: [Band], minimum: CGFloat, keep: CGFloat, hairline: CGFloat, close: CGFloat = 1.5,
                       within bounds: ClosedRange<CGFloat>, scale: CGFloat) -> [Band] {
        func snap(_ x: CGFloat) -> CGFloat { (x * scale).rounded() / scale }
        var result: [Band] = []
        for var band in bands.sorted(by: { $0.left < $1.left }) {
            band.left = snap(band.left); band.right = snap(band.right)
            if band.right - band.left < minimum {
                band.left = snap((band.left + band.right - minimum) / 2)
                band.right = band.left + minimum
            }
            band.left = max(bounds.lowerBound, band.left)
            band.right = min(bounds.upperBound, band.right)
            if let last = result.last {
                if last.color == band.color, last.place == band.place, band.left - last.right < 1 {
                    result[result.count - 1].right = max(last.right, band.right)
                    continue
                }
                if band.left - last.right < close { band.left = last.right + hairline }
            }
            guard band.right - band.left >= keep - 0.001 else { continue }
            result.append(band)
        }
        return result
    }
}

// One drawing of a shelf frame: the places strip in `bands`, which a change of frame may stretch, and the
// ticks and labels in `marks`, which only slide or fade so type never distorts.
private final class HistoryShelfPlate {
    struct Spec: Equatable {
        let frame: HistoryRulerFrame
        let interval: DateInterval
        let landmarks: HistoryLandmarks?
        let trips: [ClosedRange<Date>]
        let size: CGSize
        let strip: CGRect
        let calendar: Calendar
        let locale: Locale
        let style: UIUserInterfaceStyle
        let contrast: UIAccessibilityContrast
        let scale: CGFloat
        var ticks: [Date] = []
        var labels: [Label] = []

        struct Label: Equatable {
            let text: String
            // Centered between two times, or set just after one.
            let from: Date
            let to: Date?
        }

        static func == (a: Spec, b: Spec) -> Bool {
            a.frame == b.frame && a.interval == b.interval && a.landmarks === b.landmarks && a.trips == b.trips
                && a.size == b.size && a.calendar == b.calendar && a.locale == b.locale && a.style == b.style
                && a.contrast == b.contrast && a.scale == b.scale
        }

        init(frame: HistoryRulerFrame, interval: DateInterval, landmarks: HistoryLandmarks?, trips: [ClosedRange<Date>],
             size: CGSize, strip: CGRect, calendar: Calendar, locale: Locale, style: UIUserInterfaceStyle,
             contrast: UIAccessibilityContrast, scale: CGFloat) {
            self.frame = frame; self.interval = interval; self.landmarks = landmarks; self.trips = trips
            self.size = size; self.strip = strip; self.calendar = calendar; self.locale = locale
            self.style = style; self.contrast = contrast; self.scale = scale
        }

        func x(at time: Date) -> CGFloat {
            strip.minX + strip.width * CGFloat(time.timeIntervalSince(interval.start) / max(1, interval.duration))
        }

        // Hour, weekday, week, month or year marks, as the frame needs.
        mutating func buildMarks() {
            ticks.removeAll(); labels.removeAll()
            var calendar = calendar
            calendar.locale = locale
            // A frame at Live ends now, so its marks fall on the calendar's boundaries inside it rather
            // than at fixed offsets from its start.
            let firstDay = calendar.startOfDay(for: interval.start)
            switch frame {
            case .day:
                let hours = DateFormatter(), weekdays = DateFormatter()
                for formatter in [hours, weekdays] {
                    formatter.calendar = calendar; formatter.locale = locale; formatter.timeZone = calendar.timeZone
                }
                hours.setLocalizedDateFormatFromTemplate("j")
                weekdays.setLocalizedDateFormatFromTemplate("EEE")
                var time = firstDay
                while time < interval.end {
                    if time > interval.start {
                        ticks.append(time)
                        let midnight = calendar.component(.hour, from: time) == 0
                        labels.append(Label(text: (midnight ? weekdays : hours).string(from: time),
                                            from: time.addingTimeInterval(-3 * 3_600), to: time.addingTimeInterval(3 * 3_600)))
                    }
                    time = time.addingTimeInterval(6 * 3_600)
                }
            case .week:
                let cell = strip.width / 7
                let symbols = cell >= 30 ? calendar.shortWeekdaySymbols : calendar.veryShortWeekdaySymbols
                var day = firstDay
                while day < interval.end {
                    let next = calendar.date(byAdding: .day, value: 1, to: day) ?? interval.end
                    if day > interval.start { ticks.append(day) }
                    labels.append(Label(text: symbols[calendar.component(.weekday, from: day) - 1],
                                        from: max(day, interval.start), to: min(next, interval.end)))
                    day = next
                }
            case .month:
                var day = firstDay
                while day < interval.end {
                    if calendar.component(.weekday, from: day) == calendar.firstWeekday, day > interval.start {
                        ticks.append(day)
                        labels.append(Label(text: String(calendar.component(.day, from: day)), from: day, to: nil))
                    }
                    day = calendar.date(byAdding: .day, value: 1, to: day) ?? interval.end
                }
            case .year:
                let cell = strip.width / 12
                let symbols = cell >= 30 ? calendar.shortMonthSymbols : calendar.veryShortMonthSymbols
                var month = calendar.dateInterval(of: .month, for: interval.start)?.start ?? interval.start
                while month < interval.end {
                    let next = calendar.date(byAdding: .month, value: 1, to: month) ?? interval.end
                    if month > interval.start { ticks.append(month) }
                    let index = calendar.component(.month, from: month) - 1
                    if symbols.indices.contains(index) {
                        labels.append(Label(text: symbols[index], from: max(month, interval.start), to: min(next, interval.end)))
                    }
                    month = next
                }
            case .all:
                guard var year = calendar.dateInterval(of: .year, for: interval.start)?.start else { break }
                while year < interval.end {
                    let next = calendar.date(byAdding: .year, value: 1, to: year) ?? interval.end
                    if year > interval.start { ticks.append(year) }
                    labels.append(Label(text: String(calendar.component(.year, from: year)), from: max(interval.start, year), to: min(interval.end, next)))
                    year = next
                }
            }
        }
    }

    final class Drawing: UIView {
        var spec: Spec? { didSet { setNeedsDisplay() } }
        let marks: Bool

        init(marks: Bool) {
            self.marks = marks
            super.init(frame: .zero)
            backgroundColor = .clear
            isOpaque = false
            isUserInteractionEnabled = false
            contentMode = .redraw
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func draw(_ rect: CGRect) {
            guard let spec else { return }
            if marks { drawMarks(spec) } else { drawBands(spec) }
        }

        // The lane reads thick where you stayed, in the place's color, thin where you moved, dashed blue where
        // you flew and dashed red where nothing was recorded.
        private static let lane = (top: CGFloat(26), height: CGFloat(8))
        private static let flightFont = UIFont.systemFont(ofSize: 9, weight: .semibold)
        private static let flightSymbol = UIImage(systemName: "airplane",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))?
            .withTintColor(.systemBlue, renderingMode: .alwaysOriginal)

        private static let cloudSymbol = UIImage(systemName: "icloud",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))

        private typealias Band = HistoryShelfLane.Band

        private func drawBands(_ spec: Spec) {
            guard let landmarks = spec.landmarks, let context = UIGraphicsGetCurrentContext() else { return }
            let strip = spec.strip, interval = spec.interval
            let pixel = 1 / spec.scale
            let lane = CGRect(x: strip.minX, y: Self.lane.top, width: strip.width, height: Self.lane.height)
            // The recorded stretch, so time before the first fix and after the newest reads as empty.
            if let first = landmarks.timestamps.first, let last = landmarks.timestamps.last, first < interval.end, last > interval.start {
                let left = spec.x(at: max(interval.start, first)), right = max(spec.x(at: min(interval.end, last)), spec.x(at: max(interval.start, first)) + 2)
                UIColor.label.withAlphaComponent(spec.contrast == .high ? 0.5 : 0.25).setFill()
                UIBezierPath(roundedRect: CGRect(x: left, y: lane.midY - 1, width: right - left, height: 2), cornerRadius: 1).fill()
            }
            func noData(_ left: CGFloat, _ right: CGFloat, color: UIColor = .systemRed) {
                let right = max(right, left + 4)
                context.clear(CGRect(x: left, y: lane.midY - 1, width: right - left, height: 2))
                let dashes = UIBezierPath()
                dashes.move(to: CGPoint(x: left, y: lane.midY))
                dashes.addLine(to: CGPoint(x: right, y: lane.midY))
                dashes.lineWidth = 2
                dashes.setLineDash([2, 2], count: 2, phase: 0)
                color.setStroke()
                dashes.stroke()
            }
            // An airplane on the flight's dashes, with its route where the stretch has room.
            func flightLabel(_ flight: DawarichFlight, _ left: CGFloat, _ right: CGFloat) {
                guard let symbol = Self.flightSymbol else { return }
                let attributes: [NSAttributedString.Key: Any] = [.font: Self.flightFont, .foregroundColor: UIColor.systemBlue]
                let route = flight.route as NSString
                let full = symbol.size.width + 3 + ceil(route.size(withAttributes: attributes).width)
                let showsRoute = right - left >= full + 8
                let width = showsRoute ? full : symbol.size.width
                guard right - left >= symbol.size.width + 4 else { return }
                let x = ((left + right - width) / 2 * spec.scale).rounded() / spec.scale
                context.clear(CGRect(x: x - 3, y: lane.minY - 3, width: width + 6, height: lane.height + 6))
                symbol.draw(at: CGPoint(x: x, y: lane.midY - symbol.size.height / 2))
                if showsRoute {
                    route.draw(at: CGPoint(x: x + symbol.size.width + 3, y: lane.midY - Self.flightFont.lineHeight / 2),
                               withAttributes: attributes)
                }
            }
            // Dotted where the server holds days this phone has not downloaded. The stops the server named there are
            // drawn paler below, with a cloud where there is room.
            let remote = landmarks.serverStretches.compactMap { stretch -> (left: CGFloat, right: CGFloat)? in
                guard stretch.end > interval.start, stretch.start < interval.end else { return nil }
                let left = spec.x(at: max(interval.start, stretch.start)), right = spec.x(at: min(interval.end, stretch.end))
                return right - left >= 3 ? (left, right) : nil
            }
            for (left, right) in remote {
                context.clear(CGRect(x: left, y: lane.midY - 1, width: right - left, height: 2))
                let dots = UIBezierPath()
                dots.move(to: CGPoint(x: left + 1, y: lane.midY))
                dots.addLine(to: CGPoint(x: right - 1, y: lane.midY))
                dots.lineWidth = 2
                dots.lineCapStyle = .round
                dots.setLineDash([0, 5], count: 2, phase: 0)
                UIColor.label.setStroke()
                dots.stroke()
            }
            var bands: [Band] = []
            let fine = spec.frame == .day || spec.frame == .week
            if fine {
                for gap in landmarks.gaps {
                    let end = landmarks.rulerTimestamp(at: gap.index), start = end.addingTimeInterval(-gap.duration)
                    guard end >= interval.start, start <= interval.end else { continue }
                    let left = spec.x(at: max(interval.start, start)), right = spec.x(at: min(interval.end, end))
                    noData(left, right, color: gap.flight == nil ? .systemRed : .systemBlue)
                    if let flight = gap.flight { flightLabel(flight, left, right) }
                }
                let stops = landmarks.stops
                var index = HistoryLandmarks.lowerBound(stops.count) { stops[$0].departure >= interval.start }
                while index < stops.count, stops[index].arrival < interval.end {
                    bands.append(Band(left: spec.x(at: max(interval.start, stops[index].arrival)),
                                      right: spec.x(at: min(interval.end, stops[index].departure)), color: stops[index].color,
                                      place: stops[index].nameID ?? stops[index].name ?? ""))
                    index += 1
                }
            } else {
                // Where each day ended. A day without a night place that also lost data draws as no data.
                for cell in landmarks.dayCells where cell.day < interval.end && cell.day.addingTimeInterval(86_400) > interval.start {
                    let left = spec.x(at: max(interval.start, cell.day)), right = spec.x(at: min(interval.end, cell.day.addingTimeInterval(86_400)))
                    if let night = cell.night { bands.append(Band(left: left, right: right, color: night.color, place: night.name ?? "")) }
                    else if cell.hasGap, right - left >= 3 { noData(left, right) }
                }
            }
            // A night is a day wide, under a point across a year; hairlines there would swallow single nights.
            let roomy = fine || strip.width / CGFloat(max(1, interval.duration / 86_400)) >= 3
            // Bands that touch form one bar: only where the thin line meets it are the ends rounded. Rounding
            // every band made short ones read as beads again.
            let laid = HistoryShelfLane.placed(bands, minimum: fine ? 2 : 1.5, keep: fine ? 1 : 0.5, hairline: roomy ? pixel : 0,
                                               within: strip.minX...strip.maxX, scale: spec.scale)
            for (index, band) in laid.enumerated() {
                var corners: UIRectCorner = []
                if index == 0 || band.left - laid[index - 1].right > pixel + 0.01 { corners.formUnion([.topLeft, .bottomLeft]) }
                if index == laid.count - 1 || laid[index + 1].left - band.right > pixel + 0.01 { corners.formUnion([.topRight, .bottomRight]) }
                let rect = CGRect(x: band.left, y: lane.minY, width: band.right - band.left, height: lane.height)
                let radius = min(2.5, rect.width / 2)
                UIColor(WifiPlace.tint(for: band.color)).setFill()
                UIBezierPath(roundedRect: rect, byRoundingCorners: corners, cornerRadii: CGSize(width: radius, height: radius)).fill()
            }
            for (left, right) in remote {
                context.saveGState()
                context.setBlendMode(.destinationOut)
                UIColor.black.withAlphaComponent(spec.contrast == .high ? 0.4 : 0.55).setFill()
                context.fill(CGRect(x: left, y: lane.minY, width: right - left, height: lane.height))
                context.restoreGState()
                if right - left >= 36, let symbol = Self.cloudSymbol {
                    let x = ((left + right - symbol.size.width) / 2 * spec.scale).rounded() / spec.scale
                    context.clear(CGRect(x: x - 3, y: lane.minY - 3, width: symbol.size.width + 6, height: lane.height + 6))
                    symbol.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
                        .draw(at: CGPoint(x: x, y: lane.midY - symbol.size.height / 2))
                }
            }
            // Recorded trips underline the lane while they are few enough to find one by. An automation that
            // starts a trip for every drive dots a whole week with them, which only repeats the lane.
            let chips = HistoryShelfLane.placed(spec.trips.compactMap { trip -> Band? in
                guard trip.upperBound > interval.start, trip.lowerBound < interval.end else { return nil }
                return Band(left: spec.x(at: max(interval.start, trip.lowerBound)), right: spec.x(at: min(interval.end, trip.upperBound)), color: "")
            }, minimum: 4, keep: 2, hairline: 0, close: 0, within: strip.minX...strip.maxX, scale: spec.scale)
            if chips.count <= HistoryShelfLane.tripLimit {
                UIColor.systemRed.withAlphaComponent(0.9).setFill()
                for chip in chips {
                    UIBezierPath(roundedRect: CGRect(x: chip.left, y: lane.maxY + 2.5, width: chip.right - chip.left, height: 2.5),
                                 cornerRadius: 1.25).fill()
                }
            }
        }

        private func drawMarks(_ spec: Spec) {
            let strip = spec.strip
            let pixel = 1 / spec.scale
            // Stubs between the labels and the lane; full-height ticks crossed the bands.
            UIColor.label.withAlphaComponent(spec.contrast == .high ? 0.5 : 0.25).setFill()
            for tick in spec.ticks {
                let x = (spec.x(at: tick) * spec.scale).rounded() / spec.scale
                guard x > strip.minX + 1, x < strip.maxX - 1 else { continue }
                UIBezierPath(rect: CGRect(x: x, y: 19, width: pixel, height: 5)).fill()
            }
            let font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.secondaryLabel]
            var edge = strip.minX
            for label in spec.labels {
                let width = ceil((label.text as NSString).size(withAttributes: attributes).width)
                let x: CGFloat
                if let to = label.to {
                    let left = spec.x(at: label.from), right = spec.x(at: to)
                    guard spec.frame == .day || right - left >= width + 4 else { continue }
                    x = (left + right - width) / 2
                } else {
                    x = spec.x(at: label.from) + 3
                }
                guard x >= edge, x + width <= strip.maxX else { continue }
                (label.text as NSString).draw(at: CGPoint(x: x, y: 5), withAttributes: attributes)
                edge = x + width + 4
            }
        }
    }

    let bands = Drawing(marks: false)
    let marks = Drawing(marks: true)
    var isHidden: Bool {
        get { bands.isHidden }
        set { bands.isHidden = newValue; marks.isHidden = newValue }
    }
    var alpha: CGFloat {
        get { bands.alpha }
        set { bands.alpha = newValue; marks.alpha = newValue }
    }

    func show(_ spec: Spec) {
        bands.spec = spec
        marks.spec = spec
    }
}

private final class HistoryRulerCoarseBubble: UIView {
    let captionLabel = UILabel()
    let valueLabel = UILabel()
    private let eventLabel = UILabel()
    private var event: HistoryStopBoundary?
    private let material: UIVisualEffectView

    var usesLiquidGlass: Bool {
        if #available(iOS 26.0, *) { return material.effect is UIGlassEffect }
        return false
    }

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) {
            material = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        } else {
            material = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        }
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.cornerRadius = 12
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        accessibilityElementsHidden = true
        isAccessibilityElement = false
        material.clipsToBounds = true
        material.layer.cornerCurve = .continuous
        material.layer.cornerRadius = 12
        addSubview(material)

        let captionFont = UIFont.preferredFont(forTextStyle: .caption2)
        captionLabel.font = UIFont(descriptor: captionFont.fontDescriptor.withSymbolicTraits(.traitBold)
                                  ?? captionFont.fontDescriptor, size: 0)
        captionLabel.textColor = .label
        captionLabel.textAlignment = .center
        captionLabel.adjustsFontForContentSizeCategory = true
        valueLabel.font = .preferredFont(forTextStyle: .subheadline)
        valueLabel.textColor = .label
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.minimumScaleFactor = 0.75
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.textAlignment = .center
        captionLabel.adjustsFontSizeToFitWidth = true
        captionLabel.minimumScaleFactor = 0.75
        eventLabel.font = .preferredFont(forTextStyle: .caption1)
        eventLabel.textAlignment = .center
        eventLabel.adjustsFontForContentSizeCategory = true
        eventLabel.adjustsFontSizeToFitWidth = true
        eventLabel.minimumScaleFactor = 0.7
        eventLabel.isHidden = true
        for label in [captionLabel, valueLabel, eventLabel] {
            label.isAccessibilityElement = false
            material.contentView.addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        material.frame = bounds
        let inset: CGFloat = 12
        let valueHeight = ceil(valueLabel.font.lineHeight)
        valueLabel.frame = CGRect(x: inset, y: 7, width: bounds.width - inset * 2, height: valueHeight)
        let eventHeight = event == nil ? 0 : ceil(eventLabel.font.lineHeight) + 3
        eventLabel.frame = CGRect(x: inset, y: valueHeight + 10, width: bounds.width - inset * 2,
                                 height: max(0, eventHeight - 3))
        captionLabel.frame = CGRect(x: inset, y: valueHeight + 10 + eventHeight, width: bounds.width - inset * 2,
                                   height: ceil(captionLabel.font.lineHeight))
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    func setEvent(_ event: HistoryStopBoundary?) {
        guard self.event != event else { return }
        self.event = event
        eventLabel.isHidden = event == nil
        if let event {
            let color = UIColor(WifiPlace.tint(for: event.stop.color))
            let attachment = NSTextAttachment()
            attachment.image = UIImage(systemName: event.stop.symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: eventLabel.font.pointSize))?
                .withTintColor(color, renderingMode: .alwaysOriginal)
            let text = NSMutableAttributedString(attachment: attachment)
            text.append(NSAttributedString(string: " \(event.event)", attributes: [.foregroundColor: color]))
            eventLabel.attributedText = text
        } else { eventLabel.attributedText = nil }
        setNeedsLayout()
    }

    var preferredHeight: CGFloat {
        ceil(captionLabel.font.lineHeight + valueLabel.font.lineHeight) + 17
            + (event == nil ? 0 : ceil(eventLabel.font.lineHeight) + 3)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }
}

final class HistoryRulerContainer: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let scrollView = HistoryRulerScrollView()
    private let contentView = UIView()
    private let ticks = HistoryRulerTicks()
    private let coarsePress: UILongPressGestureRecognizer
    private let pinch: UIPinchGestureRecognizer
    private let labelTap = UITapGestureRecognizer()
    private let frameStrip = UIStackView()
    private let crumbScroll = UIScrollView()
    private let shelf = HistoryShelfView()
    private var crumbButtons: [UIButton] = []
    private var crumbs: [HistoryRulerCrumb] = []
    private struct CrumbKey: Equatable {
        let day: Date
        let today: Date
        let span: TimeInterval
        let level: HistoryRulerLevel
        let shelf: HistoryRulerFrame?
        let empty: Bool
        let active: Bool
        let calendar: Calendar
        let locale: Locale
        let textSize: UIContentSizeCategory
    }
    private var crumbKey: CrumbKey?
    // Render fixtures hold the shelf at one frame; in use both frames follow the ruler.
    private var heldShelfFrame: HistoryRulerFrame?
    private var scrubShelfFrame: HistoryRulerFrame?
    private var rollingShelf: (frame: HistoryRulerFrame, interval: DateInterval)?
    private var shelfFrame: HistoryRulerFrame = .day
    private var viewFrame: HistoryRulerFrame = .day
    private var reportedShelfInterval: DateInterval?
    private var hasReportedShelfInterval = false
    private var shelfIntervalRevision = 0
    private var shelfScrubbing = false {
        didSet {
            if !shelfScrubbing { scrubShelfFrame = nil }
            FieldLog.setFlag("shelf.scrub", on: shelfScrubbing)
        }
    }
    private var shelfLaidOut = false
    private var chromeLaidOut = true
    private var laidOutRuler = CGRect.null
    private var foldRevision = 0
    private(set) var foldOffset: CGFloat = 0
    private var lastShelfTick: Int?
    private(set) var shelfTickFeedbacks = 0
    private var fadeLink: CADisplayLink?
    static func height(shelf: Bool, chrome: Bool = true) -> CGFloat {
        (chrome ? 44 + (shelf ? HistoryShelfView.travel : 0) : 0) + HistoryRulerTicks.rulerHeight
    }
    private var stretchElements: [HistoryRulerStretchElement] = []
    private let coarseBubble = HistoryRulerCoarseBubble(frame: .zero)
    private let normalAccessibilityHint = "Older points are on the left. Drag right to browse them, or left toward Live. Pinch to change the scale; hold to scrub."
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private let boundaryFeedback = UIImpactFeedbackGenerator(style: .soft)
    private let coarseFeedback = UIImpactFeedbackGenerator(style: .light)
    private var configuration: HistoryRulerSurface?
    private var appliedRevision = 0
    private var appliedStopRevision: Int?
    private var suppressScroll = false
    private var dragging = false { didSet { FieldLog.setFlag("ruler.drag", on: dragging) } }
    private var decelerating = false { didSet { FieldLog.setFlag("ruler.coast", on: decelerating) } }
    private var coastsToLive = false
    private var coarseDragging = false { didSet { FieldLog.setFlag("ruler.hold", on: coarseDragging) } }
    private var pinching = false { didSet { FieldLog.setFlag("ruler.pinch", on: pinching) } }
    private var pinchStartStep = 1.0
    private var coarseGestureCancelled = false
    private var hold = HistoryRulerCoarseDrag.Hold(at: .zero)
    private var coarseLevel = 0
    private var stopSnap = HistoryStopSnap()
    private var coarseDetents = HistoryRulerCoarseDrag.Detents(tickCount: 1, rulerWidth: 350)
    private var interactionLiveEdge = Date()
    private weak var drawerSheet: UIView?
    private var scaleLink: CADisplayLink?
    private var scaleTo = HistoryRulerCoarseDrag.Scale()
    private(set) var scaleEase: HistoryRulerCoarseDrag.ScaleEase?
    struct LiveScroll {
        let from: Double
        var to: Double = 0
        let start: Double
        static let duration = 0.45
    }
    private(set) var liveScroll: LiveScroll?
    private struct ShelfFlight {
        let frame: HistoryRulerFrame
        let interval: DateInterval
        // The frame the ruler will be in on landing; the map's routes switch to it once, at takeoff.
        let view: DateInterval?
        let visible: ClosedRange<Date>
        let needle: Date
        let from: ClosedRange<CGFloat>
        let to: ClosedRange<CGFloat>
        let fromNeedle: CGFloat
        let toNeedle: CGFloat
        var progress: CGFloat = 0
    }
    private var shelfFlight: ShelfFlight?
    private var liveLink: CADisplayLink?
    private var pendingScaleCommit: Int?
    private var reportsContinuousScale = false
    private var lastFeedbackPosition = 0.0
    private var lastBoundary: Int?
    private var lastFeedbackTime = 0.0
    private var lastMotionTime = 0.0
    private var lastMotionPosition = 0.0
    private var velocity = 0.0
#if targetEnvironment(simulator)
    private var motionSamples: [[Double]] = []
    private var lastSampleTime = 0.0
    private lazy var motionElement = HistoryRulerMotionElement(accessibilityContainer: self)
#endif

    private var maximumOffset: CGFloat { ticks.scale.contentOffset(at: 0, tickCount: ticks.tickCount) }
    // UIScrollView rounds offsets to pixels. Reading a rounded offset back would move an anchored
    // position a little on every scale frame, and could leave Live after a pinch there.
    private var exactPosition: (offset: CGFloat, scale: HistoryRulerCoarseDrag.Scale,
                                mapping: HistoryRulerAxis.Mapping, tickCount: Int, value: Double)?
    private var position: Double {
        if let exact = exactPosition, exact.offset == scrollView.contentOffset.x,
           exact.scale == ticks.scale, exact.mapping == ticks.mapping,
           exact.tickCount == ticks.tickCount { return exact.value }
        return ticks.mapping.reversePosition(at: ticks.scale.position(at: scrollView.contentOffset.x, tickCount: ticks.tickCount))
    }

    private func setExactPosition(_ value: Double) {
        exactPosition = (scrollView.contentOffset.x, ticks.scale, ticks.mapping, ticks.tickCount, value)
    }
    private var pixel: CGFloat { 1 / max(1, traitCollection.displayScale) }
    // Momentum and bounces settle on whole pixels, and a coarse scale's Live edge usually falls between two.
    private var scrolledPosition: Double {
        guard maximumOffset - scrollView.contentOffset.x >= pixel else { return 0 }
        return min(Double(ticks.tickCount), max(0, position))
    }
    private var motionPosition: Double {
        ticks.mapping.reverseCoordinate(at: position) / ticks.scale.pointsPerTick * Double(ticks.scale.spacing)
    }
    private var held: Bool { coarseDragging || pinching || shelfScrubbing }
    private var moving: Bool { dragging || decelerating || held || liveScroll != nil }
    private var coarseBubbleVisible: Bool { coarseBubble.superview != nil }

    private var currentValue: String {
        guard moving, let configuration else { return configuration?.value ?? "" }
        if position <= 0 { return "Live" }
        let time = HistoryRulerCoarseDrag.time(at: position, pointCount: configuration.rulerPointCount,
                                              timestampAt: { configuration.timestamp(at: $0) },
                                              liveEdge: interactionLiveEdge,
                                              retentionInterval: configuration.retentionInterval)
        return time.formatted(date: .abbreviated, time: .shortened)
    }

    private var scaleLabel: HistoryRulerCoarseDrag.ScaleLabel {
        guard let configuration else { return .init(text: "", accessibility: "") }
        return HistoryRulerCoarseDrag.scaleLabel(
            pointsPerTick: pinching ? coarseDetents.nearestStep(to: ticks.scale.pointsPerTick) : ticks.scale.pointsPerTick,
            pointCount: configuration.rulerPointCount, timestampAt: { configuration.timestamp(at: $0) },
            emptyInterval: configuration.retentionInterval / 48)
    }

    init() {
        coarsePress = UILongPressGestureRecognizer()
        pinch = UIPinchGestureRecognizer()
        super.init(frame: .zero)
        backgroundColor = .clear
        ticks.backgroundColor = .clear
        ticks.isUserInteractionEnabled = false
        addSubview(ticks)
        scrollView.backgroundColor = .clear
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = false
        scrollView.isDirectionalLockEnabled = true
        scrollView.panGestureRecognizer.maximumNumberOfTouches = 1
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.scrollsToTop = false
        scrollView.delegate = self
        scrollView.isAccessibilityElement = true
        scrollView.accessibilityLabel = "Location history ruler"
        scrollView.accessibilityHint = normalAccessibilityHint
        scrollView.accessibilityTraits = .adjustable
        scrollView.onAdjust = { [weak self] direction in
            guard let self else { return }
            self.cancelMotion()
            self.selectionFeedback.prepare()
            self.configuration?.onAdjust(direction)
            self.selectionFeedback.selectionChanged()
        }
        scrollView.addSubview(contentView)
        addSubview(scrollView)
        frameStrip.axis = .horizontal
        frameStrip.distribution = .fill
        frameStrip.alignment = .center
        frameStrip.spacing = 2
        crumbScroll.showsHorizontalScrollIndicator = false
        crumbScroll.alwaysBounceHorizontal = false
        crumbScroll.addSubview(frameStrip)
        addSubview(crumbScroll)
        shelf.isHidden = true
        addSubview(shelf)
        shelf.onScrubBegin = { [weak self] time in self?.beginShelfScrub(at: time) }
        shelf.onScrub = { [weak self] time in self?.moveShelf(to: time) }
        shelf.onScrubEnd = { [weak self] cancelled in self?.endShelfScrub(cancelled: cancelled) }
        shelf.onTap = { [weak self] time in self?.fly(to: time) }
        shelf.onStep = { [weak self] direction in
            guard let self, self.canStepShelf(direction) else { return }
            self.selectionFeedback.selectionChanged()
            self.stepShelf(direction)
        }
        shelf.onNudge = { [weak self] direction in self?.nudgeShelf(direction) }
        ticks.onHitTargetsChanged = { [weak self] in
            if UIAccessibility.isVoiceOverRunning { self?.updateStretchAccessibility() }
        }
        labelTap.delegate = self
        labelTap.addTarget(self, action: #selector(labelTapped(_:)))
        scrollView.addGestureRecognizer(labelTap)
        coarsePress.minimumPressDuration = 0.35
        coarsePress.allowableMovement = 16
        coarsePress.cancelsTouchesInView = true
        coarsePress.delegate = self
        coarsePress.addTarget(self, action: #selector(coarsePressChanged(_:)))
        addGestureRecognizer(coarsePress)
        pinch.delegate = self
        pinch.addTarget(self, action: #selector(pinchChanged(_:)))
        addGestureRecognizer(pinch)
        layoutCrumbs()
        scrollView.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Finer Scale", target: self, selector: #selector(finerScale)),
            UIAccessibilityCustomAction(name: "Coarser Scale", target: self, selector: #selector(coarserScale))
        ]
        NotificationCenter.default.addObserver(self, selector: #selector(accessibilityStatusChanged),
            name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
#if targetEnvironment(simulator)
        motionElement.ruler = self
        motionElement.accessibilityLabel = "History ruler motion"
        accessibilityElements = [scrollView, motionElement]
#else
        accessibilityElements = [scrollView]
#endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ configuration: HistoryRulerSurface) {
        let interrupted = appliedRevision != configuration.revision || !configuration.active
        let wasActive = self.configuration?.active ?? false
        let scaleChanged = self.configuration.map {
            $0.detents.steps != configuration.detents.steps || $0.tickCount != configuration.tickCount
                || $0.step != configuration.step || $0.retentionInterval != configuration.retentionInterval
        } ?? false
        let completingStep = pendingScaleCommit.map { coarseDetents.steps[$0] }
            ?? (pinching ? coarseDetents.nearestStep(to: ticks.scale.pointsPerTick) : nil)
        let externalStep = self.configuration.map { $0.step != configuration.step } ?? false
        // Only a pinch or its settle depends on the previous ladder; scrolling and momentum continue. A menu
        // choice made while the ruler coasts stops it where it is, so the scale eases around a still needle.
        if interrupted || (scaleChanged && (pinching || pendingScaleCommit != nil))
            || (externalStep && (dragging || decelerating || coarseDragging || liveScroll != nil)) { cancelMotion() }
        // A tap on a drawer control stops the coasting ruler where it is; the model has already ended the interaction.
        if let appliedStopRevision, appliedStopRevision != configuration.stopRevision, decelerating {
            cancelMotion(notifying: false)
        }
        appliedStopRevision = configuration.stopRevision
        // Live flies the ruler back at the scale it shows, then eases to the new one.
        let shownIndex = Double(ticks.tickCount) - position
        let returnsToLive = configuration.position == 0 && (self.configuration?.position ?? 0) > 0 && !moving
            && position > 0 && configuration.active && !configuration.reduceMotion && window != nil
        if let completingStep, externalStep, completingStep != configuration.step {
            // An incoming menu choice follows the interrupted gesture's commit.
            configuration.onScale(configuration.step)
        }
        let publication = self.configuration.map { $0.rulerTimeline !== configuration.rulerTimeline } ?? false
        ticks.prepareArrivals(configuration.loadedServerDays, active: configuration.active && !moving,
                              reduceMotion: configuration.reduceMotion)
        self.configuration = configuration
        attachPoseChannel(configuration.poseChannel)
        let previousMapping = ticks.mapping
        // A completed utility build must not retarget the axis underneath a drag or its momentum.
        if !moving { ticks.landmarks = configuration.landmarks }
        ticks.highlight = configuration.highlight
        ticks.trips = configuration.trips
        ticks.metric = configuration.metric
        shelf.trips = configuration.trips
        ticks.pointCount = configuration.rulerPointCount
        if !moving {
            ticks.interval = HistoryRulerCoarseDrag.estimatedInterval(pointCount: configuration.rulerPointCount,
                timestampAt: { configuration.timestamp(at: $0) }, emptyInterval: configuration.retentionInterval / 48)
        }
        appliedRevision = configuration.revision
        if !moving { ticks.tickCount = configuration.tickCount }
        if ticks.mapping != previousMapping { updateGeometry(at: Double(ticks.tickCount) - shownIndex) }
        coarseDetents = configuration.detents
        ticks.detents = coarseDetents
        if !pinching && pendingScaleCommit == nil && !returnsToLive && liveScroll == nil {
            let step = (interrupted || scaleChanged) && !externalStep ? completingStep ?? configuration.step : configuration.step
            coarseLevel = coarseDetents.index(nearest: step)
            let scale = HistoryRulerCoarseDrag.scale(step: step, coarsest: coarseDetents.steps[0])
            if scale != scaleTo { setScale(scale, animated: configuration.active && !configuration.reduceMotion && !publication) }
        }
        scrollView.isScrollEnabled = configuration.active && !held
        if !held {
            if coarseBubbleVisible { removeCoarseBubble() }
            if scrollView.panGestureRecognizer.isEnabled != configuration.active {
                scrollView.panGestureRecognizer.isEnabled = configuration.active
            }
        }
        if configuration.active && !wasActive { coarseGestureCancelled = false }
        coarsePress.isEnabled = configuration.active && !pinching
        pinch.isEnabled = configuration.active
        if configuration.reduceMotion, scaleEase != nil { finishScale() }
        scrollView.decelerationRate = configuration.reduceMotion ? .fast : .normal
        if configuration.active && held { updateCoarseBubble() }
        if !configuration.active { removeCoarseBubble() }
        configureCrumbs()
        updateAccessibility()
        if returnsToLive {
            updateGeometry(at: Double(ticks.tickCount) - shownIndex)
            startLiveScroll()
        }
        // SwiftUI sets the new height after this update. Laying the rows out in the old one would give a moving
        // scroll view no height for a moment, so that layout waits for the bounds.
        let heightPending = configuration.showsCrumbs && bounds.height > 0 && abs(bounds.height
            - HistoryRulerContainer.height(shelf: configuration.shelfShown, chrome: configuration.chromeShown)) > 0.5
        if !heightPending || !moving {
            updateGeometry()
            if !moving { updateGeometry(at: configuration.position) }
        }
        redraw()
        if !moving { evaluateShelf() }
        if configuration.reduceMotion, let scroll = liveScroll {
            advanceLiveScroll(at: scroll.start + LiveScroll.duration + 1)
        }
    }

    private weak var poseChannel: ReplayPoseChannel?

    func attachPoseChannel(_ channel: ReplayPoseChannel?) {
        guard poseChannel !== channel else { return }
        poseChannel?.stopObserving(self)
        poseChannel = channel
        channel?.observe(self) { [weak self] frame in self?.followPlayback(frame) }
    }

    // Playback frames move the needle's point without a SwiftUI update, as `HistoryRuler.position` would.
    private func followPlayback(_ frame: ReplayPoseChannel.Frame) {
        guard frame.updatesRuler, var configuration, configuration.active, !moving, !configuration.points.isEmpty else { return }
        let index: Double
        if let positions = configuration.rulerSourcePositions, !positions.isEmpty {
            let lo = min(positions.count - 1, max(0, Int(frame.pose.position)))
            let hi = min(positions.count - 1, lo + 1)
            index = Double(positions[lo]) + Double(positions[hi] - positions[lo]) * (frame.pose.position - Double(lo))
        } else { index = frame.pose.position }
        let position = Double(configuration.rulerPointCount) - index
        guard position != configuration.position else { return }
        configuration.position = position
        self.configuration = configuration
        updateGeometry(at: position)
        redraw()
    }

    private func startLiveScroll(to target: Double = 0) {
        liveScroll = LiveScroll(from: position, to: target, start: ProcessInfo.processInfo.systemUptime)
        // The way back to Live folds the rows as it flies, not after it lands: the ruler holds still either way.
        if target == 0, let configuration, configuration.showsCrumbs, configuration.chromeShown,
           drawer?.anchorsResizeToBottom == true {
            configuration.onChrome(false)
        }
        let target = HistoryRulerLiveFrameTarget(ruler: self)
        let link = CADisplayLink(target: target, selector: #selector(HistoryRulerLiveFrameTarget.frame(_:)))
        let maximum = Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        liveLink = link
    }

    func advanceLiveScroll(at time: Double) {
        guard let scroll = liveScroll else { return }
        let progress = min(1, max(0, (time - scroll.start) / LiveScroll.duration))
        shelfFlight?.progress = CGFloat(1 - pow(1 - progress, 3))
        let from = ticks.mapping.reverseCoordinate(at: scroll.from), to = ticks.mapping.reverseCoordinate(at: scroll.to)
        updateGeometry(at: progress < 1 ? ticks.mapping.reversePosition(at: to + (from - to) * pow(1 - progress, 3)) : scroll.to)
        redraw()
        guard progress == 1 else { return }
        stopLiveScroll()
        if scroll.to == 0 { if let configuration { configure(configuration) } }
        else { finishMotion(at: scroll.to) }
    }

    // A shelf tap flies the needle there at the scale it shows, like Live flies home.
    func fly(to time: Date) {
        guard let configuration, configuration.active, !held else { return }
        let fromWindow = shelf.windowBounds
        let fromNeedle = shelf.needleFraction
        cancelMotion(notifying: false)
        let target = Double(configuration.rulerPointCount) - rulerIndex(at: time)
        interactionLiveEdge = configuration.onBegin()
        appliedRevision = configuration.onNavigate?(target) ?? configuration.onMove(target)
        if configuration.reduceMotion || window == nil {
            updateGeometry(at: target)
            redraw()
            finishMotion(at: target)
            return
        }
        if shelfLaidOut, let fromWindow, let visible = visibleTimeRange(at: target) {
            let frame = currentShelfFrame(at: target)
            let needle = timeAtPosition(target)
            if let interval = shelfInterval(frame, at: needle) {
                shelfFlight = ShelfFlight(frame: frame, interval: interval, view: viewInterval(currentViewFrame(at: target), at: needle),
                    visible: visible, needle: needle,
                    from: fromWindow, to: shelf.windowBounds(visible: visible, interval: interval, needle: needle),
                    fromNeedle: fromNeedle,
                    toNeedle: min(1, max(0, CGFloat(needle.timeIntervalSince(interval.start) / max(1, interval.duration)))))
            }
        }
        startLiveScroll(to: target)
        redraw()
    }

    private func rulerIndex(at time: Date) -> Double {
        guard let configuration else { return 0 }
        if let ruler = configuration.rulerTimeline { return ruler.index(at: time) }
        return HistoryRulerFraming.index(at: time, pointCount: configuration.rulerPointCount, timestampAt: { configuration.timestamp(at: $0) })
    }

    func stepShelf(_ direction: Int) {
        guard let configuration, configuration.active else { return }
        let landmarks = ticks.landmarks ?? configuration.landmarks
        guard let first = landmarks.timestamps.first, let last = landmarks.timestamps.last else { return }
        let time = HistoryRulerCoarseDrag.time(at: liveScroll?.to ?? position, pointCount: configuration.rulerPointCount,
            timestampAt: { configuration.timestamp(at: $0) }, liveEdge: Date(), retentionInterval: configuration.retentionInterval)
        let length = shelf.interval.duration
        fly(to: min(last, max(first, time.addingTimeInterval(Double(direction) * length))))
    }

    // A frame that already holds the first or newest fix has no neighbor that way; All has none at all.
    func canStepShelf(_ direction: Int) -> Bool {
        guard let configuration, configuration.active, shelfLaidOut, shelfFrame != .all else { return false }
        let landmarks = ticks.landmarks ?? configuration.landmarks
        guard let first = landmarks.timestamps.first, let last = landmarks.timestamps.last else { return false }
        return direction < 0 ? shelf.interval.start > first : shelf.interval.end <= last
    }

    // VoiceOver's swipes move the needle by the shelf's own unit: an hour in a day, a day in a week or month.
    func nudgeShelf(_ direction: Int) {
        guard let configuration, configuration.active else { return }
        let landmarks = ticks.landmarks ?? configuration.landmarks
        guard let first = landmarks.timestamps.first, let last = landmarks.timestamps.last else { return }
        let unit: TimeInterval
        switch shelfFrame {
        case .day: unit = 3_600
        case .week, .month: unit = 86_400
        case .year: unit = 30 * 86_400
        case .all: unit = max(86_400, shelf.interval.duration / 24)
        }
        let time = timeAtPosition(liveScroll?.to ?? position)
        fly(to: min(last, max(first, time.addingTimeInterval(Double(direction) * unit))))
    }

    func beginShelfScrub(at time: Date) {
        guard !held, configuration?.active == true, !dragging else { return }
        interruptLiveScroll()
        finishScale()
        if decelerating { cancelMotion() }
        shelfScrubbing = true
        scrubShelfFrame = shelfLaidOut ? shelfFrame : nil
        lastShelfTick = nil
        selectionFeedback.prepare()
        stopSnap.reset()
        interactionLiveEdge = configuration?.onBegin() ?? Date()
        velocity = 0
        scrollView.isScrollEnabled = false
        scrollView.panGestureRecognizer.isEnabled = false
        showCoarseBubble()
        moveShelf(to: time)
    }

    private func moveShelf(to time: Date) {
        guard shelfScrubbing, let configuration else { return }
        setCoarsePosition(Double(configuration.rulerPointCount) - rulerIndex(at: time))
    }

    // `endCoarseDrag` owns the flags: clearing one first would make its `held` guard skip the release.
    func endShelfScrub(cancelled: Bool) {
        guard shelfScrubbing else { return }
        endCoarseDrag(cancelled: cancelled)
    }

    private func stopLiveScroll() {
        liveLink?.invalidate()
        liveLink = nil
        liveScroll = nil
        shelfFlight = nil
        shelf.presentedWindow = nil
        shelf.presentedNeedle = nil
    }

    // A touch during the flight keeps the ruler where it is, at the scale it shows.
    private func interruptLiveScroll() {
        guard liveScroll != nil else { return }
        let wasShelfFlight = liveScroll?.to != 0
        stopLiveScroll()
        if wasShelfFlight, let configuration { appliedRevision = configuration.onMove(position) }
        if let configuration, configuration.step != ticks.scale.pointsPerTick {
            configuration.onScale(ticks.scale.pointsPerTick)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateGeometry()
        redraw()
        if held { updateCoarseBubblePosition() }
#if targetEnvironment(simulator)
        motionElement.accessibilityFrameInContainerSpace = bounds
#endif
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelMotion() }
        else if held { showCoarseBubble() }
    }

    private func updateGeometry(at anchoredPosition: Double? = nil) {
        let anchor = anchoredPosition ?? position
        let chrome = configuration?.showsCrumbs == true && configuration?.chromeShown == true
        let frameHeight: CGFloat = chrome ? 44 : 0
        let shelfHeight: CGFloat = chrome && configuration?.shelfShown == true
            ? HistoryShelfView.height + HistoryShelfView.gap : 0
        // Folded away, the crumbs and shelf keep their places above the ruler, where they fade.
        let shelfWanted = configuration?.showsCrumbs == true && configuration?.shelfShown == true
        let crumbTop: CGFloat = chrome || configuration?.showsCrumbs != true ? 0 : -(44 + (shelfWanted ? HistoryShelfView.travel : 0))
        let rulerBounds = CGRect(x: 0, y: frameHeight + shelfHeight, width: bounds.width,
                                 height: max(0, bounds.height - frameHeight - shelfHeight))
        let contentSize = CGSize(width: bounds.width + maximumOffset, height: rulerBounds.height)
        guard anchoredPosition != nil || laidOutRuler != rulerBounds || scrollView.contentSize != contentSize else { return }
        // Rows arriving above a ruler in motion move it within this view and nothing else: resetting its offset
        // there would end the drag's momentum.
        let widthKept = laidOutRuler.width == rulerBounds.width && scrollView.contentSize.width == contentSize.width
        suppressScroll = true
        // A fold in progress holds transforms on these views, so they are placed by center and size.
        place(crumbScroll, CGRect(x: 0, y: crumbTop, width: bounds.width, height: configuration?.showsCrumbs == true ? 44 : 0))
        layoutCrumbs()
        place(shelf, CGRect(x: 0, y: crumbTop + 44, width: bounds.width, height: HistoryShelfView.height))
        if configuration?.showsCrumbs == true, chrome != chromeLaidOut { foldChrome(chrome, shelf: shelfHeight > 0) }
        else if (shelfHeight > 0) != shelfLaidOut { foldShelf(shelfHeight > 0) }
        place(ticks, rulerBounds)
        place(scrollView, rulerBounds)
        laidOutRuler = rulerBounds
        if anchoredPosition == nil, widthKept, moving {
            if contentView.frame.height != contentSize.height {
                contentView.frame.size.height = contentSize.height
                scrollView.contentSize = contentSize
            }
            suppressScroll = false
            return
        }
        contentView.frame = CGRect(origin: .zero, size: contentSize)
        scrollView.contentSize = contentSize
        let offset = CGPoint(x: ticks.scale.contentOffset(at: ticks.mapping.reverseCoordinate(at: anchor),
                                                        tickCount: ticks.tickCount), y: 0)
        if scrollView.contentOffset != offset { scrollView.setContentOffset(offset, animated: false) }
        setExactPosition(anchor)
        suppressScroll = false
    }

    private func place(_ view: UIView, _ frame: CGRect) {
        if view.bounds.size != frame.size { view.bounds.size = frame.size }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if view.center != center { view.center = center }
    }

    // The layout changes at once; the picture follows the drawer. For this one resize the drawer rides its
    // content on its bottom edge (`anchorResizeToBottom`), so the ruler and every row below it hold still on
    // screen, and it reports each frame's offset so the crumbs, which belong to the drawer's top, stay with
    // it. The shelf fades in or out of the gap that opens between them.
    private func foldShelf(_ shown: Bool) {
        shelfLaidOut = shown
        foldRevision &+= 1
        let revision = foldRevision
        shelf.layer.removeAllAnimations()
        guard let configuration, configuration.active, !configuration.reduceMotion, window != nil else {
            rideDrawerTop(0)
            shelf.alpha = 1
            shelf.isHidden = !shown
            if shown { shelf.finishTransition() }
            return
        }
        if shown {
            shelf.finishTransition()
            if shelf.isHidden { shelf.alpha = 0 }
            shelf.isHidden = false
        }
        rideDrawerTop(0)
        drawer?.anchorResizeToBottom(
            travel: shown ? HistoryShelfView.travel : -HistoryShelfView.travel) { [weak self] offset in
            guard let self, self.foldRevision == revision else { return }
            self.rideDrawerTop(offset)
        }
        UIView.animate(withDuration: shown ? 0.22 : 0.12, delay: shown ? 0.06 : 0,
                       options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) { [self] in
            shelf.alpha = shown ? 1 : 0
        } completion: { [weak self] _ in
            guard let self, !self.shelfLaidOut else { return }
            self.shelf.isHidden = true
        }
    }

    // Leaving Live brings the crumbs and shelf in above the ruler and returning folds them away. The drawer
    // rides its bottom edge as for the shelf, but both rows keep their places above the ruler and only fade,
    // so the glass grows up behind them.
    private func foldChrome(_ shown: Bool, shelf shelfShown: Bool) {
        let travel = 44 + ((shown ? shelfShown : shelfLaidOut) ? HistoryShelfView.travel : 0)
        chromeLaidOut = shown
        shelfLaidOut = shelfShown
        foldRevision &+= 1
        shelf.layer.removeAllAnimations()
        crumbScroll.layer.removeAllAnimations()
        rideDrawerTop(0)
        shelf.transform = .identity
        if shown, shelfShown { shelf.finishTransition() }
        guard let configuration, configuration.active, !configuration.reduceMotion, window != nil else {
            crumbScroll.alpha = 1; crumbScroll.isHidden = !shown
            shelf.alpha = 1; shelf.isHidden = !shelfShown
            return
        }
        if shown {
            if crumbScroll.isHidden { crumbScroll.alpha = 0 }
            crumbScroll.isHidden = false
            if shelfShown {
                if shelf.isHidden { shelf.alpha = 0 }
                shelf.isHidden = false
            }
        }
        drawer?.anchorResizeToBottom(travel: shown ? CGFloat(travel) : -CGFloat(travel)) { _ in }
        // The glass reaches the rows' places first; fading sooner drew them over the grabber.
        UIView.animate(withDuration: shown ? 0.2 : 0.12, delay: shown ? 0.14 : 0,
                       options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) { [self] in
            crumbScroll.alpha = shown ? 1 : 0
            shelf.alpha = shelfShown ? 1 : 0
        } completion: { [weak self] _ in
            guard let self else { return }
            if !self.chromeLaidOut { self.crumbScroll.isHidden = true }
            if !self.shelfLaidOut { self.shelf.isHidden = true }
        }
    }

    // The drawer has moved its content by `offset`; the crumbs give it back, and so does a shelf on its way out.
    private func rideDrawerTop(_ offset: CGFloat) {
        foldOffset = offset
        let transform = offset == 0 ? CGAffineTransform.identity : CGAffineTransform(translationX: 0, y: -offset)
        crumbScroll.transform = transform
        shelf.transform = shelfLaidOut ? .identity : transform
    }

    func cancelMotion(notifying: Bool = true) {
        if pinching && pendingScaleCommit == nil {
            pendingScaleCommit = coarseDetents.index(nearest: ticks.scale.pointsPerTick)
            scaleTo = coarseDetents.scale(at: pendingScaleCommit!)
        }
        finishScale()
        let wasMoving = moving
        let wasHeld = held
        stopLiveScroll()
        coarseDragging = false
        pinching = false
        shelfScrubbing = false
        stopSnap.reset()
        dragging = false
        decelerating = false
        velocity = 0
        if wasHeld {
            coarseGestureCancelled = true
            scrollView.isScrollEnabled = configuration?.active ?? false
            scrollView.panGestureRecognizer.isEnabled = configuration?.active ?? false
            removeCoarseBubble()
            updateAccessibility()
        } else { removeCoarseBubble() }
        suppressScroll = true
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        if scrollView.isTracking || scrollView.isDragging {
            scrollView.panGestureRecognizer.isEnabled = false
            scrollView.panGestureRecognizer.isEnabled = true
        }
        suppressScroll = false
        coarsePress.isEnabled = configuration?.active ?? false
        updateAccessibility()
        if wasMoving {
            if notifying { configuration?.onCancel() }
            recordMotion(force: true)
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard !held else { return }
        interruptLiveScroll()
        finishScale()
        if let configuration, ticks.tickCount != configuration.tickCount {
            ticks.tickCount = configuration.tickCount
            updateGeometry()
            redraw()
        }
        dragging = true
        decelerating = false
        coastsToLive = false
        velocity = 0
        lastMotionTime = ProcessInfo.processInfo.systemUptime
        lastMotionPosition = motionPosition
        lastFeedbackPosition = position
        lastBoundary = boundary(at: position)
        selectionFeedback.prepare()
        boundaryFeedback.prepare()
        interactionLiveEdge = configuration?.onBegin() ?? Date()
        recordMotion(force: true)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !suppressScroll, moving, !held, liveScroll == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let points = motionPosition
        let elapsed = now - lastMotionTime
        if elapsed > 0.001 { velocity = (points - lastMotionPosition) / elapsed }
        lastMotionTime = now
        lastMotionPosition = points
        // Momentum aimed at Live returns there on arrival instead of after its bounce settles.
        if decelerating && coastsToLive && scrolledPosition == 0 {
            stopAtLive()
            return
        }
        redraw()
        let bounded = scrolledPosition
        if let configuration { appliedRevision = configuration.onMove(bounded) }
        openChrome(at: bounded)
        feedback(at: bounded, time: now)
        recordMotion()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                  targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        self.velocity = -Double(velocity.x) * 1_000
        // UIKit clamps the target to the content, so momentum that reaches Live targets its edge.
        coastsToLive = maximumOffset - targetContentOffset.pointee.x < pixel
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard dragging, !held else { return }
        dragging = false
        decelerating = decelerate
        recordMotion(force: true)
        if !decelerate { finishMotion() }
        else if coastsToLive && scrolledPosition == 0 { stopAtLive() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if decelerating { finishMotion() }
    }

    private func stopAtLive() {
        suppressScroll = true
        scrollView.setContentOffset(CGPoint(x: maximumOffset, y: 0), animated: false)
        setExactPosition(0)
        suppressScroll = false
        redraw()
        finishMotion()
    }

    private func finishMotion(at destination: Double? = nil) {
        let bounded = destination ?? scrolledPosition
        if let configuration { appliedRevision = configuration.onMove(bounded) }
        dragging = false
        decelerating = false
        velocity = 0
        configuration?.onEnd(bounded)
        recordMotion(force: true)
        evaluateShelf()
    }

    private func redraw() {
        ticks.position = position
        ticks.snappedStop = stopSnap.boundary?.stop.id
        updateLevel()
        ticks.setNeedsDisplay()
        updateAccessibility()
        if scaleEase == nil { viewFrame = currentViewFrame() }
        updateShelf()
        updateCrumbs()
    }

    private var historySpan: TimeInterval { (ticks.landmarks ?? configuration?.landmarks)?.historySpan ?? 0 }

    private var secondsPerBar: TimeInterval {
        (ticks.interval ?? (configuration?.retentionInterval ?? 86_400) / 48) * ticks.scale.pointsPerTick
    }

    var currentLevel: HistoryRulerLevel? { ticks.levels.current }

    private func updateLevel() {
        ticks.drawTime = CACurrentMediaTime()
        guard configuration?.showsCrumbs == true else { return }
        let pixels = HistoryRulerLevels.pixelsPerDay(secondsPerBar: secondsPerBar, spacing: ticks.scale.spacing)
        let value = HistoryRulerLevels.continuousLevel(pixelsPerDay: pixels, width: bounds.width, span: historySpan)
        ticks.levels.update(continuousLevel: value, now: ticks.drawTime, reduceMotion: configuration?.reduceMotion ?? false)
        if ticks.levels.isFading, fadeLink == nil, window != nil {
            let target = HistoryRulerFadeFrameTarget(ruler: self)
            let link = CADisplayLink(target: target, selector: #selector(HistoryRulerFadeFrameTarget.frame(_:)))
            let maximum = Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, maximum), maximum: maximum, preferred: maximum)
            link.add(to: .main, forMode: .common)
            fadeLink = link
        } else if !ticks.levels.isFading, let link = fadeLink {
            link.invalidate()
            fadeLink = nil
        }
    }

    func advanceFade() {
        guard ticks.levels.isFading else { fadeLink?.invalidate(); fadeLink = nil; return }
        ticks.drawTime = CACurrentMediaTime()
        ticks.setNeedsDisplay()
    }

    private var visibleTimeRange: ClosedRange<Date>? { visibleTimeRange(at: position) }

    // The stretch in the ruler's middle nine tenths. A fit leaves 4% of the width either side of its frame,
    // and on the blended axis that sliver can hold hours of a neighboring silence, so the frames are chosen
    // from this rather than from edge to edge.
    private func framingDuration(at position: Double? = nil) -> TimeInterval? {
        visibleTimeRange(at: position ?? self.position, inset: 0.05).map { $0.upperBound.timeIntervalSince($0.lowerBound) }
    }

    private func visibleTimeRange(at position: Double, inset: CGFloat = 0) -> ClosedRange<Date>? {
        guard let configuration, configuration.rulerPointCount > 0 else { return nil }
        let count = Double(configuration.rulerPointCount)
        func time(atX x: CGFloat) -> Date {
            let coordinate = ticks.mapping.coordinate(at: count - position) + Double((x - bounds.width / 2) / ticks.scale.spacing) * ticks.scale.pointsPerTick
            // The newest fix bounds the visible span; Live itself is the clock, not history.
            let index = min(count - 1, ticks.mapping.index(at: min(count, max(0, coordinate))))
            return HistoryRulerCoarseDrag.time(at: count - index, pointCount: configuration.rulerPointCount,
                timestampAt: { configuration.timestamp(at: $0) }, liveEdge: interactionLiveEdge, retentionInterval: configuration.retentionInterval)
        }
        let a = time(atX: bounds.width * inset), b = time(atX: bounds.width * (1 - inset))
        return min(a, b)...max(a, b)
    }

    private var needleTime: Date {
        timeAtPosition(position)
    }

    private func timeAtPosition(_ position: Double) -> Date {
        guard let configuration else { return Date() }
        return HistoryRulerCoarseDrag.time(at: position, pointCount: configuration.rulerPointCount,
            timestampAt: { configuration.timestamp(at: $0) }, liveEdge: moving ? interactionLiveEdge : Date(),
            retentionInterval: configuration.retentionInterval)
    }

    // A scrub keeps the frame it began in: the stretch varies along the blended axis, and the shelf must not
    // reframe under a finger.
    private func currentShelfFrame(at position: Double? = nil) -> HistoryRulerFrame {
        if let heldShelfFrame { return heldShelfFrame }
        if let scrubShelfFrame { return scrubShelfFrame }
        // An eased scale passes every frame between its ends in a fifth of a second; the shelf changes once, on landing.
        if scaleEase != nil, position == nil, shelfLaidOut { return shelfFrame }
        return HistoryShelfFraming.automaticFrame(visible: framingDuration(at: position) ?? 0, span: historySpan,
                                                  current: shelfLaidOut ? shelfFrame : nil)
    }

    private func currentViewFrame(at position: Double? = nil) -> HistoryRulerFrame {
        HistoryShelfFraming.viewFrame(visible: framingDuration(at: position) ?? 0, span: historySpan, current: viewFrame)
    }

    private func viewInterval(_ frame: HistoryRulerFrame, at time: Date) -> DateInterval? {
        frame.interval(containing: time, calendar: Calendar.current)
    }

    private func shelfInterval(_ frame: HistoryRulerFrame, at time: Date) -> DateInterval? {
        let landmarks = ticks.landmarks ?? configuration?.landmarks
        guard let first = landmarks?.timestamps.first, let last = landmarks?.timestamps.last else { return nil }
        if let rolling = rollingShelf, rolling.frame == frame, rolling.interval.contains(time) { return rolling.interval }
        return frame.interval(containing: time, calendar: Calendar.current) ?? DateInterval(start: first, end: max(first.addingTimeInterval(1), last))
    }

    // At Live the frame ends now (`HistoryShelfFraming.rollingInterval`). It stays while the needle remains
    // inside it, so scrolling back from Live moves the window along one strip, and gives way to the
    // calendar's frames once the needle leaves it or the frame changes.
    private func refreshRollingShelf(_ frame: HistoryRulerFrame) {
        // Its end rounds up to a boundary, which must not pass under a finger.
        guard !held else { return }
        if position <= 0, liveScroll == nil, heldShelfFrame == nil {
            rollingShelf = HistoryShelfFraming.rollingInterval(frame, now: Date(), calendar: Calendar.current).map { (frame, $0) }
        } else if let rolling = rollingShelf, rolling.frame != frame || !rolling.interval.contains(needleTime) {
            rollingShelf = nil
        }
    }

    private func shelfWanted() -> Bool {
        guard let configuration, configuration.showsCrumbs, ticks.levels.current != nil else { return false }
        return HistoryShelfFraming.wanted(span: historySpan, pointCount: configuration.rulerPointCount)
    }

    private var drawer: MapControlPanelController? {
        var parent: UIResponder? = next
        while let responder = parent, !(responder is MapControlPanelController) { parent = responder.next }
        return parent as? MapControlPanelController
    }

    // Leaving Live brings the crumbs and shelf in at once, under the finger: the drawer grows up from its bottom
    // edge, so the ruler holds still beneath it. Waiting for the scroll to coast to rest showed them late.
    private func openChrome(at position: Double) {
        guard position > 0, let configuration, configuration.showsCrumbs, !configuration.chromeShown,
              configuration.active, drawer?.anchorsResizeToBottom == true else { return }
        // The shelf arrives holding what was just lived: its frame ends now, as a shelf at Live's would.
        if rollingShelf == nil, heldShelfFrame == nil {
            let frame = currentShelfFrame()
            rollingShelf = HistoryShelfFraming.rollingInterval(frame, now: Date(), calendar: Calendar.current).map { (frame, $0) }
        }
        configuration.onChrome(true)
    }

    // Every other change of height waits for the gesture, settle or flight to end: the shelf's own fold, and
    // folding both rows away at Live.
    private func evaluateShelf() {
        guard let configuration, configuration.showsCrumbs, !moving, scaleEase == nil, pendingScaleCommit == nil else { return }
        let wanted = shelfWanted()
        if wanted != configuration.shelfShown { configuration.onShelf(wanted) }
        let chrome = position > 0
        if chrome != configuration.chromeShown { configuration.onChrome(chrome) }
    }

    private func updateShelf() {
        guard shelfLaidOut, let configuration, let visible = visibleTimeRange else {
            reportShelfInterval(nil)
            return
        }
        let frame = shelfFlight?.frame ?? currentShelfFrame()
        if shelfFlight == nil { refreshRollingShelf(frame) }
        let time = shelfFlight?.needle ?? needleTime
        guard let interval = shelfFlight?.interval ?? shelfInterval(frame, at: time) else { return }
        // The map shows the routes of the frame the ruler is in, which a fit makes finer than the shelf's.
        reportShelfInterval(shelfFlight.map(\.view) ?? viewInterval(viewFrame, at: time))
        shelfFrame = frame
        shelf.frame_ = frame
        shelf.interval = interval
        shelf.visible = shelfFlight?.visible ?? visible
        shelf.needle = time
        if let flight = shelfFlight {
            func blend(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * flight.progress }
            shelf.presentedWindow = blend(flight.from.lowerBound, flight.to.lowerBound)...blend(flight.from.upperBound, flight.to.upperBound)
            shelf.presentedNeedle = blend(flight.fromNeedle, flight.toNeedle)
        }
        shelf.landmarks = ticks.landmarks ?? configuration.landmarks
        shelf.reduceMotion = configuration.reduceMotion
        shelf.windowRidesTransition = shelfFlight == nil
        shelf.canStepBack = canStepShelf(-1)
        shelf.canStepForward = canStepShelf(1)
        shelf.update()
    }

    private func reportShelfInterval(_ interval: DateInterval?) {
        guard !hasReportedShelfInterval || interval != reportedShelfInterval else { return }
        hasReportedShelfInterval = true
        reportedShelfInterval = interval
        shelfIntervalRevision &+= 1
        let revision = shelfIntervalRevision
        // Layout may be running inside SwiftUI's update; coalesce before publishing back to the model.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shelfIntervalRevision == revision else { return }
            self.configuration?.onShelfInterval(interval)
        }
    }

    private func configureCrumbs() {
        guard let configuration else { return }
        if !configuration.showsCrumbs { crumbScroll.isHidden = true }
        else if chromeLaidOut, crumbScroll.alpha == 1 { crumbScroll.isHidden = false }
        updateCrumbs()
        updateStretchAccessibility()
    }

    private func crumbButton(_ title: String, accessibility: String, selected: Bool, enabled: Bool, frame: HistoryRulerFrame) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.title = title
        // A breadcrumb trail: plain levels, with the frame in use on a pill. The pill is 28 points tall
        // inside a 44-point target.
        style.baseForegroundColor = selected ? .label : .secondaryLabel
        style.background.backgroundColor = selected ? .tertiarySystemFill : .clear
        style.cornerStyle = .capsule
        style.background.backgroundInsets = NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)
        let side: CGFloat = selected ? 10 : 8
        style.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: side, bottom: 14, trailing: side)
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFontMetrics(forTextStyle: .caption1)
                .scaledFont(for: UIFont.systemFont(ofSize: 12, weight: selected ? .semibold : .medium))
            return attributes
        }
        style.titleLineBreakMode = .byClipping
        let button = UIButton(configuration: style)
        button.titleLabel?.numberOfLines = 1
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.accessibilityLabel = accessibility
        button.accessibilityHint = "Fits this stretch on the ruler and map."
        button.isSelected = selected
        if selected { button.accessibilityTraits.insert(.selected) }
        button.isEnabled = enabled
        button.addAction(UIAction { [weak self] _ in _ = self?.fitFrame(frame) }, for: .touchUpInside)
        return button
    }

    private func layoutCrumbs() {
        let natural = frameStrip.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = max(bounds.width, natural.width)
        frameStrip.frame = CGRect(x: 0, y: 0, width: width, height: 44)
        crumbScroll.contentSize = CGSize(width: width, height: 44)
    }

    // Rebuilt only when a level, day, shelf frame or history changes, never per frame.
    private func updateCrumbs() {
        guard let configuration, configuration.showsCrumbs else { return }
        let landmarks = ticks.landmarks ?? configuration.landmarks
        let empty = configuration.rulerPointCount == 0
        let time = needleTime
        let level = ticks.levels.current ?? .points
        let calendar = Calendar.current, locale = Locale.current, today = Date()
        let key = CrumbKey(day: calendar.startOfDay(for: time), today: calendar.startOfDay(for: today),
            span: landmarks.historySpan, level: level, shelf: viewFrame, empty: empty,
            active: configuration.active, calendar: calendar, locale: locale,
            textSize: traitCollection.preferredContentSizeCategory)
        guard key != crumbKey else { return }
        crumbKey = key
        let items: [HistoryRulerCrumb] = empty ? [.init(frame: .day, title: "Today", accessibility: "Today")]
            : HistoryRulerCrumbs.items(at: time, span: landmarks.historySpan, level: level, today: today,
                                       calendar: calendar, locale: locale)
        crumbs = items
        // The pill marks the frame the ruler is in. Crumbs run coarse to fine, so where that frame has no
        // crumb of its own the nearest coarser one stands for it, and All when there is none.
        let frames = HistoryRulerFrame.allCases
        let pill = viewFrame == .all ? nil : items.lastIndex {
            (frames.firstIndex(of: $0.frame) ?? 0) >= (frames.firstIndex(of: viewFrame) ?? 0)
        }
        for view in frameStrip.arrangedSubviews { frameStrip.removeArrangedSubview(view); view.removeFromSuperview() }
        crumbButtons.removeAll(keepingCapacity: true)
        for (index, item) in items.enumerated() {
            if index > 0 {
                let separator = UIImageView(image: UIImage(systemName: "chevron.right",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold)))
                separator.tintColor = .tertiaryLabel
                separator.contentMode = .center
                separator.setContentHuggingPriority(.required, for: .horizontal)
                separator.setContentCompressionResistancePriority(.required, for: .horizontal)
                separator.isAccessibilityElement = false
                frameStrip.addArrangedSubview(separator)
            }
            let selected = index == pill
            let button = crumbButton(item.title, accessibility: item.accessibility, selected: selected,
                                     enabled: configuration.active && !empty, frame: item.frame)
            frameStrip.addArrangedSubview(button)
            crumbButtons.append(button)
        }
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        frameStrip.addArrangedSubview(spacer)
        if !empty {
            let all = crumbButton("All", accessibility: "Fit all history", selected: pill == nil,
                                  enabled: configuration.active, frame: .all)
            frameStrip.addArrangedSubview(all)
            crumbButtons.append(all)
        }
        scrollView.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Finer Scale", target: self, selector: #selector(finerScale)),
            UIAccessibilityCustomAction(name: "Coarser Scale", target: self, selector: #selector(coarserScale))
        ] + items.map { item in
            UIAccessibilityCustomAction(name: item.accessibility) { [weak self] _ in self?.fitFrame(item.frame) ?? false }
        } + (empty ? [] : [UIAccessibilityCustomAction(name: "Fit all history") { [weak self] _ in self?.fitFrame(.all) ?? false }])
        updateStretchAccessibility()
    }

#if !WHEREWOLF_APP_STORE
    // Render fixtures hold the shelf at one frame without fitting the ruler to it.
    func holdShelfFrame(_ frame: HistoryRulerFrame?) {
        heldShelfFrame = frame
        redraw()
    }
#endif

    var crumbTitles: [String] { crumbs.map(\.title) + (crumbButtons.count > crumbs.count ? ["All"] : []) }
    var selectedCrumbTitle: String? { crumbButtons.first { $0.isSelected }?.configuration?.title }
    var shelfVisible: Bool { shelfLaidOut }
    var chromeVisible: Bool { chromeLaidOut }
    var isFolding: Bool { foldOffset != 0 }
    var shelfFrameShown: HistoryRulerFrame { shelfFrame }
    var viewFrameShown: HistoryRulerFrame { viewFrame }
    var shelfWantedNow: Bool { shelfWanted() }
    var isHeld: Bool { held }
    var acceptsScrolls: Bool { scrollView.isScrollEnabled && scrollView.panGestureRecognizer.isEnabled }
    var bubbleShown: Bool { coarseBubbleVisible }

    @discardableResult
    func fitFrame(_ frame: HistoryRulerFrame) -> Bool {
        // Freeze at the displayed needle before calculating its calendar frame, including during a coast.
        cancelMotion()
        guard let configuration, configuration.active,
              let stretch = configuration.landmarks.stretch(frame: frame, at: Double(ticks.tickCount) - position) else { return false }
        (configuration.onCrumb ?? configuration.onFit)(stretch)
        return true
    }

    @objc private func labelTapped(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        _ = fitLabel(at: gesture.location(in: ticks))
    }

    @discardableResult
    func fitLabel(at point: CGPoint) -> Bool {
        guard let target = HistoryRulerHitTarget.pick(at: point, in: ticks.hitTargets, bounds: ticks.bounds),
              let configuration, configuration.active else { return false }
        cancelMotion()
        configuration.onFit(target.stretch)
        return true
    }

    private func updateStretchAccessibility() {
        var seen: [HistoryRulerStretch] = []
        let targets = UIAccessibility.isVoiceOverRunning ? ticks.hitTargets.filter {
            guard !seen.contains($0.stretch) else { return false }
            seen.append($0.stretch)
            return true
        } : []
        stretchElements = targets.map { target in
            let element = HistoryRulerStretchElement(accessibilityContainer: self)
            element.accessibilityLabel = target.stretch.accessibility
            element.accessibilityHint = "Fits this stretch on the ruler and map."
            element.accessibilityTraits = .button
            element.accessibilityFrameInContainerSpace = ticks.convert(target.touchFrame(in: ticks.bounds), to: self)
            element.activate = { [weak self] in
                guard let self, let configuration = self.configuration, configuration.active else { return false }
                self.cancelMotion()
                configuration.onFit(target.stretch)
                return true
            }
            return element
        }
        var elements: [Any] = chromeLaidOut ? crumbButtons : []
        if shelfLaidOut { elements.append(shelf) }
        elements.append(scrollView)
#if targetEnvironment(simulator)
        elements.append(motionElement)
#endif
        elements.append(contentsOf: stretchElements)
        accessibilityElements = elements
    }

    @objc private func accessibilityStatusChanged() { updateStretchAccessibility() }

    private func setScale(_ scale: HistoryRulerCoarseDrag.Scale, animated: Bool) {
        scaleLink?.invalidate()
        scaleLink = nil
        scaleEase = nil
        scaleTo = scale
        guard animated, ticks.scale != scale, window != nil else {
            finishScale()
            evaluateShelf()
            return
        }
        scaleEase = .init(from: ticks.scale.pointsPerTick, to: scale.pointsPerTick,
                          start: ProcessInfo.processInfo.systemUptime)
        let target = HistoryRulerScaleFrameTarget(ruler: self)
        let link = CADisplayLink(target: target, selector: #selector(HistoryRulerScaleFrameTarget.frame(_:)))
        let maximum = Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        scaleLink = link
        redraw()
    }

    func advanceScale(at time: Double) {
        guard let ease = scaleEase else { return }
        applyScale(ease.value(at: time))
        if ease.progress(at: time) == 1 { finishScale(); evaluateShelf() }
    }

    private func applyScale(_ value: Double) {
        let anchor = position
        ticks.scale = HistoryRulerCoarseDrag.scale(step: value, coarsest: coarseDetents.steps[0])
        updateGeometry(at: anchor)
        redraw()
        if reportsContinuousScale {
            configuration?.onContinuousScale(.init(pointsPerBar: value, detents: coarseDetents, width: bounds.width,
                                                   axis: ticks.landmarks?.rulerAxis, interval: ticks.interval))
        }
    }

    private func finishScale() {
        scaleLink?.invalidate()
        scaleLink = nil
        scaleEase = nil
        applyScale(scaleTo.pointsPerTick)
        if let level = pendingScaleCommit {
            pendingScaleCommit = nil
            coarseLevel = level
            configuration?.onScale(coarseDetents.steps[level])
        }
        if reportsContinuousScale {
            reportsContinuousScale = false
            configuration?.onContinuousScale(nil)
        }
    }

    static func levelName(_ level: HistoryRulerLevel) -> String {
        switch level {
        case .points: return "showing points"
        case .stops: return "showing stops"
        case .days: return "showing days"
        case .months: return "showing months"
        case .years: return "showing years"
        }
    }

    var displayedPointsPerBar: Double { ticks.scale.pointsPerTick }
    var anchoredPosition: Double { position }
    var visibleStretchTargets: [HistoryRulerHitTarget] { ticks.hitTargets }
    var displayedAxis: HistoryRulerAxis? { ticks.landmarks?.rulerAxis }

    // UIView's own method and the delegate's share this selector; both reach here for the ruler's recognizers.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinch {
            return configuration?.active == true && !coarseDragging && !shelfScrubbing && !coarseGestureCancelled
                && pinch.location(in: self).y >= scrollView.frame.minY
        }
        if gestureRecognizer === coarsePress {
            return configuration?.active == true && !pinching && !dragging && !shelfScrubbing && coarsePress.numberOfTouches == 1
                && coarsePress.location(in: self).y >= scrollView.frame.minY
        }
        if gestureRecognizer === labelTap { return configuration?.active == true && !held }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // A second finger can take over a one-finger scroll, but cannot take over a hold.
        (gestureRecognizer === pinch && other === scrollView.panGestureRecognizer)
            || (other === pinch && gestureRecognizer === scrollView.panGestureRecognizer)
    }

    @objc private func finerScale() -> Bool { adjustScale(by: 1) }
    @objc private func coarserScale() -> Bool { adjustScale(by: -1) }

    private func adjustScale(by direction: Int) -> Bool {
        cancelMotion()
        let next = min(coarseDetents.steps.count - 1, max(0, coarseLevel + direction))
        guard next != coarseLevel else { return false }
        changeScale(to: next)
        return true
    }

    private func changeScale(to level: Int) {
        guard level != coarseLevel else { return }
        coarseLevel = level
        let scale = coarseDetents.scale(at: level)
        setScale(scale, animated: configuration?.reduceMotion != true)
        configuration?.onScale(scale.pointsPerTick)
        if held { publishHoldScale(); updateCoarseBubble() }
        coarseFeedback.impactOccurred(intensity: 0.55)
        coarseFeedback.prepare()
    }

    @objc private func pinchChanged(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            beginPinch()
        case .changed:
            updatePinch(scale: Double(pinch.scale))
        case .ended:
            endPinch(scale: Double(pinch.scale), velocity: Double(pinch.velocity))
        case .cancelled, .failed:
            endPinch(scale: Double(pinch.scale), cancelled: true)
            coarseGestureCancelled = false
        default:
            break
        }
    }

    func beginPinch() {
        guard !held, configuration?.active == true else { return }
        interruptLiveScroll()
        // A pinch interrupts the curve at its displayed value rather than its target.
        let value = ticks.scale.pointsPerTick
        scaleLink?.invalidate()
        scaleLink = nil
        scaleEase = nil
        pendingScaleCommit = nil
        let continuing = reportsContinuousScale
        reportsContinuousScale = false
        scaleTo = ticks.scale
        cancelMotion(notifying: false)
        reportsContinuousScale = true
        pinching = true
        coarseGestureCancelled = true
        pinchStartStep = value
        stopSnap.reset()
        interactionLiveEdge = configuration?.onBegin() ?? Date()
        scrollView.isScrollEnabled = false
        coarsePress.isEnabled = false
        publishHoldScale()
        if !continuing { applyScale(value) }
        showCoarseBubble()
    }

    func updatePinch(scale: Double) {
        guard pinching else { return }
        applyScale(HistoryRulerCoarseDrag.continuous(start: pinchStartStep, pinchScale: scale,
                                                    coarsest: coarseDetents.steps[0]))
        updateCoarseBubble()
    }

    func endPinch(scale: Double, velocity: Double = 0, cancelled: Bool = false) {
        guard pinching else { return }
        if !cancelled { updatePinch(scale: scale) }
        let target = coarseDetents.settleTarget(at: ticks.scale.pointsPerTick,
                                               velocity: cancelled ? 0 : velocity, pinchScale: scale)
        pendingScaleCommit = target
        setScale(coarseDetents.scale(at: target), animated: configuration?.reduceMotion != true)
        endCoarseDrag(cancelled: cancelled)
    }

    @objc private func coarsePressChanged(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began:
            guard !coarseGestureCancelled else { return }
            beginCoarseDrag(at: press.location(ofTouch: 0, in: window))
        case .changed:
            guard coarseDragging else { return }
            let location = press.location(ofTouch: 0, in: window)
            let translation = hold.translation(to: location)
            if translation != 0 { moveCoarse(translation: translation, finger: location.x) }
        case .ended:
            coarseGestureCancelled = false
            if coarseDragging { endCoarseDrag() }
        case .cancelled, .failed:
            if coarseDragging { cancelMotion() }
            coarseGestureCancelled = false
        default:
            break
        }
    }

    private func beginCoarseDrag(at location: CGPoint) {
        guard !held, configuration?.active == true, !dragging else { return }
        interruptLiveScroll()
        finishScale()
        if decelerating { cancelMotion() }
        coarseGestureCancelled = false
        coarseDragging = true
        hold = HistoryRulerCoarseDrag.Hold(at: location)
        stopSnap.reset()
        interactionLiveEdge = configuration?.onBegin() ?? Date()
        publishHoldScale()
        velocity = 0
        lastFeedbackPosition = min(Double(ticks.tickCount), max(0, position))
        lastBoundary = boundary(at: lastFeedbackPosition)
        scrollView.isScrollEnabled = false
        scrollView.panGestureRecognizer.isEnabled = false
        showCoarseBubble()
        updateAccessibility()
        coarseFeedback.prepare()
        coarseFeedback.impactOccurred(intensity: 0.8)
        selectionFeedback.prepare()
        boundaryFeedback.prepare()
        moveCoarse(translation: 0, finger: location.x)
        recordMotion(force: true)
    }

    private func publishHoldScale() {
        let scale = coarseDetents.scale(at: coarseLevel)
        configuration?.onHold(ReplayRulerHold(pointsPerBar: scale.pointsPerTick,
                                             visibleBars: Double(bounds.width / scale.spacing),
                                             coarseness: HistoryRulerCoarseDrag.coarseness(
                                                step: scale.pointsPerTick, coarsest: coarseDetents.steps[0])))
    }

    private func moveCoarse(translation: CGFloat, finger: CGFloat) {
        guard let configuration else { return }
        let previousSnap = stopSnap.boundary
        let target = stopSnap.move(position: min(Double(ticks.tickCount), max(0, position)),
                                   translation: Double(translation), finger: Double(finger),
                                   pointsPerBar: ticks.scale.pointsPerTick, spacing: Double(ticks.scale.spacing),
                                   pointCount: configuration.rulerPointCount,
                                   landmarks: ticks.landmarks ?? configuration.landmarks, mapping: ticks.mapping)
        if stopSnap.boundary != nil && stopSnap.boundary != previousSnap {
            selectionFeedback.selectionChanged()
            selectionFeedback.prepare()
            lastFeedbackTime = ProcessInfo.processInfo.systemUptime
        }
        setCoarsePosition(target)
    }

    private func setCoarsePosition(_ target: Double) {
        let bounded = min(Double(ticks.tickCount), max(0, target))
        suppressScroll = true
        scrollView.setContentOffset(CGPoint(x: ticks.scale.contentOffset(at: ticks.mapping.reverseCoordinate(at: bounded),
                                                                         tickCount: ticks.tickCount), y: 0), animated: false)
        setExactPosition(bounded)
        suppressScroll = false
        redraw()
        let now = ProcessInfo.processInfo.systemUptime
        if let configuration { appliedRevision = configuration.onMove(bounded) }
        openChrome(at: bounded)
        updateCoarseBubble()
        if shelfScrubbing { shelfFeedback(time: now) } else { feedback(at: bounded, time: now) }
        recordMotion()
    }

    private func endCoarseDrag(cancelled: Bool = false) {
        guard held else { return }
        let bounded = min(Double(ticks.tickCount), max(0, position))
        let wasScrubbing = coarseDragging || shelfScrubbing
        coarseDragging = false
        pinching = false
        shelfScrubbing = false
        stopSnap.reset()
        coarseGestureCancelled = false
        coarsePress.isEnabled = false
        scrollView.isScrollEnabled = configuration?.active ?? false
        scrollView.panGestureRecognizer.isEnabled = configuration?.active ?? false
        removeCoarseBubble()
        updateAccessibility()
        if wasScrubbing, let configuration { appliedRevision = configuration.onMove(bounded) }
        if cancelled { configuration?.onCancel() }
        else { configuration?.onEnd(bounded) }
        coarsePress.isEnabled = configuration?.active ?? false
        recordMotion(force: true)
        if pendingScaleCommit == nil && scaleEase == nil { evaluateShelf() }
    }

    private func updateAccessibility() {
        let stop = position > 0 ? ticks.landmarks?.stop(containing: Double(ticks.tickCount) - position,
                                                       pointCount: configuration?.rulerPointCount) : nil
        let level = ticks.levels.current.map { ", \(Self.levelName($0))" } ?? ""
        let flight = position > 0 && stop == nil
            ? ticks.landmarks?.flightGap(containing: Double(ticks.tickCount) - position) : nil
        let value = currentValue + (stop.map { ", \($0.accessibility)" } ?? flight.map { ", \($0.title)" } ?? "")
        scrollView.accessibilityValue = "\(value), \(scaleLabel.accessibility)\(level)"
        scrollView.accessibilityHint = held
            ? "Drag sideways to scrub while holding, or pinch to change the scale. Release to stop."
            : normalAccessibilityHint
    }

    private func showCoarseBubble() {
        guard held else { return }
        if let window {
            if coarseBubble.superview !== window {
                coarseBubble.removeFromSuperview()
                window.addSubview(coarseBubble)
            }
        } else if coarseBubble.superview !== self {
            coarseBubble.removeFromSuperview()
            addSubview(coarseBubble)
        }
        coarseBubble.isHidden = false
        updateCoarseBubble()
    }

    private func updateCoarseBubble() {
        guard held else { return }
        let value = currentValue
        if coarseBubble.valueLabel.text != value { coarseBubble.valueLabel.text = value }
        coarseBubble.setEvent(stopSnap.boundary)
        let scale = scaleLabel.text
        if coarseBubble.captionLabel.text != scale { coarseBubble.captionLabel.text = scale }
        coarseBubble.isHidden = false
        updateAccessibility()
        updateCoarseBubblePosition()
    }

    private func updateCoarseBubblePosition() {
        guard held, let host = coarseBubble.superview else { return }
        var anchor = convert(CGPoint(x: bounds.midX, y: bounds.minY), to: host)
        if drawerSheet?.window !== window { drawerSheet = nil }
        if drawerSheet == nil { drawerSheet = findDrawer(in: host) }
        let hasDrawer = drawerSheet != nil
        if let drawerSheet {
            let layer = drawerSheet.layer.presentation() ?? drawerSheet.layer
            let frame = layer.convert(layer.bounds, to: host.layer.presentation() ?? host.layer)
            anchor = CGPoint(x: frame.midX, y: frame.minY)
        }
        let width = min(260, max(1, host.bounds.width - 24))
        let height = coarseBubble.preferredHeight
        let left = max(12, min(anchor.x - width / 2, host.bounds.width - width - 12))
        let above = anchor.y - height - 8
        let below = convert(CGPoint(x: bounds.midX, y: bounds.maxY), to: host).y + 8
        let desired = hasDrawer || above >= host.safeAreaInsets.top + 8 ? above : below
        let top = max(host.safeAreaInsets.top + 8, min(desired, host.bounds.height - host.safeAreaInsets.bottom - height - 8))
        coarseBubble.frame = CGRect(x: left, y: top, width: width, height: height)
    }

    private func findDrawer(in view: UIView) -> UIView? {
        guard !view.isHidden, view.alpha > 0.01 else { return nil }
        if view.accessibilityIdentifier == MapControlPanelController.sheetIdentifier { return view }
        for child in view.subviews {
            if let drawer = findDrawer(in: child) { return drawer }
        }
        return nil
    }

    private func removeCoarseBubble() {
        coarseBubble.removeFromSuperview()
        coarseBubble.isHidden = true
    }

    // A shelf scrub crosses thousands of points, so it ticks at the shelf's own marks instead of each bar.
    private func shelfFeedback(time: Double) {
        let marks = shelf.tickTimes, needle = shelf.needle
        let index = HistoryLandmarks.lowerBound(marks.count) { marks[$0] > needle }
        defer { lastShelfTick = index }
        guard let last = lastShelfTick, last != index, time - lastFeedbackTime >= 0.06 else { return }
        shelfTickFeedbacks += 1
        selectionFeedback.selectionChanged()
        selectionFeedback.prepare()
        lastFeedbackTime = time
    }

    private func boundary(at position: Double) -> Int? {
        if position <= 0 { return 0 }
        if position >= Double(ticks.tickCount) { return ticks.tickCount }
        return nil
    }

    private func feedback(at position: Double, time: Double) {
        let edge = boundary(at: position)
        let crossedTick = position > lastFeedbackPosition
            ? floor(position) > floor(lastFeedbackPosition)
            : ceil(position) < ceil(lastFeedbackPosition)
        if let edge, edge != lastBoundary {
            boundaryFeedback.impactOccurred(intensity: 0.65)
            boundaryFeedback.prepare()
            lastFeedbackTime = time
        } else if crossedTick && time - lastFeedbackTime >= 0.055 {
            selectionFeedback.selectionChanged()
            selectionFeedback.prepare()
            lastFeedbackTime = time
        }
        lastBoundary = edge
        lastFeedbackPosition = position
    }

    private func recordMotion(force: Bool = false) {
#if targetEnvironment(simulator)
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastSampleTime >= 1.0 / 30.0 else { return }
        lastSampleTime = now
        motionSamples.append([now, motionPosition, velocity,
                              dragging ? 1 : 0, decelerating ? 1 : 0])
        if motionSamples.count > 180 { motionSamples.removeFirst(motionSamples.count - 180) }
#endif
    }

#if targetEnvironment(simulator)
    var motionValue: String {
        let values: [String: Any] = [
            "position": motionPosition, "ticks": position,
            "velocity": velocity, "dragging": dragging, "decelerating": decelerating,
            "coarse": coarseDragging,
            "pinching": pinching,
            "bubbleVisible": coarseBubbleVisible,
            "bubbleGlass": coarseBubble.usesLiquidGlass,
            "bubbleTime": coarseBubbleVisible ? (coarseBubble.valueLabel.text ?? "") : "",
            "pointsPerTick": ticks.scale.pointsPerTick, "tickSpacing": ticks.scale.spacing,
            "level": coarseLevel,
            "bubbleScale": coarseBubbleVisible ? (coarseBubble.captionLabel.text ?? "") : "",
            "maximum": Double(maximumOffset), "decelerationRate": scrollView.decelerationRate.rawValue,
            "sampleColumns": ["uptime", "position", "velocity", "dragging", "decelerating"],
            "samples": motionSamples
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]),
              let value = String(data: data, encoding: .utf8) else { return "{}" }
        return value
    }
#endif
}

private final class HistoryRulerStretchElement: UIAccessibilityElement {
    var activate: () -> Bool = { false }
    override func accessibilityActivate() -> Bool { activate() }
}

@MainActor
private final class HistoryRulerLiveFrameTarget: NSObject {
    private weak var ruler: HistoryRulerContainer?

    init(ruler: HistoryRulerContainer) { self.ruler = ruler }

    @objc func frame(_ link: CADisplayLink) {
        guard let ruler else { link.invalidate(); return }
        ruler.advanceLiveScroll(at: link.timestamp)
    }
}

@MainActor
private final class HistoryRulerFadeFrameTarget: NSObject {
    private weak var ruler: HistoryRulerContainer?

    init(ruler: HistoryRulerContainer) { self.ruler = ruler }

    @objc func frame(_ link: CADisplayLink) {
        guard let ruler else { link.invalidate(); return }
        ruler.advanceFade()
    }
}

@MainActor
private final class HistoryRulerScaleFrameTarget: NSObject {
    private weak var ruler: HistoryRulerContainer?

    init(ruler: HistoryRulerContainer) { self.ruler = ruler }

    @objc func frame(_ link: CADisplayLink) {
        guard let ruler else { link.invalidate(); return }
        ruler.advanceScale(at: link.timestamp)
    }
}

#if targetEnvironment(simulator)
private final class HistoryRulerMotionElement: UIAccessibilityElement {
    weak var ruler: HistoryRulerContainer?

    override var accessibilityValue: String? {
        get { ruler?.motionValue }
        set {}
    }
}
#endif

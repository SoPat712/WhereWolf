import MapKit
import os

private let flightTilesLog = Logger(subsystem: "me.joshpatra.WhereWolf", category: "FlightTiles")

// While the camera follows the replay marker and the marker is in the air, the map frames the whole flight's arc,
// then flies back to the marker on landing. One transition in, one out; a freed camera or the overview is left alone.
// A flight is named by its arrival fix's time, which stays put when arriving history shifts every index.
struct ReplayFlightFraming: Equatable {
    enum Action: Equatable {
        case none
        // Fly out to fit this flight's arc and hold it there.
        case enter(Date)
        // Landed, or the needle left the flight: fly back to the marker at the follow distance.
        case leave
        // The camera stopped following during the flight; it stays where the person left it.
        case release
    }

    private(set) var framed: Date?
    // A zoom during a flight takes the camera to the marker; the rest of that flight follows it normally.
    private(set) var declined: Date?

    mutating func update(edge: Date?, following: Bool) -> Action {
        if declined != edge { declined = nil }
        guard following else {
            guard framed != nil else { return .none }
            framed = nil
            return .release
        }
        if let edge, edge != declined {
            guard framed != edge else { return .none }
            framed = edge
            return .enter(edge)
        }
        guard framed != nil else { return .none }
        framed = nil
        return .leave
    }

    mutating func decline() {
        declined = framed
        framed = nil
    }

    mutating func reset() { self = Self() }
}

enum ReplayFlightTiles {
    // While playing, a flight this far ahead of the needle warms before the ruler reaches it.
    static let playbackLookahead: TimeInterval = 3 * 3_600
    static let fixSnapshotSide: CGFloat = 320

    // Flight edges due for warming: any with a fix inside the ruler's visible stretch, the one the marker is in,
    // and while playing, any departing within the lookahead after the needle.
    static func due(flightEdges: IndexSet, timestamps: [Date], window: Range<Int>, position: Double,
                    playing: Bool, lookahead: TimeInterval = playbackLookahead) -> [Int] {
        guard !flightEdges.isEmpty, !timestamps.isEmpty, position.isFinite else { return [] }
        let base = min(timestamps.count - 1, max(0, Int(floor(position))))
        let next = min(timestamps.count - 1, base + 1)
        let fraction = min(1, max(0, position - Double(base)))
        let needle = timestamps[base].addingTimeInterval(timestamps[next].timeIntervalSince(timestamps[base]) * fraction)
        return Array(flightEdges).filter { edge in
            guard edge > 0, edge < timestamps.count else { return false }
            if window.contains(edge) || window.contains(edge - 1) { return true }
            if Double(edge - 1) <= position, position <= Double(edge) { return true }
            guard playing else { return false }
            let departure = timestamps[edge - 1]
            return departure >= needle && departure.timeIntervalSince(needle) <= lookahead
        }
    }

    // The arc's bounds in map points, unwrapped across the antimeridian so they stay one piece.
    static func bounds(_ coordinates: [CLLocationCoordinate2D]) -> MKMapRect? {
        guard let first = coordinates.first else { return nil }
        let world = MKMapRect.world.width
        var previous = MKMapPoint(first).x
        var minX = previous, maxX = previous, minY = MKMapPoint(first).y, maxY = minY
        for coordinate in coordinates.dropFirst() {
            let point = MKMapPoint(coordinate)
            var x = point.x
            x -= ((x - previous) / world).rounded() * world
            previous = x
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        guard minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite else { return nil }
        return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

// Once per flight per launch, at most two snapshots at a time. A flight cancelled before every part finished
// may warm again later.
struct ReplayTileWarmupPlan: Equatable {
    enum Part: Int, CaseIterable, Hashable {
        case arc, arrival, departure
    }

    struct Job: Hashable {
        let flight: Date
        let part: Part
    }

    static let maximumRunning = 2
    private(set) var requested: Set<Date> = []
    private(set) var waiting: [Job] = []
    private(set) var running: Set<Job> = []
    private var expected: [Date: Int] = [:]
    private var succeeded: [Date: Int] = [:]

    mutating func request(_ flight: Date, parts: [Part] = Part.allCases) -> [Job] {
        guard !parts.isEmpty, requested.insert(flight).inserted else { return [] }
        expected[flight] = parts.count
        waiting += parts.map { Job(flight: flight, part: $0) }
        return startable()
    }

    mutating func finish(_ job: Job, succeeded ok: Bool) -> [Job] {
        guard running.remove(job) != nil else { return [] }
        if ok { succeeded[job.flight, default: 0] += 1 }
        return startable()
    }

    // The running jobs to cancel.
    mutating func cancelAll() -> [Job] {
        let cancelled = Array(running)
        for flight in Set(cancelled.map(\.flight) + waiting.map(\.flight)) {
            requested.remove(flight)
            expected[flight] = nil
            succeeded[flight] = nil
        }
        running = []
        waiting = []
        return cancelled
    }

    func isWarm(_ flight: Date) -> Bool {
        expected[flight].map { succeeded[flight, default: 0] >= $0 } ?? false
    }

    func isWarming(_ flight: Date) -> Bool {
        running.contains { $0.flight == flight } || waiting.contains { $0.flight == flight }
    }

    private mutating func startable() -> [Job] {
        var started: [Job] = []
        while running.count < Self.maximumRunning, !waiting.isEmpty {
            let job = waiting.removeFirst()
            running.insert(job)
            started.append(job)
        }
        return started
    }
}

// MapKit has no public tile prefetch. Rendering a snapshot of a region at the zoom the map will need normally
// fills MapKit's shared tile cache, so the flight's arc and both ends draw sooner when the camera gets there.
@MainActor
final class ReplayTileWarmer {
    static let shared = ReplayTileWarmer()
    nonisolated static var log: Logger { flightTilesLog }

    private var plan = ReplayTileWarmupPlan()
    private var pending: [ReplayTileWarmupPlan.Job: MKMapSnapshotter.Options] = [:]
    private var snapshotters: [ReplayTileWarmupPlan.Job: MKMapSnapshotter] = [:]
    private let start: (MKMapSnapshotter.Options, @escaping (Bool) -> Void) -> MKMapSnapshotter?

    init(start: ((MKMapSnapshotter.Options, @escaping (Bool) -> Void) -> MKMapSnapshotter?)? = nil) {
        self.start = start ?? { options, done in
            let snapshotter = MKMapSnapshotter(options: options)
            // The image itself is not needed; rendering it is the point.
            snapshotter.start(with: .global(qos: .utility)) { snapshot, _ in done(snapshot != nil) }
            return snapshotter
        }
    }

    // Launch with `-WhereWolfFlightTileWarmupOff YES` to measure the same flights without warming.
    static var enabled: Bool {
#if WHEREWOLF_APP_STORE
        true
#else
        !UserDefaults.standard.bool(forKey: "WhereWolfFlightTileWarmupOff")
#endif
    }

    var runningCount: Int { plan.running.count }

    func hasRequested(_ flight: Date) -> Bool { plan.requested.contains(flight) }

    func state(of flight: Date) -> String {
        plan.isWarm(flight) ? "warm" : plan.isWarming(flight) ? "warming" : Self.enabled ? "cold" : "off"
    }

    func warm(_ flight: Date, parts: [(ReplayTileWarmupPlan.Part, MKMapSnapshotter.Options)]) {
        guard Self.enabled, !plan.requested.contains(flight) else { return }
        for (part, options) in parts { pending[ReplayTileWarmupPlan.Job(flight: flight, part: part)] = options }
        launch(plan.request(flight, parts: parts.map(\.0)))
    }

    func cancelAll() {
        guard !plan.running.isEmpty || !plan.waiting.isEmpty else { return }
        for job in plan.cancelAll() { snapshotters.removeValue(forKey: job)?.cancel() }
        pending.removeAll()
    }

    private func launch(_ jobs: [ReplayTileWarmupPlan.Job]) {
        for job in jobs {
            guard let options = pending.removeValue(forKey: job) else { continue }
            let begun = CACurrentMediaTime()
            let snapshotter = start(options) { [weak self] ok in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finish(job, ok: ok, since: begun) }
                }
            }
            if let snapshotter { snapshotters[job] = snapshotter }
        }
    }

    // Tests finish jobs by hand; a snapshotter that already finished or was cancelled is ignored.
    func finish(_ job: ReplayTileWarmupPlan.Job, ok: Bool, since begun: TimeInterval? = nil) {
        guard plan.running.contains(job) else { return }
        snapshotters.removeValue(forKey: job)
#if !WHEREWOLF_APP_STORE
        if let begun {
            Self.log.notice("warm \(String(describing: job.part), privacy: .public) \(ok ? "done" : "failed", privacy: .public) in \(CACurrentMediaTime() - begun, format: .fixed(precision: 2), privacy: .public) s")
        }
#endif
        launch(plan.finish(job, succeeded: ok))
    }
}

#if !WHEREWOLF_APP_STORE
// From a flight camera transition landing to MapKit's next fully rendered map, so warming can be compared on a
// device. Logs no coordinates.
struct ReplayFlightRenderLog {
    private var landed: (time: TimeInterval, phase: String, warm: String)?

    mutating func land(phase: String, warm: String, at time: TimeInterval) {
        landed = (time, phase, warm)
    }

    // MapKit starts no render when the landed view was already drawn.
    mutating func idle(at time: TimeInterval) {
        guard let landed, time - landed.time >= 0.25 else { return }
        ReplayTileWarmer.log.notice("flight \(landed.phase, privacy: .public) landed already rendered, tiles \(landed.warm, privacy: .public)")
        self.landed = nil
    }

    mutating func rendered(fully: Bool, at time: TimeInterval) {
        guard fully, let landed else { return }
        ReplayTileWarmer.log.notice("flight \(landed.phase, privacy: .public) landed to fully rendered \(time - landed.time, format: .fixed(precision: 2), privacy: .public) s, tiles \(landed.warm, privacy: .public)")
        self.landed = nil
    }

    var isWaiting: Bool { landed != nil }
}
#endif

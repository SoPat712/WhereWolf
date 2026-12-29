import Foundation
import CryptoKit
import Observation
import CoreLocation
import MapKit
import UIKit

extension Notification.Name {
    static let serverHistoryChanged = Notification.Name("WhereWolfServerHistoryChanged")
    static let serverHistoryNamesChanged = Notification.Name("WhereWolfServerHistoryNamesChanged")
}

struct ServerHistorySnapshot {
    var firstDay: Date?
    var days: [ServerHistoryDay] = []
    var points: [Date: [ServerHistoryPoint]] = [:]
    var loadingDays: Set<Date> = []
    var calendar: Calendar = .current
    var tracks: [Date: [[MKMapPoint]]] = [:]
    var stopNames = DawarichStopNames()
    var windows: [Date: [ServerHistoryWindowProgress]] = [:]

    func coverage(on day: Date) -> [ServerHistoryWindow] {
        if let progress = windows[day], !progress.isEmpty {
            return ServerHistoryWindow.merged(progress.map(\.coverage))
        }
        // Old cache entries and complete in-memory snapshots predate window records.
        guard points[day] != nil, days.first(where: { $0.day == day })?.state != .partial, let end = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
        return [.init(start: day, end: end)]
    }

    /// Whether the part of a range that falls on a day has been downloaded.
    func covers(_ range: ClosedRange<Date>, on day: Date) -> Bool {
        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return false }
        let start = max(day, range.lowerBound), end = min(next, range.upperBound)
        return coverage(on: day).contains { $0.start <= start && $0.end >= end }
    }

    func contains(_ time: Date) -> Bool {
        coverage(on: calendar.startOfDay(for: time)).contains { $0.contains(time) }
    }
}

enum ServerHistoryRequestSource: Hashable { case ruler, calendar, calendarMonth, navigation, phoneNames }

@MainActor
protocol ServerHistorySource: AnyObject {
    var snapshot: ServerHistorySnapshot { get }
    func requestDays(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource)
    func request(_ demand: ServerHistoryDemand?, source: ServerHistoryRequestSource)
    func points(on date: Date) async -> [RecordedLocation]
    func requestStopNames(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource)
    func requestTracks(in range: ClosedRange<Date>)
    func cancelPointRequests()
    func cancelTrackRequests()
}

enum ServerHistoryResolution: Int {
    case points, days, index

    init(visibleSeconds: TimeInterval) {
        self = visibleSeconds < 86_400 ? .points : (visibleSeconds <= 45 * 86_400 ? .days : .index)
    }

    init(level: HistoryRulerLevel) {
        switch level {
        case .points, .stops: self = .points
        case .days: self = .days
        case .months, .years: self = .index
        }
    }
}

struct ServerHistoryDemand: Equatable {
    let range: ClosedRange<Date>
    let needle: Date
    let resolution: ServerHistoryResolution
    var direction: Int = 0
    var moving = false
}

// Pure planning keeps calendar/DST arithmetic and ordering independent of network timing.
enum ServerHistoryPlan {
    static func days(in range: ClosedRange<Date>, calendar: Calendar) -> [Date] {
        var day = calendar.startOfDay(for: range.lowerBound), result: [Date] = []
        let last = calendar.startOfDay(for: range.upperBound)
        while day <= last {
            result.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            // Where clocks change at midnight a day starts at 1:00, and the one after it at 0:00 again.
            day = calendar.startOfDay(for: next)
        }
        return result
    }

    static func distance(_ window: ServerHistoryWindow, from needle: Date) -> TimeInterval {
        if window.contains(needle) { return 0 }
        return max(0.001, max(window.start.timeIntervalSince(needle), needle.timeIntervalSince(window.end)))
    }

    // Three clock hours around the needle paint first, then the rest of the day on each side; a day the needle is not
    // in comes whole. Windows start on the hour, so scrolling within one keeps its request instead of starting over.
    static func windows(on day: Date, around needle: Date, calendar: Calendar, direction: Int = 0) -> [ServerHistoryWindow] {
        guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
        let whole = ServerHistoryWindow(start: day, end: end)
        guard whole.contains(needle) else { return [whole] }
        let hour = day.addingTimeInterval(floor(needle.timeIntervalSince(day) / 3_600) * 3_600)
        let center = ServerHistoryWindow(start: max(day, hour.addingTimeInterval(-3_600)),
                                         end: min(end, hour.addingTimeInterval(7_200)))
        return [center] + whole.subtracting([center]).sorted {
            let left = reach($0, from: needle, direction: direction), right = reach($1, from: needle, direction: direction)
            if left != right { return left < right }
            return direction >= 0 ? $0.start > $1.start : $0.start < $1.start
        }
    }

    // Loading spreads out from the needle. While the timeline moves one way, a stretch already passed counts as
    // four times as far, so what comes next arrives first and what was passed still follows.
    static func reach(_ window: ServerHistoryWindow, from needle: Date, direction: Int) -> TimeInterval {
        let distance = distance(window, from: needle)
        let passed = direction > 0 ? window.end <= needle : direction < 0 && window.start >= needle
        return passed ? distance * 4 : distance
    }

    // Accuracy, altitude and battery are read for the hour and a half around the needle.
    static func detailWindow(on day: Date, around needle: Date, calendar: Calendar) -> ServerHistoryWindow? {
        guard let end = calendar.date(byAdding: .day, value: 1, to: day), needle >= day, needle < end else { return nil }
        let half = day.addingTimeInterval(floor(needle.timeIntervalSince(day) / 1_800) * 1_800)
        return .init(start: max(day, half.addingTimeInterval(-1_800)), end: min(end, half.addingTimeInterval(3_600)))
    }

    static func pendingWindows(on day: Date, around needle: Date, calendar: Calendar, direction: Int = 0,
                               progress: [ServerHistoryWindowProgress]) -> [ServerHistoryWindow] {
        let covered = progress.map(\.coverage), pending = progress.filter { $0.nextPage > 0 }
        var result: [ServerHistoryWindow] = [], seen = Set<ServerHistoryWindow>()
        for window in windows(on: day, around: needle, calendar: calendar, direction: direction) {
            for missing in window.subtracting(covered) {
                // A larger, unfinished window may still be paging hours away. A new
                // central window takes precedence; the old checkpoint remains reusable.
                let checkpoint = pending.first {
                    $0.window.start >= window.start && $0.window.start <= missing.start && $0.window.end == window.end
                }
                let request = checkpoint?.window ?? missing
                if seen.insert(request).inserted { result.append(request) }
            }
        }
        return result
    }

    static func orderedDays(_ days: [Date], around needle: Date, calendar: Calendar, direction: Int = 0) -> [Date] {
        days.sorted { a, b in
            let left = reach(.init(start: a, end: calendar.date(byAdding: .day, value: 1, to: a)!), from: needle, direction: direction)
            let right = reach(.init(start: b, end: calendar.date(byAdding: .day, value: 1, to: b)!), from: needle, direction: direction)
            if left != right { return left < right }
            return direction >= 0 ? a > b : a < b
        }
    }
}

// Reads have one ranked producer; stop names share its two-request transport.
// Each page is a scheduling boundary, so useful partial work survives a retarget.
@Observable @MainActor
final class ServerHistoryStore: ServerHistorySource {
    static let shared = ServerHistoryStore(followsApplicationState: true)
    private(set) var available = false
    private(set) var storageBytes: Int64 = 0
    private(set) var errorMessage: String?
    private(set) var firstServerDay: Date?
    private(set) var days: [ServerHistoryDay] = []
    @ObservationIgnored private let cache: ServerHistoryCache
    @ObservationIgnored private let names: ServerHistoryNames
    @ObservationIgnored private let configuration: URLSessionConfiguration
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let discoveryRetryDelay: TimeInterval
    @ObservationIgnored private let idleDelay: TimeInterval
    @ObservationIgnored private var client: DawarichHistoryClient?
    @ObservationIgnored private var remoteEnabled = false
    @ObservationIgnored private var clientVersion: String?
    @ObservationIgnored private var isClearing = false
    @ObservationIgnored private var identity: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var setup: Task<Void, Never>?
    @ObservationIgnored private var draining: Task<Void, Never>?
    @ObservationIgnored private var retired: [Task<Void, Never>] = []
    @ObservationIgnored private var bootstrap: Task<Void, Never>?
    @ObservationIgnored private var bootstrapRetry: DispatchWorkItem?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var active: Work?
    @ObservationIgnored private var workerID = UUID()
    @ObservationIgnored private var demands: [ServerHistoryRequestSource: ServerHistoryDemand] = [:]
    @ObservationIgnored private var downloaded: [Date: [ServerHistoryPoint]] = [:]
    @ObservationIgnored private var progress: [Date: [ServerHistoryWindowProgress]] = [:]
    @ObservationIgnored private var hydrated = Set<Date>()
    @ObservationIgnored private var detailed: [Date: [ServerHistoryWindow]] = [:]
    @ObservationIgnored private var viewed: [Date] = []
    @ObservationIgnored private var retryAfter: [Work: Date] = [:]
    @ObservationIgnored private var publishedLoading = Set<Date>()
    @ObservationIgnored private var calendar = Calendar.current
    @ObservationIgnored private var tracks: [Date: [[MKMapPoint]]] = [:]
    @ObservationIgnored private var refreshedToday = false
    @ObservationIgnored private var trackRequestsSuspended = false
    @ObservationIgnored private var publication: DispatchWorkItem?
    @ObservationIgnored private var idleWork: DispatchWorkItem?
    @ObservationIgnored private var idleDemand: ServerHistoryDemand?
    @ObservationIgnored private var prefetch: ServerHistoryDemand?
    @ObservationIgnored private var retryWork: DispatchWorkItem?
    // Downloads serve the screen. WhereWolf stays awake in the background to record, and a backfill there spent
    // battery and data, often roaming, that a phone without a server never would.
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var applicationObservers: [NSObjectProtocol] = []

    private enum Work: Hashable {
        case hydrate(Date), points(Date, ServerHistoryWindow), details(Date, ServerHistoryWindow), summary(Date), track(Date)

        var logName: String {
            switch self {
            case .hydrate: "hydrate"
            case .points: "points"
            case .details: "details"
            case .summary: "summary"
            case .track: "track"
            }
        }
        var day: Date {
            switch self {
            case .hydrate(let day), .points(let day, _), .details(let day, _), .summary(let day), .track(let day): return day
            }
        }
    }
    private struct Ranked {
        let work: Work
        let level: Int
        let distance: TimeInterval
        let side: Int
        let kind: Int
    }

    init(cache: ServerHistoryCache = ServerHistoryCache(), configuration: URLSessionConfiguration = .default,
         clock: @escaping () -> Date = Date.init, discoveryRetryDelay: TimeInterval = 60, idleDelay: TimeInterval = 2,
         followsApplicationState: Bool = false) {
        self.cache = cache; self.configuration = configuration; self.clock = clock
        self.discoveryRetryDelay = max(0, discoveryRetryDelay)
        self.idleDelay = max(0, idleDelay)
        names = ServerHistoryNames(cache: cache)
        names.changed = { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: .serverHistoryNamesChanged, object: self)
        }
        guard followsApplicationState else { return }
        inBackground = UIApplication.shared.applicationState == .background
        let center = NotificationCenter.default
        applicationObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setInBackground(true) }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setInBackground(false) }
            },
        ]
    }

    // Cached days still hydrate in the background; requests wait for the foreground.
    func setInBackground(_ background: Bool) {
        guard background != inBackground else { return }
        inBackground = background
        if background {
            if let bootstrap { bootstrap.cancel(); retired.append(bootstrap) }
            bootstrap = nil; bootstrapRetry?.cancel(); bootstrapRetry = nil
            retryWork?.cancel(); retryWork = nil
            if let active, active != .hydrate(active.day) { worker?.cancel() }
        } else if remoteEnabled {
            if firstServerDay == nil { startBootstrap() }
            schedule()
        }
    }

    var snapshot: ServerHistorySnapshot {
        return .init(firstDay: firstServerDay, days: days, points: downloaded, loadingDays: loadingDays(),
                     calendar: calendar, tracks: tracks, stopNames: names.snapshot, windows: progress)
    }

    // A day reads as loading from the moment its points are wanted, not from its first page: until then it
    // said Not downloaded, which looked like a dead end. A day whose request failed waits out its retry as that.
    private func loadingDays() -> Set<Date> {
        var loading = Set<Date>()
        if case .points(let day, _)? = active { loading.insert(day) }
        guard remoteEnabled, available, let first = firstServerDay else { return loading }
        let now = clock()
        for demand in demands.values where demand.resolution == .points {
            let lower = max(first, demand.range.lowerBound), upper = min(now, demand.range.upperBound)
            guard lower <= upper else { continue }
            for day in ServerHistoryPlan.days(in: lower...upper, calendar: calendar) {
                let summary = daySummary(on: day)
                if summary?.state == .loaded || (summary?.hasSummary == true && summary?.pointCount == 0) { continue }
                if retryAfter.contains(where: { $0.key.day == day && $0.value > now }) { continue }
                loading.insert(day)
            }
        }
        return loading
    }

    func daySummary(on date: Date) -> ServerHistoryDay? { summary(ofDay: calendar.startOfDay(for: date)) }

    // Planning asks for every day of a long history after each request, always by its midnight.
    private func summary(ofDay day: Date) -> ServerHistoryDay? {
        let index = HistoryLandmarks.lowerBound(days.count) { days[$0].day >= day }
        return index < days.count && days[index].day == day ? days[index] : nil
    }

    func matches(endpoint: String, token: String, headers: [String: String]) -> Bool {
        if identity == nil, DawarichServer(endpoint: endpoint, token: token) == nil { return true }
        return identity == Self.sourceIdentity(endpoint: endpoint, token: token, headers: headers, calendar: .current)
    }

    private static func sourceIdentity(endpoint: String, token: String, headers: [String: String], calendar: Calendar) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["endpoint": endpoint, "token": token,
            "headers": headers, "timezone": calendar.timeZone.identifier], options: .sortedKeys)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func configure(endpoint: String, token: String, headers: [String: String], status: DawarichStatus) {
        guard !isClearing else { return }
        guard let server = DawarichServer(endpoint: endpoint, token: token) else { disconnect(); return }
        let calendar = Calendar.current
        let identity = Self.sourceIdentity(endpoint: endpoint, token: token, headers: headers, calendar: calendar)
        if self.identity != identity {
            disconnect()
            self.identity = identity; self.calendar = calendar
            let generation = generation, draining = draining
            setup = Task { [weak self] in
                guard let self else { return }
                await draining?.value
                guard self.generation == generation, !Task.isCancelled else { return }
                do {
                    try await self.cache.selectSource(identity)
                    let cached = try await self.cache.days(), first = try await self.cache.firstPointDate()
                    guard self.generation == generation, !Task.isCancelled else { return }
                    self.days = cached
                    self.firstServerDay = first.map { calendar.startOfDay(for: $0) } ?? cached.first?.day
                    self.available = self.firstServerDay != nil
                    self.changed(immediately: true)
                    self.schedule()
                    await self.refreshStorageSize()
                } catch { }
            }
            names.configure(client: nil, identity: identity, calendar: calendar, after: setup)
        }
        guard case .dawarich(let version?, true, _) = status else {
            if case .dawarich(_, false, _) = status { disconnect() }
            else if status != .checking {
                remoteEnabled = false
                if let bootstrap { bootstrap.cancel(); retired.append(bootstrap) }
                bootstrap = nil; bootstrapRetry?.cancel(); bootstrapRetry = nil
                worker?.cancel()
                names.configure(client: nil, identity: identity, calendar: calendar, after: setup)
            }
            return
        }
        guard DawarichHistoryClient.supports(version: version) else { disconnect(); return }
        if remoteEnabled, clientVersion == version {
            refreshedToday = false
            if firstServerDay == nil, bootstrap == nil, bootstrapRetry == nil { startBootstrap() }
            if bootstrap == nil { names.configure(client: client, identity: identity, calendar: calendar, after: setup) }
            schedule(); return
        }
        remoteEnabled = true; retryAfter.removeAll()
        if client == nil || clientVersion != version {
            client = DawarichHistoryClient(server: server, headers: headers, version: version, configuration: configuration)
        }
        clientVersion = version
        startBootstrap()
    }

    private func startBootstrap() {
        guard remoteEnabled, !inBackground, let identity, let client else { return }
        bootstrapRetry?.cancel(); bootstrapRetry = nil
        let calendar = calendar
        let generation = generation, preparation = setup
        if let bootstrap { bootstrap.cancel(); retired.append(bootstrap) }
        bootstrap = Task { [weak self] in
            guard let self else { return }
            await preparation?.value
            guard self.generation == generation, !Task.isCancelled else { return }
            do {
                if let first = try await client.firstPointDate() {
                    guard self.generation == generation, !Task.isCancelled else { return }
                    try await self.cache.setFirstPointDate(first)
                    guard self.generation == generation, !Task.isCancelled else { return }
                    self.firstServerDay = calendar.startOfDay(for: first); self.available = true
                    self.changed(immediately: true)
                }
            } catch { }
            guard self.generation == generation, !Task.isCancelled else { return }
            self.bootstrap = nil
            self.schedule()
            self.names.configure(client: client, identity: identity, calendar: calendar, after: self.setup)
            if self.firstServerDay == nil {
                let retry = DispatchWorkItem { [weak self] in
                    guard let self, self.generation == generation, self.remoteEnabled else { return }
                    self.bootstrapRetry = nil
                    self.startBootstrap()
                }
                self.bootstrapRetry = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + self.discoveryRetryDelay, execute: retry)
            }
        }
    }

    private func disconnect() {
        let tasks = stop()
        let oldDrain = draining
        draining = Task {
            await oldDrain?.value
            for task in tasks { await task.value }
        }
        identity = nil
        changed(immediately: true)
    }

    private func stop() -> [Task<Void, Never>] {
        generation &+= 1
        var tasks = names.reset()
        tasks += [setup, bootstrap, worker].compactMap { $0 } + retired
        retired.removeAll()
        for task in tasks { task.cancel() }
        publication?.cancel(); publication = nil
        bootstrapRetry?.cancel(); bootstrapRetry = nil
        trackRequestsSuspended = false
        idleWork?.cancel(); idleWork = nil; retryWork?.cancel(); retryWork = nil
        setup = nil; bootstrap = nil; worker = nil; active = nil; workerID = UUID()
        downloaded.removeAll(); progress.removeAll(); hydrated.removeAll(); detailed.removeAll(); viewed.removeAll()
        demands.removeAll(); tracks.removeAll(); retryAfter.removeAll()
        idleDemand = nil; prefetch = nil; refreshedToday = false
        remoteEnabled = false; client = nil; clientVersion = nil
        firstServerDay = nil; days = []; available = false
        return tasks
    }

    func requestDays(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource = .ruler) {
        let resolution: ServerHistoryResolution = source == .calendarMonth ? .index : .points
        request(range.map { .init(range: $0, needle: $0.lowerBound, resolution: resolution) }, source: source)
    }

    func request(_ demand: ServerHistoryDemand?, source: ServerHistoryRequestSource = .ruler) {
        guard demands[source] != demand else { return }
        demands[source] = demand
        if let demand, demand.resolution != .index {
            let resident = downloaded.keys.filter {
                $0 <= demand.range.upperBound && calendar.date(byAdding: .day, value: 1, to: $0)! > demand.range.lowerBound
            }
            if let day = ServerHistoryPlan.orderedDays(resident, around: demand.needle, calendar: calendar).first { touch(day) }
        }
        if demand?.resolution == .days { trackRequestsSuspended = false }
        if source == .ruler {
            idleWork?.cancel(); idleWork = nil; idleDemand = nil; prefetch = nil
            if let demand, !demand.moving {
                idleDemand = demand
                let generation = generation
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.generation == generation, self.idleDemand == demand else { return }
                    self.idleWork = nil
                    self.prefetch = demand
                    self.schedule()
                }
                idleWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + idleDelay, execute: work)
            }
        }
        // Names are point/stop detail, not a prerequisite for broad calendar views.
        names.request(demand?.resolution == .points ? demand?.range : nil, source: source)
        schedule()
    }

    func points(on date: Date) async -> [RecordedLocation] {
        let day = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
        request(.init(range: day...end.addingTimeInterval(-1), needle: date, resolution: .points), source: .calendar)
        while available, !Task.isCancelled {
            if daySummary(on: day)?.state == .loaded, let points = downloaded[day] { return points.map(\.location) }
            guard let worker else { return downloaded[day]?.map(\.location) ?? [] }
            await worker.value
        }
        return []
    }

    func cancelPointRequests() {
        demands.removeAll(); prefetch = nil; idleDemand = nil
        idleWork?.cancel(); idleWork = nil
        for source in [ServerHistoryRequestSource.ruler, .calendar, .calendarMonth, .navigation, .phoneNames] {
            names.request(nil, source: source)
        }
        worker?.cancel()
    }

    func requestStopNames(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource) {
        names.request(range, source: source)
    }

    func trips(in interval: DateInterval) async throws -> [DawarichTrip] {
        guard remoteEnabled, let client else { throw DawarichHistoryError.unavailable }
        let generation = generation
        let trips = try await client.trips(in: interval)
        guard self.generation == generation else { throw CancellationError() }
        return trips
    }

    func requestTracks(in range: ClosedRange<Date>) {
        trackRequestsSuspended = false
        request(.init(range: range, needle: range.lowerBound, resolution: .days))
        schedule()
    }

    func cancelTrackRequests() {
        trackRequestsSuspended = true
        if active.map({ if case .track = $0 { return true }; return false }) == true { worker?.cancel() }
    }

    private func rankedWork() -> [Ranked] {
        guard available, let first = firstServerDay else { return [] }
        let today = calendar.startOfDay(for: clock())
        var candidates: [Ranked] = []
        func add(_ work: Work, level: Int, needle: Date, direction: Int, kind: Int = 0) {
            guard (retryAfter[work] ?? .distantPast) <= clock() else { return }
            if !remoteEnabled {
                guard case .hydrate = work else { return }
            }
            let interval: ServerHistoryWindow
            if case .points(_, let window) = work { interval = window }
            else if case .details(_, let window) = work { interval = window }
            else { interval = .init(start: work.day, end: calendar.date(byAdding: .day, value: 1, to: work.day)!) }
            // At rest the stretch after the needle comes first: it is what playback and reading reach next.
            let ahead = direction >= 0 ? interval.start >= needle : interval.end <= needle
            var distance = ServerHistoryPlan.reach(interval, from: needle, direction: direction)
            if case .points(let day, let window) = work,
               let checkpoint = progress[day]?.first(where: { $0.window == window && $0.nextPage > 0 }) {
                distance = max(distance, abs(checkpoint.coveredUntil.timeIntervalSince(needle)))
            }
            candidates.append(.init(work: work, level: level, distance: distance, side: ahead ? 0 : 1, kind: kind))
        }
        func plan(_ demand: ServerHistoryDemand, level: Int) {
            let lower = max(first, demand.range.lowerBound), upper = min(clock(), demand.range.upperBound)
            guard lower <= upper else { return }
            for day in ServerHistoryPlan.orderedDays(ServerHistoryPlan.days(in: lower...upper, calendar: calendar),
                                                     around: demand.needle, calendar: calendar, direction: demand.direction) {
                let summary = self.summary(ofDay: day)
                let raw = demand.resolution == .points
                if (raw || (demand.resolution == .days && summary?.state == .loaded)) && !hydrated.contains(day) {
                    add(.hydrate(day), level: level, needle: demand.needle, direction: demand.direction)
                    continue
                }
                if raw && summary?.state != .loaded {
                    for window in ServerHistoryPlan.pendingWindows(on: day, around: demand.needle, calendar: calendar,
                        direction: demand.direction, progress: progress[day] ?? []) {
                        add(.points(day, window), level: level, needle: demand.needle, direction: demand.direction)
                    }
                }
                if summary?.hasSummary != true || (day == today && !refreshedToday) {
                    add(.summary(day), level: level + (raw ? 1 : 0), needle: demand.needle, direction: demand.direction)
                }
                if demand.resolution == .days, !trackRequestsSuspended, tracks[day] == nil, summary?.state != .loaded {
                    add(.track(day), level: level, needle: demand.needle, direction: demand.direction, kind: 1)
                }
            }
        }
        for demand in demands.values { plan(demand, level: demand.resolution.rawValue * 10) }
        if let demand = demands[.ruler], demand.resolution == .points {
            let day = calendar.startOfDay(for: demand.needle)
            // The trail of the visible stretch comes first, then the details at the needle.
            if let window = missingDetails(on: day, around: demand.needle) {
                add(.details(day, window), level: 2, needle: demand.needle, direction: demand.direction)
            }
            // While the timeline moves, the next day that way starts before the ruler reaches it.
            if demand.moving, demand.direction != 0,
               let next = calendar.date(byAdding: .day, value: demand.direction,
                                        to: demand.direction > 0 ? demand.range.upperBound : demand.range.lowerBound) {
                plan(.init(range: next...next, needle: demand.needle, resolution: .points, direction: demand.direction,
                           moving: true), level: 3)
            }
        }
        // A resting needle wants its marker at every scale. The hours around it are enough, unless the phone
        // recorded nothing in them; then the rest of the day follows until a fix is found. On days without any fix the
        // marker rests at the last place before them, so the end of the day that has it is needed.
        if let demand = demands[.ruler], !demand.moving, demand.range.contains(demand.needle),
           demand.needle >= first, demand.needle <= clock() {
            var day = calendar.startOfDay(for: demand.needle), needle = demand.needle
            let empty = isKnownEmpty(day)
            while isKnownEmpty(day), day > first {
                needle = day.addingTimeInterval(-1); day = calendar.startOfDay(for: needle)
            }
            let level = demand.resolution == .points ? 1 : 12
            if !empty, demand.resolution == .points { }
            else if !hydrated.contains(day) { add(.hydrate(day), level: level, needle: needle, direction: 0) }
            else if summary(ofDay: day)?.state != .loaded, !isKnownEmpty(day) {
                let covered = ServerHistoryWindow.merged((progress[day] ?? []).map(\.coverage))
                let around = covered.first { $0.contains(needle) }
                let placed = empty ? downloaded[day]?.last.map { around?.contains($0.location.timestamp) == true } ?? false
                    : around != nil && downloaded[day]?.isEmpty == false
                if !placed, let window = ServerHistoryPlan.pendingWindows(on: day, around: needle, calendar: calendar,
                                                                          progress: progress[day] ?? []).first {
                    add(.points(day, window), level: level, needle: needle, direction: 0)
                }
            }
        }
        if let prefetch, !prefetch.moving, prefetch.range.contains(prefetch.needle),
           prefetch.needle >= first, prefetch.needle <= clock() {
            let day = calendar.startOfDay(for: prefetch.needle)
            if prefetch.resolution == .points {
                let previous = calendar.date(byAdding: .day, value: -1, to: day)!
                let next = calendar.date(byAdding: .day, value: 2, to: day)!.addingTimeInterval(-1)
                plan(.init(range: previous...next, needle: prefetch.needle, resolution: .points,
                           direction: prefetch.direction), level: 40)
            }
        }
        // The remaining index advances from today backward, after every visible scope.
        // An index row costs one statistics request and never reads raw points.
        if remoteEnabled {
            var day = today
            while day >= first {
                if summary(ofDay: day)?.hasSummary != true || (day == today && !refreshedToday) {
                    let work = Work.summary(day)
                    if (retryAfter[work] ?? .distantPast) <= clock() {
                        add(work, level: 90, needle: today, direction: -1); break
                    }
                }
                guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
                // Where clocks change at midnight a day starts at 1:00, and the one before it still at 0:00.
                day = calendar.startOfDay(for: previous)
            }
        }
        return candidates.sorted {
            if $0.level != $1.level { return $0.level < $1.level }
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if $0.side != $1.side { return $0.side < $1.side }
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            return $0.work.day > $1.work.day
        }
    }

    private func isKnownEmpty(_ day: Date) -> Bool {
        guard downloaded[day]?.isEmpty != false, let summary = self.summary(ofDay: day) else { return false }
        return summary.hasSummary && summary.pointCount == 0 || summary.state == .loaded && downloaded[day] != nil
    }

    // Points from before details were read apart, and those read earlier, already carry them.
    private func missingDetails(on day: Date, around needle: Date) -> ServerHistoryWindow? {
        guard let window = ServerHistoryPlan.detailWindow(on: day, around: needle, calendar: calendar),
              let points = downloaded[day],
              !(detailed[day] ?? []).contains(where: { $0.start <= window.start && $0.end >= window.end }),
              daySummary(on: day)?.state == .loaded
                || window.subtracting((progress[day] ?? []).map(\.coverage)).isEmpty else { return nil }
        let start = HistoryLandmarks.lowerBound(points.count) { points[$0].location.timestamp >= window.start }
        let end = HistoryLandmarks.lowerBound(points.count) { points[$0].location.timestamp >= window.end }
        guard start < end, points[start..<end].allSatisfy({ $0.payload?.accuracy == nil }) else { return nil }
        return window
    }

    // A page still on its way for the visible stretch is worth finishing: dropping it at every nudge of the needle
    // left a moving timeline with nothing.
    private func isStillWanted(_ work: Work) -> Bool {
        guard let demand = demands[.ruler], demand.resolution == .points,
              case .points(_, let window) = work else { return false }
        return window.start <= demand.range.upperBound && window.end > demand.range.lowerBound
    }

    private func schedule() {
        guard setup != nil, available else { return }
        let loading = loadingDays()
        if loading != publishedLoading { publishedLoading = loading; changed() }
        let ranked = rankedWork()
        if let active, worker != nil {
            // Retarget the producer without discarding already committed pages.
            if ranked.first?.work != active, !isStillWanted(active) { worker?.cancel() }
            return
        }
        guard let work = ranked.first?.work else { scheduleRetry(); return }
        if case .hydrate = work { }
        else if !remoteEnabled || bootstrap != nil || inBackground { return }
        let id = UUID(), generation = generation, preparation = setup
        workerID = id; active = work
        worker = Task { [weak self] in
            guard let self else { return }
            await preparation?.value
            defer {
                if self.workerID == id {
                    if Task.isCancelled, case .points(let day, _) = work { self.hydrated.remove(day) }
                    self.worker = nil; self.active = nil
                    self.changed()
                    self.schedule()
                }
            }
            guard self.generation == generation, !Task.isCancelled else { return }
            do { try await self.perform(work, generation: generation) }
            catch {
                if self.generation == generation, !Task.isCancelled {
                    let restart = (error as? DawarichHistoryError) == .invalidResponse
                        || (error as? ServerHistoryCacheError) == .invalidData
                    if restart, case .points(let day, let window) = work {
                        // A changing numbered result set must restart this window,
                        // while preserving its already received point IDs.
                        try? await self.cache.forgetWindow(window, on: day)
                        if self.generation == generation { self.progress[day]?.removeAll { $0.window == window } }
                    }
                    guard self.generation == generation, !Task.isCancelled else { return }
                    FieldLog.event("history.failed", ["work": work.logName, "error": historyLogName(error)])
                    self.retryAfter[work] = self.clock().addingTimeInterval(60)
                }
            }
        }
    }

    private func perform(_ work: Work, generation: Int) async throws {
        switch work {
        case .hydrate(let day):
            let points = try await cache.points(on: day, touch: true)
            let windows = try await cache.windows(on: day)
            guard self.generation == generation, !Task.isCancelled else { return }
            hydrated.insert(day)
            if daySummary(on: day)?.state == .loaded || !windows.isEmpty || !points.isEmpty {
                downloaded[day] = points; progress[day] = windows; touch(day)
                changed()
            }
        case .points(let day, let window):
            guard let client, let end = calendar.date(byAdding: .day, value: 1, to: day) else { return }
            let previous = progress[day]?.first { $0.window == window }
            let page = try await client.pointPage(in: window, page: previous?.nextPage ?? 1,
                                                  expectedPages: previous?.totalPages)
            guard self.generation == generation, !Task.isCancelled else { return }
            try await cache.mergeWindow(page.points, on: day, endingAt: end, progress: page.progress)
            let windows = try await cache.windows(on: day), saved = try await cache.days()
            guard self.generation == generation, !Task.isCancelled else { return }
            replaceDays(saved)
            // The day is already in memory: reading every point back from disk for each page took longer than the page.
            downloaded[day] = Self.merged(downloaded[day] ?? [], with: page.points)
            progress[day] = windows; hydrated.insert(day)
            touch(day); changed()
        case .details(let day, let window):
            guard let client else { return }
            let points = try await client.detailedPoints(in: window)
            guard self.generation == generation, !Task.isCancelled, downloaded[day] != nil else { return }
            try await cache.storeDetails(points, on: day)
            guard self.generation == generation, !Task.isCancelled, let current = downloaded[day] else { return }
            detailed[day] = ServerHistoryWindow.merged((detailed[day] ?? []) + [window])
            downloaded[day] = Self.merged(current, with: points)
            changed()
        case .summary(let day):
            guard let client else { return }
            let summary = try await client.summary(on: day, calendar: calendar)
            guard self.generation == generation, !Task.isCancelled else { return }
            try await cache.storeDays([summary])
            let saved = try await cache.days()
            guard self.generation == generation, !Task.isCancelled else { return }
            replaceDays(saved)
            if day == calendar.startOfDay(for: clock()) { refreshedToday = true }
            changed()
        case .track(let day):
            guard let client else { return }
            let lines: [[MKMapPoint]]
            if daySummary(on: day)?.pointCount == 0 && daySummary(on: day)?.hasSummary == true { lines = [] }
            else { lines = try await client.tracks(on: day, calendar: calendar) }
            guard self.generation == generation, !Task.isCancelled else { return }
            tracks[day] = lines
            var count = tracks.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
            for key in tracks.keys.sorted(by: { abs($0.timeIntervalSince(day)) > abs($1.timeIntervalSince(day)) })
                where count > 250_000 && key != day {
                count -= tracks.removeValue(forKey: key)?.reduce(0) { $0 + $1.count } ?? 0
            }
            changed()
        }
    }

    // The cache's order: time, then newest identifier first.
    static func merged(_ current: [ServerHistoryPoint], with added: [ServerHistoryPoint]) -> [ServerHistoryPoint] {
        guard !added.isEmpty else { return current }
        let ids = Set(added.map(\.location.id))
        return (current.filter { !ids.contains($0.location.id) } + added).sorted {
            $0.location.timestamp == $1.location.timestamp
                ? $0.location.id > $1.location.id : $0.location.timestamp < $1.location.timestamp
        }
    }

    private func replaceDays(_ values: [ServerHistoryDay]) {
        days = values
        let retained = Set(values.filter { $0.state == .loaded || $0.state == .partial }.map(\.day))
        for day in downloaded.keys where !retained.contains(day) {
            downloaded.removeValue(forKey: day); progress.removeValue(forKey: day); hydrated.remove(day); detailed[day] = nil
        }
        viewed.removeAll { !retained.contains($0) }
    }

    private func touch(_ day: Date) {
        guard viewed.last != day else { return }
        viewed.removeAll { $0 == day }; viewed.append(day)
        let generation = generation
        Task {
            guard self.generation == generation else { return }
            try? await self.cache.touch(day)
        }
        while viewed.count > 90 {
            let removed = viewed.removeFirst()
            downloaded.removeValue(forKey: removed); progress.removeValue(forKey: removed); hydrated.remove(removed); detailed[removed] = nil
        }
    }

    private func scheduleRetry() {
        retryWork?.cancel(); retryWork = nil
        guard remoteEnabled, !inBackground, let date = retryAfter.values.filter({ $0 > clock() }).min() else { return }
        let generation = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation else { return }
            self.retryWork = nil; self.schedule()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, date.timeIntervalSince(clock())), execute: work)
    }

    func clear() async {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }
        let tasks = stop()
        identity = nil
        errorMessage = nil
        changed(immediately: true)
        await draining?.value
        for task in tasks { await task.value }
        do { try await cache.clear() }
        catch {
            errorMessage = "Downloaded history could not be cleared. Try again."
            days = (try? await cache.days()) ?? []
            firstServerDay = days.first?.day; available = !days.isEmpty
            changed(immediately: true)
        }
        await refreshStorageSize()
    }

    func refreshStorageSize() async { storageBytes = (try? await cache.storageBytes()) ?? 0 }

    private func changed(immediately: Bool = false) {
        if immediately {
            publication?.cancel(); publication = nil
            NotificationCenter.default.post(name: .serverHistoryChanged, object: self)
            return
        }
        guard publication == nil else { return }
        let generation = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation else { return }
            self.publication = nil
            NotificationCenter.default.post(name: .serverHistoryChanged, object: self)
            Task { await self.refreshStorageSize() }
        }
        publication = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
}

enum ServerHistoryMerge {
    // Stored fixes count up from zero and the server's down from it; those waiting to upload take the lowest quarter.
    private static let firstQueuedID = Int64.min
    static func isRecordedHere(_ id: Int64) -> Bool { id >= 0 || id < Int64.min / 2 }

    static func loadQueue(completion: @escaping ([ServerHistoryPoint]) -> Void) {
        GLManager.shared().loadQueuedReplayLocations { rows in
            DispatchQueue.global(qos: .utility).async {
                let points = (rows ?? []).compactMap { queuedPoint($0 as NSDictionary) }
                DispatchQueue.main.async { completion(points) }
            }
        }
    }

    static func queuedPoint(_ entry: NSDictionary) -> ServerHistoryPoint? {
        guard let key = entry["key"] as? String, !key.hasPrefix("healthkit:"),
              let record = entry["record"] as? [String: Any],
              let raw = try? JSONSerialization.data(withJSONObject: record) else { return nil }
        let date: Date, latitude: Double, longitude: Double, metadata: [String: Any], format: String
        // NSNumber accepts integer values too, such as OwnTracks' whole-second tst.
        if record["_type"] as? String == "location", let stamp = (record["tst"] as? NSNumber)?.doubleValue,
           let lat = (record["lat"] as? NSNumber)?.doubleValue, let lon = (record["lon"] as? NSNumber)?.doubleValue {
            date = Date(timeIntervalSince1970: stamp); latitude = lat; longitude = lon
            metadata = record; format = "owntracks"
        } else if let properties = record["properties"] as? [String: Any],
                  properties["source"] as? String != "healthkit", properties["action"] == nil, properties["type"] == nil,
                  let stamp = properties["timestamp"] as? String,
                  let geometry = record["geometry"] as? [String: Any], geometry["type"] as? String == "Point",
                  let coordinates = (geometry["coordinates"] as? [NSNumber])?.map(\.doubleValue), coordinates.count >= 2 {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions.insert(.withFractionalSeconds)
            let parsed = formatter.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp)
            guard let parsed else { return nil }
            date = parsed; latitude = coordinates[1]; longitude = coordinates[0]
            metadata = properties; format = "geojson"
        } else { return nil }
        guard date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 > 0,
              CLLocationCoordinate2DIsValid(.init(latitude: latitude, longitude: longitude)) else { return nil }
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let id = firstQueuedID + Int64(hash & 0x3fff_ffff_ffff_ffff)
        let payload = RecordedPayload(format: format, speed: (metadata["speed"] as? NSNumber)?.doubleValue,
            accuracy: ((metadata["horizontal_accuracy"] ?? metadata["acc"]) as? NSNumber)?.doubleValue,
            altitude: ((metadata["altitude"] ?? metadata["alt"]) as? NSNumber)?.doubleValue, device: nil, battery: nil, rawJSON: raw)
        return .init(location: .init(id: id, timestamp: date, latitude: latitude, longitude: longitude), payload: payload)
    }

    static func points(phone: [RecordedLocation], server: [RecordedLocation], queued: [RecordedLocation] = [],
                       retentionStart: Date) -> [RecordedLocation] {
        let boundary = phone.map(\.timestamp).min() ?? retentionStart
        var ids = Set<Int64>()
        var merged = phone.filter { ids.insert($0.id).inserted }
        let phoneTimes = Set(merged.map(\.timestamp))
        for point in queued where !phoneTimes.contains(point.timestamp) && ids.insert(point.id).inserted {
            merged.append(point)
        }
        let localTimes = Set(merged.map(\.timestamp))
        // A timestamp match selects the phone; distinct fixes within either source remain intact.
        for point in server where point.timestamp < boundary && !localTimes.contains(point.timestamp)
            && ids.insert(point.id).inserted { merged.append(point) }
        return merged.sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
    }
}

/// A history failure's name for the test build's field log: the error case and status, never its description.
private func historyLogName(_ error: Error) -> String {
    if let error = error as? DawarichHistoryError { return String(describing: error) }
    if let error = error as? ServerHistoryCacheError { return "cache.\(error)" }
    let error = error as NSError
    return "\(error.domain):\(error.code)"
}

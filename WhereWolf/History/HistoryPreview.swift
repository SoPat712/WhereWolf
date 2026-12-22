#if !WHEREWOLF_APP_STORE
import Foundation
import CoreLocation
import MapKit
import Observation

struct HistoryPreviewConfiguration: Equatable {
    // `empty` is a fresh install with no points; `hour` keeps only the last hour of phone history. `busy` is
    // phone history with the texture of real days: short unnamed stops back to back, errands, a night away.
    enum Source: String { case phone, dawarich, empty, hour, busy }
    // `photo` pins an invented photo, drawn as preview artwork, to render the Tracker map's card.
    // `loading` opens a day still on the server and `loadplay` then plays into what has not arrived; both want latency.
    // `live` stays at Live, and `leave` goes to history three seconds later, to show the ruler's rows arriving.
    // `rollup` opens yesterday evening's drive home and taps Live three seconds later, to roll up to Live.
    enum Opening: String { case goto, ruler, month, year, all, photo, loading, loadplay, live, leave, rollup }
    let source: Source
    var opening: Opening = .ruler
    // Seconds each window of server points takes to arrive, to render loading as a slow server shows it.
    var latency: TimeInterval = 0
    // With `dawarich`, an invented day trip by air three days ago, with the server's flights.
    var flight = false

    static func parse(arguments: [String] = ProcessInfo.processInfo.arguments) -> Self? {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard let name = value("-WhereWolfHistoryPreview"), let source = Source(rawValue: name) else { return nil }
        return Self(source: source, opening: value("-WhereWolfHistoryPreviewOpen").flatMap(Opening.init(rawValue:)) ?? .ruler,
                    latency: value("-WhereWolfHistoryPreviewLatency").flatMap(TimeInterval.init).map { min(30, max(0, $0)) } ?? 0,
                    flight: arguments.contains("-WhereWolfHistoryPreviewFlight"))
    }
}

// Six complete local days keep the same IDs, routes and times throughout a render day.
// Coordinates describe an invented street grid in the Atlantic, with no real addresses.
struct HistoryPreviewFixture {
    static let serverYears = 4
    static let tracksPerDay = 4
    static let verticesPerTrack = 40
    let source: HistoryPreviewConfiguration.Source
    let calendar: Calendar
    let now: Date
    let phone: [RecordedLocation]
    let payloads: [Int64: RecordedPayload]
    let places: [WifiPlace]
    let trips: [TripSummary]
    let server: ServerHistorySnapshot
    let serverDetails: [Date: [ServerHistoryPoint]]

    static func coordinate(east: Double, north: Double) -> CLLocationCoordinate2D {
        .init(latitude: 40 + north / 111_111, longitude: -30 + east / (111_111 * cos(40 * .pi / 180)))
    }

    init(source: HistoryPreviewConfiguration.Source, now: Date = Date(), calendar: Calendar = .current, slow: Bool = false,
         flight: Bool = false) {
        self.source = source
        self.calendar = calendar
        self.now = calendar.startOfDay(for: now)
        let today = self.now
        let sites: [(String, Double, Double, String, String)] = [
            ("Home", 0, 0, "house.fill", "blue"),
            ("Studio", 2_600, 1_800, "paintbrush.fill", "purple"),
            ("Corner Café", 3_000, 1_800, "cup.and.saucer.fill", "orange"),
            ("Climbing Gym", 4_200, 3_600, "figure.climbing", "green")
        ]
        places = sites.enumerated().map { index, site in
            let coordinate = Self.coordinate(east: site.1, north: site.2)
            return WifiPlace(id: String(format: "00000000-0000-4000-8000-%012d", index + 1), name: site.0,
                latitude: coordinate.latitude, longitude: coordinate.longitude,
                networks: ["Invented \(site.0)"], symbol: site.3, color: site.4, symbolChosen: true)
        }
        var phone: [RecordedLocation] = [], payloads: [Int64: RecordedPayload] = [:]
        // Thirteen busy days give the shelf a whole week to frame; their six patterns repeat.
        for offset in (source == .busy ? -13 : -6) ... -1 {
            let day = calendar.date(byAdding: .day, value: offset, to: today)!
            let route = Self.route(on: day, calendar: calendar, firstID: Int64(phone.count + 1),
                                   server: false, gap: offset == -1, busy: source == .busy ? Self.busyVariant(offset) : nil)
            phone += route.map(\.location)
            for point in route { payloads[point.location.id] = point.payload }
        }
        var flights: [DawarichFlight] = []
        if flight, source == .dawarich {
            // Out in the morning, an afternoon 1,700 km away over the ocean, back overnight. Each lands at the
            // first fix after it, as a phone that logs on landing would.
            let day = calendar.date(byAdding: .day, value: -3, to: today)!
            func landing(after date: Date) -> Date? {
                phone.first { $0.timestamp >= date }.map { $0.timestamp.addingTimeInterval(-600) }
            }
            let outStart = Self.time(10, 30, on: day, calendar: calendar)
            let backStart = Self.time(19, 50, on: day, calendar: calendar)
            if let outEnd = landing(after: Self.time(15, 30, on: day, calendar: calendar)), outEnd < backStart,
               let backEnd = landing(after: backStart.addingTimeInterval(3 * 3_600)) {
                let out = DateInterval(start: outStart, end: outEnd), back = DateInterval(start: backStart, end: backEnd)
                let home = Self.coordinate(east: 0, north: 0), away = Self.coordinate(east: -1_400_000, north: 900_000)
                phone = phone.compactMap { point in
                    if out.contains(point.timestamp) || back.contains(point.timestamp) { return nil }
                    guard point.timestamp > out.end, point.timestamp < back.start else { return point }
                    return RecordedLocation(id: point.id, timestamp: point.timestamp,
                        latitude: point.latitude + away.latitude - home.latitude,
                        longitude: point.longitude + away.longitude - home.longitude)
                }
                payloads = payloads.filter { entry in phone.contains { $0.id == entry.key } }
                func leg(_ id: Int64, _ from: String, _ to: String, _ window: DateInterval,
                         _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> DawarichFlight {
                    DawarichFlight(id: id, fromCode: from, toCode: to, fromName: nil, toName: nil, airline: "Invented Air",
                        number: "IA \(id)", departure: window.start, arrival: window.end,
                        lines: [[.init(latitude: a.latitude, longitude: a.longitude),
                                 .init(latitude: b.latitude, longitude: b.longitude)]])
                }
                flights = [leg(101, "AAA", "BBB", out, home, away), leg(102, "BBB", "AAA", back, away, home)]
            }
        }
        if source == .empty { phone = []; payloads = [:] }
        else if source == .hour, let last = phone.last {
            phone = phone.filter { $0.timestamp >= last.timestamp.addingTimeInterval(-3_600) }
            payloads = payloads.filter { entry in phone.contains { $0.id == entry.key } }
        }
        self.phone = phone
        self.payloads = payloads
        let tripDay = calendar.date(byAdding: .day, value: -2, to: today)!
        let start = Self.time(8, 10, on: tripDay, calendar: calendar)
        let end = Self.time(8, 17, on: tripDay, calendar: calendar)
        let tripPoints = phone.filter { $0.timestamp >= start && $0.timestamp <= end }
        var trips = [TripSummary(mode: "car", start: start, end: end,
            distance: zip(tripPoints, tripPoints.dropFirst()).reduce(0) { $0 + ReplayTimeline.distance($1.0, $1.1) },
            topSpeed: 12.5, climb: 12)]
        if source == .busy {
            // Every drive is a trip, as with a CarPlay automation.
            trips = (-13 ... -1).flatMap { offset -> [TripSummary] in
                let day = calendar.date(byAdding: .day, value: offset, to: today)!
                let variant = Self.busyVariant(offset)
                let leave = variant == 5 ? 480 : 395 + variant * 7
                return [(leave, leave + (variant == 5 ? 65 : 7)), (970, 980), (1_055, variant == 4 ? 1_130 : 1_064)].map {
                    TripSummary(mode: "car", start: Self.time($0.0 / 60, $0.0 % 60, on: day, calendar: calendar),
                                end: Self.time($0.1 / 60, $0.1 % 60, on: day, calendar: calendar),
                                distance: 5_000, topSpeed: 12.5, climb: 12)
                }
            }
        }
        self.trips = trips

        guard source == .dawarich else {
            server = ServerHistorySnapshot(calendar: calendar)
            serverDetails = [:]
            return
        }
        let first = calendar.date(byAdding: .year, value: -Self.serverYears, to: today)!
        let last = calendar.date(byAdding: .day, value: -7, to: today)!
        let loaded = Set([-7, -8, -28, -365, -400].map { calendar.date(byAdding: .day, value: $0, to: today)! } + [first])
        // One extra day can arrive through the stub. Other days deliberately stay Not downloaded.
        // With latency, the last 120 days can all arrive, window by window.
        let available = loaded.union((slow ? Array(8...120) : [15]).map { calendar.date(byAdding: .day, value: -$0, to: today)! })
        let stopPlaces = places.enumerated().map { index, place in
            DawarichStopPlace(id: Int64(index + 1), name: place.name,
                              latitude: place.latitude, longitude: place.longitude)
        }
        var snapshot = ServerHistorySnapshot(firstDay: first, calendar: calendar)
        var details: [Date: [ServerHistoryPoint]] = [:]
        var visits: [DawarichStopVisit] = []
        var day = first, ordinal = 0
        while day < today {
            let stops = Self.visits(on: day, calendar: calendar, ordinal: ordinal, places: stopPlaces)
            visits += stops
            if day <= last {
                let route = available.contains(day)
                    ? Self.route(on: day, calendar: calendar, firstID: -Int64(ordinal + 1) * 10_000,
                                 server: true, gap: false) : []
                if !route.isEmpty { details[day] = route }
                if loaded.contains(day) { snapshot.points[day] = route }
                // Four years remain below the production 250,000-vertex transient-track budget.
                // Missing point days have independent track spans, never invented point timestamps.
                if !loaded.contains(day) { snapshot.tracks[day] = Self.tracks(ordinal: ordinal) }
                let distance = route.isEmpty ? 12_400 + Double(ordinal % 7) * 320
                    : zip(route, route.dropFirst()).reduce(0) { $0 + ReplayTimeline.distance($1.0.location, $1.1.location) }
                snapshot.days.append(ServerHistoryDay(day: day, pointCount: route.isEmpty ? 450 + ordinal % 90 : route.count,
                    distance: distance, firstTimestamp: day,
                    lastTimestamp: Self.time(23, 55, on: day, calendar: calendar),
                    state: loaded.contains(day) ? .loaded : .notDownloaded,
                    stops: stops.map { .init(startedAt: $0.startedAt, endedAt: $0.endedAt, visit: $0) },
                    drives: [.init(startedAt: Self.time(8, 10, on: day, calendar: calendar),
                                   endedAt: Self.time(8, 17, on: day, calendar: calendar))]))
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
            ordinal += 1
        }
        snapshot.stopNames = DawarichStopNames(places: stopPlaces, visits: visits,
                                               days: Set(visits.map { calendar.startOfDay(for: $0.startedAt) }),
                                               flights: flights)
        server = snapshot
        serverDetails = details
    }

    private static func tracks(ordinal: Int) -> [[MKMapPoint]] {
        func anchor(_ day: Int) -> MKMapPoint {
            MKMapPoint(Self.coordinate(east: sin(Double(day) * 0.17) * 18_000,
                                       north: cos(Double(day) * 0.11) * 14_000))
        }
        let first = anchor(ordinal), last = anchor(ordinal + 1)
        let middle = MKMapPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
        return (0..<tracksPerDay).map { track in
            let start: MKMapPoint, end: MKMapPoint
            if track < 2 {
                // An itinerary joins over day boundaries; the other spans retain real gaps.
                start = track == 0 ? first : middle
                end = track == 0 ? middle : last
            } else {
                let east = Double((ordinal * 17 + track * 7) % 41) * 900 - 18_000
                let north = Double((ordinal * 11 + track * 13) % 37) * 800 - 14_000
                start = MKMapPoint(Self.coordinate(east: east, north: north))
                end = MKMapPoint(Self.coordinate(east: east + 5_000, north: north))
            }
            let phase = Double((ordinal + track) % 7) * .pi / 7
            let dx = end.x - start.x, dy = end.y - start.y
            let length = max(1, hypot(dx, dy))
            let scale = MKMapPointsPerMeterAtLatitude(40)
            return (0..<verticesPerTrack).map { vertex in
                if vertex == 0 { return start }
                if vertex == verticesPerTrack - 1 { return end }
                let progress = Double(vertex) / Double(verticesPerTrack - 1)
                let bend = (sin(progress * 6 * .pi + phase) * 450 + sin(progress * 14 * .pi) * 100)
                    * sin(progress * .pi) * scale
                return MKMapPoint(x: start.x + dx * progress - dy / length * bend,
                                  y: start.y + dy * progress + dx / length * bend)
            }
        }
    }

    static func busyVariant(_ offset: Int) -> Int { ((offset % 6) + 6) % 6 }

    static func time(_ hour: Int, _ minute: Int, on day: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private static func visits(on day: Date, calendar: Calendar, ordinal: Int,
                               places: [DawarichStopPlace]) -> [DawarichStopVisit] {
        [(0, 0, 490), (1, 497, 720), (2, 728, 758), (1, 766, 1_020),
         (3, 1_026, 1_140), (0, 1_155, 1_435)].enumerated().map { index, entry in
            let (place, start, end) = entry
            return DawarichStopVisit(id: Int64(ordinal * 10 + index + 1),
                startedAt: time(start / 60, start % 60, on: day, calendar: calendar),
                endedAt: time(end / 60, end % 60, on: day, calendar: calendar),
                status: "confirmed", placeID: places[place].id, place: places[place])
        }
    }

    private static func route(on day: Date, calendar: Calendar, firstID: Int64,
                              server: Bool, gap: Bool, busy: Int? = nil) -> [ServerHistoryPoint] {
        var samples: [(Date, Double, Double, Double, String)] = []
        func append(_ minute: Int, _ east: Double, _ north: Double, _ speed: Double, _ motion: String) {
            let date = time(minute / 60, minute % 60, on: day, calendar: calendar)
            guard samples.last?.0 != date else { return }
            samples.append((date, east, north, speed, motion))
        }
        func stop(_ from: Int, _ through: Int, _ east: Double, _ north: Double) {
            for minute in stride(from: from, through: through, by: 5) {
                append(minute, east, north, 0, "stationary")
            }
            append(through, east, north, 0, "stationary")
        }
        func move(_ from: Int, _ through: Int, _ vertices: [(Double, Double)], walking: Bool = false, gap: Bool = false) {
            let lengths = zip(vertices, vertices.dropFirst()).map { hypot($1.0 - $0.0, $1.1 - $0.1) }
            let total = lengths.reduce(0, +)
            for minute in from...through {
                if gap, minute > from + 15, minute < from + 45 { continue }
                var distance = total * Double(minute - from) / Double(through - from)
                var segment = 0
                while segment < lengths.count - 1, distance > lengths[segment] {
                    distance -= lengths[segment]; segment += 1
                }
                let fraction = min(1, distance / max(1, lengths[segment]))
                let a = vertices[segment], b = vertices[segment + 1]
                append(minute, a.0 + (b.0 - a.0) * fraction, a.1 + (b.1 - a.1) * fraction,
                       total / Double((through - from) * 60), walking ? "walking" : "driving")
            }
        }
        if let variant = busy {
            // Day 4 ends away from home and day 5 begins there; unnamed stops lie over 300 m from every place.
            if variant == 5 {
                stop(0, 480, 9_000, -3_000)
                move(480, 545, [(9_000, -3_000), (9_000, 1_800), (2_600, 1_800)], gap: true)
                stop(545, 700, 2_600, 1_800)
            } else {
                let leave = 395 + variant * 7
                stop(0, leave, 0, 0)
                move(leave, leave + 7, [(0, 0), (0, 1_800), (2_600, 1_800)])
                stop(leave + 7, 700, 2_600, 1_800)
            }
            move(700, 703, [(2_600, 1_800), (3_200, 1_500)], walking: true)
            stop(703, 711, 3_200, 1_500)
            move(711, 713, [(3_200, 1_500), (3_400, 1_300)], walking: true)
            stop(713, 719, 3_400, 1_300)
            move(719, 722, [(3_400, 1_300), (3_000, 1_800)], walking: true)
            stop(722, 747, 3_000, 1_800)
            move(747, 752, [(3_000, 1_800), (2_600, 1_800)], walking: true)
            stop(752, 970, 2_600, 1_800)
            move(970, 980, [(2_600, 1_800), (2_600, 3_600), (4_200, 3_600)])
            stop(980, 1_035, 4_200, 3_600)
            move(1_035, 1_041, [(4_200, 3_600), (5_000, 3_600)])
            stop(1_041, 1_055, 5_000, 3_600)
            if variant == 4 {
                move(1_055, 1_130, [(5_000, 3_600), (9_000, 3_600), (9_000, -3_000)])
                stop(1_130, 1_435, 9_000, -3_000)
            } else {
                move(1_055, 1_064, [(5_000, 3_600), (5_000, -800), (0, -800), (0, 0)])
                if variant.isMultiple(of: 2) {
                    stop(1_064, 1_140, 0, 0)
                    move(1_140, 1_152, [(0, 0), (-600, 500)], walking: true)
                    stop(1_152, 1_187, -600, 500)
                    move(1_187, 1_199, [(-600, 500), (0, 0)], walking: true)
                    stop(1_199, 1_435, 0, 0)
                } else {
                    stop(1_064, 1_435, 0, 0)
                }
            }
        } else {
            stop(0, 490, 0, 0)
            move(490, 497, [(0, 0), (0, 1_800), (2_600, 1_800)])
            stop(497, 720, 2_600, 1_800)
            move(720, 728, [(2_600, 1_800), (3_000, 1_800)], walking: true)
            stop(728, 758, 3_000, 1_800)
            move(758, 766, [(3_000, 1_800), (2_600, 1_800)], walking: true)
            stop(766, 1_020, 2_600, 1_800)
            move(1_020, 1_026, [(2_600, 1_800), (2_600, 3_600), (4_200, 3_600)])
            stop(1_026, 1_140, 4_200, 3_600)
            let home = gap ? 1_210 : 1_155
            move(1_140, home, [(4_200, 3_600), (5_000, 3_600), (5_000, -800), (0, -800), (0, 0)], gap: gap)
            stop(home, 1_435, 0, 0)
        }
        let formatter = ISO8601DateFormatter()
        return samples.enumerated().map { index, sample in
            let coordinate = Self.coordinate(east: sample.1, north: sample.2)
            let location = RecordedLocation(id: firstID + Int64(server ? -index : index), timestamp: sample.0,
                                             latitude: coordinate.latitude, longitude: coordinate.longitude)
            let properties: [String: Any] = ["timestamp": formatter.string(from: sample.0), "speed": sample.3,
                "horizontal_accuracy": 6, "altitude": 24, "motion": [sample.4], "device_id": "Preview phone"]
            let record: [String: Any] = ["type": "Feature", "properties": properties,
                "geometry": ["type": "Point", "coordinates": [coordinate.longitude, coordinate.latitude]]]
            let payload = RecordedPayload(format: "GeoJSON", speed: sample.3, accuracy: 6, altitude: 24,
                device: "Preview phone", battery: "84%", rawJSON: try! JSONSerialization.data(withJSONObject: record, options: .sortedKeys),
                motion: [sample.4])
            return ServerHistoryPoint(location: location, payload: payload)
        }
    }
}

// This client has no transport, URL, credentials or cache. Missing detail stays missing after a read.
struct HistoryPreviewClient {
    let details: [Date: [ServerHistoryPoint]]
    func points(on day: Date) -> [ServerHistoryPoint]? { details[day] }
}

@MainActor
final class HistoryPreviewServerStore: ServerHistorySource {
    private(set) var snapshot: ServerHistorySnapshot
    private let client: HistoryPreviewClient

    private let latency: TimeInterval
    private var demands: [ServerHistoryRequestSource: ServerHistoryDemand] = [:]
    private var active: (day: Date, window: ServerHistoryWindow, arrival: DispatchWorkItem)?

    init(fixture: HistoryPreviewFixture, latency: TimeInterval = 0) {
        snapshot = fixture.server
        client = HistoryPreviewClient(details: fixture.serverDetails)
        self.latency = latency
    }

    func request(_ demand: ServerHistoryDemand?, source: ServerHistoryRequestSource) {
        guard latency > 0 else { requestDays(in: demand?.range, source: source); return }
        demands[source] = demand?.resolution == .points ? demand : nil
        deliver()
    }

    // The production store's shape: one window in flight, nearest the needle first, retargeted by a new demand.
    private func nextWindow() -> (Date, ServerHistoryWindow)? {
        let calendar = snapshot.calendar
        for demand in [demands[.navigation], demands[.ruler], demands[.calendar]].compactMap({ $0 }) {
            let days = ServerHistoryPlan.orderedDays(ServerHistoryPlan.days(in: demand.range, calendar: calendar),
                                                     around: demand.needle, calendar: calendar, direction: demand.direction)
            for day in days where client.points(on: day) != nil
                && snapshot.days.first(where: { $0.day == day })?.state != .loaded {
                if let window = ServerHistoryPlan.pendingWindows(on: day, around: demand.needle, calendar: calendar,
                    direction: demand.direction, progress: snapshot.windows[day] ?? []).first { return (day, window) }
            }
        }
        return nil
    }

    private func deliver() {
        let next = nextWindow()
        if let active {
            guard next?.0 != active.day || next?.1 != active.window else { return }
            active.arrival.cancel(); self.active = nil
            snapshot.loadingDays.remove(active.day)
        }
        guard let (day, window) = next.map({ ($0.0, $0.1) }) as (Date, ServerHistoryWindow)? else {
            NotificationCenter.default.post(name: .serverHistoryChanged, object: self); return
        }
        let arrival = DispatchWorkItem { [weak self] in
            guard let self, let all = self.client.points(on: day),
                  let end = self.snapshot.calendar.date(byAdding: .day, value: 1, to: day) else { return }
            self.active = nil
            self.snapshot.loadingDays.remove(day)
            self.snapshot.windows[day, default: []].append(.init(window: window, nextPage: 0, totalPages: 1, coveredUntil: window.end))
            let covered = self.snapshot.coverage(on: day)
            let whole = covered == [ServerHistoryWindow(start: day, end: end)]
            self.snapshot.points[day] = all.filter { point in covered.contains { $0.contains(point.location.timestamp) } }
            if let index = self.snapshot.days.firstIndex(where: { $0.day == day }) {
                self.snapshot.days[index].state = whole ? .loaded : .partial
            }
            self.deliver()
        }
        active = (day, window, arrival)
        snapshot.loadingDays.insert(day)
        NotificationCenter.default.post(name: .serverHistoryChanged, object: self)
        DispatchQueue.main.asyncAfter(deadline: .now() + latency, execute: arrival)
    }

    func requestDays(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource) {
        guard let range else { return }
        var day = snapshot.calendar.startOfDay(for: range.lowerBound)
        let last = snapshot.calendar.startOfDay(for: range.upperBound)
        var changed = false, count = 0
        while day <= last, count < 31 {
            if snapshot.points[day] == nil, let points = client.points(on: day) {
                snapshot.points[day] = points
                if let index = snapshot.days.firstIndex(where: { $0.day == day }) { snapshot.days[index].state = .loaded }
                changed = true
            }
            day = snapshot.calendar.date(byAdding: .day, value: 1, to: day)!
            count += 1
        }
        if changed { NotificationCenter.default.post(name: .serverHistoryChanged, object: self) }
    }

    func points(on date: Date) async -> [RecordedLocation] {
        let day = snapshot.calendar.startOfDay(for: date)
        requestDays(in: day...day, source: .navigation)
        return snapshot.points[day]?.map(\.location) ?? []
    }

    func requestStopNames(in range: ClosedRange<Date>?, source: ServerHistoryRequestSource) {}
    func requestTracks(in range: ClosedRange<Date>) {}
    func cancelPointRequests() { demands.removeAll(); if latency > 0 { deliver() } }
    func cancelTrackRequests() {}
}

@Observable @MainActor
final class HistoryPreviewSession {
    let configuration: HistoryPreviewConfiguration
    let fixture: HistoryPreviewFixture
    let history: HistoryPlaybackModel
    let tripLog: TripLog
    let server: HistoryPreviewServerStore?
    let photoLibrary = InsightsPhotoLibrary(preview: true)
    private(set) var ready = false
    private var preparing = false

    init(configuration: HistoryPreviewConfiguration, now: Date = Date(), calendar: Calendar = .current) {
        self.configuration = configuration
        let fixture = HistoryPreviewFixture(source: configuration.source, now: now, calendar: calendar, slow: configuration.latency > 0,
                                            flight: configuration.flight)
        self.fixture = fixture
        tripLog = TripLog(inMemory: fixture.trips)
        let server = configuration.source == .dawarich ? HistoryPreviewServerStore(fixture: fixture, latency: configuration.latency) : nil
        self.server = server
        history = HistoryPlaybackModel(pointLoader: { after, done in done(fixture.phone.filter { $0.id > after }) },
            payloadLoader: { ids, done in done(Dictionary(ids.compactMap { id in fixture.payloads[id].map { (id, $0) } },
                                                         uniquingKeysWith: { first, _ in first })) },
            retentionDuration: { configuration.source == .busy ? 336 * 3_600 : 168 * 3_600 }, places: { configuration.source == .dawarich ? [] : fixture.places },
            landmarkBuilder: { points, timeline, places, _, locale, done in
                done(HistoryLandmarks(points: points, timeline: timeline, places: places, calendar: fixture.calendar, locale: locale))
            }, clock: { fixture.now }, serverHistory: server, queueLoader: { $0([]) })
    }

    func prepare() async {
        guard !preparing, !ready else { return }
        preparing = true
        history.setConsumerActive(true)
        if let server {
            await withCheckedContinuation { continuation in
                history.applyServerHistory(server.snapshot) { continuation.resume() }
            }
        }
        show(configuration.opening)
        ready = true
        preparing = false
    }

    func show(_ opening: HistoryPreviewConfiguration.Opening) {
        guard configuration.source != .empty else { return }
        if configuration.source == .hour { history.goTo(fixture.phone[fixture.phone.count / 2].timestamp); return }
        if opening == .live { return }
        if opening == .leave {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.show(.ruler) }
            return
        }
        let calendar = fixture.calendar
        var day = calendar.date(byAdding: .day, value: -1, to: fixture.now)!
        if opening == .rollup {
            // Four hours back: the end of the drive home, then the evening there.
            history.goTo(HistoryPreviewFixture.time(19, 50, on: day, calendar: calendar))
            history.setRulerStep(1)
            return
        }
        let frame: HistoryRulerFrame
        switch opening {
        case .month:
            frame = .month
            if configuration.source == .dawarich { day = calendar.date(byAdding: .month, value: -1, to: day)! }
        case .year:
            frame = .year
            if configuration.source == .dawarich { day = calendar.date(byAdding: .year, value: -1, to: day)! }
        case .all: frame = .all
        case .ruler, .goto, .photo, .live, .leave, .rollup: frame = .day
        case .loading, .loadplay:
            frame = .day
            day = calendar.date(byAdding: .day, value: -20, to: fixture.now)!
        }
        let time = HistoryPreviewFixture.time(12, 20, on: day, calendar: calendar)
        if opening == .photo, let pin = photoPin(on: day), let request = HistoryNavigationRequest.photo(pin) {
            history.navigate(to: request)
            return
        }
        history.goTo(time)
        let index = history.serverRuler?.index(at: time) ?? HistoryRulerFraming.index(at: time, timestamps: history.landmarks.timestamps)
        let availableFrame = history.rulerLandmarks.rulerFrames.contains(frame) ? frame : .all
        if let stretch = history.rulerLandmarks.stretch(frame: availableFrame, at: index) { history.fitRuler(stretch) }
        if opening == .loadplay {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [history] in
                history.setRulerStep(1)
                if !history.isPlaying { history.togglePlayback() }
            }
        }
    }

    // Three invented photos at the fixture's stops, newest first; the card opens on the midday one.
    func photoPin(on day: Date) -> HistoryPinnedPhoto? {
        let calendar = fixture.calendar
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.calendar = calendar
        local.timeZone = calendar.timeZone
        local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let photos = [(19, 10, 3, "video", "portrait"), (12, 20, 2, "image", "landscape"), (9, 30, 1, "image", "landscape")]
            .map { hour, minute, place, type, orientation in
                let time = HistoryPreviewFixture.time(hour, minute, on: day, calendar: calendar)
                return DawarichInsights.Photo(id: "preview-\(hour)", source: "immich", localDateTime: local.string(from: time),
                    capturedAt: ISO8601DateFormatter().string(from: time), city: fixture.places[place].name, country: nil,
                    type: type, latitude: fixture.places[place].latitude, longitude: fixture.places[place].longitude,
                    orientation: DawarichInsights.photoOrientation(orientation))
            }
        return HistoryPinnedPhoto(photos: photos, index: 1, library: photoLibrary)
    }
}
#endif

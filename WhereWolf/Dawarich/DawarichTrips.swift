import Foundation
import Observation
import UIKit

// A trip Dawarich worked out from the points it holds. Nobody started or ended it.
struct DawarichTrip: Equatable, Identifiable, Sendable {
    let id: Int64
    let mode: String?
    let start: Date
    let end: Date
    let distance: Double?

    // Drift around a stay reads as short tracks, so a trip lasts a minute and covers 150 meters.
    var isTrip: Bool {
        mode != "stationary" && end.timeIntervalSince(start) >= 60 && (distance ?? 150) >= 150
    }

    // The app's own mode where it has one, so a renamed or restyled Car looks the same in both.
    var modeID: String? {
        switch mode {
        case "walking": "walk"
        case "running": "run"
        case "cycling": "bicycle"
        case "driving", "motorcycle": "car"
        case "bus": "bus"
        case "train": "train"
        case "flying": "plane"
        case "boat": "boat"
        default: nil
        }
    }

    var name: String {
        switch mode {
        case "motorcycle": "Motorcycle"
        default: modeID.map(TripModeStore.name) ?? "Trip"
        }
    }

    var symbol: String {
        if mode == "motorcycle", UIImage(systemName: "motorcycle.fill") != nil { return "motorcycle.fill" }
        return modeID.map(TripModeStore.symbol) ?? "point.topleft.down.curvedto.point.bottomright.up"
    }

    // Recorded trips win: the server sees the same drive in the points this app sent.
    func repeats(_ trip: TripSummary) -> Bool {
        let shared = min(end, trip.end).timeIntervalSince(max(start, trip.start))
        return shared * 2 > min(end.timeIntervalSince(start), trip.end.timeIntervalSince(trip.start))
    }
}

// The server's trips for the trip list, a month at a time from the newest.
@Observable @MainActor
final class DawarichTripList {
    typealias Loader = (DateInterval) async throws -> [DawarichTrip]
    private(set) var trips: [DawarichTrip] = []
    private(set) var loading = false
    private(set) var failed = false
    private(set) var finished = false
    @ObservationIgnored private var next: Date?
    @ObservationIgnored private var firstDay: Date?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let load: Loader
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: Calendar

    init(calendar: Calendar = .current, clock: @escaping () -> Date = Date.init, load: @escaping Loader) {
        self.calendar = calendar; self.clock = clock; self.load = load
    }

    func open(firstDay: Date) {
        close()
        trips = []; failed = false; finished = false
        self.firstDay = firstDay
        next = clock()
        more()
    }

    func close() {
        task?.cancel(); task = nil
        loading = false
    }

    func more() {
        guard !loading, !finished, next != nil, firstDay != nil else { return }
        loading = true; failed = false
        task = Task { [weak self] in await self?.loadMonths() }
    }

    // Quiet months are passed over, so one request for more always brings trips or the end.
    private func loadMonths() async {
        while let end = next, let firstDay {
            guard end > firstDay else { finished = true; break }
            let month = calendar.dateInterval(of: .month, for: end.addingTimeInterval(-1))?.start ?? firstDay
            let start = max(firstDay, month)
            do {
                let found = try await load(DateInterval(start: start, end: end))
                guard !Task.isCancelled else { return }
                trips += found
                next = start
                if start <= firstDay { finished = true }
                if finished || !found.isEmpty { break }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                break
            }
        }
        loading = false
        task = nil
    }
}

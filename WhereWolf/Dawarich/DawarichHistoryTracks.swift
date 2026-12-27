import Foundation
import MapKit

extension DawarichHistoryClient {
    // Verified in 1.20.0 and current Swagger. The index filters overlapping tracks;
    // its vertices have no times, so a track crossing midnight cannot be clipped safely.
    func tracks(on date: Date, calendar: Calendar) async throws -> [[MKMapPoint]] {
        try checkSupported()
        let day = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: day) else {
            throw DawarichHistoryError.invalidResponse
        }
        var lines: [[MKMapPoint]] = [], seen = Set<Int64>()
        try await trackPages(from: day, to: end) { (features: [DawarichTrackCollection<DawarichTrackShape>.Feature]) in
            for feature in features {
                guard let start = Self.trackDate(feature.properties.start_at),
                      let finish = Self.trackDate(feature.properties.end_at), finish >= start else {
                    throw DawarichHistoryError.invalidResponse
                }
                guard seen.insert(feature.properties.id).inserted, start >= day, finish < end else { continue }
                lines += try feature.geometry.lines()
            }
            guard lines.reduce(0, { $0 + $1.count }) <= 250_000 else { throw DawarichHistoryError.unavailable }
        }
        return lines
    }

    // The trips the server found by itself: each track with its times, distance and the way of moving that covered
    // most of it. Its route is left undecoded; opening a trip loads the day's points.
    func trips(in interval: DateInterval) async throws -> [DawarichTrip] {
        try checkSupported()
        var trips: [DawarichTrip] = [], seen = Set<Int64>()
        try await trackPages(from: interval.start, to: interval.end) { (features: [DawarichTrackCollection<DawarichUnreadShape>.Feature]) in
            for feature in features {
                let track = feature.properties
                guard let start = Self.trackDate(track.start_at), let end = Self.trackDate(track.end_at), end >= start else {
                    throw DawarichHistoryError.invalidResponse
                }
                // A track that began before the interval is listed with the interval it began in.
                guard seen.insert(track.id).inserted, start >= interval.start, start < interval.end else { continue }
                let trip = DawarichTrip(id: track.id, mode: track.dominant_mode, start: start, end: end, distance: track.distance)
                if trip.isTrip { trips.append(trip) }
            }
        }
        return trips.sorted { $0.start > $1.start }
    }

    private func trackPages<Shape: Decodable>(from start: Date, to end: Date,
        _ read: ([DawarichTrackCollection<Shape>.Feature]) throws -> Void) async throws {
        let formatter = ISO8601DateFormatter()
        var page = 1
        repeat {
            try Task.checkCancellation()
            let response = try await get("/api/v1/tracks", [
                .init(name: "start_at", value: formatter.string(from: start)),
                .init(name: "end_at", value: formatter.string(from: end.addingTimeInterval(-1))),
                .init(name: "mask_privacy_zones", value: "true"),
                .init(name: "page", value: String(page)), .init(name: "per_page", value: "500")
            ], priority: 20)
            guard let collection = try? JSONDecoder().decode(DawarichTrackCollection<Shape>.self, from: response.data),
                  collection.type == "FeatureCollection",
                  response.http.value(forHTTPHeaderField: "X-Current-Page").flatMap(Int.init) == page,
                  let total = response.http.value(forHTTPHeaderField: "X-Total-Pages").flatMap(Int.init),
                  total >= 0, total <= 10_000, collection.features.count <= 500,
                  total >= page || (page == 1 && total == 0 && collection.features.isEmpty),
                  collection.features.allSatisfy({ $0.type == "Feature" }) else {
                throw DawarichHistoryError.invalidResponse
            }
            try read(collection.features)
            if page >= total { break }
            guard !collection.features.isEmpty else { throw DawarichHistoryError.invalidResponse }
            page += 1
        } while true
    }

    private static func trackDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

private struct DawarichTrackCollection<Shape: Decodable>: Decodable {
    let type: String
    let features: [Feature]
    struct Feature: Decodable {
        let type: String
        let geometry: Shape
        let properties: DawarichTrackProperties
    }
}

private struct DawarichTrackProperties: Decodable {
    let id: Int64
    let start_at: String
    let end_at: String
    // Meters. Missing from older servers, like the mode.
    let distance: Double?
    let dominant_mode: String?
}

private struct DawarichUnreadShape: Decodable { init(from decoder: Decoder) throws {} }

private struct DawarichTrackShape: Decodable {
    let type: String
    let coordinates: [[[Double]]]
    enum CodingKeys: String, CodingKey { case type, coordinates }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decode(String.self, forKey: .type)
        switch type {
        case "LineString": coordinates = [try values.decode([[Double]].self, forKey: .coordinates)]
        case "MultiLineString": coordinates = try values.decode([[[Double]]].self, forKey: .coordinates)
        default: throw DawarichHistoryError.invalidResponse
        }
    }

    func lines() throws -> [[MKMapPoint]] {
        try coordinates.map { line in
            try line.map { value in
                guard value.count >= 2, value[0].isFinite, value[1].isFinite,
                      (-180...180).contains(value[0]), (-90...90).contains(value[1]) else {
                    throw DawarichHistoryError.invalidResponse
                }
                return MKMapPoint(CLLocationCoordinate2D(latitude: value[1], longitude: value[0]))
            }
        }.filter { $0.count > 1 }
    }
}

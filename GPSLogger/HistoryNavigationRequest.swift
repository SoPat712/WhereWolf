import Foundation

// A photo opened from Insights, with the list it was paged in, so the Tracker's card reopens the same viewer.
struct HistoryPinnedPhoto: Equatable {
    let photos: [DawarichInsights.Photo]
    let index: Int
    let library: InsightsPhotoLibrary

    init?(photos: [DawarichInsights.Photo], index: Int, library: InsightsPhotoLibrary) {
        guard photos.indices.contains(index) else { return nil }
        self.photos = photos
        self.index = index
        self.library = library
    }

    var photo: DawarichInsights.Photo { photos[index] }

    static func == (first: Self, second: Self) -> Bool {
        first.library === second.library && first.index == second.index && first.photos.count == second.photos.count
            && first.photo.identity == second.photo.identity
    }
}

struct HistoryNavigationRequest: Equatable, Identifiable {
    let id = UUID()
    let date: Date
    let interval: DateInterval?
    var photo: HistoryPinnedPhoto? = nil

    static func moment(_ date: Date) -> Self { Self(date: date, interval: nil) }

    static func photo(_ pin: HistoryPinnedPhoto) -> Self? {
        pin.photo.date.map { Self(date: $0, interval: nil, photo: pin) }
    }

    static func month(year: Int, month: Int, calendar: Calendar = Calendar(identifier: .gregorian)) -> Self? {
        guard (1970...9998).contains(year), (1...12).contains(month),
              let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let interval = calendar.dateInterval(of: .month, for: start) else { return nil }
        return Self(date: start, interval: interval)
    }
}

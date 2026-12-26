import CoreLocation
import Foundation

// Only the presentation fields are decoded; server coordinates never enter replay or uploads here.
enum DawarichInsights {
    struct TrackedYear: Decodable { let year: Int; let months: [String] }
    struct Overview: Decodable {
        let year: Int
        let availableYears: [Int]?
        let totals: Totals?
        let activityHeatmap: Heatmap?
        struct Totals: Decodable {
            let totalDistance: Double?
            let distanceUnit: String?
            // Requests ask for km; a server that answers in miles anyway is converted.
            var km: Double? { totalDistance.map { distanceUnit == "mi" ? $0 * 1.609344 : $0 } }
            let countriesCount: Int?
            let citiesCount: Int?
            let countriesList: [String]?
            let daysTraveling: Double?
            // Open object in the spec; the month name and distance are read leniently.
            let biggestMonth: Value?
        }
        struct Heatmap: Decodable {
            let dailyData: [String: Double]?
            let activeDays: Int?
            let currentStreak: Int?
            let longestStreak: Int?
        }
        var stats: [Stat] {
            var result: [Stat] = []
            if let distance = totals?.km, distance > 0 {
                result.append(Stat(title: "Distance", value: distanceText(distance)))
            }
            result += [Stat.count("Active Days", activityHeatmap?.activeDays),
                       Stat.count("Countries", totals?.countriesCount), Stat.count("Cities", totals?.citiesCount),
                       Stat.count("Longest Streak", activityHeatmap?.longestStreak, suffix: " days"),
                       Stat.count("Current Streak", activityHeatmap?.currentStreak, suffix: " days")].compactMap { $0 }
            if let days = totals?.daysTraveling, days > 0 {
                result.append(Stat(title: "Days Traveling", value: number(days)))
            }
            return result
        }
        var months: [Month] {
            var totals: [Int: Double] = [:]
            for (day, meters) in activityHeatmap?.dailyData ?? [:] where meters.isFinite && meters >= 0 {
                let parts = day.split(separator: "-")
                guard parts.count == 3, Int(parts[0]) == year, let month = Int(parts[1]),
                      (1...12).contains(month) else { continue }
                totals[month, default: 0] += meters
            }
            guard totals.values.contains(where: { $0 > 0 }) else { return [] }
            return totals.keys.sorted().map { Month(year: year, month: $0, meters: totals[$0]!) }
        }
        /// The longest run of consecutive active days in dailyData, with the day it ended.
        var computedStreak: Streak? {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let days = (activityHeatmap?.dailyData ?? [:]).compactMap { key, meters -> Date? in
                guard meters.isFinite, meters > 0, key.hasPrefix(String(year)) else { return nil }
                return DawarichInsights.parseDay(key)
            }.sorted()
            guard let first = days.first else { return nil }
            var best = Streak(days: 1, end: first), run = 1, previous = first
            for day in days.dropFirst() {
                let gap = calendar.dateComponents([.day], from: previous, to: day).day ?? 0
                run = gap == 1 ? run + 1 : (gap == 0 ? run : 1)
                if run > best.days { best = Streak(days: run, end: day) }
                previous = day
            }
            return best
        }
        /// The server's streak length; its end day only when dailyData shows the same run.
        var longestStreak: Streak? {
            let computed = computedStreak
            guard let reported = activityHeatmap?.longestStreak, reported > 0 else { return computed }
            return Streak(days: reported, end: computed?.days == reported ? computed?.end : nil)
        }
        var biggestMonthName: String? {
            guard case .object(let values)? = totals?.biggestMonth else { return nil }
            for key in ["month", "name", "monthName"] {
                if case .string(let name)? = values[key], !name.isEmpty { return name }
            }
            return nil
        }
    }
    struct Streak: Equatable {
        let days: Int
        let end: Date?
    }
    struct Stats: Decodable {
        let totalDistanceKm: Double?
        let totalCountriesVisited: Double?
        let totalCitiesVisited: Double?
        let yearlyStats: [YearStat]?
        struct YearStat: Decodable, Identifiable {
            let year: Int
            let totalDistanceKm: Double?
            let totalCountriesVisited: Double?
            let totalCitiesVisited: Double?
            let monthlyDistanceKm: [String: Double]?
            var id: Int { year }
            var months: [Month] {
                let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
                return names.enumerated().compactMap { index, name in
                    guard let km = monthlyDistanceKm?[name], km.isFinite, km >= 0 else { return nil }
                    return Month(year: year, month: index + 1, meters: km * 1_000)
                }
            }
        }
    }
    struct Details: Decodable {
        let year: Int
        let comparison: Comparison?
        let travelPatterns: Patterns?
    }
    struct Comparison: Decodable {
        let previousYear: Int?
        let distanceChangePercent: Double?
        let countriesChange: Int?
        let citiesChange: Int?
        let daysChange: Double?
        var stats: [Stat] {
            var result: [Stat] = []
            if let value = distanceChangePercent {
                result.append(Stat(title: "Distance Change", value: signed(value) + "%"))
            }
            if let value = countriesChange { result.append(Stat(title: "Countries Change", value: signed(Double(value)))) }
            if let value = citiesChange { result.append(Stat(title: "Cities Change", value: signed(Double(value)))) }
            if let value = daysChange { result.append(Stat(title: "Days Traveling Change", value: signed(value))) }
            return result
        }
    }
    struct Patterns: Decodable {
        let timeOfDay: Value?
        let dayOfWeek: [Double]?
        let seasonality: Value?
        let activityBreakdown: Value?
        let topVisitedLocations: [TopLocation]?
        struct TopLocation: Decodable {
            let name: String
            let visitCount: Int?
            let totalDuration: Double?
        }
        var weekdayStats: [Stat] {
            guard let values = dayOfWeek, values.count == 7, values.contains(where: { $0 > 0 }) else { return [] }
            let names = Calendar.current.weekdaySymbols
            return values.enumerated().map {
                Stat(title: names[($0.offset + 1) % 7], value: DawarichInsights.distanceText($0.element / 1_000))
            }
        }
        var isEmpty: Bool {
            (timeOfDay?.rows.isEmpty ?? true) && (seasonality?.rows.isEmpty ?? true)
                && (activityBreakdown?.rows.isEmpty ?? true) && weekdayStats.isEmpty
        }
    }
    struct Countries: Decodable {
        let countries: [Country]
        struct Country: Decodable, Identifiable {
            let iso_a3: String
            let name: String
            var id: String { iso_a3 }
            var flag: String { DawarichInsights.flag(iso_a3) }
        }
    }
    struct Cities: Decodable {
        let data: [Country]
        struct Country: Decodable {
            let country: String
            let cities: [City]
        }
        struct City: Decodable {
            let city: String
            let points: Int?
            let timestamp: Double?
            let stayed_for: Double?
        }
    }
    struct Residency: Decodable {
        let year: Int?
        let countries: [Country]
        let available_years: [Int]?
        struct Country: Decodable {
            let country_name: String
            let country_code: String?
            let days: Int
            let periods: [Period]?
            var firstDay: Date? {
                (periods ?? []).compactMap { $0.start_date.flatMap { DawarichInsights.parseDay($0) } }.min()
            }
        }
        struct Period: Decodable {
            let start_date: String?
            let end_date: String?
            let consecutive_days: Int?
        }
    }
    struct Place: Decodable, Identifiable {
        let id: Int
        let name: String
        let archived: Bool?
        let visits_count: Int?
        var latitude: Value? = nil
        var longitude: Value? = nil
        var coordinate: CLLocationCoordinate2D? { DawarichInsights.coordinate(latitude, longitude) }
    }
    struct Visit: Decodable, Identifiable {
        let id: Int
        let name: String
        let display_name: String?
        let place_id: Int?
        let status: String
        let started_at: String
        let ended_at: String
        let duration: Double
        let place: Reference?
        var center: Value? = nil
        struct Reference: Decodable {
            let id: Int?
            let name: String?
            var latitude: Value? = nil
            var longitude: Value? = nil
        }
        // The place's pin, or the middle of the visit's points when it has none.
        var coordinate: CLLocationCoordinate2D? {
            if let found = DawarichInsights.coordinate(place?.latitude, place?.longitude) { return found }
            guard case .object(let values)? = center else { return nil }
            return DawarichInsights.coordinate(values["latitude"], values["longitude"])
        }
        var navigationRequest: HistoryNavigationRequest? {
            date.map { .place(title, at: coordinate, date: $0) }
        }
        var date: Date? { parseDate(started_at) }
        var title: String { display_name ?? name }
    }
    struct Photo: Decodable, Identifiable {
        let id: String
        let source: String
        let localDateTime: String
        let capturedAt: String?
        let city: String?
        let country: String?
        let type: String?
        // Where the photo was taken; both nil unless the server sent a usable pair.
        var latitude: Double? = nil
        var longitude: Double? = nil
        var orientation: Orientation? = nil
        enum Orientation: String { case landscape, portrait }
        var identity: String { source + ":" + id }
        var date: Date? { capturedAt.flatMap(parseDate) ?? parseDate(localDateTime) }
        var day: String { String(localDateTime.prefix(10)) }
        var title: String { [city, country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }
        var isVideo: Bool { type == "video" }
        var when: String { date?.formatted(date: .abbreviated, time: .shortened) ?? day }
        var accessibilityLabel: String {
            "\(isVideo ? "Video" : "Photo"), \(title.isEmpty ? when : title + ", " + when)"
        }
    }
    struct DigestList: Decodable {
        let digests: [Entry]
        let availableYears: [Int]?
        struct Entry: Decodable {
            let year: Int
            let distance: Value?
            let countriesCount: Int?
            let citiesCount: Int?
        }
    }
    struct Digest: Decodable {
        let year: Int
        let distance: Distance?
        let toponyms: Toponyms?
        let monthlyDistances: [String: Double]?
        let timeSpentByLocation: Value?
        let firstTimeVisits: Value?
        let yearOverYear: Comparison?
        let allTimeStats: AllTime?
        let travelPatterns: Patterns?
        let createdAt: String?
        struct Distance: Decodable { let meters: Double?; let converted: Double?; let unit: String?; let comparisonText: String? }
        struct Toponyms: Decodable {
            let countriesCount: Int?
            let citiesCount: Int?
            let countries: [Country]?
            struct Country: Decodable { let country: String; let cities: [String]? }
        }
        struct AllTime: Decodable {
            let totalCountries: Int?
            let totalCities: Int?
            let totalDistance: String?
            var stats: [Stat] {
                var result = [Stat.count("Countries", totalCountries), Stat.count("Cities", totalCities)].compactMap { $0 }
                if let text = totalDistance, let meters = Double(text), meters.isFinite, meters > 0 {
                    result.append(Stat(title: "Distance", value: DawarichInsights.distanceText(meters / 1_000)))
                }
                return result
            }
        }
        var months: [Month] {
            let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
            guard monthlyDistances?.values.contains(where: { $0 > 0 }) == true else { return [] }
            return names.enumerated().compactMap { index, name in
                guard let meters = monthlyDistances?[name], meters.isFinite, meters >= 0 else { return nil }
                return Month(year: year, month: index + 1, meters: meters)
            }
        }
        var stats: [Stat] {
            var result: [Stat] = []
            if let meters = distance?.meters, meters > 0 { result.append(Stat(title: "Distance", value: distanceText(meters / 1_000))) }
            result += [Stat.count("Countries", toponyms?.countriesCount), Stat.count("Cities", toponyms?.citiesCount)].compactMap { $0 }
            return result
        }
        var isEmpty: Bool {
            stats.isEmpty && months.isEmpty && (distance?.comparisonText?.isEmpty ?? true)
                && (toponyms?.countries?.isEmpty ?? true) && (timeSpentByLocation?.rows.isEmpty ?? true)
                && (firstTimeVisits?.rows.isEmpty ?? true) && (yearOverYear?.stats.isEmpty ?? true)
                && (allTimeStats?.stats.isEmpty ?? true) && (travelPatterns?.isEmpty ?? true)
        }
    }

    // These objects are intentionally open in the spec. Keep their hierarchy and literal units.
    static func coordinate(_ latitude: Value?, _ longitude: Value?) -> CLLocationCoordinate2D? {
        guard let latitude = latitude?.double, let longitude = longitude?.double else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }
    enum Value: Decodable {
        case number(Double), string(String), bool(Bool), array([Value]), object([String: Value]), null
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .null }
            else if let v = try? value.decode(Double.self) { self = .number(v) }
            else if let v = try? value.decode(String.self) { self = .string(v) }
            else if let v = try? value.decode(Bool.self) { self = .bool(v) }
            else if let v = try? value.decode([Value].self) { self = .array(v) }
            else { self = .object(try value.decode([String: Value].self)) }
        }
        // Rails writes decimals as text.
        var double: Double? {
            switch self {
            case .number(let value): return value
            case .string(let text): return Double(text)
            default: return nil
            }
        }
        var rows: [Stat] { rows(prefix: "", percentages: false) }
        var percentageRows: [Stat] { rows(prefix: "", percentages: true) }
        private func rows(prefix: String, percentages: Bool) -> [Stat] {
            switch self {
            case .null: return []
            case .number(let n):
                guard n.isFinite, n != 0 else { return [] }
                let field = prefix.lowercased()
                let text: String
                if field.hasSuffix("minutes") { text = DawarichInsights.duration(n) }
                else if field.hasSuffix("duration") { text = DawarichInsights.duration(n / 60) }
                else if field.hasSuffix("distance") { text = DawarichInsights.distanceText(n / 1_000) }
                else { text = DawarichInsights.number(n) + (percentages || field.hasSuffix("percentage") ? "%" : "") }
                return [Stat(title: prefix, value: text)]
            case .string(let text): return text.isEmpty ? [] : [Stat(title: prefix, value: text)]
            case .bool(let value): return [Stat(title: prefix, value: value ? "Yes" : "No")]
            case .array(let values):
                let names = values.compactMap { if case .string(let name) = $0 { return name }; return String?.none }
                if names.count == values.count { return names.isEmpty ? [] : [Stat(title: prefix, value: names.joined(separator: ", "))] }
                return values.enumerated().flatMap { $0.element.rows(prefix: prefix + " \($0.offset + 1)", percentages: percentages) }
            case .object(let values):
                if let nameValue = values["name"], case .string(let name) = nameValue,
                   let timeValue = values["minutes"], case .number(let minutes) = timeValue {
                    return [Stat(title: name, value: DawarichInsights.duration(minutes))]
                }
                return values.keys.sorted().flatMap { key in
                    let title = key.replacingOccurrences(of: "_", with: " ").capitalized
                    return values[key]!.rows(prefix: prefix.isEmpty ? title : prefix + " · " + title, percentages: percentages)
                }
            }
        }
    }
    struct Stat: Identifiable {
        let title: String
        let value: String
        var id: String { title }
        var accessibilityLabel: String { title + ", " + value }
        static func count(_ title: String, _ value: Int?, suffix: String = "") -> Stat? {
            guard let value, value > 0 else { return nil }
            return Stat(title: title, value: value.formatted() + suffix)
        }
    }
    struct Month: Identifiable {
        let year: Int
        let month: Int
        let meters: Double
        var id: Int { month }
        var date: Date { Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: 1))! }
        var title: String { date.formatted(.dateTime.month(.wide).year()) }
        var accessibilityLabel: String { title + ", " + distanceText(meters / 1_000) }
        var navigationRequest: HistoryNavigationRequest? { .month(year: year, month: month) }
    }
    struct ActivityDay: Equatable {
        let date: Date
        let meters: Double
        // 0 for a day without movement, then the quartile among the year's active days.
        let level: Int
        // The rank of the residency country that day, which picks its color; nil without residency.
        let country: Int?
    }
    // The year as Dawarich's activity calendar draws it: a cell a day, stronger for a longer day.
    struct ActivityCalendar: Equatable {
        let year: Int
        let days: [ActivityDay]
        // Weekday of January 1, Monday first.
        let leading: Int
        // Where July begins, and each month, as indices into `days`.
        let secondHalf: Int
        let monthStarts: [Int]
        static let alphas: [Double] = [0, 0.32, 0.5, 0.72, 1]
    }
    // A country's stays as shares of the year, for Dawarich's residency ribbon.
    struct CountryRibbon: Equatable {
        let rank: Int
        let spans: [ClosedRange<Double>]
    }
    struct TopPlace: Identifiable {
        let id: String
        let name: String
        let minutes: Double
        let visits: Int
        var latest: Date? = nil
        var coordinate: CLLocationCoordinate2D? = nil
        var navigationRequest: HistoryNavigationRequest? { latest.map { .place(name, at: coordinate, date: $0) } }
        var accessibilityLabel: String { "\(name), \(DawarichInsights.duration(minutes)), \(visits) \(visits == 1 ? "visit" : "visits")" }
    }
    struct YearDistance: Identifiable, Equatable {
        let year: Int
        let km: Double
        var id: Int { year }
    }
    struct CountryRow: Identifiable {
        let name: String
        let flag: String
        let days: Int?
        let isNew: Bool
        let firstDay: Date?
        var id: String { name }
        var accessibilityLabel: String {
            name + (days.map { $0 == 1 ? ", 1 day" : ", \($0) days" } ?? "") + (isNew ? ", new this year" : "")
        }
    }
    enum Detail: Hashable { case months, countries, places, photos, digest }
    struct Highlight: Identifiable {
        enum Kind: String { case biggestMonth, newThisYear, newHome, mostTimeAt, longestStreak }
        let kind: Kind
        let title: String
        let value: String
        let detail: String
        let action: String
        var moment: Date? = nil
        var month: Month? = nil
        var destination: Detail? = nil
        var id: String { kind.rawValue }
        var navigationRequest: HistoryNavigationRequest? {
            if let month { return month.navigationRequest }
            return moment.map { .moment($0) }
        }
        var accessibilityLabel: String { title + ", " + value + ", " + detail }
    }
    struct NewHome {
        let name: String
        let flag: String
        let days: Int
        let since: Date
    }
    struct Snapshot {
        var overview: Overview?
        var details: Details?
        var countries: Countries?
        var cities: Cities?
        var residency: Residency?
        var places: [Place] = []
        var visits: [Visit] = []
        var photos: [Photo] = []
        var digest: Digest?
        var stats: Stats?
        var updated: Date?
        var offline = false
        // Presentation is built once on the utility worker, never during SwiftUI body evaluation.
        private(set) var months: [Month] = []
        private(set) var topPlaces: [TopPlace] = []
        private(set) var countryRows: [CountryRow] = []
        private(set) var yearlyDistances: [YearDistance] = []
        private(set) var highlights: [Highlight] = []
        private(set) var sections = Set<String>()
        private(set) var newCountryNames = Set<String>()
        private(set) var newCityNames = Set<String>()
        private(set) var newHome: NewHome?
        private(set) var activity: ActivityCalendar?
        private(set) var ribbons: [String: CountryRibbon] = [:]
        private(set) var photoDays: [String] = []
        private(set) var photosByDay: [String: [Photo]] = [:]
        private(set) var preparationCount = 0
        private(set) var preparedOnMainThread = false
        private(set) var overviewHasContent = false

        init() { }
        mutating func prepare() {
            preparationCount += 1
            preparedOnMainThread = Thread.isMainThread
            visits = DawarichInsights.sortedVisits(visits)
            photos = DawarichInsights.sortedPhotos(photos)
            photosByDay = Dictionary(grouping: photos, by: \.day)
            photoDays = photosByDay.keys.sorted(by: >)
            let recorded = overview?.months ?? []
            months = recorded.isEmpty ? digest?.months ?? [] : recorded
            overviewHasContent = !(overview?.stats.isEmpty ?? true) || !recorded.isEmpty
            newCountryNames = Self.names(in: digest?.firstTimeVisits, key: "countries")
            newCityNames = Self.names(in: digest?.firstTimeVisits, key: "cities")
            topPlaces = makeTopPlaces()
            countryRows = makeCountryRows()
            yearlyDistances = makeYearlyDistances()
            newHome = makeNewHome()
            highlights = makeHighlights()
            sections = makeSections()
            activity = makeActivity()
            ribbons = makeRibbons()
        }

        private static var localCalendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            return calendar
        }

        // Residency countries by days, most first: the order Dawarich assigns its country colors in.
        private var rankedResidency: [Residency.Country] {
            (residency?.countries ?? []).sorted { $0.days == $1.days ? $0.country_name < $1.country_name : $0.days > $1.days }
        }

        private func makeActivity() -> ActivityCalendar? {
            guard let overview, let data = overview.activityHeatmap?.dailyData else { return nil }
            let active = data.values.filter { $0.isFinite && $0 > 0 }.sorted()
            let calendar = Self.localCalendar
            guard !active.isEmpty, let start = calendar.date(from: DateComponents(year: overview.year, month: 1, day: 1)),
                  let count = calendar.range(of: .day, in: .year, for: start)?.count else { return nil }
            let cuts = [0.25, 0.5, 0.75].map { active[min(active.count - 1, Int(Double(active.count - 1) * $0))] }
            // A shorter stay is ranked later and written last, so a trip shows over the country lived in.
            var countries: [Date: Int] = [:]
            for (rank, country) in rankedResidency.enumerated() {
                for period in country.periods ?? [] {
                    guard let first = period.start_date.flatMap({ DawarichInsights.parseDay($0) }) else { continue }
                    let last = period.end_date.flatMap { DawarichInsights.parseDay($0) } ?? first
                    var day = calendar.startOfDay(for: first), steps = 0
                    while day <= last, steps < 400 {
                        countries[day] = rank
                        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                        day = next
                        steps += 1
                    }
                }
            }
            let days = (0..<count).compactMap { offset -> ActivityDay? in
                guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
                let parts = calendar.dateComponents([.month, .day], from: date)
                let key = String(format: "%04d-%02d-%02d", overview.year, parts.month ?? 1, parts.day ?? 1)
                let meters = data[key].flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
                let level = meters <= 0 ? 0 : 1 + cuts.filter { meters > $0 }.count
                return ActivityDay(date: date, meters: meters, level: level, country: countries[date])
            }
            let monthStarts = (1...12).compactMap { month -> Int? in
                calendar.date(from: DateComponents(year: overview.year, month: month, day: 1))
                    .flatMap { calendar.dateComponents([.day], from: start, to: $0).day }
            }
            guard monthStarts.count == 12 else { return nil }
            return ActivityCalendar(year: overview.year, days: days, leading: (calendar.component(.weekday, from: start) + 5) % 7,
                                    secondHalf: monthStarts[6], monthStarts: monthStarts)
        }

        private func makeRibbons() -> [String: CountryRibbon] {
            let calendar = Self.localCalendar
            guard let year = residency?.year ?? overview?.year,
                  let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let count = calendar.range(of: .day, in: .year, for: start)?.count else { return [:] }
            func share(_ date: Date, end: Bool) -> Double {
                let day = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
                return min(1, max(0, Double(day + (end ? 1 : 0)) / Double(count)))
            }
            var result: [String: CountryRibbon] = [:]
            for (rank, country) in rankedResidency.enumerated() {
                let spans = (country.periods ?? []).compactMap { period -> ClosedRange<Double>? in
                    guard let first = period.start_date.flatMap({ DawarichInsights.parseDay($0) }) else { return nil }
                    let last = period.end_date.flatMap { DawarichInsights.parseDay($0) } ?? first
                    let lower = share(first, end: false), upper = share(last, end: true)
                    return upper > lower ? lower...upper : nil
                }
                if !spans.isEmpty { result[country.country_name.lowercased()] = CountryRibbon(rank: rank, spans: spans) }
            }
            return result
        }
        var comparison: Comparison? {
            if let value = details?.comparison, !value.stats.isEmpty { return value }
            return digest?.yearOverYear
        }
        var heroStats: [Stat] {
            var result: [Stat] = []
            if let distance = overview?.totals?.km, distance.isFinite, distance >= 0 {
                result.append(Stat(title: "Distance", value: distanceText(distance)))
            } else if let meters = digest?.distance?.meters, meters.isFinite, meters >= 0 {
                result.append(Stat(title: "Distance", value: distanceText(meters / 1_000)))
            }
            let counts: [(String, Int?)] = [
                ("Active Days", overview?.activityHeatmap?.activeDays),
                ("Countries", overview?.totals?.countriesCount ?? digest?.toponyms?.countriesCount),
                ("Cities", overview?.totals?.citiesCount ?? digest?.toponyms?.citiesCount)
            ]
            result += counts.compactMap { title, value in
                guard let value, value >= 0 else { return nil }
                return Stat(title: title, value: value.formatted())
            }
            return result
        }
        private func makeTopPlaces() -> [TopPlace] {
            let dates = DateParser()
            let known = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let groups = Dictionary(grouping: visits.filter { $0.status != "declined" && $0.duration > 0 }) {
                ($0.place_id ?? $0.place?.id).map(String.init) ?? "name:" + $0.title
            }
            return groups.map { key, visits in
                let first = visits[0]
                let place = (first.place_id ?? first.place?.id).flatMap { known[$0] }
                let name = place?.name ?? first.place?.name ?? first.title
                return TopPlace(id: key, name: name, minutes: visits.reduce(0) { $0 + $1.duration }, visits: visits.count,
                                latest: visits.compactMap { dates.parse($0.started_at) }.max(),
                                coordinate: place?.coordinate ?? visits.lazy.compactMap(\.coordinate).first)
            }.sorted { $0.minutes == $1.minutes ? $0.id < $1.id : $0.minutes > $1.minutes }
        }
        var distanceKm: Double? {
            if let distance = overview?.totals?.km, distance.isFinite, distance >= 0 { return distance }
            if let meters = digest?.distance?.meters, meters.isFinite, meters >= 0 { return meters / 1_000 }
            return nil
        }
        var activeDays: Int? { overview?.activityHeatmap?.activeDays }
        var countriesCount: Int? { overview?.totals?.countriesCount ?? digest?.toponyms?.countriesCount ?? (countries.map { $0.countries.count }) }
        var citiesCount: Int? { overview?.totals?.citiesCount ?? digest?.toponyms?.citiesCount }
        var comparisonText: String? {
            guard let text = digest?.distance?.comparisonText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        private static func names(in value: Value?, key: String) -> Set<String> {
            guard case .object(let values)? = value, case .array(let items)? = values[key] else { return [] }
            return Set(items.compactMap { item -> String? in
                if case .string(let name) = item { return name.lowercased() }
                return nil
            })
        }
        private func makeCountryRows() -> [CountryRow] {
            let listed = countries?.countries ?? []
            let residency = residency?.countries ?? []
            let newNames = newCountryNames
            let names = Set(listed.map { $0.name.lowercased() })
            var rows = listed.map { country -> CountryRow in
                let stay = residency.first { $0.country_name.lowercased() == country.name.lowercased() }
                return CountryRow(name: country.name, flag: country.flag, days: stay?.days,
                                  isNew: newNames.contains(country.name.lowercased()), firstDay: stay?.firstDay)
            } + residency.filter { !names.contains($0.country_name.lowercased()) }.map { stay in
                CountryRow(name: stay.country_name, flag: DawarichInsights.flag(stay.country_code ?? ""), days: stay.days,
                           isNew: newNames.contains(stay.country_name.lowercased()), firstDay: stay.firstDay)
            }
            var known = Set(rows.map { $0.name.lowercased() })
            for country in cities?.data ?? [] where !country.cities.isEmpty {
                guard known.insert(country.country.lowercased()).inserted else { continue }
                rows.append(CountryRow(name: country.country, flag: "", days: nil,
                                       isNew: newNames.contains(country.country.lowercased()), firstDay: nil))
            }
            return rows.sorted { ($0.days ?? -1) == ($1.days ?? -1) ? $0.name < $1.name : ($0.days ?? -1) > ($1.days ?? -1) }
        }
        var biggestMonth: Month? {
            months.filter { $0.meters > 0 }.max { lhs, rhs in lhs.meters == rhs.meters ? lhs.month > rhs.month : lhs.meters < rhs.meters }
        }
        private func makeYearlyDistances() -> [YearDistance] {
            (stats?.yearlyStats ?? []).compactMap { stat -> YearDistance? in
                guard (1970...9998).contains(stat.year), let km = stat.totalDistanceKm, km.isFinite, km >= 0 else { return nil }
                return YearDistance(year: stat.year, km: km)
            }.sorted { $0.year < $1.year }
        }
        /// A new country holding at least 90 days whose first stay began after January: a move, not a trip.
        private func makeNewHome() -> NewHome? {
            guard let year = overview?.year ?? digest?.year ?? residency?.year else { return nil }
            let newNames = newCountryNames
            guard !newNames.isEmpty, let cutoff = DawarichInsights.parseDay("\(year)-01-31") else { return nil }
            return (residency?.countries ?? []).filter { stay in
                stay.days >= 90 && newNames.contains(stay.country_name.lowercased()) && (stay.firstDay ?? .distantPast) > cutoff
            }.max { $0.days < $1.days }.map { stay in
                NewHome(name: stay.country_name, flag: DawarichInsights.flag(stay.country_code ?? ""), days: stay.days, since: stay.firstDay!)
            }
        }
        private func makeHighlights() -> [Highlight] {
            var result: [Highlight] = []
            let total = distanceKm ?? 0
            if let month = biggestMonth {
                let share = total > 0 ? Int((month.meters / 1_000 / total * 100).rounded()) : 0
                result.append(Highlight(kind: .biggestMonth, title: "Biggest month", value: month.date.formatted(.dateTime.month(.wide)),
                                        detail: distanceText(month.meters / 1_000) + (share > 0 ? ", \(share)% of the year" : ""),
                                        action: "Show month", month: month))
            }
            let rows = countryRows
            let fresh = rows.filter(\.isNew)
            if !fresh.isEmpty {
                let cities = newCityNames.sorted().prefix(3).map { $0.capitalized }
                result.append(Highlight(kind: .newThisYear, title: "New this year",
                                        value: fresh.map { ($0.flag.isEmpty ? "" : $0.flag + " ") + $0.name }.joined(separator: ", "),
                                        detail: cities.isEmpty ? "\(fresh.count) new \(fresh.count == 1 ? "country" : "countries")" : cities.joined(separator: " · "),
                                        action: "Countries", destination: .countries))
            }
            if let home = newHome {
                result.append(Highlight(kind: .newHome, title: "New home", value: (home.flag.isEmpty ? "" : home.flag + " ") + home.name,
                                        detail: "\(home.days) days since " + home.since.formatted(date: .abbreviated, time: .omitted),
                                        action: "That day", moment: home.since))
            }
            if let place = topPlaces.first {
                result.append(Highlight(kind: .mostTimeAt, title: "Most time at", value: place.name,
                                        detail: DawarichInsights.duration(place.minutes) + " over \(place.visits) \(place.visits == 1 ? "visit" : "visits")",
                                        action: "Places", destination: .places))
            }
            if let streak = overview?.longestStreak, streak.days >= 3 {
                result.append(Highlight(kind: .longestStreak, title: "Longest streak", value: "\(streak.days) days",
                                        detail: streak.end.map { "Moving every day, ending " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "Moving every day",
                                        action: streak.end == nil ? "" : "Show day", moment: streak.end))
            }
            return result
        }
        private func makeSections() -> Set<String> {
            var result = Set<String>()
            if !(overview?.stats.isEmpty ?? true) || !(digest?.stats.isEmpty ?? true) || !months.isEmpty { result.insert("year") }
            if !(comparison?.stats.isEmpty ?? true) { result.insert("comparison") }
            if details?.travelPatterns?.isEmpty == false { result.insert("patterns") }
            if !(countries?.countries.isEmpty ?? true) || !(residency?.countries.isEmpty ?? true) { result.insert("countries") }
            if cities?.data.contains(where: { !$0.cities.isEmpty }) == true { result.insert("cities") }
            if !topPlaces.isEmpty { result.insert("places") }
            if visits.contains(where: { $0.status != "declined" }) { result.insert("visits") }
            if !photos.isEmpty { result.insert("photos") }
            if let digest, !digest.isEmpty { result.insert("digest") }
            if !yearlyDistances.isEmpty { result.insert("years") }
            return result
        }
    }

    static func sortedVisits(_ values: [Visit]) -> [Visit] {
        let dates = DateParser()
        return values.compactMap { visit -> (Visit, Date)? in
            guard visit.status != "declined", let date = dates.parse(visit.started_at) else { return nil }
            return (visit, date)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func photoCoordinate(latitude: Double?, longitude: Double?) -> (latitude: Double, longitude: Double)? {
        guard let latitude, let longitude, latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude),
              latitude != 0 || longitude != 0 else { return nil }
        return (latitude, longitude)
    }

    // Integrations name the orientation or pass EXIF's 1–8 code, whose upper half is rotated a quarter turn.
    static func photoOrientation(_ text: String?) -> Photo.Orientation? {
        guard let text = text?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return nil }
        if let named = Photo.Orientation(rawValue: text) { return named }
        guard let code = Int(text), (1...8).contains(code) else { return nil }
        return code >= 5 ? .portrait : .landscape
    }

    static func sortedPhotos(_ values: [Photo]) -> [Photo] {
        var identities = Set<String>()
        let dates = DateParser()
        return values.compactMap { photo -> (Photo, Date)? in
            guard let date = photo.capturedAt.flatMap(dates.parse) ?? dates.parse(photo.localDateTime), ["immich", "photoprism"].contains(photo.source),
                  identities.insert(photo.identity).inserted else { return nil }
            return (photo, date)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }
    static func signed(_ value: Double) -> String { (value > 0 ? "+" : "") + number(value) }
    // Distances stay in kilometers until they are shown, in the unit chosen on the server.
    static var distanceUnit: DawarichDistanceUnit { .current }
    static func distanceValue(_ km: Double) -> Double { distanceUnit.value(km: km) }
    static func distanceText(_ km: Double) -> String { number(distanceValue(km)) + " " + distanceUnit.rawValue }
    static func duration(_ minutes: Double) -> String {
        let value = max(0, minutes)
        if value >= 1_440 { return number(value / 1_440) + " days" }
        if value >= 60 { return number(value / 60) + " hours" }
        return number(value) + " minutes"
    }
    // A calendar day has no UTC offset; keep its label and Tracker target on the same local day.
    static func parseDay(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              bytes.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || (48...57).contains($0.element) }),
              let year = Int(text.prefix(4)), let month = Int(text.dropFirst(5).prefix(2)),
              let day = Int(text.suffix(2)) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return nil }
        let actual = calendar.dateComponents([.year, .month, .day], from: date)
        guard actual.year == year, actual.month == month, actual.day == day else { return nil }
        return date
    }
    static func parseDate(_ text: String) -> Date? { DateParser().parse(text) }

    // Each preparation owns its formatters; no shared mutable formatter crosses executors.
    private final class DateParser {
        private let fractional = ISO8601DateFormatter()
        private let internet = ISO8601DateFormatter()
        private let local: [DateFormatter]

        init() {
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            internet.formatOptions = [.withInternetDateTime]
            local = ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"].map { format in
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = format
                return formatter
            }
        }

        func parse(_ text: String) -> Date? {
            if let date = fractional.date(from: text) ?? internet.date(from: text) { return date }
            // Older photo integrations return a local wall-clock value with no offset.
            for formatter in local {
                if let date = formatter.date(from: text) { return date }
            }
            return nil
        }
    }
    static func flag(_ code: String) -> String {
        let code = code.uppercased()
        let region = code.count == 3 ? regionCodes[code] : code
        guard let region, region.count == 2, region.unicodeScalars.allSatisfy({ (65...90).contains($0.value) }) else { return "" }
        return String(String.UnicodeScalarView(region.unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }))
    }
    // ISO alpha-3 aliases from Unicode CLDR; flags need alpha-2 region codes.
    private static let regionCodes: [String: String] = {
        let aliases = "AAA:AA ABW:AW AFG:AF AGO:AO AIA:AI ALA:AX ALB:AL AND:AD ARE:AE ARG:AR ARM:AM ASC:AC ASM:AS ATA:AQ ATF:TF ATG:AG AUS:AU AUT:AT AZE:AZ BDI:BI BEL:BE BEN:BJ BES:BQ BFA:BF BGD:BD BGR:BG BHR:BH BHS:BS BIH:BA BLM:BL BLR:BY BLZ:BZ BMU:BM BOL:BO BRA:BR BRB:BB BRN:BN BTN:BT BUR:MM BVT:BV BWA:BW CAF:CF CAN:CA CCK:CC CHE:CH CHL:CL CHN:CN CIV:CI CMR:CM COD:CD COG:CG COK:CK COL:CO COM:KM CPT:CP CPV:CV CRI:CR CUB:CU CUW:CW CXR:CX CYM:KY CYP:CY CZE:CZ DDR:DE DEU:DE DGA:DG DJI:DJ DMA:DM DNK:DK DOM:DO DZA:DZ ECU:EC EGY:EG ERI:ER ESH:EH ESP:ES EST:EE ETH:ET FIN:FI FJI:FJ FLK:FK FRA:FR FRO:FO FSM:FM FXX:FR GAB:GA GBR:GB GEO:GE GGY:GG GHA:GH GIB:GI GIN:GN GLP:GP GMB:GM GNB:GW GNQ:GQ GRC:GR GRD:GD GRL:GL GTM:GT GUF:GF GUM:GU GUY:GY HKG:HK HMD:HM HND:HN HRV:HR HTI:HT HUN:HU IDN:ID IMN:IM IND:IN IOT:IO IRL:IE IRN:IR IRQ:IQ ISL:IS ISR:IL ITA:IT JAM:JM JEY:JE JOR:JO JPN:JP KAZ:KZ KEN:KE KGZ:KG KHM:KH KIR:KI KNA:KN KOR:KR KWT:KW LAO:LA LBN:LB LBR:LR LBY:LY LCA:LC LIE:LI LKA:LK LSO:LS LTU:LT LUX:LU LVA:LV MAC:MO MAF:MF MAR:MA MCO:MC MDA:MD MDG:MG MDV:MV MEX:MX MHL:MH MKD:MK MLI:ML MLT:MT MMR:MM MNE:ME MNG:MN MNP:MP MOZ:MZ MRT:MR MSR:MS MTQ:MQ MUS:MU MWI:MW MYS:MY MYT:YT NAM:NA NCL:NC NER:NE NFK:NF NGA:NG NIC:NI NIU:NU NLD:NL NOR:NO NPL:NP NRU:NR NZL:NZ OMN:OM PAK:PK PAN:PA PCN:PN PER:PE PHL:PH PLW:PW PNG:PG POL:PL PRI:PR PRK:KP PRT:PT PRY:PY PSE:PS PYF:PF QAT:QA QMM:QM QNN:QN QPP:QP QQQ:QQ QRR:QR QSS:QS QTT:QT QUU:EU QVV:QV QWW:QW QXX:QX QYY:QY QZZ:QZ REU:RE ROU:RO RUS:RU RWA:RW SAU:SA SDN:SD SEN:SN SGP:SG SGS:GS SHN:SH SJM:SJ SLB:SB SLE:SL SLV:SV SMR:SM SOM:SO SPM:PM SRB:RS SSD:SS STP:ST SUR:SR SVK:SK SVN:SI SWE:SE SWZ:SZ SXM:SX SYC:SC SYR:SY TAA:TA TCA:TC TCD:TD TGO:TG THA:TH TJK:TJ TKL:TK TKM:TM TLS:TL TMP:TL TON:TO TTO:TT TUN:TN TUR:TR TUV:TV TWN:TW TZA:TZ UGA:UG UKR:UA UMI:UM URY:UY USA:US UZB:UZ VAT:VA VCT:VC VEN:VE VGB:VG VIR:VI VNM:VN VUT:VU WLF:WF WSM:WS XAA:XA XBB:XB XCC:XC XDD:XD XEE:XE XFF:XF XGG:XG XHH:XH XII:XI XJJ:XJ XKK:XK XLL:XL XMM:XM XNN:XN XOO:XO XPP:XP XQQ:XQ XRR:XR XSS:XS XTT:XT XUU:XU XVV:XV XWW:XW XXX:XX XYY:XY XZZ:XZ YEM:YE YMD:YE ZAF:ZA ZAR:CD ZMB:ZM ZWE:ZW ZZZ:ZZ"
        return Dictionary(uniqueKeysWithValues: aliases.split(separator: " ").map {
            let pair = $0.split(separator: ":"); return (String(pair[0]), String(pair[1]))
        })
    }()

}

// Declared in an extension so Photo keeps its memberwise initializer for fixtures.
extension DawarichInsights.Photo {
    private enum CodingKeys: String, CodingKey {
        case id, source, localDateTime, capturedAt, city, country, type, latitude, longitude, orientation
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Coordinates and orientation arrive as numbers or strings, depending on the integration.
        func text(_ key: CodingKeys) -> String? {
            if let text = try? values.decode(String.self, forKey: key) { return text }
            if let number = try? values.decode(Double.self, forKey: key) {
                return number == number.rounded() && abs(number) < 1e9 ? String(Int(number)) : String(number)
            }
            return nil
        }
        id = try values.decode(String.self, forKey: .id)
        source = try values.decode(String.self, forKey: .source)
        localDateTime = try values.decode(String.self, forKey: .localDateTime)
        capturedAt = try values.decodeIfPresent(String.self, forKey: .capturedAt)
        city = try values.decodeIfPresent(String.self, forKey: .city)
        country = try values.decodeIfPresent(String.self, forKey: .country)
        type = try values.decodeIfPresent(String.self, forKey: .type)
        let coordinate = DawarichInsights.photoCoordinate(
            latitude: text(.latitude).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) },
            longitude: text(.longitude).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) })
        latitude = coordinate?.latitude
        longitude = coordinate?.longitude
        orientation = DawarichInsights.photoOrientation(text(.orientation))
    }
}

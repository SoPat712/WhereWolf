import SwiftUI
import Charts
import ImageIO

// Replay: a poster hero and highlight cards first, then quiet grouped sections. Every section publishes on its
// own, keeps a redacted placeholder while loading and offers Retry when it failed. Everything is static layout:
// no per-frame effects, so scrolling stays cheap.
struct DawarichInsightsView: View {
    let connection: DawarichInsightsConnection?
    var active = true
    let onNavigate: (HistoryNavigationRequest) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: DawarichInsightsModel
    @State private var selectedMonth: Int?
    @State private var selectedDay: Int?
    @State private var previewDetail: DawarichInsights.Detail?

    init(connection: DawarichInsightsConnection?, active: Bool = true, preview: Bool = false,
         onNavigate: @escaping (HistoryNavigationRequest) -> Void) {
        self.connection = connection
        self.active = active
        self.onNavigate = onNavigate
        _model = State(initialValue: DawarichInsightsModel(preview: preview))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.showEmptyState {
                        emptyState
                    } else {
                        periodRow
                        totalsSection.id("totals")
                        activitySection.id("activity")
                        monthsSection.id("months")
                        countriesSection.id("countries")
                        placesSection.id("places")
                        highlightsSection.id("highlights")
                        photosSection.id("photos")
                        digestSection.id("digest")
                        yearsSection.id("years")
                        if model.snapshot.offline, !model.preview {
                            Label("Saved copy", systemImage: "clock.arrow.circlepath")
                                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 32)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            .task { await applyPreviewArguments(proxy) }
        }
        .background(InsightsPalette.canvas)
        .tint(InsightsPalette.blue)
        .navigationTitle("Insights")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(for: DawarichInsights.Detail.self) { detail in
            InsightsDetailView(detail: detail, model: model, onNavigate: onNavigate)
        }
        .navigationDestination(item: $previewDetail) { detail in
            InsightsDetailView(detail: detail, model: model, onNavigate: onNavigate)
        }
        .dynamicTypeSize(model.preview ? (Self.previewTextSize ?? dynamicTypeSize) : dynamicTypeSize)
        .accessibilityIdentifier("wherewolf.insights")
        .refreshable { await model.load(connection: connection, force: true) }
        .task(id: active ? connection?.id ?? (model.preview ? "preview" : "") : "inactive") {
            guard active else { return }
            await model.load(connection: connection)
        }
        .onReceive(NotificationCenter.default.publisher(for: DawarichInsightsCache.cleared).receive(on: RunLoop.main)) { _ in
            model.clearPresentation()
        }
        .onChange(of: model.year) { _, _ in
            selectedMonth = nil
            selectedDay = nil
        }
    }

    // Render fixtures: scroll to a section, push a detail page or force a text size at launch.
#if WHEREWOLF_APP_STORE
    private static var previewTextSize: DynamicTypeSize? { nil }
    private func applyPreviewArguments(_ proxy: ScrollViewProxy) async {}
#else
    private static func previewArgument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    private static var previewTextSize: DynamicTypeSize? {
        switch previewArgument("-WhereWolfInsightsPreviewTextSize") {
        case "xxxLarge": return .xxxLarge
        case "accessibility1": return .accessibility1
        case "accessibility3": return .accessibility3
        default: return nil
        }
    }
    private func applyPreviewArguments(_ proxy: ScrollViewProxy) async {
        guard model.preview else { return }
        try? await Task.sleep(nanoseconds: 600_000_000)
        if let section = Self.previewArgument("-WhereWolfInsightsPreviewScroll") { proxy.scrollTo(section, anchor: .top) }
        if let day = Self.previewArgument("-WhereWolfInsightsPreviewDay").flatMap({ Int($0) }) { selectedDay = day }
        switch Self.previewArgument("-WhereWolfInsightsPreviewDetail") {
        case "months": previewDetail = .months
        case "countries": previewDetail = .countries
        case "places": previewDetail = .places
        case "photos": previewDetail = .photos
        case "digest": previewDetail = .digest
        default: break
        }
        if let index = Self.previewArgument("-WhereWolfInsightsPreviewPhoto").flatMap({ Int($0) }),
           let photo = model.snapshot.photos.dropFirst(max(0, index)).first ?? model.snapshot.photos.last {
            if previewDetail != nil { try? await Task.sleep(nanoseconds: 700_000_000) }
            InsightsPhotoViewerController.open(photo, in: model.snapshot.photos, model: model, onNavigate: onNavigate)
        }
    }
#endif

    // Dawarich picks the period from a row of buttons; here they are this app's glass capsules.
    @ViewBuilder private var periodRow: some View {
        if !model.years.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.years.sorted(by: >), id: \.self) { year in
                        Button { Task { await model.selectYear(year) } } label: {
                            Text(String(year)).font(.subheadline.weight(.semibold)).monospacedDigit().padding(.horizontal, 2)
                        }
                        .glassButtonStyle(prominent: year == model.year, tint: InsightsPalette.blue)
                        .buttonBorderShape(.capsule)
                        .accessibilityAddTraits(year == model.year ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 2)
            }
            .padding(.horizontal, -16)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Year")
            .accessibilityIdentifier("wherewolf.insights.year")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Nothing recorded in \(String(model.year))", systemImage: "chart.bar.xaxis")
        } description: {
            Text(model.emptyMessage)
        } actions: {
            Button("Try Again") { Task { await model.load(connection: connection, force: true) } }
                .buttonStyle(.borderedProminent).disabled(model.loading)
                .accessibilityIdentifier("wherewolf.insights.retry")
        }
        .padding(.vertical, 30)
    }

    // MARK: - Totals

    @ViewBuilder private var totalsSection: some View {
        let snapshot = model.snapshot
        if let km = snapshot.distanceKm {
            let change = snapshot.comparison?.distanceChangePercent
            let card = InsightsDistanceCard(value: DawarichInsights.number(km), unit: snapshot.overview?.totals?.distanceUnit ?? "km",
                change: change.flatMap { $0 == 0 ? nil : InsightsDistanceCard.signed($0) + "%" }, positive: (change ?? 0) > 0, line: totalsLine)
            if snapshot.sections.contains("digest") {
                NavigationLink(value: DawarichInsights.Detail.digest) { card }
                    .buttonStyle(.plain).accessibilityHint("Opens your digest")
                    .accessibilityIdentifier("wherewolf.insights.hero")
            } else {
                card.accessibilityIdentifier("wherewolf.insights.hero")
            }
            statRow(Self.tiles(snapshot))
        } else if model.state(for: .overview).isLoading {
            Group {
                InsightsDistanceCard(value: "12,450", unit: "km", change: "+24%", positive: true, line: "Loading your year in motion.")
                statRow(Self.placeholderTiles)
            }
            .modifier(InsightsLoading(section: .overview))
        }
        failureRow(.overview)
        failureRow(.details)
    }

    private var totalsLine: String {
        let snapshot = model.snapshot
        if let text = snapshot.comparisonText { return text }
        if let previous = snapshot.comparison?.previousYear, snapshot.comparison?.distanceChangePercent != nil {
            return "Compared with \(String(previous))."
        }
        let current = Calendar.current.component(.year, from: Date())
        if model.year == current { return "So far this year." }
        if let days = snapshot.activeDays, let first = snapshot.yearlyDistances.first, first.year == model.year {
            return "Your first \(days) days of tracking."
        }
        return "Your year in motion."
    }

    @ViewBuilder private func statRow(_ tiles: [InsightsStatTile.Model]) -> some View {
        if !tiles.isEmpty {
            InsightsStatRow(tiles: tiles).accessibilityIdentifier("wherewolf.insights.comparison")
        }
    }

    private static func tiles(_ snapshot: DawarichInsights.Snapshot) -> [InsightsStatTile.Model] {
        var result: [InsightsStatTile.Model] = []
        let comparison = snapshot.comparison
        let previous = comparison?.previousYear.map { " from \(String($0))" } ?? ""
        func change(_ value: Double?) -> (text: String, positive: Bool)? {
            guard let value, value != 0 else { return nil }
            return (InsightsDistanceCard.signed(value) + previous, value > 0)
        }
        if let days = snapshot.activeDays, days >= 0 {
            let streak = snapshot.overview?.activityHeatmap?.longestStreak
            result.append(.init(id: "days", symbol: "calendar", title: "Active days", value: days.formatted(),
                                caption: streak.flatMap { $0 > 1 ? "\($0)-day streak" : nil }))
        }
        if let countries = snapshot.countriesCount, countries >= 0 {
            let delta = change(comparison?.countriesChange.map { Double($0) })
            result.append(.init(id: "countries", symbol: "globe", title: "Countries", value: countries.formatted(),
                                caption: delta?.text, positive: delta?.positive ?? false))
        }
        if let cities = snapshot.citiesCount, cities >= 0 {
            let delta = change(comparison?.citiesChange.map { Double($0) })
            result.append(.init(id: "cities", symbol: "building.2", title: "Cities", value: cities.formatted(),
                                caption: delta?.text, positive: delta?.positive ?? false))
        }
        return result
    }

    // MARK: - Activity

    @ViewBuilder private var activitySection: some View {
        if let activity = model.snapshot.activity {
            InsightsActivityCard(activity: activity, heat: model.snapshot.overview?.activityHeatmap,
                                 selection: $selectedDay, onNavigate: onNavigate)
                .accessibilityIdentifier("wherewolf.insights.activity")
        } else if model.state(for: .overview).isLoading {
            InsightsActivityCard(activity: Self.placeholderActivity, heat: nil, selection: .constant(nil), onNavigate: { _ in })
                .modifier(InsightsLoading(section: .overview))
        }
    }

    // MARK: - Months

    @ViewBuilder private var monthsSection: some View {
        let months = model.snapshot.months
        if !months.isEmpty {
            InsightsCard {
                InsightsCardHeader(title: "Months", detail: .months)
                InsightsMonthGrid(months: months, onNavigate: onNavigate)
            }
            .accessibilityIdentifier("wherewolf.insights.months")
        } else if model.state(for: .overview).isLoading {
            InsightsCard {
                InsightsCardHeader(title: "Months")
                InsightsMonthGrid(months: Self.placeholderMonths(year: model.year), onNavigate: { _ in })
            }
            .modifier(InsightsLoading(section: .overview))
        }
    }

    // MARK: - Countries

    @ViewBuilder private var countriesSection: some View {
        let rows = model.snapshot.countryRows
        let loading = [DawarichInsightsSection.countries, .residency, .cities].contains { model.state(for: $0).isLoading }
        if !rows.isEmpty {
            InsightsCard {
                InsightsCardHeader(title: "Countries", detail: rows.count > 4 || model.snapshot.sections.contains("cities") ? .countries : nil)
                VStack(spacing: 10) {
                    ForEach(Array(rows.prefix(4))) { row in
                        countryRow(row, max: rows.first?.days ?? 0)
                    }
                }
                if rows.prefix(4).contains(where: { model.snapshot.ribbons[$0.name.lowercased()] != nil }) { InsightsMonthAxis() }
            }
            .accessibilityIdentifier("wherewolf.insights.countries")
        } else if loading {
            InsightsCard {
                InsightsCardHeader(title: "Countries")
                VStack(spacing: 10) {
                    ForEach(Self.placeholderCountries) { countryRow($0, max: 184) }
                }
            }
            .modifier(InsightsLoading(section: [DawarichInsightsSection.countries, .residency, .cities].first { model.state(for: $0).isLoading } ?? .countries))
        }
        failureRow(.countries)
        failureRow(.residency)
        failureRow(.cities)
    }

    @ViewBuilder private func countryRow(_ row: DawarichInsights.CountryRow, max: Int) -> some View {
        let content = InsightsCountryLane(row: row, ribbon: model.snapshot.ribbons[row.name.lowercased()],
                                          share: row.days.map { max > 0 ? Double($0) / Double(max) : 0 })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
        if let day = row.firstDay {
            Button { onNavigate(.moment(day)) } label: { content }
                .buttonStyle(.plain).accessibilityHint("Shows your first day there in Tracker")
        } else {
            NavigationLink(value: DawarichInsights.Detail.countries) { content }.buttonStyle(.plain)
        }
    }

    // MARK: - Places

    @ViewBuilder private var placesSection: some View {
        let places = model.snapshot.topPlaces
        let loading = model.state(for: .places).isLoading || model.state(for: .visits).isLoading
        if !places.isEmpty {
            InsightsCard {
                InsightsCardHeader(title: "Places", detail: .places)
                VStack(spacing: 8) {
                    ForEach(Array(places.prefix(3).enumerated()), id: \.element.id) { index, place in
                        placeRow(place, rank: index + 1)
                    }
                }
            }
            .accessibilityIdentifier("wherewolf.insights.places")
        } else if loading {
            InsightsCard {
                InsightsCardHeader(title: "Places")
                VStack(spacing: 8) {
                    ForEach(Array(Self.placeholderPlaces.enumerated()), id: \.element.id) { index, place in
                        placeRow(place, rank: index + 1)
                    }
                }
            }
            .modifier(InsightsLoading(section: model.state(for: .places).isLoading ? .places : .visits))
        }
        failureRow(.places)
        failureRow(.visits)
    }

    @ViewBuilder private func placeRow(_ place: DawarichInsights.TopPlace, rank: Int) -> some View {
        let content = InsightsPlaceTile(place: place, rank: rank)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(place.accessibilityLabel)
        if let latest = place.latest {
            Button { onNavigate(.moment(latest)) } label: { content }
                .buttonStyle(.plain).accessibilityHint("Shows your latest visit in Tracker")
        } else {
            NavigationLink(value: DawarichInsights.Detail.places) { content }.buttonStyle(.plain)
        }
    }

    // MARK: - Highlights

    @ViewBuilder private var highlightsSection: some View {
        let highlights = model.snapshot.highlights
        let loading = model.state(for: .overview).isLoading || model.state(for: .visits).isLoading
        if !highlights.isEmpty {
            InsightsCard {
                InsightsCardHeader(title: "Highlights")
                VStack(spacing: 8) {
                    ForEach(highlights) { highlightRow($0) }
                }
            }
            .accessibilityIdentifier("wherewolf.insights.highlights")
        } else if loading {
            InsightsCard {
                InsightsCardHeader(title: "Highlights")
                VStack(spacing: 8) {
                    ForEach(Self.placeholderHighlights) { InsightsHighlightTile(highlight: $0, navigates: false) }
                }
            }
            .modifier(InsightsLoading(section: .overview))
        }
    }

    @ViewBuilder private func highlightRow(_ highlight: DawarichInsights.Highlight) -> some View {
        if let request = highlight.navigationRequest {
            Button { onNavigate(request) } label: { InsightsHighlightTile(highlight: highlight, navigates: true) }
                .buttonStyle(.plain).accessibilityHint("Shows this in Tracker")
        } else if let destination = highlight.destination {
            NavigationLink(value: destination) { InsightsHighlightTile(highlight: highlight, navigates: true) }.buttonStyle(.plain)
        } else {
            InsightsHighlightTile(highlight: highlight, navigates: false)
        }
    }

    // MARK: - Photos

    @ViewBuilder private var photosSection: some View {
        let photos = model.snapshot.photos
        if !photos.isEmpty {
            InsightsCard {
                InsightsCardHeader(title: "Photos", detail: .photos)
                InsightsPhotoGrid(photos: Array(photos.prefix(6)), model: model) { photo in
                    InsightsPhotoViewerController.open(photo, in: Array(photos.prefix(6)), model: model, onNavigate: onNavigate)
                }
                Text(photoFooter(photos)).font(.caption).foregroundStyle(.secondary)
            }
        } else if model.state(for: .photos).isLoading {
            InsightsCard {
                InsightsCardHeader(title: "Photos")
                InsightsPhotoGrid(photos: [], placeholders: 3, model: model, onOpen: { _ in })
            }
            .modifier(InsightsLoading(section: .photos))
        }
        failureRow(.photos)
    }

    private func photoFooter(_ photos: [DawarichInsights.Photo]) -> String {
        let shown = Array(photos.prefix(6))
        guard let newest = shown.first?.date, let oldest = shown.last?.date else { return "\(photos.count) photos this year" }
        let range = Calendar.current.isDate(newest, inSameDayAs: oldest)
            ? newest.formatted(date: .abbreviated, time: .omitted)
            : oldest.formatted(date: .abbreviated, time: .omitted) + " – " + newest.formatted(date: .abbreviated, time: .omitted)
        return range + ", \(photos.count) photos this year"
    }

    // MARK: - Digest and years

    @ViewBuilder private var digestSection: some View {
        if let digest = model.snapshot.digest, model.snapshot.sections.contains("digest") {
            NavigationLink(value: DawarichInsights.Detail.digest) {
                InsightsDigestCard(year: digest.year, line: model.snapshot.comparisonText ?? "Your \(String(digest.year)) in review",
                                   detail: digestDetail(digest))
            }
            .buttonStyle(.plain).accessibilityIdentifier("wherewolf.insights.digest")
        } else if model.state(for: .digest).isLoading {
            InsightsDigestCard(year: model.year, line: "A look back at the places and journeys that shaped your year.", detail: "")
                .modifier(InsightsLoading(section: .digest))
        }
        failureRow(.digest)
    }

    private func digestDetail(_ digest: DawarichInsights.Digest) -> String {
        var parts: [String] = []
        let countries = model.snapshot.newCountryNames.count
        let cities = model.snapshot.newCityNames.count
        if countries > 0 { parts.append("\(countries) new \(countries == 1 ? "country" : "countries")") }
        if cities > 0 { parts.append("\(cities) new \(cities == 1 ? "city" : "cities")") }
        if let text = digest.allTimeStats?.totalDistance, let meters = Double(text), meters > 0 {
            parts.append("all time " + DawarichInsights.distanceText(meters / 1_000))
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var yearsSection: some View {
        let years = model.snapshot.yearlyDistances
        if !years.isEmpty {
            InsightsCard {
                InsightsCardHeader(title: "Every year")
                InsightsYearBars(years: years, selected: model.year, available: Set(model.years)) { year in
                    Task { await model.selectYear(year) }
                }
            }
            .accessibilityIdentifier("wherewolf.insights.years")
        } else if model.state(for: .stats).isLoading {
            InsightsCard {
                InsightsCardHeader(title: "Every year")
                InsightsYearBars(years: Self.placeholderYears(year: model.year), selected: model.year, available: []) { _ in }
            }
            .modifier(InsightsLoading(section: .stats))
        }
        failureRow(.stats)
    }

    // MARK: - Failures and placeholders

    @ViewBuilder private func failureRow(_ section: DawarichInsightsSection) -> some View {
        if let failure = model.state(for: section).failure {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(InsightsPalette.amber)
                    .font(.title3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(section.title) couldn’t load").font(.subheadline.weight(.medium))
                    Text(failure.message).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Retry") { Task { await model.retry(section) } }
                    .font(.subheadline.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(model.state(for: section).isLoading)
                    .accessibilityLabel("Retry \(section.title)")
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(InsightsPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityIdentifier("wherewolf.insights.error.\(section.rawValue)")
        }
    }

    private static let placeholderTiles: [InsightsStatTile.Model] = [
        .init(id: "days", symbol: "calendar", title: "Active days", value: "248", caption: "21-day streak"),
        .init(id: "countries", symbol: "globe", title: "Countries", value: "8", caption: "+3 from 2024", positive: true),
        .init(id: "cities", symbol: "building.2", title: "Cities", value: "41", caption: "+12 from 2024", positive: true),
    ]
    // A full year of invented levels, so the loading calendar has the real one's shape.
    private static let placeholderActivity = DawarichInsights.ActivityCalendar(year: 2025,
        days: (0..<365).map {
            .init(date: Date(timeIntervalSinceReferenceDate: Double($0) * 86_400), meters: 0, level: [0, 1, 0, 2, 3, 0, 4, 1][$0 % 8], country: nil)
        }, leading: 2, secondHalf: 181, monthStarts: [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334])
    private static let placeholderHighlights: [DawarichInsights.Highlight] = [
        .init(kind: .biggestMonth, title: "Biggest month", value: "July", detail: "1,600 km, 24% of the year", action: "Show month"),
        .init(kind: .newThisYear, title: "New this year", value: "Two countries", detail: "Three cities", action: "Countries"),
        .init(kind: .mostTimeAt, title: "Most time at", value: "Riverside Gardens", detail: "60 hours over 24 visits", action: "Places"),
    ]
    private static let placeholderCountries: [DawarichInsights.CountryRow] = [
        .init(name: "United Kingdom", flag: "🇬🇧", days: 184, isNew: false, firstDay: nil),
        .init(name: "France", flag: "🇫🇷", days: 24, isNew: true, firstDay: nil),
        .init(name: "Japan", flag: "🇯🇵", days: 18, isNew: false, firstDay: nil),
    ]
    private static let placeholderPlaces: [DawarichInsights.TopPlace] = [
        .init(id: "loading-1", name: "Riverside Gardens", minutes: 3_600, visits: 24),
        .init(id: "loading-2", name: "Neighborhood Café", minutes: 1_200, visits: 16),
        .init(id: "loading-3", name: "City Library", minutes: 720, visits: 8),
    ]
    private static func placeholderMonths(year: Int) -> [DawarichInsights.Month] {
        [420.0, 680, 560, 920, 1_300, 1_080, 1_600, 1_400, 880, 720, 540, 360].enumerated().map {
            .init(year: year, month: $0.offset + 1, meters: $0.element * 1_000)
        }
    }
    private static func placeholderYears(year: Int) -> [DawarichInsights.YearDistance] {
        [3_200.0, 9_800, 12_450, 7_600].enumerated().map { .init(year: year - 3 + $0.offset, km: $0.element) }
    }
}

// MARK: - Cards

// The year's distance, the one figure set in this app's rounded numerals at display size.
private struct InsightsDistanceCard: View {
    let value: String
    let unit: String
    let change: String?
    let positive: Bool
    let line: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 40
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func signed(_ value: Double) -> String {
        let text = DawarichInsights.number(abs(value))
        return value > 0 ? "+" + text : value < 0 ? "−" + text : text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar").font(.footnote.weight(.medium))
                Text("Distance").font(.subheadline)
                Spacer(minLength: 8)
                if let change {
                    Text(change).font(.subheadline.weight(.medium)).monospacedDigit()
                        .foregroundStyle(positive ? InsightsPalette.teal : Color.secondary)
                }
            }
            .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: min(size, 54), weight: .medium, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.primary)
                Text(unit).font(.title3).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.6).padding(.top, 6)
            // Two lines hold the comparison at default sizes; accessibility sizes let it wrap in full.
            Text(line).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(InsightsPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Distance, \(value) \(unit)" + (change.map { ", \($0)" } ?? "") + ". " + line)
    }
}

// Three tiles side by side, or stacked once the text is too large for a third of the width each.
private struct InsightsStatRow: View {
    let tiles: [InsightsStatTile.Model]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            ForEach(tiles) { InsightsStatTile(model: $0) }
        }
    }
}

// Dawarich's stat card: a quiet label, the figure, and what changed since the year before.
private struct InsightsStatTile: View {
    struct Model: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let value: String
        var caption: String? = nil
        var positive = false
    }
    let model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A narrow tile drops the symbol before it cuts the label short.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    Image(systemName: model.symbol).font(.caption.weight(.medium))
                    Text(model.title).font(.footnote)
                }
                Text(model.title).font(.footnote)
                Text(model.title).font(.footnote).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.secondary).lineLimit(1)
            Text(model.value).font(.system(.title2, design: .rounded, weight: .medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7).padding(.top, 6)
            // An empty caption keeps the three tiles one height.
            Text(model.caption ?? " ").font(.caption2)
                .foregroundStyle(model.positive ? InsightsPalette.teal : Color.secondary)
                .lineLimit(1).minimumScaleFactor(0.8).padding(.top, 2)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(InsightsPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.title + ", " + model.value + (model.caption.map { ", " + $0 } ?? ""))
    }
}

// Dawarich's activity calendar: a cell a day, in the country's color, stronger for a longer day. It is
// set as two half-year blocks so a phone draws cells large enough to tap.
private struct InsightsActivityCard: View {
    let activity: DawarichInsights.ActivityCalendar
    let heat: DawarichInsights.Overview.Heatmap?
    @Binding var selection: Int?
    let onNavigate: (HistoryNavigationRequest) -> Void

    var body: some View {
        InsightsCard {
            // At large text sizes the legend moves under the heading instead of wrapping beside it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer()
                    legend
                }
                VStack(alignment: .leading, spacing: 4) {
                    title
                    legend
                }
            }
            InsightsHeatmapBlock(activity: activity, range: 0..<activity.secondHalf, selection: $selection)
            InsightsHeatmapBlock(activity: activity, range: activity.secondHalf..<activity.days.count, selection: $selection)
            footer
        }
    }

    private var title: some View {
        Text("Activity").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
    }

    private var legend: some View {
        HStack(spacing: 3) {
            Text("Less").padding(.trailing, 2)
            ForEach(1..<DawarichInsights.ActivityCalendar.alphas.count, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(InsightsPalette.blue.opacity(DawarichInsights.ActivityCalendar.alphas[level]))
                    .frame(width: 9, height: 9)
            }
            Text("More").padding(.leading, 2)
        }
        .font(.caption2).foregroundStyle(.secondary).fixedSize().accessibilityHidden(true)
    }

    @ViewBuilder private var footer: some View {
        if let selection, activity.days.indices.contains(selection) {
            let day = activity.days[selection]
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(day.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(.subheadline.weight(.medium))
                    Text(day.meters > 0 ? DawarichInsights.distanceText(day.meters / 1_000) : "No movement recorded")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 8)
                // Noon keeps the request inside the local day whatever the time zone's offset.
                Button { onNavigate(.moment(day.date.addingTimeInterval(12 * 3_600))) } label: {
                    HStack(spacing: 3) {
                        Text("Show in Tracker")
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline).foregroundStyle(InsightsPalette.blue).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 44)
        } else {
            // Three columns while their labels fit; otherwise one row each, the figure before its label.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 0) { figures(stacked: false) }
                VStack(alignment: .leading, spacing: 6) { figures(stacked: true) }
            }
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder private func figures(stacked: Bool) -> some View {
        figure(heat?.activeDays, "Active days", stacked: stacked)
        figure(heat?.longestStreak, "Longest streak", stacked: stacked)
        figure(heat?.currentStreak, "Current streak", stacked: stacked)
    }

    @ViewBuilder private func figure(_ value: Int?, _ label: String, stacked: Bool) -> some View {
        if let value, value >= 0 {
            let layout = stacked ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
            layout {
                Text(value.formatted()).font(.callout.weight(.semibold)).monospacedDigit()
                if stacked {
                    Text(label).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore).accessibilityLabel("\(label), \(value)")
        }
    }
}

private struct InsightsHeatmapBlock: View {
    let activity: DawarichInsights.ActivityCalendar
    let range: Range<Int>
    @Binding var selection: Int?
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 14
    // July to December can reach 28 weeks; both blocks use that many columns so their cells match.
    private static let columns = 28
    // The gap between cells, as a share of a cell.
    private static let gap: CGFloat = 0.18
    private static let units = CGFloat(columns) + CGFloat(columns - 1) * gap
    private static let monthNames = Calendar.current.shortMonthSymbols

    private var offset: Int { (activity.leading + range.lowerBound) % 7 }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geometry in
                let pitch = geometry.size.width / Self.units * (1 + Self.gap)
                let step = labelStep(pitch: pitch)
                ForEach(Array(activity.monthStarts.enumerated()), id: \.offset) { month, start in
                    if range.contains(start), Self.monthNames.indices.contains(month), month % step == 0 {
                        Text(Self.monthNames[month]).font(.caption2).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                            .offset(x: CGFloat((offset + start - range.lowerBound) / 7) * pitch)
                    }
                }
            }
            .frame(height: labelHeight).accessibilityHidden(true)
            Canvas { context, size in
                let cell = size.width / Self.units, pitch = cell * (1 + Self.gap)
                let today = Date()
                for index in range {
                    let slot = offset + index - range.lowerBound
                    let rect = CGRect(x: CGFloat(slot / 7) * pitch, y: CGFloat(slot % 7) * pitch, width: cell, height: cell)
                    context.fill(Path(roundedRect: rect, cornerRadius: cell * 0.24, style: .continuous),
                                 with: .color(color(activity.days[index], today: today)))
                    if index == selection {
                        context.stroke(Path(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), cornerRadius: cell * 0.3, style: .continuous),
                                       with: .color(.primary), lineWidth: 1.5)
                    }
                }
            }
            .aspectRatio(Self.units / (7 + 6 * Self.gap), contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { location in select(at: location, width: geometry.size.width) }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Activity calendar, \(monthSpan)")
            .accessibilityHint("Tap a day to see its distance")
        }
    }

    // Every month's name while they fit between their columns, else every second, then every quarter's; at
    // accessibility text sizes the names ran together ("MayJun").
    private func labelStep(pitch: CGFloat) -> Int {
        let font = UIFont.preferredFont(forTextStyle: .caption2,
                                        compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize)))
        let months = activity.monthStarts.enumerated().filter { range.contains($0.element) && Self.monthNames.indices.contains($0.offset) }
        func column(_ start: Int) -> CGFloat { CGFloat((offset + start - range.lowerBound) / 7) * pitch }
        for step in [1, 2, 3] {
            let shown = months.filter { $0.offset % step == 0 }
            let fits = zip(shown, shown.dropFirst()).allSatisfy { left, right in
                let width = (Self.monthNames[left.offset] as NSString).size(withAttributes: [.font: font]).width
                return column(right.element) - column(left.element) >= width + 4
            }
            if fits { return step }
        }
        return 6
    }

    private var monthSpan: String {
        let first = activity.monthStarts.lastIndex { $0 <= range.lowerBound } ?? 0
        let last = activity.monthStarts.lastIndex { $0 < range.upperBound } ?? 11
        guard Self.monthNames.indices.contains(first), Self.monthNames.indices.contains(last) else { return "" }
        return Self.monthNames[first] + " to " + Self.monthNames[last]
    }

    private func select(at location: CGPoint, width: CGFloat) {
        let pitch = width / Self.units * (1 + Self.gap)
        guard pitch > 0, location.x >= 0, location.y >= 0 else { return }
        let slot = Int(location.x / pitch) * 7 + min(6, Int(location.y / pitch))
        let index = range.lowerBound + slot - offset
        guard range.contains(index) else { return }
        selection = selection == index ? nil : index
    }

    private func color(_ day: DawarichInsights.ActivityDay, today: Date) -> Color {
        if redactionReasons.contains(.placeholder) { return Color.secondary.opacity(day.level > 0 ? 0.22 : 0.1) }
        if day.date > today { return InsightsPalette.line.opacity(0.45) }
        guard day.level > 0 else { return InsightsPalette.line }
        let base = day.country.map(InsightsPalette.country) ?? InsightsPalette.blue
        return base.opacity(DawarichInsights.ActivityCalendar.alphas[min(4, day.level)])
    }
}

// Dawarich's month cards: the month in its own color, its distance, and its share of the year's longest month.
private struct InsightsMonthGrid: View {
    let months: [DawarichInsights.Month]
    let onNavigate: (HistoryNavigationRequest) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.redactionReasons) private var redactionReasons
    private static let names = Calendar.current.shortMonthSymbols

    var body: some View {
        let maximum = months.reduce(0.0) { $1.meters.isFinite ? max($0, $1.meters) : $0 }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: dynamicTypeSize.isAccessibilitySize ? 2 : 3)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(1...12, id: \.self) { number in
                if let month = InsightsMonthChart.month(at: Double(number), in: months) {
                    Button {
                        if let request = month.navigationRequest { onNavigate(request) }
                    } label: {
                        tile(number, km: month.meters / 1_000, share: maximum > 0 ? month.meters / maximum : 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(month.accessibilityLabel).accessibilityHint("Shows this month in Tracker")
                } else {
                    tile(number, km: nil, share: 0).accessibilityHidden(true)
                }
            }
        }
    }

    private func tile(_ number: Int, km: Double?, share: Double) -> some View {
        let color = redactionReasons.contains(.placeholder) ? Color.secondary.opacity(0.3) : InsightsPalette.month(number)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: InsightsPalette.monthSymbol(number)).font(.caption2.weight(.semibold)).foregroundStyle(color)
                Text(Self.names.indices.contains(number - 1) ? Self.names[number - 1] : String(number))
                    .font(.footnote.weight(.medium)).foregroundStyle(km == nil ? Color.secondary : Color.primary)
            }
            .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(km.map { DawarichInsights.number($0.rounded()) } ?? "—").font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(km == nil ? Color.secondary : Color.primary)
                if km != nil { Text("km").font(.caption2).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7).padding(.top, 3)
            GeometryReader { geometry in
                if km != nil {
                    Capsule().fill(color).frame(width: geometry.size.width * CGFloat(min(1, max(0.03, share))))
                }
            }
            .frame(height: 4).background(InsightsPalette.line, in: Capsule()).padding(.top, 8)
        }
        .padding(.horizontal, 10).padding(.vertical, 9).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(InsightsPalette.canvas.opacity(km == nil ? 0 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(InsightsPalette.line, style: StrokeStyle(lineWidth: 1, dash: km == nil ? [4, 3] : [])))
        .contentShape(Rectangle())
    }
}

// Dawarich's residency ribbon, a lane a country: where in the year you were there.
private struct InsightsCountryLane: View {
    let row: DawarichInsights.CountryRow
    let ribbon: DawarichInsights.CountryRibbon?
    let share: Double?
    @Environment(\.redactionReasons) private var redactionReasons

    private var color: Color {
        if redactionReasons.contains(.placeholder) { return Color.secondary.opacity(0.3) }
        return ribbon.map { InsightsPalette.country($0.rank) } ?? InsightsPalette.teal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if row.flag.isEmpty {
                    Image(systemName: "globe").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text(row.flag).font(.body)
                }
                Text(row.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                if row.isNew {
                    Text("New").font(.caption2.weight(.semibold)).foregroundStyle(InsightsPalette.teal)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(InsightsPalette.teal.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 8)
                if let days = row.days {
                    Text("\(days) d").font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            // Without stays or a day count there is nothing for a lane to show.
            if ribbon != nil || share != nil {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(InsightsPalette.line)
                        if let ribbon {
                            ForEach(Array(ribbon.spans.enumerated()), id: \.offset) { _, span in
                                Capsule().fill(color)
                                    .frame(width: max(4, geometry.size.width * CGFloat(span.upperBound - span.lowerBound)))
                                    .offset(x: geometry.size.width * CGFloat(span.lowerBound))
                            }
                        } else if let share {
                            Capsule().fill(color).frame(width: geometry.size.width * CGFloat(min(1, max(0.03, share))))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 6)
            }
        }
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

private struct InsightsMonthAxis: View {
    private static let letters = Calendar.current.veryShortMonthSymbols
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(Self.letters.enumerated()), id: \.offset) { _, letter in
                Text(letter).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

// Dawarich's top visited locations: a ranked row with the time spent and the visits behind it.
private struct InsightsPlaceTile: View {
    let place: DawarichInsights.TopPlace
    let rank: Int
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        HStack(spacing: 10) {
            Text(String(rank)).font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(redactionReasons.contains(.placeholder) ? Color.secondary.opacity(0.3) : InsightsPalette.blue, in: Circle())
            Text(place.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                Text(DawarichInsights.duration(place.minutes)).font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(.primary)
                Text(place.visits == 1 ? "1 visit" : "\(place.visits) visits").font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(1).fixedSize()
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .insightsTile()
    }
}

private struct InsightsHighlightTile: View {
    let highlight: DawarichInsights.Highlight
    let navigates: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var symbol: String {
        switch highlight.kind {
        case .biggestMonth: return "chart.bar.fill"
        case .newThisYear: return "sparkles"
        case .newHome: return "house.fill"
        case .mostTimeAt: return "mappin.and.ellipse"
        case .longestStreak: return "flame.fill"
        }
    }
    private var tint: Color {
        if redactionReasons.contains(.placeholder) { return Color.secondary.opacity(0.5) }
        switch highlight.kind {
        case .biggestMonth, .mostTimeAt: return InsightsPalette.blue
        case .newThisYear, .longestStreak: return InsightsPalette.teal
        case .newHome: return InsightsPalette.amber
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(tint)
                .frame(width: 28, height: 28).background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(highlight.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(highlight.value).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !highlight.detail.isEmpty {
                    Text(highlight.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if navigates {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .insightsTile()
        .accessibilityElement(children: .ignore).accessibilityLabel(highlight.accessibilityLabel)
    }
}

private struct InsightsDigestCard: View {
    let year: Int
    let line: String
    let detail: String
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "text.book.closed").font(.footnote.weight(.medium))
                    Text("\(String(year)) digest").font(.subheadline)
                }
                .foregroundStyle(.secondary)
                Text(line).font(.headline.weight(.medium)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(InsightsPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine).accessibilityHint("Opens your digest")
    }
}

private struct InsightsYearBars: View {
    let years: [DawarichInsights.YearDistance]
    let selected: Int
    let available: Set<Int>
    let onSelect: (Int) -> Void
    @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 20

    var body: some View {
        let maximum = years.map(\.km).max() ?? 1
        GeometryReader { geometry in
            let width = max(60, (geometry.size.width - CGFloat(max(0, years.count - 1)) * 6) / CGFloat(max(1, years.count)))
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(years) { year in
                        Button { onSelect(year.year) } label: {
                            VStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(year.year == selected ? InsightsPalette.blue : InsightsPalette.blue.opacity(0.35))
                                    .frame(height: max(4, 84 * year.km / max(maximum, 1)))
                                Text(String(year.year)).font(.caption.weight(year.year == selected ? .semibold : .regular)).monospacedDigit()
                                    .foregroundStyle(year.year == selected ? .primary : .secondary)
                                    .lineLimit(1).minimumScaleFactor(0.6).frame(height: labelHeight)
                            }
                            .frame(width: width, alignment: .bottom).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(!available.contains(year.year))
                        .accessibilityLabel("\(String(year.year)), \(DawarichInsights.distanceText(year.km))")
                        .accessibilityAddTraits(year.year == selected ? .isSelected : [])
                        .accessibilityHint(available.contains(year.year) ? "Shows this year" : "")
                    }
                }
                .frame(minHeight: 90 + labelHeight, alignment: .bottom)
            }
        }
        .frame(height: 90 + labelHeight)
    }
}

// MARK: - Shared pieces

// Dawarich sets a section's heading inside its card.
private struct InsightsCardHeader: View {
    let title: String
    var detail: DawarichInsights.Detail? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
            Spacer()
            if let detail {
                NavigationLink(value: detail) {
                    HStack(spacing: 3) {
                        Text("See All")
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline).foregroundStyle(InsightsPalette.blue)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("See all \(title.lowercased())")
                // The link keeps a 44-point target without stretching the heading row.
                .padding(.vertical, -12)
            }
        }
    }
}

private struct InsightsCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(InsightsPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private extension View {
    // Dawarich's inner tiles: the page color inside a card, held by a hairline.
    func insightsTile() -> some View {
        background(InsightsPalette.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(InsightsPalette.line, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

private struct InsightsLoading: ViewModifier {
    let section: DawarichInsightsSection
    func body(content: Content) -> some View {
        content.redacted(reason: .placeholder).disabled(true).allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading \(section.title)").accessibilityRemoveTraits(.isButton)
    }
}

// Dawarich's own theme tokens (its `dawarich` and `dawarich-dark` themes, month colors and country colors)
// for the page's surfaces and data. Type, controls and navigation stay the system's.
private enum InsightsPalette {
    static let blue = adaptive(light: 0x3B82F6, dark: 0x60A5FA)
    static let teal = adaptive(light: 0x0D9488, dark: 0x2DD4BF)
    static let amber = adaptive(light: 0xD97706, dark: 0xFBBF24)
    static let canvas = adaptive(light: 0xFFFFFF, dark: 0x1C1C1C)
    static let card = adaptive(light: 0xF5F5F3, dark: 0x141414)
    // Dawarich's dark base-300 is nearly the card's own color; hairlines and empty cells need to show on it.
    static let line = adaptive(light: 0xE5E5E2, dark: 0x2A2A2A)

    // Several of Dawarich's month and country colors are too deep to read on its dark cards, so dark
    // appearance lifts each toward white.
    private static let monthValues: [UInt32] = [0x397BB5, 0x5A4E9D, 0x3B945E, 0x7BC96F, 0xFFD54F, 0xFFA94D,
                                                0xFF6B6B, 0xFF8C42, 0xC97E4F, 0x8B4513, 0x5A2E2E, 0x265D7D]
    private static let countryValues: [UInt32] = [0x2563EB, 0xC2410C, 0x059669, 0xC026D3, 0xB45309, 0x0E7490, 0xE11D48,
                                                  0x8B5CF6, 0x4D7C0F, 0xDB2777, 0x0D9488, 0xA16207, 0x6366F1, 0xDC2626]
    private static let months: [Color] = monthValues.map { adaptive(light: $0, dark: lifted($0, by: 0.35)) }
    private static let countries: [Color] = countryValues.map { adaptive(light: $0, dark: lifted($0, by: 0.25)) }

    static func month(_ number: Int) -> Color { months[min(11, max(0, number - 1))] }
    static func country(_ rank: Int) -> Color { countries[max(0, rank) % countries.count] }
    static func monthSymbol(_ number: Int) -> String {
        switch number {
        case 3...5: return "camera.macro"
        case 6...8: return "sun.max.fill"
        case 9...11: return "leaf.fill"
        default: return "snowflake"
        }
    }

    private static func lifted(_ value: UInt32, by share: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let level = Double((value >> shift) & 255)
            return UInt32(min(255, level + (255 - level) * share)) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

// MARK: - Months

struct InsightsMonthChart: View {
    let months: [DawarichInsights.Month]
    @Binding var selectedMonth: Int?
    let onNavigate: (HistoryNavigationRequest) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.redactionReasons) private var redactionReasons

    /// A chart coordinate can only resolve to a valid month actually returned by the server.
    static func month(at value: Double, in months: [DawarichInsights.Month]) -> DawarichInsights.Month? {
        guard value.isFinite, value >= 0.5, value < 12.5 else { return nil }
        let number = Int(value.rounded())
        return months.first {
            $0.month == number && $0.meters.isFinite && $0.meters >= 0 && $0.navigationRequest != nil
        }
    }

    private var validMonths: [DawarichInsights.Month] {
        months.filter { (1...12).contains($0.month) && $0.meters.isFinite && $0.meters >= 0 && $0.navigationRequest != nil }
    }

    private var highlightedMonth: DawarichInsights.Month? {
        if let selectedMonth, let month = Self.month(at: Double(selectedMonth), in: validMonths) { return month }
        return validMonths.max { lhs, rhs in
            lhs.meters == rhs.meters ? lhs.month < rhs.month : lhs.meters < rhs.meters
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let month = highlightedMonth {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedMonth == nil ? "Biggest month · " + month.date.formatted(.dateTime.month(.wide))
                                                   : month.date.formatted(.dateTime.month(.wide)))
                            .font(.caption.weight(.semibold)).textCase(.uppercase).kerning(0.4).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(DawarichInsights.number(month.meters / 1_000))
                                .font(.system(.title, design: .rounded, weight: .bold)).monospacedDigit().foregroundStyle(.primary)
                            Text("km").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore).accessibilityLabel(month.accessibilityLabel)
                    Button {
                        if let request = month.navigationRequest { onNavigate(request) }
                    } label: {
                        HStack(spacing: 3) {
                            Text("Show in Tracker")
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }
                        .font(.body).foregroundStyle(InsightsPalette.blue).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain).disabled(month.navigationRequest == nil)
                    .accessibilityLabel("Show \(month.title) in Tracker")
                }
            }
            chart
        }
        .onChange(of: months.first?.year) { _, _ in selectedMonth = nil }
    }

    // Split out of body: as one expression the chart exceeded the type checker's time limit.
    private var chart: some View {
        Chart(validMonths) { month in
            BarMark(x: .value("Month", Double(month.month)), y: .value("Distance (km)", month.meters / 1_000), width: .ratio(0.62))
                .foregroundStyle(barColor(month))
                .cornerRadius(3)
                .accessibilityLabel(month.title)
                .accessibilityValue(DawarichInsights.distanceText(month.meters / 1_000))
        }
        .chartXScale(domain: 0.5...12.5)
        .chartXAxis {
            AxisMarks(values: Array(1...12)) { value in
                AxisValueLabel {
                    if let label = value.as(Int.self).flatMap(Self.narrowMonth) {
                        Text(label).font(.caption2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.secondary.opacity(0.25))
                AxisValueLabel().font(.caption2)
            }
        }
        .frame(height: dynamicTypeSize.isAccessibilitySize ? 220 : 150)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture { location in tap(at: location, proxy: proxy, geometry: geometry) }
            }
        }
        .accessibilityLabel("Monthly distance")
        .accessibilityIdentifier("wherewolf.insights.monthly")
    }

    private func barColor(_ month: DawarichInsights.Month) -> Color {
        if redactionReasons.contains(.placeholder) { return Color.secondary.opacity(0.14) }
        guard let selectedMonth else { return InsightsPalette.blue }
        return month.month == selectedMonth ? InsightsPalette.teal : InsightsPalette.blue.opacity(0.4)
    }

    private static func narrowMonth(_ month: Int) -> String? {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2025, month: month))?
            .formatted(.dateTime.month(.narrow))
    }

    private func tap(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plot = proxy.plotFrame else { return }
        let frame = geometry[plot]
        guard frame.contains(location),
              let value = proxy.value(atX: location.x - frame.minX, as: Double.self),
              let month = Self.month(at: value, in: validMonths) else { return }
        selectedMonth = selectedMonth == month.month ? nil : month.month
    }
}

// MARK: - Photos

private struct InsightsPhotoGrid: View {
    let photos: [DawarichInsights.Photo]
    var placeholders = 0
    let model: DawarichInsightsModel
    let onOpen: (DawarichInsights.Photo) -> Void
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
            ForEach(photos, id: \.identity) { photo in
                InsightPhotoThumbnail(photo: photo, model: model, onOpen: onOpen)
            }
            ForEach(0..<placeholders, id: \.self) { _ in
                InsightPhotoThumbnail(photo: nil, model: model, onOpen: onOpen)
            }
        }
        .accessibilityIdentifier("wherewolf.insights.photos")
    }
}

private struct InsightPhotoThumbnail: View {
    let photo: DawarichInsights.Photo?
    let model: DawarichInsightsModel
    let onOpen: (DawarichInsights.Photo) -> Void
    var cornerRadius: CGFloat = 6
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retryRevision = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            if let photo {
                Button {
                    onOpen(photo)
                } label: {
                    imageSurface.background(InsightsPhotoAnchor(identity: photo.identity)).overlay(alignment: .bottomTrailing) {
                        if photo.isVideo {
                            Image(systemName: "play.fill").font(.caption).foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.4), radius: 2).padding(6)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(photo.accessibilityLabel)
                .accessibilityHint("Opens the photo")
            } else {
                imageSurface.accessibilityHidden(true)
            }
            if failed && image == nil {
                Button { retryRevision += 1 } label: {
                    Image(systemName: "arrow.clockwise").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).padding(6)
                .accessibilityLabel("Retry photo, \(photo?.title ?? "")")
            }
        }
        .task(id: "\(photo?.identity ?? "placeholder")-\(model.thumbnailRevision)-\(retryRevision)") {
            guard let photo, !model.preview else { return }
            failed = false
            let data = await model.thumbnail(photo, force: retryRevision > 0)
            guard !Task.isCancelled else { return }
            guard let data else { failed = true; return }
            let loaded = await Task.detached(priority: .utility) {
                InsightsPhotoLibrary.decode(data, pixels: 480)
            }.value
            guard !Task.isCancelled else { return }
            if let loaded { image = loaded } else { failed = true }
        }
    }

    private var imageSurface: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if model.preview, let photo {
                    InsightsPreviewPhoto(identity: photo.identity)
                } else {
                    ZStack {
                        Color(.tertiarySystemFill)
                        Image(systemName: "photo").font(.title3).foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct InsightsPreviewPhoto: View {
    let identity: String
    private var variation: Int { identity.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 4 }
    private var colors: [Color] {
        switch variation {
        case 0: return [Color(red: 0.30, green: 0.63, blue: 0.80), Color(red: 0.09, green: 0.38, blue: 0.48)]
        case 1: return [Color(red: 0.91, green: 0.68, blue: 0.47), Color(red: 0.61, green: 0.33, blue: 0.38)]
        case 2: return [Color(red: 0.51, green: 0.69, blue: 0.59), Color(red: 0.16, green: 0.39, blue: 0.35)]
        default: return [Color(red: 0.54, green: 0.60, blue: 0.80), Color(red: 0.28, green: 0.32, blue: 0.55)]
        }
    }
    private var symbol: String { ["mountain.2.fill", "building.2.fill", "leaf.fill", "sailboat.fill"][variation] }
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(.white.opacity(0.20)).frame(width: geometry.size.width * 0.55)
                    .offset(x: geometry.size.width * 0.33, y: -geometry.size.height * 0.30)
                Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(.white.opacity(0.82))
                    .frame(width: geometry.size.width * 0.6, height: geometry.size.height * 0.54)
                    .rotationEffect(.degrees(variation == 2 ? -18 : 0)).offset(y: geometry.size.height * 0.08)
            }
            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }
    }
}

// MARK: - Detail pages

private struct InsightsDetailView: View {
    let detail: DawarichInsights.Detail
    let model: DawarichInsightsModel
    let onNavigate: (HistoryNavigationRequest) -> Void
    @State private var selectedMonth: Int?

    var body: some View {
        Group {
            switch detail {
            case .months: months
            case .countries: countries
            case .places: places
            case .photos: photos
            case .digest:
                if let digest = model.snapshot.digest { DawarichDigestView(digest: digest, snapshot: model.snapshot) }
                else { ContentUnavailableView("No digest yet", systemImage: "sparkles", description: Text("Dawarich writes a digest once the year has ended.")) }
            }
        }
        .tint(InsightsPalette.blue)
    }

    private var months: some View {
        List {
            Section {
                InsightsMonthChart(months: model.snapshot.months, selectedMonth: $selectedMonth, onNavigate: onNavigate)
                    .padding(.vertical, 4)
            }
            Section {
                let max = model.snapshot.months.map(\.meters).max() ?? 1
                ForEach(model.snapshot.months) { month in
                    Button {
                        if let request = month.navigationRequest { onNavigate(request) }
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(month.date.formatted(.dateTime.month(.wide))).foregroundStyle(.primary)
                                Capsule().fill(InsightsPalette.blue.opacity(month.month == model.snapshot.biggestMonth?.month ? 1 : 0.4))
                                    .frame(width: 160 * CGFloat(max > 0 ? month.meters / max : 0), height: 4)
                            }
                            Spacer()
                            Text(DawarichInsights.distanceText(month.meters / 1_000)).foregroundStyle(.secondary).monospacedDigit()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain).disabled(month.navigationRequest == nil)
                    .accessibilityLabel(month.accessibilityLabel).accessibilityHint("Shows this month in Tracker")
                }
            } footer: {
                Text("Tap a month to frame it on the Tracker ruler.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Months of \(String(model.year))").navigationBarTitleDisplayMode(.inline)
    }

    private var countries: some View {
        let cities = model.snapshot.cities?.data ?? []
        return List {
            ForEach(model.snapshot.countryRows) { row in
                Section {
                    let list = cities.first { $0.country.lowercased() == row.name.lowercased() }?.cities ?? []
                    if list.isEmpty {
                        countryOnlyRow(row)
                    }
                    ForEach(Array(list.enumerated()), id: \.offset) { _, city in
                        let when = city.timestamp.map { Date(timeIntervalSince1970: $0) }
                        Button {
                            if let when { onNavigate(.moment(when)) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(city.city).foregroundStyle(.primary)
                                        if model.snapshot.newCityNames.contains(city.city.lowercased()) {
                                            Text("New").font(.caption.weight(.semibold)).foregroundStyle(InsightsPalette.teal)
                                        }
                                    }
                                    if let points = city.points {
                                        Text("\(points.formatted()) points" + (when.map { " · from " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""))
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let stayed = city.stayed_for { Text(DawarichInsights.duration(stayed)).foregroundStyle(.secondary) }
                                if when != nil {
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .buttonStyle(.plain).disabled(when == nil)
                        .accessibilityLabel(city.city + (city.stayed_for.map { ", " + DawarichInsights.duration($0) } ?? ""))
                        .accessibilityHint(when == nil ? "" : "Shows your first day there in Tracker")
                    }
                } header: {
                    HStack {
                        Text((row.flag.isEmpty ? "" : row.flag + " ") + row.name)
                        if row.isNew { Text("New").foregroundStyle(InsightsPalette.teal) }
                        Spacer()
                        if let days = row.days { Text(days == 1 ? "1 day" : "\(days) days") }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Countries").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func countryOnlyRow(_ row: DawarichInsights.CountryRow) -> some View {
        if let day = row.firstDay {
            Button { onNavigate(.moment(day)) } label: {
                HStack {
                    Text("First day").foregroundStyle(.primary)
                    Spacer()
                    Text(day.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain).accessibilityHint("Shows that day in Tracker")
        } else {
            Text("No cities recorded").foregroundStyle(.secondary)
        }
    }

    private var places: some View {
        let places = model.snapshot.topPlaces
        let visits = model.snapshot.visits.prefix(12)
        return List {
            Section("Top places by time") {
                ForEach(Array(places.enumerated()), id: \.element.id) { index, place in
                    Button {
                        if let latest = place.latest { onNavigate(.moment(latest)) }
                    } label: {
                        HStack(spacing: 12) {
                            Text(String(index + 1)).font(.system(.subheadline, design: .rounded, weight: .semibold))
                                .foregroundStyle(.tertiary).frame(width: 22, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(place.name).foregroundStyle(.primary)
                                Text("\(place.visits) visits · \(DawarichInsights.duration(place.minutes))")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if place.latest != nil {
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain).disabled(place.latest == nil)
                    .accessibilityLabel(place.accessibilityLabel).accessibilityHint("Shows your latest visit in Tracker")
                }
            }
            if !visits.isEmpty {
                Section {
                    ForEach(Array(visits)) { visit in
                        Button {
                            if let date = visit.date { onNavigate(.moment(date)) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(visit.title).foregroundStyle(.primary)
                                    if let date = visit.date {
                                        Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text(DawarichInsights.duration(visit.duration)).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain).disabled(visit.date == nil)
                        .accessibilityLabel("\(visit.title), \(DawarichInsights.duration(visit.duration))")
                        .accessibilityHint("Shows this visit in Tracker")
                    }
                } header: {
                    Text("Recent visits")
                } footer: {
                    Text("Read-only. Confirm or decline visits in Dawarich.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Places").navigationBarTitleDisplayMode(.inline)
    }

    private var photos: some View {
        let photos = model.snapshot.photos
        let days = model.snapshot.photosByDay
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text("\(photos.count) photos from your photo library. Tap one to open it and show it on the map.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 4)
                ForEach(model.snapshot.photoDays, id: \.self) { day in
                    let group = days[day] ?? []
                    HStack {
                        Text(DawarichInsights.parseDay(day)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? day)
                        Spacer()
                        if let city = group.first?.city, !city.isEmpty { Text(city) }
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 2).padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
                    InsightsPhotoGrid(photos: group, model: model) { photo in
                        // Pages run through the year in the order shown, across the day headers.
                        InsightsPhotoViewerController.open(photo, in: model.snapshot.photoDays.flatMap { days[$0] ?? [] },
                                                           model: model, onNavigate: onNavigate)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Photos of \(String(model.year))").navigationBarTitleDisplayMode(.inline)
    }
}

private struct DawarichDigestView: View {
    let digest: DawarichInsights.Digest
    let snapshot: DawarichInsights.Snapshot
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "chart.bar").font(.footnote.weight(.medium))
                        Text("Distance").font(.subheadline)
                    }
                    .foregroundStyle(.secondary)
                    if let km = snapshot.distanceKm {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(DawarichInsights.number(km)).font(.system(.largeTitle, design: .rounded, weight: .medium)).monospacedDigit()
                            Text("km").font(.title3).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.6).padding(.top, 6)
                    }
                    if let text = digest.distance?.comparisonText, !text.isEmpty {
                        Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            if let countries = digest.toponyms?.countries, !countries.isEmpty {
                Section("Countries and Cities") {
                    ForEach(Array(countries.enumerated()), id: \.offset) { _, country in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(country.country)
                            if let cities = country.cities, !cities.isEmpty {
                                Text(cities.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            valueSection("First Time", digest.firstTimeVisits)
            valueSection("Time Spent", digest.timeSpentByLocation)
            if let comparison = digest.yearOverYear, !comparison.stats.isEmpty {
                Section("Year over Year") { ForEach(comparison.stats) { InsightStatRow(stat: $0) } }
            }
            if let stats = digest.allTimeStats?.stats, !stats.isEmpty {
                Section("All Time") { ForEach(stats) { InsightStatRow(stat: $0) } }
            }
            valueSection("Time of Day", digest.travelPatterns?.timeOfDay, percentages: true)
            valueSection("Seasons", digest.travelPatterns?.seasonality, percentages: true)
            valueSection("Activities", digest.travelPatterns?.activityBreakdown)
            Section { } footer: { Text("Digests are written by Dawarich; WhereWolf only reads them.") }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("\(String(digest.year)) Digest").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func valueSection(_ title: String, _ value: DawarichInsights.Value?, percentages: Bool = false) -> some View {
        if let rows = percentages ? value?.percentageRows : value?.rows, !rows.isEmpty {
            Section(title) { ForEach(Array(rows.enumerated()), id: \.offset) { _, row in InsightStatRow(stat: row) } }
        }
    }
}

private struct InsightStatRow: View {
    let stat: DawarichInsights.Stat
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(stat.title).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
            Text(stat.value).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore).accessibilityLabel(stat.accessibilityLabel)
    }
}

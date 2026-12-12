#if !WHEREWOLF_APP_STORE
import SwiftUI
import CoreLocation
import MapKit

@MainActor
struct HistoryPreviewView: View {
    @State var session: HistoryPreviewSession
    @State private var selection = 0
    @State private var mapTab = 0
    @State private var activation = 0
    @State private var tripSlide = 0
    @State private var drawerGeometry = MapDrawerGeometry()
    @State private var routeTourStarted = false
    @State private var rollUpOverview = false
    @State private var rollUpCameraAction = 0
    @Environment(\.scenePhase) private var scenePhase

    private var routesTour: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard session.configuration.source == .dawarich,
              let index = arguments.firstIndex(of: "-WhereWolfMotionTour"),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "routes"
    }

    private var scrubTour: Bool { UserDefaults.standard.string(forKey: "WhereWolfMotionTour") == "scrub" }
    private var shelfTour: Bool { UserDefaults.standard.string(forKey: "WhereWolfMotionTour") == "shelf" }
    private var rollUpTour: Bool { session.configuration.opening == .rollup }
    // An invented live location beside the fixture's home, where the roll lands.
    private static let previewLive = ReplayCoordinate(HistoryPreviewFixture.coordinate(east: 40, north: 25))

    var body: some View {
        WhereWolfShell(drawerGeometry: drawerGeometry, selection: selection, activation: activation,
            // The hosted preview captures its scene environment, so refresh it when activation changes too.
            controlsID: session.ready ? mapTab + (scenePhase == .active ? 0 : 10) : -1,
            contentInteracting: session.history.isRulerInteracting, slideActivation: tripSlide,
            map: AnyView(previewMap.overlay { photoCard }),
            controls: AnyView(controls.environment(\.scenePhase, scenePhase)), onSelect: select,
            settings: AnyView(NavigationStack {
                ContentUnavailableView("History Preview", systemImage: "calendar",
                    description: Text("Invented history for renders. Relaunch without the preview argument to use your settings."))
                    .navigationTitle("Settings")
            }))
            .ignoresSafeArea(.container)
            .environment(\.calendar, session.fixture.calendar)
            .tint(.blue)
            .task {
                await session.prepare()
                await runRouteTour()
                await runScrubTour()
                await runShelfTour()
                await runRollUpTour()
                await showShelfFrame()
                await fitCrumb()
            }
            .onChange(of: session.ready) { _, _ in updateConsumer() }
            .onChange(of: session.history.rollUpLiveRequest) { _, _ in previewReturnToLive() }
            .onChange(of: scenePhase) { _, _ in updateConsumer() }
            .onDisappear { session.history.setConsumerActive(false) }
    }

    @ViewBuilder private var previewMap: some View {
        if routesTour || scrubTour || shelfTour || rollUpTour {
            let history = session.history
            let follows = scrubTour || shelfTour || rollUpTour
            NativeMapSurface(position: rollUpTour && !history.isBrowsing
                ? .camera(MapCamera(centerCoordinate: Self.previewLive.coordinate, distance: 2_000))
                : .camera(MapCamera(centerCoordinate: HistoryPreviewFixture.coordinate(east: 0, north: 0), distance: 70_000)),
                mapType: .mutedStandard, coordinates: [], replayRoute: history.routeGeometry,
                replayPosition: history.mapPose?.position ?? 0, replayAccuracy: history.mapAccuracy,
                replayDayTracks: history.replayDayTracks, replayServerDays: history.serverRouteDays,
                replayNeedleTime: history.rulerTime, replayHistoryInterval: history.mapHistoryInterval,
                replayFlights: history.flights,
                replayPublicationRevision: history.serverPublicationRevision,
                replayCameraIntent: history.cameraIntentRevision, replaySecondsPerBar: history.rulerSecondsPerBar,
                replayFrame: history.replayFrame, replayActive: !rollUpTour || history.isBrowsing, replayPlaying: history.isPlaying,
                replayFollowing: follows,
                replayFollowDistance: follows ? 2_000 : nil, replayOverview: rollUpTour && rollUpOverview,
                replayHighlight: history.highlightedRange, replayFitRange: history.highlightedFitRange,
                rulerZoom: shelfTour ? history.rulerZoom : nil, replayPoseChannel: history.poseChannel,
                replayCameraAction: rollUpCameraAction,
                replayNavigationAction: history.rulerNavigationRevision, selected: history.mapPose?.coordinate.coordinate,
                selectedTitle: "Invented recorded point", scenePhase: scenePhase, pageActive: selection < 2,
                onCameraChange: { _, _ in }, onInteraction: { history.stopRollUp() }, previewOffline: true,
                replayRollUp: rollUpTour ? history.rollUp : nil, onRollUp: history.receiveRollUp)
                .overlay(alignment: .topTrailing) {
                    if scrubTour {
                        TrackerSpeedometer(replaySpeed: history.payload?.speed, isReplaying: true)
                            .padding(.top, 70).padding(.trailing, 16)
                    }
                }
        } else {
            HistoryPreviewMap(fixture: session.fixture, history: session.history)
        }
    }

    private var photoCard: some View {
        GeometryReader { geometry in
            if mapTab == 0, let pin = session.history.pinnedPhoto {
                MapPhotoCard(pin: pin, onOpen: { card in
                    InsightsPhotoViewerController.present(pin, from: card, source: { [weak card] identity in
                        identity == pin.photo.identity ? card : nil
                    }) { pin in
                        if let request = HistoryNavigationRequest.photo(pin) { session.history.navigate(to: request) }
                    }
                }, onClose: session.history.unpinPhoto)
                    .frame(width: MapChrome.photoCardSide, height: MapChrome.photoCardSide)
                    .padding(.leading, MapChrome.edge)
                    .padding(.top, MapChrome.photoCardTop(safeTop: geometry.safeAreaInsets.top))
            }
        }
    }

    private var liveButton: (() -> Void)? {
        guard rollUpTour else { return nil }
        return { previewRollUp() }
    }

    // As the Tracker's Live chip does, with the invented live location.
    private func previewRollUp() {
        guard rollUpTour, session.history.rollUp == nil, let map = drawerGeometry.readMap?(),
              session.history.beginRollUp(live: Self.previewLive, fits: { NativeMapSurface.rollUpFits($0, on: map) }) else {
            previewReturnToLive()
            return
        }
        rollUpOverview = true
        rollUpCameraAction &+= 1
    }

    private func previewReturnToLive() {
        rollUpOverview = false
        session.history.returnToLive()
    }

    // Reports each phase of the roll up to Live with its time since the tap, and where it ended.
    private func runRollUpTour() async {
        guard rollUpTour, !routeTourStarted else { return }
        routeTourStarted = true
        let recorder = MotionTourRecorder("rollup")
        let history = session.history
        await recorder.step("rollup warmup", 3) {}
        let plan = history.rollUpPlan()
        recorder.report("rollup plan eligible=\(plan != nil) distance=\(Int(plan?.distance ?? 0)) "
            + "duration=\(String(format: "%.2f", plan?.duration ?? 0)) fixes=\(plan.map { $0.range.count } ?? 0)")
        var watch: Task<[String], Never>?
        await recorder.step("roll up", 5) {
            let started = CACurrentMediaTime()
            previewRollUp()
            watch = Task { @MainActor in
                var events: [String] = []
                var last = "start"
                while CACurrentMediaTime() - started < 5, !Task.isCancelled {
                    let phase = history.rollUp.map { "\($0.phase)" } ?? (history.isBrowsing ? "browsing" : "live")
                    if phase != last {
                        events.append("\(phase)@\(String(format: "%.2f", CACurrentMediaTime() - started))")
                        last = phase
                    }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                return events
            }
        }
        let events = await watch?.value ?? []
        recorder.report("rollup phases " + events.joined(separator: " "))
        recorder.report("rollup ended browsing=\(history.isBrowsing) selected=\(history.selectedIndex.map(String.init) ?? "none")")
        recorder.report("done")
    }

    private func runScrubTour() async {
        guard scrubTour, !routeTourStarted else { return }
        routeTourStarted = true
        let history = session.history
        let recorder = MotionTourRecorder("scrub")
        guard history.points.count > 20 else { recorder.report("failed no fixture points"); return }
        history.select(history.points.count / 2)
        await recorder.step("scrub warmup", 3) {}
        var scrubTask: Task<Void, Never>?
        await recorder.step("ruler scrub", 6) {
            scrubTask = Task { @MainActor in
                history.beginRulerInteraction()
                let count = Double(history.points.count)
                for tick in 0..<150 {
                    if Task.isCancelled { break }
                    history.scrub(rulerPosition: count / 2 + sin(Double(tick) / 25) * min(40, count / 4), liveEdge: session.fixture.now)
                    try? await Task.sleep(for: .milliseconds(tick.isMultiple(of: 3) ? 50 : 20))
                }
                history.endRulerInteraction(cancelled: false)
            }
        }
        await scrubTask?.value
        recorder.report("done")
    }

    // `-WhereWolfHistoryPreviewShelf day|week|month|year|all` holds the shelf at that frame for renders.
    private func showShelfFrame() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-WhereWolfHistoryPreviewShelf"), arguments.indices.contains(index + 1),
              let frame = HistoryRulerFrame.allCases.first(where: { $0.rawValue.lowercased() == arguments[index + 1] }) else { return }
        let history = session.history, calendar = session.fixture.calendar
        let day = calendar.date(byAdding: .day, value: session.configuration.source == .dawarich ? -8 : -2, to: session.fixture.now)!
        history.scrub(to: calendar.date(bySettingHour: 19, minute: 30, second: 0, of: day)!)
        history.setRulerStep(1)
        history.setRulerShelf(true)
        func findRuler(_ view: UIView) -> HistoryRulerContainer? {
            if let ruler = view as? HistoryRulerContainer, ruler.acceptsScrolls { return ruler }
            return view.subviews.lazy.compactMap { findRuler($0) }.first
        }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(100))
            if let window = drawerGeometry.readMap?()?.window ?? UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, let ruler = findRuler(window), ruler.shelfVisible {
                ruler.holdShelfFrame(frame)
                return
            }
        }
    }

    // `-WhereWolfHistoryPreviewFit day|week|month|year|all` taps that crumb, to render a fitted ruler with its shelf.
    private func fitCrumb() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-WhereWolfHistoryPreviewFit"), arguments.indices.contains(index + 1),
              let frame = HistoryRulerFrame.allCases.first(where: { $0.rawValue.lowercased() == arguments[index + 1] }) else { return }
        let history = session.history, calendar = session.fixture.calendar
        // The flight preview's trip is three days back, its first flight landing in the afternoon.
        let back = session.configuration.source == .dawarich && !session.configuration.flight ? -8 : -3
        let day = calendar.date(byAdding: .day, value: back, to: session.fixture.now)!
        history.scrub(to: calendar.date(bySettingHour: 14, minute: 30, second: 0, of: day)!)
        history.setRulerStep(1)
        func findRuler(_ view: UIView) -> HistoryRulerContainer? {
            if let ruler = view as? HistoryRulerContainer, ruler.acceptsScrolls { return ruler }
            return view.subviews.lazy.compactMap { findRuler($0) }.first
        }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(100))
            if let window = drawerGeometry.readMap?()?.window ?? UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, let ruler = findRuler(window), ruler.crumbTitles.count > 1 {
                _ = ruler.fitFrame(frame)
                return
            }
        }
    }

    private func runShelfTour() async {
        guard shelfTour, !routeTourStarted else { return }
        routeTourStarted = true
        let recorder = MotionTourRecorder("shelf")
        let history = session.history
        let calendar = session.fixture.calendar
        let day = calendar.date(byAdding: .day, value: -2, to: session.fixture.now)!
        history.scrub(to: calendar.date(bySettingHour: 19, minute: 30, second: 0, of: day)!)
        history.setRulerStep(1)
        history.setRulerShelf(true)
        await recorder.step("shelf warmup", 3) {}
        func findRuler(_ view: UIView) -> HistoryRulerContainer? {
            if let ruler = view as? HistoryRulerContainer, ruler.acceptsScrolls { return ruler }
            return view.subviews.lazy.compactMap { findRuler($0) }.first
        }
        guard let window = drawerGeometry.readMap?()?.window, let ruler = findRuler(window), ruler.shelfVisible else {
            recorder.report("failed missing shelf"); return
        }
        let steps: [(StaticString, Int)] = [("shelf forward", 1), ("shelf backward", -1),
                                          ("shelf forward again", 1), ("shelf backward again", -1)]
        for (name, direction) in steps {
            var destination: Double?
            let source = ruler.anchoredPosition
            await recorder.step(name, 1.5) {
                ruler.stepShelf(direction)
                destination = ruler.liveScroll?.to
            }
            guard let destination, abs(destination - source) > 0.01,
                  ruler.liveScroll == nil, abs(ruler.anchoredPosition - destination) < 0.001 else {
                recorder.report("failed shelf flight from=\(source) to=\(String(describing: destination)) at=\(ruler.anchoredPosition)")
                return
            }
            recorder.report("\(name) landed from=\(source) to=\(destination)")
        }
        func findShelf(_ view: UIView) -> HistoryShelfView? {
            if let shelf = view as? HistoryShelfView { return shelf }
            return view.subviews.lazy.compactMap { findShelf($0) }.first
        }
        if let shelf = findShelf(ruler) {
            let interval = shelf.interval
            var scrubTask: Task<Void, Never>?
            await recorder.step("shelf scrub", 4) {
                scrubTask = Task { @MainActor in
                    shelf.onScrubBegin?(interval.start.addingTimeInterval(interval.duration * 0.5))
                    for tick in 0..<180 {
                        if Task.isCancelled { break }
                        let fraction = 0.5 + 0.4 * sin(Double(tick) / 22)
                        shelf.onScrub?(interval.start.addingTimeInterval(interval.duration * fraction))
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    shelf.onScrubEnd?(false)
                }
            }
            await scrubTask?.value
        }
        // A crumb changes the scale around the needle; the needle's time and the crumbs' names must not move.
        func state() -> String {
            let needle = history.isBrowsing ? history.rulerTime.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "none" : "Live"
            return "needle=\(needle) crumbs=\(ruler.crumbTitles.joined(separator: ">")) pill=\(ruler.selectedCrumbTitle ?? "none") "
                + "shelf=\(ruler.shelfVisible ? ruler.shelfFrameShown.rawValue : "hidden")"
        }
        recorder.report("crumbs before \(state())")
        for frame in [HistoryRulerFrame.day, .week, .day] {
            var fitted = false
            await recorder.step("crumb fit", 1.6) { fitted = ruler.fitFrame(frame) }
            recorder.report("crumb fit \(frame.rawValue) fitted=\(fitted) \(state())")
        }
        await recorder.step("to live", 1.6) { history.returnToLive() }
        recorder.report("at live \(state())")
        for frame in [HistoryRulerFrame.week, .day] {
            var fitted = false
            await recorder.step("crumb at live", 1.6) { fitted = ruler.fitFrame(frame) }
            recorder.report("crumb at live \(frame.rawValue) fitted=\(fitted) \(state())")
        }
        await recorder.step("shelf fold", 1.5) { history.setRulerStep(history.rulerDetents.steps[0]) }
        recorder.report("shelf fold shown=\(ruler.shelfVisible)")
        await recorder.step("shelf unfold", 1.5) { history.setRulerStep(1) }
        recorder.report("shelf unfold shown=\(ruler.shelfVisible)")
        recorder.report("done")
    }

    private func runRouteTour() async {
        guard routesTour, !routeTourStarted else { return }
        routeTourStarted = true
        let recorder = MotionTourRecorder("routes")
        defer { recorder.report("done") }
        let tracks = session.fixture.server.tracks
        recorder.report("fixture years=\(HistoryPreviewFixture.serverYears) track_days=\(tracks.count) "
            + "track_segments=\(tracks.values.reduce(0) { $0 + $1.count }) "
            + "track_vertices=\(tracks.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }) "
            + "loaded_point_days=\(session.fixture.server.points.count)")
        for _ in 0..<80 where drawerGeometry.readMap?() == nil && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let map = drawerGeometry.readMap?(), !Task.isCancelled else {
            recorder.report("failed native map unavailable")
            return
        }
        try? await Task.sleep(for: .seconds(2))
        let frames: [(HistoryPreviewConfiguration.Opening, [StaticString])] = [
            (.month, ["routes month fit", "routes month pan", "routes month zoom in", "routes month rotate",
                      "routes month zoom out", "routes month pan back", "routes month north"]),
            (.year, ["routes year fit", "routes year pan", "routes year zoom in", "routes year rotate",
                     "routes year zoom out", "routes year pan back", "routes year north"])
        ]
        for (opening, names) in frames {
            let previous = session.history.replayFrame
            session.show(opening)
            for _ in 0..<80 where (session.history.replayFrame == nil || session.history.replayFrame === previous)
                && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let frame = session.history.replayFrame, frame !== previous, !Task.isCancelled else {
                recorder.report("failed \(opening.rawValue) frame unavailable")
                return
            }
            guard session.history.rulerSecondsPerBar >= ReplayRouteDetail.day else {
                recorder.report("failed \(opening.rawValue) frame did not enter day-track detail")
                return
            }
            let rect = frame.coordinates.reduce(MKMapRect.null) { rect, coordinate in
                rect.union(MKMapRect(origin: MKMapPoint(coordinate), size: MKMapSize(width: 1, height: 1)))
            }
            let clear = NativeMapSurface.replayClearRect(on: map)
            await recorder.step(names[0], 2) {
                map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: clear.minY + 30, left: 30,
                    bottom: map.bounds.height - clear.maxY + 30, right: 30), animated: !UIAccessibility.isReduceMotionEnabled)
            }
            guard await waitForRoute(on: map, recorder: recorder) else { return }
            reportRouteCounts(names[0], on: map, recorder: recorder)
            let home = map.camera.copy() as! MKMapCamera
            for index in 1..<names.count {
                guard !Task.isCancelled else { recorder.report("failed cancelled"); return }
                await recorder.step(names[index], 1.6) {
                    let camera = map.camera.copy() as! MKMapCamera
                    switch index {
                    case 1:
                        camera.centerCoordinate = map.convert(CGPoint(x: map.bounds.width * 0.72,
                            y: map.bounds.height * 0.44), toCoordinateFrom: map)
                    case 2: camera.centerCoordinateDistance *= 0.45
                    case 3: camera.heading = 70
                    case 4: camera.centerCoordinateDistance = home.centerCoordinateDistance
                    case 5: camera.centerCoordinate = home.centerCoordinate
                    default: camera.heading = 0
                    }
                    map.setCamera(camera, animated: !UIAccessibility.isReduceMotionEnabled)
                }
                guard await waitForRoute(on: map, recorder: recorder) else { return }
                reportRouteCounts(names[index], on: map, recorder: recorder)
            }
        }
    }

    private func waitForRoute(on map: MKMapView, recorder: MotionTourRecorder) async -> Bool {
        for _ in 0..<150 where !NativeMapSurface.routeTourReady(on: map) && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled, NativeMapSurface.routeTourReady(on: map) else {
            recorder.report("failed route detail did not settle")
            return false
        }
        return true
    }

    private func reportRouteCounts(_ name: StaticString, on map: MKMapView, recorder: MotionTourRecorder) {
        var values = NativeMapSurface.routeTourValues(on: map)
        values["seconds_per_bar"] = session.history.rulerSecondsPerBar
        recorder.report("\(name) counts " + values.keys.sorted().map {
            "\($0)=\(String(format: "%.0f", values[$0]!))"
        }.joined(separator: " "))
    }

    @ViewBuilder private var controls: some View {
        if !session.ready {
            ProgressView().frame(height: 174)
        } else if mapTab == 0, ProcessInfo.processInfo.arguments.contains("-WhereWolfHistoryPreviewTracker") {
            // The Tracker page itself, so leaving Live swaps its tracking buttons for playback as on a phone.
            TrackerView(history: session.history, onLive: session.history.returnToLive)
        } else if mapTab == 0 {
            VStack(spacing: 8) {
                HistoryRuler(history: session.history, onLive: previewReturnToLive, metric: true,
                             opensGoTo: session.configuration.opening == .goto,
                             trips: session.tripLog.previewTrips.map { $0.start...$0.end },
                             onLiveButton: liveButton)
                HistoryPlaybackView(history: session.history,
                    showingDetails: ProcessInfo.processInfo.arguments.contains("-WhereWolfHistoryPreviewDetails"))
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent Trips").font(.headline)
                ForEach(session.tripLog.previewTrips) { trip in
                    Button {
                        session.history.showTrip(trip.start...trip.end)
                        tripSlide += 1
                        select(0)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "car.fill").foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Drive · \(ReplayStatus.distanceText(trip.distance, metric: true))")
                                    .font(.subheadline.weight(.semibold))
                                Text(trip.start.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
            .drawerCard()
        }
    }

    private func select(_ tab: Int) {
        selection = tab
        activation += 1
        if tab < 2 { mapTab = tab }
        updateConsumer()
    }

    private func updateConsumer() {
        guard session.ready else { return }
        session.history.setConsumerActive(scenePhase == .active && selection == 0)
    }
}

// Installed before the first native-map update; MapKit never needs a base-map tile URL.
final class HistoryPreviewTileOverlay: MKTileOverlay {
    private let tile: Data

    init(size: CGSize = CGSize(width: 256, height: 256)) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        tile = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor(white: 0.93, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            UIColor(white: 0.87, alpha: 1).setStroke()
            context.cgContext.setLineWidth(1)
            for offset in stride(from: 0, through: 256, by: 64) {
                context.cgContext.move(to: CGPoint(x: CGFloat(offset), y: 0))
                context.cgContext.addLine(to: CGPoint(x: CGFloat(offset), y: 256))
                context.cgContext.move(to: CGPoint(x: 0, y: CGFloat(offset)))
                context.cgContext.addLine(to: CGPoint(x: 256, y: CGFloat(offset)))
            }
            context.cgContext.strokePath()
        }
        super.init(urlTemplate: nil)
        tileSize = size
        canReplaceMapContent = true
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        result(tile, nil)
    }
}

// A local street drawing avoids MapKit tile, attribution and location requests in this launch mode.
private struct HistoryPreviewMap: View {
    let fixture: HistoryPreviewFixture
    let history: HistoryPlaybackModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let day = fixture.calendar.startOfDay(for: history.rulerTime ?? fixture.phone.last?.timestamp ?? fixture.now)
        let next = fixture.calendar.date(byAdding: .day, value: 1, to: day)!
        let points = history.points.filter { $0.timestamp >= day && $0.timestamp < next }
        let dark = colorScheme == .dark
        Canvas { context, size in
            let origin = HistoryPreviewFixture.coordinate(east: 0, north: 0)
            func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
                let east = (coordinate.longitude - origin.longitude) * 111_111 * cos(40 * .pi / 180)
                let north = (coordinate.latitude - origin.latitude) * 111_111
                return CGPoint(x: size.width * (0.12 + east / 6_400),
                               y: size.height * (0.58 - north / 9_000))
            }
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(dark ? Color(white: 0.12) : Color(white: 0.92)))
            for column in -1...8 {
                for row in -2...10 {
                    let a = project(HistoryPreviewFixture.coordinate(east: Double(column) * 800 + 80, north: Double(row) * 800 + 80))
                    let b = project(HistoryPreviewFixture.coordinate(east: Double(column + 1) * 800 - 80, north: Double(row + 1) * 800 - 80))
                    let rect = CGRect(x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y)
                    let park = (column == 1 && row == 3) || (column == 4 && row == 1)
                    context.fill(Path(roundedRect: rect, cornerRadius: 5),
                        with: .color(park ? Color.green.opacity(dark ? 0.16 : 0.12)
                                         : Color.primary.opacity(dark ? 0.035 : 0.045)))
                }
            }
            var path = Path()
            for (index, point) in points.enumerated() {
                let coordinate = project(point.coordinate)
                if index == 0 || point.timestamp.timeIntervalSince(points[index - 1].timestamp) >= 1_800 {
                    path.move(to: coordinate)
                } else { path.addLine(to: coordinate) }
            }
            context.stroke(path, with: .color(.blue.opacity(0.8)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            for place in fixture.places {
                let point = project(place.coordinate)
                context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)),
                             with: .color(place.tint))
                context.draw(Text(place.name).font(.caption2.weight(.medium)).foregroundColor(.secondary),
                             at: CGPoint(x: point.x, y: point.y + 14))
            }
            if let selected = history.mapPose?.coordinate {
                let point = project(CLLocationCoordinate2D(latitude: selected.latitude, longitude: selected.longitude))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)), with: .color(.white))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)), with: .color(.blue))
            }
        }
        .accessibilityLabel("Invented city map")
        .ignoresSafeArea()
    }
}
#endif

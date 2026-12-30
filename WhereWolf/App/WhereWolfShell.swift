import SwiftUI
import UIKit
import MapKit

@Observable
final class MapDrawerGeometry {
    var userLocation: CLLocation?
    @ObservationIgnored var read: (() -> (top: CGFloat, collapsedTop: CGFloat)?)?
    @ObservationIgnored var readMap: (() -> MKMapView?)?
    @ObservationIgnored var settle: ((_ expanded: Bool) -> Void)?
}

struct WhereWolfShell: UIViewControllerRepresentable {
    let drawerGeometry: MapDrawerGeometry
    var setupPresented = false
    var selection: Int
    var activation: Int
    var controlsID: Int
    var contentInteracting: Bool
    // Changes when a trip opens from the Trip tab, so that switch slides instead of fading.
    var slideActivation = 0
    let map: AnyView
    let controls: AnyView
    let onSelect: (Int) -> Void
    let settings: AnyView
    var insights: AnyView? = nil

    func makeUIViewController(context: Context) -> WhereWolfShellController {
        let controller = WhereWolfShellController(
            map: map, controls: controls, settings: settings,
            selection: selection, controlsID: controlsID, onSelect: onSelect, insights: insights
        )
        controller.setSetupPresented(setupPresented)
        drawerGeometry.readMap = { [weak controller] in controller?.currentMap() }
        controller.onUserLocation = { [weak geometry = drawerGeometry] in geometry?.userLocation = $0 }
        drawerGeometry.read = { [weak controller] in
            controller?.currentDrawerGeometry()
        }
        drawerGeometry.settle = { [weak controller] in controller?.settleDrawer(expanded: $0) }
        return controller
    }

    func updateUIViewController(_ controller: WhereWolfShellController, context: Context) {
        controller.setSetupPresented(setupPresented)
        drawerGeometry.readMap = { [weak controller] in controller?.currentMap() }
        controller.onUserLocation = { [weak geometry = drawerGeometry] in geometry?.userLocation = $0 }
        drawerGeometry.read = { [weak controller] in controller?.currentDrawerGeometry() }
        drawerGeometry.settle = { [weak controller] in controller?.settleDrawer(expanded: $0) }
        controller.onSelect = onSelect
        controller.update(map: map, controls: controls, settings: settings,
                          selection: selection, activation: activation,
                          controlsID: controlsID, contentInteracting: contentInteracting,
                          slideActivation: slideActivation, insights: insights)
    }
}

// The map keeps one container across its placeholders. The drawer stays above all tab pages
// while its glass changes into the native bar, whose layout owns both full pages’ safe areas.
final class WhereWolfShellController: UITabBarController, UITabBarControllerDelegate {
    var onSelect: (Int) -> Void
    var onUserLocation: ((CLLocation?) -> Void)? {
        get { mapHost.onUserLocation }
        set { mapHost.onUserLocation = newValue }
    }

    private let mapPage = UIViewController()
    private let mapHost: FullScreenMapHost
    private let settingsHost: UIHostingController<AnyView>
    private let insightsHost: UIHostingController<AnyView>
    private let mapPages = [UIViewController(), UIViewController()]
    private(set) var showsInsights: Bool
    private let panel: MapControlPanelController
    private var setupPresented = false
    private var currentSelection = -1
    private var renderedSelection: Int
    private var appliedSlideActivation = 0
    private var currentActivation = 0
    private var pendingNativeSelection: (index: Int, activation: Int)?
    private var selectingNative = false
    private var currentControlsID: Int
    private var collapsedTop: CGFloat?
    private var expandsAfterHandoff = false
    private(set) var systemPlatterGeometry: DrawerBarGeometry?
    private var systemTabsInset = SystemTabBarGeometry.defaultStripInset
    private var updatingBar = false
    private var suppressSystemBar = true
    private var barLayoutSize = CGSize.zero
    private var preparedPages = Set<Int>()
#if targetEnvironment(simulator)
    private let tabAudit = ShellTabAuditView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
#endif

    private(set) var drawerTabs: DrawerTabStrip

    init(map: AnyView, controls: AnyView, settings: AnyView,
         selection: Int, controlsID: Int, onSelect: @escaping (Int) -> Void, insights: AnyView? = nil) {
        self.onSelect = onSelect
        mapHost = FullScreenMapHost(rootView: map)
        settingsHost = UIHostingController(rootView: settings)
        insightsHost = UIHostingController(rootView: insights ?? AnyView(EmptyView()))
        showsInsights = insights != nil
        let tabs = DrawerTabStrip(selection: selection, showsInsights: insights != nil, onSelect: onSelect)
        drawerTabs = tabs
        panel = MapControlPanelController(controls: controls, tabs: AnyView(tabs.tint(.blue)))
        currentControlsID = controlsID
        renderedSelection = selection
        super.init(nibName: nil, bundle: nil)
        panel.onCollapsedTopChange = { [weak self] top in
            self?.collapsedTop = top
            self?.updateMapClosedTop()
        }
        panel.onPresentedTopChange = { [weak self] top in
            self?.updateMapClearance(top)
        }
        panel.onBarTransitionCompletion = { [weak self] toSystem in self?.finishBarTransition(toSystem: toSystem) }
        panel.onBarTransitionFrame = { [weak self] in self?.applySystemBarSuppression() }
#if targetEnvironment(simulator)
        panel.barAuditMetadata = { [weak self] in
            guard let self else { return [:] }
            return ["systemBarVisible": self.systemBarIsVisible ? 1 : 0,
                    "systemBarAlpha": self.tabBar.alpha,
                    "settingsSafeBottom": self.settingsHost.view.safeAreaInsets.bottom]
        }
#endif
        configurePages()
        delegate = self
        apply(selection: selection)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        tabBar.accessibilityIdentifier = "wherewolf.system.tabs"
        // On wide screens iOS puts tab titles beside their symbols. The drawer's tabs, which turn into these, keep them below.
        tabBar.traitOverrides.horizontalSizeClass = .compact
        tabBar.traitOverrides.verticalSizeClass = .regular
        install(mapHost, in: mapPage)
        install(panel, in: self)
#if targetEnvironment(simulator)
        tabAudit.isAccessibilityElement = true
        tabAudit.accessibilityLabel = "Tab presentation"
        tabAudit.isUserInteractionEnabled = false
        tabAudit.value = { [weak self] in self?.tabAuditValue() ?? "" }
        view.addSubview(tabAudit)
#endif
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Build full pages after launch settles, so their first native switch is already laid out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.prepareNativePages() }
    }

    private var drawerTabItems: [DrawerTab] { DrawerTabStrip.items(showsInsights: showsInsights) }

    private func configurePages() {
        let pages: [UIViewController] = drawerTabItems.map { tab in
            let page: UIViewController = tab.id < 2 ? mapPages[tab.id] : tab.id == 2 ? settingsHost : insightsHost
            page.tabBarItem = UITabBarItem(title: tab.title, image: UIImage(systemName: tab.symbol), tag: tab.id)
            return page
        }
        setViewControllers(pages, animated: false)
    }

    private func prepareNativePages() {
        guard view.window != nil else { return }
        for (id, host) in [(2, settingsHost), (3, insightsHost)] where id == 2 || showsInsights {
            guard !preparedPages.contains(id) else { continue }
            if currentSelection == id { preparedPages.insert(id); continue }
            guard host.view.superview == nil else { continue }
            preparedPages.insert(id)
            // SwiftUI builds hosted views only in a window. Remove each before the frame is drawn.
            UIView.performWithoutAnimation {
                host.view.frame = view.bounds
                view.insertSubview(host.view, at: 0)
                host.view.layoutIfNeeded()
                host.view.removeFromSuperview()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applySystemBarSuppression()
        view.bringSubviewToFront(panel.view)
#if targetEnvironment(simulator)
        view.bringSubviewToFront(tabAudit)
#endif
        if setupPresented { panel.view.isHidden = true }
        updateMapClearance(panel.currentGeometry().top)
        updatePageInsets()
        guard !updatingBar, view.bounds.size != barLayoutSize else { return }
        barLayoutSize = view.bounds.size
        if currentSelection >= 2 {
            measureSystemBar()
        }
        if panel.isBarTransitioning, let geometry = systemPlatterGeometry {
            panel.transitionBar(toSystem: currentSelection >= 2, systemGeometry: geometry,
                                systemTabsInset: systemTabsInset, animated: true)
        }
    }

    func setSetupPresented(_ presented: Bool) {
        guard setupPresented != presented else { return }
        setupPresented = presented
        mapHost.view.isUserInteractionEnabled = !presented
        panel.view.isHidden = presented || (currentSelection >= 2 && !panel.isBarTransitioning)
        applySystemBarSuppression()
    }

    func update(map: AnyView, controls: AnyView, settings: AnyView,
                selection: Int, activation: Int, controlsID: Int, contentInteracting: Bool,
                slideActivation: Int = 0, insights: AnyView? = nil) {
        // Native selection moves UIKit before SwiftUI publishes the matching selection.
        guard activation >= currentActivation else { return }
        let availabilityChanged = showsInsights != (insights != nil)
        let selection = ShellTabPolicy.validSelection(selection, insights: insights != nil)
        if availabilityChanged {
            if panel.isBarTransitioning, let geometry = systemPlatterGeometry {
                panel.transitionBar(toSystem: currentSelection >= 2, systemGeometry: geometry,
                                    systemTabsInset: systemTabsInset, animated: false)
            }
            showsInsights = insights != nil
            pendingNativeSelection = nil
            UIView.performWithoutAnimation { configurePages() }
            systemPlatterGeometry = nil
            barLayoutSize = .zero
        }
        if selectingNative, selection != currentSelection { return }
        if let pending = pendingNativeSelection {
            guard activation >= pending.activation,
                  selection == pending.index || (!selectingNative && activation > pending.activation) else { return }
            pendingNativeSelection = nil
        }
        let previousRenderedSelection = renderedSelection
        let slides = slideActivation != appliedSlideActivation
        appliedSlideActivation = slideActivation
        mapHost.rootView = map
        insightsHost.rootView = insights ?? AnyView(EmptyView())
        let controlsChanged = selection != renderedSelection || controlsID != currentControlsID
        if availabilityChanged || controlsChanged {
            renderedSelection = selection
            currentControlsID = controlsID
            settingsHost.rootView = settings
            // Settings hands its bar to the drawer with its own fade.
            let crossfade = selection < 2 && selection != previousRenderedSelection
                && (0..<2).contains(previousRenderedSelection)
            let side: CGFloat? = crossfade && slides ? (selection < previousRenderedSelection ? -1 : 1) : nil
            drawerTabs = DrawerTabStrip(selection: selection, animatesSelection: side != nil,
                                        showsInsights: showsInsights, animatesHighlight: !availabilityChanged, onSelect: onSelect)
            if selection < 2, controlsChanged {
                panel.update(controls: controls, tabs: AnyView(drawerTabs.tint(.blue)), crossfade: crossfade, slide: side)
            } else {
                panel.updateTabs(AnyView(drawerTabs.tint(.blue)))
            }
        }
        panel.setContentInteracting(contentInteracting)
        apply(selection: selection, animated: !availabilityChanged, force: availabilityChanged)
        if availabilityChanged {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.prepareNativePages() }
        }
        // Tapping the current map tab reopens a collapsed drawer.
        if activation != currentActivation {
            currentActivation = activation
            if currentSelection < 2, selection == previousRenderedSelection { panel.expand() }
        }
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        let index = viewController.tabBarItem.tag
        guard drawerTabItems.contains(where: { $0.id == index }) else { return }
        // UIKit has already shown the placeholder page; move the map in before SwiftUI's update.
        pendingNativeSelection = (index, currentActivation + 1)
        selectingNative = true
        defer { selectingNative = false }
        // The drawer takes over from the native bar before SwiftUI publishes the selection, so its
        // strip must already show the new tab.
        if drawerTabs.selection != index {
            drawerTabs = DrawerTabStrip(selection: index, showsInsights: showsInsights, onSelect: onSelect)
            panel.updateTabs(AnyView(drawerTabs.tint(.blue)))
        }
        apply(selection: index)
        onSelect(index)
    }

    private func apply(selection requested: Int, animated: Bool = true, force: Bool = false) {
        let index = ShellTabPolicy.validSelection(requested, insights: showsInsights)
        guard force || index != currentSelection else { return }
        let previous = currentSelection
        let fromSystem = previous >= 2 && !suppressSystemBar
        currentSelection = index
        FieldLog.setTab(index >= 0 && index < 4 ? ["Tracker", "Trip", "Settings", "Insights"][index] : String(index))
        loadViewIfNeeded()
        updatingBar = true
        defer { updatingBar = false }
        let showsMap = index < 2
        let crossesSettings = previous >= 0 && ((previous >= 2) != (index >= 2))
        let continuesTween = panel.isBarTransitioning
        UIView.performWithoutAnimation {
            // Reserve the native bar's final safe area before Settings draws its first frame.
            if index >= 2 { setSystemBar(hidden: false, transparent: true) }
            if previous >= 2 {
                tabBar.layoutIfNeeded()
                measureSystemBar()
            }
            if showsMap, let page = viewControllers?[index], mapPage.parent !== page {
                if mapPage.parent != nil {
                    mapPage.willMove(toParent: nil)
                    mapPage.view.removeFromSuperview()
                    mapPage.removeFromParent()
                }
                install(mapPage, in: page)
            }
            selectedIndex = drawerTabItems.firstIndex { $0.id == index } ?? 0
            mapHost.view.isHidden = !showsMap
            if showsMap { setSystemBar(hidden: true) }
            view.layoutIfNeeded()
            barLayoutSize = view.bounds.size
            if index >= 2 {
                tabBar.layoutIfNeeded()
                measureSystemBar()
            }
            if (crossesSettings || continuesTween), let geometry = systemPlatterGeometry {
                panel.transitionBar(toSystem: !showsMap, systemGeometry: geometry, systemTabsInset: systemTabsInset,
                                    animated: animated && !UIAccessibility.isReduceMotionEnabled, fromSystem: fromSystem)
            } else {
                panel.setVisible(showsMap)
                setSystemBar(hidden: showsMap)
                if previous >= 0, previous < 2, previous != index, showsMap { panel.expand() }
            }
            view.bringSubviewToFront(panel.view)
        }
        if index >= 2 { expandsAfterHandoff = false }
        expandPendingDrawer()
        view.setNeedsLayout()
    }

    private func measureSystemBar() {
        let geometry = SystemTabBarGeometry.measure(tabBar, in: view)
        systemPlatterGeometry = geometry
        systemTabsInset = SystemTabBarGeometry.stripInset(
            for: geometry, items: SystemTabBarGeometry.itemFrames(in: tabBar, container: view), itemCount: drawerTabItems.count)
    }

    private func setSystemBar(hidden: Bool, transparent: Bool = false) {
        suppressSystemBar = hidden || transparent
        if #available(iOS 18.0, *) {
            setTabBarHidden(hidden, animated: false)
        } else {
            tabBar.isHidden = hidden
        }
        // UIKit's unhide and layout can restore alpha; apply presentation after the native API.
        tabBar.alpha = suppressSystemBar ? 0 : 1
        tabBar.accessibilityElementsHidden = suppressSystemBar
        tabBar.isUserInteractionEnabled = !suppressSystemBar
    }

    private func applySystemBarSuppression() {
        guard suppressSystemBar || setupPresented else { return }
        UIView.performWithoutAnimation {
            if setupPresented { panel.view.isHidden = true }
            tabBar.alpha = 0
            tabBar.accessibilityElementsHidden = true
            tabBar.isUserInteractionEnabled = false
        }
    }

    private func finishBarTransition(toSystem: Bool) {
        guard toSystem == (currentSelection >= 2) else { return }
        UIView.performWithoutAnimation { setSystemBar(hidden: !toSystem) }
        expandPendingDrawer()
    }

    private func expandPendingDrawer() {
        guard expandsAfterHandoff, currentSelection < 2, !panel.isBarTransitioning else { return }
        expandsAfterHandoff = false
        panel.expand()
    }

    private var systemBarIsVisible: Bool {
        tabBar.window != nil && !tabBar.isHidden && tabBar.alpha > 0.01
            && tabBar.convert(tabBar.bounds, to: view).intersects(view.bounds)
    }

    func currentMap() -> MKMapView? {
        mapHost.currentMap()
    }

    func currentDrawerGeometry() -> (top: CGFloat, collapsedTop: CGFloat)? {
        guard currentSelection < 2 else { return nil }
        return panel.currentGeometry()
    }

    func settleDrawer(expanded: Bool) {
        // Arriving from a native page, the drawer opens once the bar handoff has landed it closed.
        expandsAfterHandoff = expanded && (currentSelection >= 2 || panel.isBarTransitioning)
        guard currentSelection < 2, !expandsAfterHandoff else { return }
        if expanded { panel.expand() } else { panel.collapse() }
    }

    private func updateMapClosedTop() {
        guard isViewLoaded, currentSelection >= 0, currentSelection < 2, let collapsedTop else { return }
        mapHost.setDrawerSide(panel.sideEdge.map { mapHost.view.convert(CGPoint(x: $0, y: 0), from: panel.view).x })
        mapHost.setClosedDrawerTop(mapHost.view.convert(CGPoint(x: 0, y: collapsedTop), from: panel.view).y)
    }

    private func updateMapClearance(_ top: CGFloat) {
        guard isViewLoaded, currentSelection >= 0, currentSelection < 2, top.isFinite, top > 0 else { return }
        updateMapClosedTop()
        let point = mapHost.view.convert(CGPoint(x: 0, y: top), from: panel.view)
        mapHost.setDrawerTop(point.y)
    }

    private func updatePageInsets() {
        let inset = SideDrawer.pageInset(width: view.bounds.width, safeArea: view.safeAreaInsets)
        for host in [settingsHost, insightsHost] where host.additionalSafeAreaInsets.left != inset {
            host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
        }
    }

    private func install(_ child: UIViewController, in parent: UIViewController) {
        parent.addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        parent.view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
            child.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
        ])
        child.didMove(toParent: parent)
    }

#if targetEnvironment(simulator)
    private func auditGeometry(_ geometry: DrawerBarGeometry?) -> [String: Double] {
        guard let geometry else { return [:] }
        return ["x": geometry.frame.minX, "y": geometry.frame.minY, "width": geometry.frame.width,
                "height": geometry.frame.height, "radius": geometry.radius]
    }

    private func tabAuditValue() -> String {
        let barHidden: Bool
        if #available(iOS 18.0, *) { barHidden = isTabBarHidden } else { barHidden = tabBar.isHidden }
        let measuredPlatter = currentSelection >= 2 && !panel.isBarTransitioning
            ? SystemTabBarGeometry.measure(tabBar, in: view) : systemPlatterGeometry
        let values: [String: Any] = [
            "selection": currentSelection,
            "systemBarHidden": barHidden,
            "systemBarVisible": systemBarIsVisible,
            "systemBarAlpha": tabBar.alpha,
            "systemBarFloating": SystemTabBarGeometry.isFloating,
            "systemItemFrames": SystemTabBarGeometry.itemFrames(in: tabBar, container: view).map {
                ["x": Double($0.minX), "y": Double($0.minY), "width": Double($0.width), "height": Double($0.height)]
            },
            "systemItemContent": currentSelection >= 2 ? SystemTabBarGeometry.itemContent(in: tabBar, container: view) : [],
            "barTransitioning": panel.isBarTransitioning,
            "drawerSettled": panel.isLayoutSettled,
            "reduceMotion": UIAccessibility.isReduceMotionEnabled,
            "barTransitions": panel.barTransitionAudits,
            "systemPlatter": auditGeometry(measuredPlatter),
            "closedDrawer": auditGeometry(panel.closedBarGeometry()),
            "drawerFrame": auditGeometry(panel.currentBarGeometry()),
            "drawerHidden": panel.view.isHidden,
            "mapHidden": mapHost.view.isHidden,
            "mapHost": String(describing: ObjectIdentifier(mapHost)),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: values) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
#endif
}

@MainActor
enum SystemTabBarGeometry {
    // On a 402-point iOS 27 phone, the 266 × 54 item union sits in a 274 × 62 platter.
    static let platterPadding: CGFloat = 4
    // System items start one padding inside the platter and overlap their neighbors by two, so the
    // drawer strip fills the platter when its cells line up with them.
    static let defaultStripInset: CGFloat = max(0, platterPadding * 2 - DrawerTabStrip.sideInset)

    static var isFloating: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    private static func itemLayoutFrame(_ item: UIView, in bar: UIView, container: UIView) -> CGRect? {
        var frame = item.bounds
        var current = item
        // Ignore UIKit's item press transforms, including compensating transforms on nested buttons.
        while current !== bar {
            guard let parent = current.superview else { return nil }
            frame = frame.offsetBy(dx: current.center.x - current.bounds.midX,
                                   dy: current.center.y - current.bounds.midY)
            current = parent
        }
        return bar.convert(frame, to: container)
    }

    static func itemFrames(in bar: UIView, container: UIView) -> [CGRect] {
        var frames: [CGRect] = []
        @MainActor func collect(_ view: UIView) {
            // The bar itself is transparent while UIKit lays out its visible item controls.
            guard view === bar || (!view.isHidden && view.alpha > 0.01) else { return }
            if view !== bar, view is UIControl || view.accessibilityTraits.contains(.button) {
                if let frame = itemLayoutFrame(view, in: bar, container: container),
                   frame.width > 0, frame.height > 0,
                   frame.minX.isFinite, frame.minY.isFinite, frame.maxX.isFinite, frame.maxY.isFinite {
                    frames.append(frame)
                }
            }
            for child in view.subviews { collect(child) }
        }
        collect(bar)
        return frames
    }

#if targetEnvironment(simulator)
    static func itemContent(in bar: UIView, container: UIView) -> [[String: Any]] {
        var items: [[String: Any]] = []
        @MainActor func rect(_ r: CGRect) -> [String: Double] {
            ["x": Double(r.minX), "y": Double(r.minY), "width": Double(r.width), "height": Double(r.height)]
        }
        @MainActor func collect(_ view: UIView, depth: Int) {
            if let label = view as? UILabel, !label.isHidden {
                let weight = (label.font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight]
                items.append(["kind": "label", "text": label.text ?? "", "frame": rect(label.convert(label.bounds, to: container)),
                              "pointSize": Double(label.font.pointSize), "weight": (weight as? CGFloat).map(Double.init) ?? 0,
                              "transformA": Double(label.transform.a)])
            } else if let image = view as? UIImageView, !image.isHidden, image.image != nil {
                let config = image.image?.symbolConfiguration ?? image.preferredSymbolConfiguration
                items.append(["kind": "image", "frame": rect(image.convert(image.bounds, to: container)),
                              "imageSize": ["width": Double(image.image?.size.width ?? 0), "height": Double(image.image?.size.height ?? 0)],
                              "config": config.map { String(describing: $0) } ?? "",
                              "transformA": Double(image.transform.a)])
            }
            for child in view.subviews { collect(child, depth: depth + 1) }
        }
        collect(bar, depth: 0)
        return items
    }
#endif

    // The drawer strip's side inset that puts its equal cells on the system items' centers.
    static func stripInset(for platter: DrawerBarGeometry, items: [CGRect], itemCount: Int = 3) -> CGFloat {
        var lefts: [CGFloat] = []
        for x in items.map(\.minX).sorted() where lefts.last.map({ x - $0 > 1 }) ?? true { lefts.append(x) }
        guard lefts.count == itemCount, lefts.count > 1, let first = lefts.first, let last = lefts.last else {
            return defaultStripInset
        }
        let pitch = (last - first) / CGFloat(lefts.count - 1)
        let strip = pitch * CGFloat(lefts.count) + DrawerTabStrip.sideInset * 2
        return max(0, (platter.frame.width - strip) / 2)
    }

    static func measure(_ bar: UIView, in container: UIView) -> DrawerBarGeometry {
        let frame = bar.convert(bar.bounds, to: container)
        guard isFloating else { return DrawerBarGeometry(frame: frame, radius: 0) }
        let items = itemFrames(in: bar, container: container).reduce(CGRect.null) { $0.union($1) }
        let platter = items.isNull ? frame : items.insetBy(dx: -platterPadding, dy: -platterPadding)
        return DrawerBarGeometry(frame: platter, radius: min(platter.width, platter.height) / 2)
    }
}

enum ShellTabPolicy {
    // IDs stay stable when Insights is inserted before Settings; native indices may change.
    static func showsInsights(status: DawarichStatus, preview: Bool = false) -> Bool {
        if preview { return true }
        if case .dawarich(_, true, _) = status { return true }
        return false
    }

    static func validSelection(_ selection: Int, insights: Bool) -> Int {
        if selection == 3 { return insights ? 3 : 2 }
        return min(2, max(0, selection))
    }
}

struct DrawerTab: Identifiable {
    let id: Int
    let title: String
    let symbol: String
}

struct DrawerTabStrip: View {
    var selection: Int
    var animatesSelection = false
    var showsInsights = false
    var animatesHighlight = true
    var onSelect: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight
    // The system bar's selection is darker than its platter in dark appearance and a faint tint in light;
    // matching it keeps the handoff's exchange frame from changing the highlight.
    @Environment(\.colorScheme) private var colorScheme
    @State private var width: CGFloat = 0
    @GestureState private var pressed: Int?

    static let contentInset: CGFloat = 4
    // The selection reaches past its cell by the content inset, so the ends need twice the inset to
    // leave the same gap beside the selection as above and below it.
    static let sideInset: CGFloat = contentInset * 2
    // Items match the system tab bar measured on iOS 27: 54-point cells with a symbol centered 20
    // points down and a 10-point label centered 41 down. UIKit draws its 16-point semibold tab
    // symbols about 1.4 times larger, which a 22.6-point semibold symbol matches. The strip is never
    // scaled, so the bar can hand off to the system one without the items changing size.
    static let cellHeight: CGFloat = 54

    static let tabs = [
        DrawerTab(id: 0, title: "Tracker", symbol: "location.fill"),
        DrawerTab(id: 1, title: "Trip", symbol: "figure.walk"),
        DrawerTab(id: 2, title: "Settings", symbol: "gearshape.fill"),
    ]

    static func items(showsInsights: Bool) -> [DrawerTab] {
        guard showsInsights else { return tabs }
        return [tabs[0], tabs[1], DrawerTab(id: 3, title: "Insights", symbol: "chart.bar.xaxis"), tabs[2]]
    }

    var items: [DrawerTab] { Self.items(showsInsights: showsInsights) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { tab in
                VStack(spacing: 0) {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 22.6, weight: .semibold))
                        .frame(height: 30)
#if targetEnvironment(simulator)
                        .background(DrawerIconAuditProbe(index: tab.id))
#endif
                    Text(tab.title)
                        .font(.system(size: 10, weight: highlighted == tab.id ? .semibold : .medium))
                        .lineLimit(1)
                        .frame(height: 12)
                }
                .padding(.top, 5)
                .padding(.bottom, Self.cellHeight - 47)
                .foregroundStyle(highlighted == tab.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity, minHeight: Self.cellHeight)
                .background {
                    // System items overlap their neighbors by 8 points, and so does their selection.
                    if highlighted == tab.id {
                        Capsule()
                            .fill(colorScheme == .dark ? Color.black.opacity(pressed == nil ? 0.54 : 0.62)
                                  : Color.primary.opacity(pressed == nil ? 0.08 : 0.12))
                            .padding(.horizontal, -Self.contentInset)
                            .matchedGeometryEffect(id: "selection", in: highlight)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selection == tab.id ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { onSelect(tab.id) }
            }
        }
        .padding(.vertical, Self.contentInset)
        .padding(.horizontal, Self.sideInset)
        .animation(animatesSelection && !reduceMotion ? .snappy(duration: 0.38) : nil, value: selection)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // One gesture handles taps and sideways scrubbing, like the system tab bar: the highlight
        // follows the finger and the tab under it is chosen on release. Vertical drags
        // belong to the drawer's simultaneous pan recognizer.
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($pressed) { value, state, _ in state = tab(at: value.location.x) }
                .onEnded { value in
                    guard abs(value.translation.height) <= max(8, abs(value.translation.width)) else { return }
                    if let index = tab(at: value.location.x) { onSelect(index) }
                }
        )
        .animation(animatesHighlight ? .spring(response: 0.35, dampingFraction: 0.82) : nil, value: highlighted)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var highlighted: Int { pressed ?? selection }

    private func tab(at x: CGFloat) -> Int? {
        guard width > 0 else { return nil }
        return items[min(items.count - 1, max(0, Int(x / (width / CGFloat(items.count)))))].id
    }
}

final class FullScreenMapHost: UIViewController {
    var onUserLocation: ((CLLocation?) -> Void)?
    // Long enough that a quick look at another app keeps the map as it is.
    static let releaseDelay: TimeInterval = 10
    // Without a connection a map may never finish drawing.
    static let coverLimit: TimeInterval = 4
    // A fully drawn map still fades its place names in.
    static let labelFade: TimeInterval = 0.5
    static let stillDelay: TimeInterval = 2
    // In megabytes. A new map settles at 230 to 350; an old one has passed 1,000.
    static let memoryLimit = 500
    static let memoryGrowth = 200

    static func needsFreshMap(used: Int, fresh: Int) -> Bool {
#if !WHEREWOLF_APP_STORE
        if UserDefaults.standard.bool(forKey: "WhereWolfMapSwapPreview") { return true }
#endif
        // Memory that a new map did not free belongs to something else; swapping again would not help.
        return used >= max(memoryLimit, fresh + memoryGrowth)
    }

    private var host: UIHostingController<AnyView>?
    private var releasedRoot: AnyView?
    private var releaseTimer: DispatchWorkItem?
    private var releaseTask = UIBackgroundTaskIdentifier.invalid
    private var cover: UIView?
    private var coveredCamera: MKMapCamera?
    private var stillCheck: DispatchWorkItem?
    // What the app used just after the last swap. Zero until then: a first map has no earlier one to compare with.
    private(set) var freshMemory = 0
    private weak var observedMap: MKMapView?
    private var locationObservation: NSKeyValueObservation?
    private var drawerTop: CGFloat?
    private var closedDrawerTop: CGFloat?
    private var drawerSide: CGFloat?

    var rootView: AnyView {
        get { host?.rootView ?? releasedRoot ?? AnyView(EmptyView()) }
        set {
            if let host { host.rootView = newValue } else { releasedRoot = newValue }
        }
    }

    init(rootView: AnyView) {
        host = UIHostingController(rootView: rootView)
        super.init(nibName: nil, bundle: nil)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneEnteredBackground(_:)),
                           name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillEnterForeground(_:)),
                           name: UIScene.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillEnterForeground),
                           name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneActivated(_:)),
                           name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(refreshMap),
                           name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let surface = FullScreenMapTouchView(frame: .zero)
        surface.onMapFound = { [weak self] in
            self?.observeLocation(on: $0)
            self?.observeDrawing(of: $0)
        }
        surface.onTouch = { [weak self] in self?.uncover(animated: false) }
        view = surface
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let host { attach(host) }
    }

    private func attach(_ host: UIHostingController<AnyView>) {
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(host.view, at: 0)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }

    // MapKit keeps hundreds of megabytes of tiles and labels for as long as its view exists, and tracking
    // keeps the app running, so the map is let go in the background. SwiftUI skips updates there; only
    // removing the whole host frees the view.
    @objc private func sceneEnteredBackground(_ notification: Notification) {
        guard isOwnScene(notification), host != nil, releaseTimer == nil else { return }
        releaseTask = UIApplication.shared.beginBackgroundTask(withName: "Release map") { [weak self] in
            self?.cancelRelease()
        }
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.view.window?.windowScene?.activationState == .background { self.releaseMap() }
            self.cancelRelease()
        }
        releaseTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.releaseDelay, execute: timer)
    }

    @objc private func sceneWillEnterForeground(_ notification: Notification) {
        if isOwnScene(notification) { cancelRelease() }
    }

    // The scene's own notification comes first, while MapKit still counts the app as in the background: a map
    // built then never draws its tiles.
    @objc private func appWillEnterForeground() {
        cancelRelease()
        restoreMap()
    }

    // A second scene can come forward without the app leaving the foreground.
    @objc private func sceneActivated(_ notification: Notification) {
        guard isOwnScene(notification) else { return }
        cancelRelease()
        restoreMap()
    }

    private func isOwnScene(_ notification: Notification) -> Bool {
        guard let scene = notification.object as? UIWindowScene else { return false }
        return scene === viewIfLoaded?.window?.windowScene
    }

    private func cancelRelease() {
        releaseTimer?.cancel()
        releaseTimer = nil
        guard releaseTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(releaseTask)
        releaseTask = .invalid
    }

    // MapKit keeps the tiles and labels of every place it has shown and drops nothing when memory runs low, so a new
    // map takes over behind a picture of the old one.
    @objc func refreshMap() {
        guard cover == nil, host != nil, view.window?.windowScene?.activationState == .foregroundActive,
              let map = currentMap(), let picture = view.snapshotView(afterScreenUpdates: false) else { return }
        FieldLog.event("map", ["state": "refreshed", "memoryMB": MemoryUse.current().total])
        coveredCamera = map.camera.copy() as? MKMapCamera
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        // On screen before the old map goes: releasing it draws a frame.
        view.addSubview(picture)
        cover = picture
        releaseMap(keepsFraming: true)
        restoreMap()
        uncover(after: Self.coverLimit)
    }

    private func uncover(after delay: TimeInterval) {
        guard let picture = cover else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak picture] in
            guard let self, let picture, self.cover === picture else { return }
            self.uncover(animated: true)
        }
    }

    private func uncover(animated: Bool) {
        guard let picture = cover else { return }
        cover = nil
        coveredCamera = nil
        freshMemory = MemoryUse.current().total
        guard animated else { return picture.removeFromSuperview() }
        UIView.animate(withDuration: 0.2, animations: { picture.alpha = 0 }) { _ in picture.removeFromSuperview() }
    }

    private func observeDrawing(of map: MKMapView) {
        guard let map = map as? AttributionMapView else { return }
        map.onRendered = { [weak self] in
            self?.uncover(after: Self.labelFade)
            self?.checkMemoryOnceStill()
        }
        map.onRegionChange = { [weak self, weak map] in
            guard let self, let map, let from = self.coveredCamera else { return }
            let moved = MKMapPoint(from.centerCoordinate).distance(to: MKMapPoint(map.camera.centerCoordinate))
            let distance = max(1, from.centerCoordinateDistance)
            // The picture shows where the map was; once the map moves on it would only hold the screen back.
            if moved > distance * 0.02 || abs(map.camera.centerCoordinateDistance / distance - 1) > 0.02 {
                self.uncover(animated: false)
            }
        }
    }

    // The swap takes the main thread for a moment, so it waits until nothing on the map has changed for a while.
    private func checkMemoryOnceStill() {
        stillCheck?.cancel()
        let seen = currentMap().flatMap(NativeMapSurface.stillness)
        let work = DispatchWorkItem { [weak self] in
            guard let self, let map = self.currentMap(), self.cover == nil else { return }
            guard Self.needsFreshMap(used: MemoryUse.current().total, fresh: self.freshMemory) else { return }
            guard let seen, NativeMapSurface.stillness(of: map) == seen else { return self.checkMemoryOnceStill() }
            self.refreshMap()
        }
        stillCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stillDelay, execute: work)
    }

    func releaseMap(keepsFraming: Bool = false) {
        guard let host else { return }
        NativeMapSurface.resume = currentMap().flatMap { NativeMapSurface.resumeState(of: $0, keepsFraming: keepsFraming) }
        releasedRoot = host.rootView
        locationObservation = nil
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        self.host = nil
        ReplayOverviewFit.releaseProjection()
        CATransaction.flush()
        FieldLog.event("map", ["state": "released"])
    }

    func restoreMap() {
        guard host == nil, let root = releasedRoot else { return }
        releasedRoot = nil
        freshMemory = 0
        let host = UIHostingController(rootView: root)
        self.host = host
        attach(host)
        view.layoutIfNeeded()
        FieldLog.event("map", ["state": "restored"])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        _ = (view as? FullScreenMapTouchView)?.currentMap()
        updateMapClearance()
    }

    func currentMap() -> MKMapView? {
        (view as? FullScreenMapTouchView)?.currentMap()
    }

    func setDrawerTop(_ top: CGFloat) {
        drawerTop = top
        updateMapClearance()
    }

    func setClosedDrawerTop(_ top: CGFloat) {
        closedDrawerTop = top
        updateMapClearance()
    }

    func setDrawerSide(_ edge: CGFloat?) {
        drawerSide = edge
        updateMapClearance()
    }

    private func updateMapClearance() {
        guard let map = currentMap() else { return }
        NativeMapSurface.setDrawerSide(drawerSide.map { map.convert(CGPoint(x: $0, y: 0), from: view).x }, on: map)
        if let closedDrawerTop {
            NativeMapSurface.setClosedDrawerTop(map.convert(CGPoint(x: 0, y: closedDrawerTop), from: view).y, on: map)
        }
        if let drawerTop {
            NativeMapSurface.setDrawerTop(map.convert(CGPoint(x: 0, y: drawerTop), from: view).y, on: map)
        }
    }

    private func observeLocation(on map: MKMapView) {
        guard map !== observedMap else { return }
        observedMap = map
        locationObservation = map.userLocation.observe(\.coordinate, options: [.initial, .new]) { [weak self] user, _ in
            guard let location = user.location else { return }
            DispatchQueue.main.async { [weak self] in self?.onUserLocation?(location) }
        }
    }
}

private final class FullScreenMapTouchView: UIView {
    // Chrome drawn over the map takes its own touches; every other touch goes to the map beneath it.
    private static let chromeIdentifiers: Set<String> = ["wherewolf.map.controls", "wherewolf.map.compass",
                                                         MapPhotoCardView.identifier]
    var onMapFound: ((MKMapView) -> Void)?
    var onTouch: (() -> Void)?
    private weak var map: MKMapView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, bounds.contains(point) else { return nil }
        onTouch?()
        let hit = super.hitTest(point, with: event)
        let map = currentMap()
        var ancestor = hit
        while let candidate = ancestor, candidate !== self {
            if let identifier = candidate.accessibilityIdentifier, Self.chromeIdentifiers.contains(identifier) { return hit }
            ancestor = candidate.superview
        }
        guard let map else { return hit }
        let local = map.convert(point, from: self)
        return map.hitTest(local, with: event) ?? hit
    }

    func currentMap() -> MKMapView? {
        if map?.window == nil {
            let found = findMap(in: self)
            if found !== map {
                map = found
                if let found { onMapFound?(found) }
            }
        }
        return map
    }

    private func findMap(in view: UIView) -> MKMapView? {
        if let map = view as? MKMapView { return map }
        for child in view.subviews {
            if let map = findMap(in: child) { return map }
        }
        return nil
    }
}

#if targetEnvironment(simulator)
private final class ShellTabAuditView: UIView {
    var value: (() -> String)?
    override var accessibilityValue: String? {
        get { value?() }
        set { }
    }
}

private struct DrawerIconAuditProbe: UIViewRepresentable {
    let index: Int

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = "wherewolf.drawer.icon.\(index)"
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { }
}
#endif

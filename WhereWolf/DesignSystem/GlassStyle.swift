import SwiftUI

private struct GlassSettingsSheetKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var glassSettingsSheet: Bool {
        get { self[GlassSettingsSheetKey.self] }
        set { self[GlassSettingsSheetKey.self] = newValue }
    }
}

private struct SettingsFormStyle: ViewModifier {
    @Environment(\.glassSettingsSheet) private var glassSheet

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(glassSheet ? .hidden : .visible)
            .clearNavigationBackground(when: glassSheet)
            .toolbarBackground(glassSheet ? .hidden : .automatic, for: .navigationBar)
    }
}

private struct SettingsRowBackground: ViewModifier {
    @Environment(\.glassSettingsSheet) private var glassSheet

    func body(content: Content) -> some View {
        if glassSheet {
            content.listRowBackground(ExpandingSheetRowBackground())
        } else {
            content.listRowBackground(Color.settingsRow)
        }
    }
}

extension View {
    func settingsFormStyle() -> some View {
        modifier(SettingsFormStyle())
    }

    // Inside the glass sheet, row cards follow the sheet from translucent to solid.
    func settingsRowBackground() -> some View {
        modifier(SettingsRowBackground())
    }

    @ViewBuilder
    func clearNavigationBackground(when enabled: Bool = true) -> some View {
        if #available(iOS 18.0, *), enabled {
            self.containerBackground(.clear, for: .navigation)
        } else {
            self
        }
    }

    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent).tint(tint)
            } else {
                self.buttonStyle(.glass).tint(tint)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent).tint(tint)
            } else {
                self.buttonStyle(.bordered).tint(tint)
            }
        }
    }

    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular,
                             in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    @ViewBuilder
    func glassPanel<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }

    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            self.background(Capsule().fill(.ultraThinMaterial))
        }
    }
}

struct ExpandingSheetBackground: UIViewRepresentable {
    let detent: PresentationDetent

    func makeUIView(context: Context) -> ExpandingSheetBackgroundView {
        ExpandingSheetBackgroundView()
    }

    func updateUIView(_ view: ExpandingSheetBackgroundView, context: Context) {
        view.configure(detent: detent)
    }

    static func dismantleUIView(_ view: ExpandingSheetBackgroundView, coordinator: ()) {
        view.disconnect()
    }
}

final class ExpandingSheetBackgroundView: UIView {
    private let glass: UIVisualEffectView
    private let fill = UIView()
    private var containerSize = CGSize.zero
    private var mediumHeight: CGFloat?
    private weak var sheet: UISheetPresentationController?
    private var displayLink: CADisplayLink?
    private var lastHeight: CGFloat = -1
    private var stableFrames = 0
    private var followUntil: CFTimeInterval = 0
    private var lastFrameTime: CFTimeInterval = 0
    private var targetOpacity: CGFloat = 0
    private var detent: PresentationDetent?
    private let observedPans = NSHashTable<UIPanGestureRecognizer>.weakObjects()
    private static let backgrounds = NSHashTable<ExpandingSheetBackgroundView>.weakObjects()
    private static let rows = NSHashTable<ExpandingSheetRowBackgroundView>.weakObjects()

    var solidOpacity: CGFloat { fill.alpha }
    var solidColor: UIColor { fill.backgroundColor ?? .clear }
    var isFollowing: Bool { displayLink != nil }

    init() {
        if #available(iOS 26.0, *) {
            glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        } else {
            glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        }
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        fill.backgroundColor = .systemGroupedBackground
        fill.alpha = 0
        addSubview(glass)
        addSubview(fill)
        Self.backgrounds.add(self)
        NotificationCenter.default.addObserver(self, selector: #selector(accessibilityChanged),
                                               name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stopFollowing),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(accessibilityChanged),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            mediumHeight = nil
            sheet = nil
            disconnect()
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let resized = glass.frame != bounds
        glass.frame = bounds
        fill.frame = bounds
        updateOpacity()
        observePans()
        if resized || abs(targetOpacity - fill.alpha) > 0.001 { followForTransition() }
    }

    func configure(detent: PresentationDetent) {
        guard detent != self.detent else { return }
        self.detent = detent
        followForTransition()
    }

    func followForTransition() {
        followUntil = CACurrentMediaTime() + 0.9
        stableFrames = 0
        guard window?.windowScene?.activationState == .foregroundActive, displayLink == nil else { return }
        lastFrameTime = 0
        let target = ExpandingSheetFrameTarget(view: self)
        let link = CADisplayLink(target: target, selector: #selector(ExpandingSheetFrameTarget.frame(_:)))
        let maximum = Float(window?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    fileprivate func advanceFrame(at timestamp: CFTimeInterval) {
        guard window?.windowScene?.activationState == .foregroundActive else { stopFollowing(); return }
        let height = updateOpacity()
        let elapsed = lastFrameTime > 0 ? min(0.05, max(0, timestamp - lastFrameTime)) : 1.0 / 60
        lastFrameTime = timestamp
        let difference = targetOpacity - fill.alpha
        // UIKit can commit a detent's layout before its visual transition starts.
        fill.alpha = abs(difference) < 0.001 ? targetOpacity
            : fill.alpha + difference * (1 - exp(-elapsed / 0.07))
        publish()
        stableFrames = abs(height - lastHeight) < 0.1 ? stableFrames + 1 : 0
        lastHeight = height
        if stableFrames >= 8 && fill.alpha == targetOpacity && CACurrentMediaTime() >= followUntil { stopFollowing() }
    }

    @objc func stopFollowing() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func disconnect() {
        stopFollowing()
        for pan in observedPans.allObjects { pan.removeTarget(self, action: #selector(sheetPanChanged(_:))) }
        observedPans.removeAllObjects()
    }

    private func observePans() {
        guard observedPans.count == 0, let container = sheet?.containerView else { return }
        var pending = [container]
        while let view = pending.popLast() {
            for case let pan as UIPanGestureRecognizer in view.gestureRecognizers ?? [] where !observedPans.contains(pan) {
                pan.addTarget(self, action: #selector(sheetPanChanged(_:)))
                observedPans.add(pan)
            }
            pending.append(contentsOf: view.subviews)
        }
    }

    @objc private func sheetPanChanged(_ pan: UIPanGestureRecognizer) { followForTransition() }

    @discardableResult private func updateOpacity() -> CGFloat {
        guard let window, bounds.height > 0 else { return bounds.height }
        if sheet == nil {
            var owner = window.rootViewController?.presentedViewController
            while let controller = owner {
                if let candidate = controller.sheetPresentationController,
                   let container = candidate.containerView, isDescendant(of: container) {
                    sheet = candidate
                }
                owner = controller.presentedViewController
            }
            observePans()
        }
        let presented = sheet?.presentedView?.layer ?? layer
        let surface = presented.presentation() ?? presented
        let frame = surface.convert(surface.bounds, to: nil)
        let visible = frame.intersection(window.layer.convert(window.layer.bounds, to: nil))
        let height = visible.isNull ? bounds.height : visible.height
        if containerSize != window.bounds.size {
            containerSize = window.bounds.size
            mediumHeight = nil
        }
        let expanded = max(1, window.bounds.height - window.safeAreaInsets.top - 10)
        // The first layout can precede the sheet's medium-detent sizing.
        let medium = mediumHeight ?? min(height, expanded * 0.6)
        mediumHeight = medium
        let progress = min(1, max(0, (height - medium) / max(1, expanded - medium)))
        targetOpacity = progress * progress * (3 - 2 * progress)
        if UIAccessibility.isReduceTransparencyEnabled {
            targetOpacity = 1
            fill.alpha = 1
        }
        publish()
        return height
    }

    fileprivate static func attach(_ row: ExpandingSheetRowBackgroundView) {
        rows.add(row)
        row.solid = backgrounds.allObjects.first { $0.owns(row) }?.fill.alpha ?? 1
    }

    private func owns(_ view: UIView) -> Bool {
        guard let window, view.window === window else { return false }
        guard let container = sheet?.containerView else { return true }
        return view.isDescendant(of: container)
    }

    // Rows update in UIKit on the background's own frames, without re-rendering SwiftUI.
    private func publish() {
        for row in Self.rows.allObjects where owns(row) { row.solid = fill.alpha }
    }

    @objc private func accessibilityChanged() { setNeedsLayout() }
}

private final class ExpandingSheetFrameTarget: NSObject {
    weak var view: ExpandingSheetBackgroundView?

    init(view: ExpandingSheetBackgroundView) { self.view = view }

    @objc func frame(_ link: CADisplayLink) {
        guard let view else { link.invalidate(); return }
        view.advanceFrame(at: link.timestamp)
    }
}

struct ExpandingSheetRowBackground: UIViewRepresentable {
    func makeUIView(context: Context) -> ExpandingSheetRowBackgroundView { ExpandingSheetRowBackgroundView() }
    func updateUIView(_ view: ExpandingSheetRowBackgroundView, context: Context) {}
}

// A row card that is a translucent fill over the sheet's glass and the solid grouped
// row color once the sheet's own background is solid.
final class ExpandingSheetRowBackgroundView: UIView {
    private let glassFill = UIView()
    private let solidFill = UIView()

    var solid: CGFloat = 1 {
        didSet {
            solidFill.alpha = solid
            glassFill.alpha = 1 - solid
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        glassFill.backgroundColor = .tertiarySystemFill
        solidFill.backgroundColor = .secondarySystemGroupedBackground
        glassFill.alpha = 0
        addSubview(glassFill)
        addSubview(solidFill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassFill.frame = bounds
        solidFill.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { ExpandingSheetBackgroundView.attach(self) }
    }
}

// Map chrome shares one width so the speedometer and control stack line up.
enum MapChrome {
    static let width: CGFloat = 52
    static let edge: CGFloat = 14
    static let topInset: CGFloat = 6
    // The speedometer is a speed limit sign; the replay panel beside it shares its corners.
    static let speedometerHeight: CGFloat = 68
    static let speedometerRadius: CGFloat = 18
    static let attributionHeight: CGFloat = 44
    static let attributionGap: CGFloat = 8
    // The replay panel shares the speedometer's row, stopping short of the top-left credit and Legal link.
    static let replayStatusClearance: CGFloat = 112
    static let replayStatusWidth: CGFloat = 280
    // Tall status areas leave free space between the clock and the safe area.
    static func attributionTop(safeTop: CGFloat) -> CGFloat {
        safeTop >= 44 ? safeTop - 14 : safeTop + topInset
    }
    static let buttonHeight: CGFloat = 48
    static let controlsHeight = buttonHeight * 4 + 8

    // The pinned photo's card sits under the credit and Legal row. Its longer side ends 6 points short of the
    // replay panel, which shares the speedometer's row from `replayStatusClearance` in and can grow downward.
    static let photoCardSide = replayStatusClearance - edge - 6

    // The card keeps its photo's shape between 3:4 and 4:3.
    static func photoCardSize(aspect: CGFloat) -> CGSize {
        let aspect = aspect.isFinite && aspect > 0 ? min(4.0 / 3, max(3.0 / 4, aspect)) : 1
        return aspect >= 1 ? CGSize(width: photoCardSide, height: (photoCardSide / aspect).rounded())
            : CGSize(width: (photoCardSide * aspect).rounded(), height: photoCardSide)
    }

    // Measured from the safe area's top, like the other map chrome.
    static func photoCardTop(safeTop: CGFloat) -> CGFloat {
        attributionTop(safeTop: safeTop) + attributionHeight - safeTop + attributionGap
    }

    static func replayClearRect(in bounds: CGRect, safeArea: UIEdgeInsets, drawerTop: CGFloat?,
                                drawerSide: CGFloat? = nil, statusHeight: CGFloat = 0) -> CGRect {
        var safe = bounds.inset(by: safeArea)
        if let drawerSide { safe = safe.intersection(MapViewport.besideDrawer(in: bounds, safeArea: safeArea, edge: drawerSide)) }
        let top = max(safe.minY + topInset + statusHeight,
                      bounds.minY + attributionTop(safeTop: safeArea.top) + attributionHeight)
        let bottom = min(safe.maxY, drawerSide == nil ? drawerTop ?? safe.maxY : safe.maxY)
        let right = safe.maxX - edge - width
        let rect = CGRect(x: safe.minX + edge, y: top,
                          width: max(0, right - safe.minX - edge), height: max(0, bottom - top))
        return rect.insetBy(dx: min(attributionGap, rect.width / 4),
                            dy: min(attributionGap, rect.height / 4))
    }
}

struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct SettingsRowLabel: View {
    let title: String
    let symbol: String
    let color: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            SettingsIcon(symbol: symbol, color: color)
        }
    }
}

struct DrawerHeader<Accessory: View>: View {
    let title: String?
    let subtitle: String
    var indicator: Color? = nil
    @ViewBuilder var accessory: Accessory
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: title == nil ? .center : .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(title)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                }
                HStack(spacing: 6) {
                    if let indicator {
                        Circle().fill(indicator).frame(width: 8, height: 8)
                    }
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            accessory
        }
        .padding(.horizontal, 20)
        .padding(.top, 2)
    }
}

struct DrawerCircleButton: View {
    let symbol: String
    let label: String
    var contentSize: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .frame(width: contentSize, height: contentSize)
        }
        .glassButtonStyle()
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
    }
}

// The small capsules inside the drawer's glass: the ruler's time, scale and Live chips. The capsule stays
// 24 points tall; its target reaches 44, mostly into the padding beneath the row so it takes nothing from
// the ruler above.
struct DrawerChip: ViewModifier {
    static let height: CGFloat = 24
    var tint: Color? = nil
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .frame(height: Self.height)
            .background(tint.map { AnyShapeStyle($0.opacity(0.14)) } ?? AnyShapeStyle(Color.drawerChip), in: Capsule())
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(.interaction, DrawerChipTarget())
    }
}

struct DrawerChipTarget: Shape {
    static func target(for rect: CGRect) -> CGRect {
        let width = max(44, rect.width)
        return CGRect(x: rect.midX - width / 2, y: rect.minY - 4, width: width, height: max(44, rect.height + 4))
    }

    func path(in rect: CGRect) -> Path { Path(Self.target(for: rect)) }
}

struct DrawerChipButtonStyle: ButtonStyle {
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(DrawerChip(tint: tint))
            .opacity(configuration.isPressed ? 0.5 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func drawerChip(tint: Color? = nil) -> some View { modifier(DrawerChip(tint: tint)) }
}

struct DrawerDetailsButton: View {
    @Binding var expanded: Bool
    let subject: String
    var willToggle: (() -> Void)? = nil

    var body: some View {
        Button {
            willToggle?()
            expanded.toggle()
        } label: {
            // Beside the playback buttons at the largest text sizes, the word broke a few letters a line; the
            // symbol alone stands in when it does not fit, and VoiceOver keeps the full label.
            ViewThatFits(in: .horizontal) {
                Label("Details", systemImage: symbol).lineLimit(1)
                Image(systemName: symbol)
            }
            .font(.caption.weight(.semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(minHeight: DrawerMetrics.controlContent)
        }
        .glassButtonStyle(tint: expanded ? .blue : nil)
        .buttonBorderShape(.capsule)
        .accessibilityLabel("\(expanded ? "Hide" : "Show") \(subject) details")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private var symbol: String { expanded ? "info.circle.fill" : "info.circle" }
}

// Cards inside the open drawer sit 16 points in from its 46-point corners, so theirs are 30: concentric with
// the drawer and with the tab strip below, which sits 15 in on a 31-point radius.
enum DrawerMetrics {
    static let cardInset: CGFloat = 16
    static let cardRadius: CGFloat = 30
    // Every button in the drawer is 44 points tall: small glass buttons add 9 to their content. The Tracker's
    // were 41 and the Trip page's 49, so the main button changed size as the tabs swapped.
    static let controlContent: CGFloat = 35
}

extension View {
    func drawerCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.drawerCard, in: RoundedRectangle(cornerRadius: DrawerMetrics.cardRadius, style: .continuous))
            .padding(.horizontal, DrawerMetrics.cardInset)
    }
}

extension Color {
    static let settingsRow = Color(uiColor: .secondarySystemGroupedBackground)

    static let drawerChip = Color(uiColor: .tertiarySystemFill)

    static let drawerCard = Color(uiColor: UIColor { traits in
        UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.08 : 0.45)
    })
}

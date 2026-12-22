import SwiftUI
import UIKit
import ImageIO
import Observation

// MARK: - Images

// Decoded photos for the viewer and the Tracker's card. Dawarich serves one preview per photo, so both reuse the
// thumbnail bytes Insights already caches; nothing here adds a request. Only a few decoded images stay in memory.
@MainActor
final class InsightsPhotoLibrary {
    typealias Source = @MainActor (DawarichInsights.Photo, Bool) async -> Data?
    static let capacity = 5
    static let cardPixels: CGFloat = 480
    static func screenPixels(for view: UIView) -> CGFloat {
        min(4_096, max(view.bounds.width, view.bounds.height, 320) * max(view.traitCollection.displayScale, 2))
    }

    let preview: Bool
    private let revision: @MainActor () -> Int
    private let source: Source?
    private var entries: [(identity: String, revision: Int, pixels: CGFloat, image: UIImage)] = []
    private var generation = 0

    init(preview: Bool = false, revision: @escaping @MainActor () -> Int = { 0 }, source: Source? = nil) {
        self.preview = preview
        self.revision = revision
        self.source = source
    }

    var count: Int { entries.count }

    func cached(_ photo: DawarichInsights.Photo, pixels: CGFloat) -> UIImage? {
        let revision = self.revision()
        return entries.last { $0.identity == photo.identity && $0.revision == revision && $0.pixels >= pixels }?.image
    }

    func image(for photo: DawarichInsights.Photo, pixels: CGFloat, force: Bool = false) async -> UIImage? {
        if !force, let index = entries.lastIndex(where: {
            $0.identity == photo.identity && $0.revision == revision() && $0.pixels >= pixels
        }) {
            entries.append(entries.remove(at: index))
            return entries.last?.image
        }
        let generation = self.generation
        let image: UIImage?
        if preview {
            image = Self.artwork(photo.identity)
        } else {
            guard let data = await source?(photo, force) else { return nil }
            image = await Task.detached(priority: .userInitiated) {
                InsightsPhotoLibrary.decode(data, pixels: pixels)
            }.value
        }
        // Clear arrived while this one was loading.
        guard let image, generation == self.generation else { return nil }
        entries.removeAll { $0.identity == photo.identity }
        entries.append((photo.identity, revision(), pixels, image))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        return image
    }

    func clear() {
        generation &+= 1
        entries = []
    }

    nonisolated static func decode(_ data: Data, pixels: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(pixels)),
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    // Preview fixtures draw the same invented artwork as their thumbnails, never an image file.
    static func artwork(_ identity: String) -> UIImage? {
        let renderer = ImageRenderer(content: InsightsPreviewPhoto(identity: identity).frame(width: 1_200, height: 900))
        renderer.scale = 1
        return renderer.uiImage
    }
}

// MARK: - Paging

struct InsightsPhotoPaging: Equatable {
    let count: Int
    private(set) var index: Int

    init(count: Int, start: Int) {
        self.count = max(0, count)
        index = min(max(0, start), max(0, count - 1))
    }

    var position: String { "\(index + 1) of \(count)" }

    mutating func select(_ value: Int) {
        if (0..<count).contains(value) { index = value }
    }

    static func neighbor(of index: Int, by offset: Int, count: Int) -> Int? {
        let target = index + offset
        return (0..<count).contains(index) && (0..<count).contains(target) ? target : nil
    }
}

@Observable @MainActor
final class InsightsPhotoViewerState {
    let photos: [DawarichInsights.Photo]
    private(set) var paging: InsightsPhotoPaging

    init(photos: [DawarichInsights.Photo], index: Int) {
        self.photos = photos
        paging = InsightsPhotoPaging(count: photos.count, start: index)
    }

    var photo: DawarichInsights.Photo { photos[paging.index] }
    func select(_ index: Int) { paging.select(index) }
}

// MARK: - Zoom sources

// SwiftUI thumbnails have no view of their own, so each lays this behind itself for the viewer to zoom from.
struct InsightsPhotoAnchor: UIViewRepresentable {
    let identity: String

    func makeUIView(context: Context) -> InsightsPhotoAnchorView { InsightsPhotoAnchorView() }
    func updateUIView(_ view: InsightsPhotoAnchorView, context: Context) { view.identity = identity }
}

final class InsightsPhotoAnchorView: UIView {
    var identity = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        InsightsPhotoSources.anchors.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
enum InsightsPhotoSources {
    fileprivate static let anchors = NSHashTable<InsightsPhotoAnchorView>.weakObjects()

    // The photo's thumbnail on the page now on screen; covered pages keep theirs out of the window.
    static func view(for identity: String) -> UIView? {
        anchors.allObjects.first { $0.identity == identity && $0.window != nil }
    }
}

// MARK: - Zooming page

final class InsightsPhotoZoomView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    var onTap: (() -> Void)?
    private var fitted = CGSize.zero

    var image: UIImage? {
        didSet {
            imageView.image = image
            minimumZoomScale = 1
            maximumZoomScale = 1
            zoomScale = 1
            imageView.frame = CGRect(origin: .zero, size: image?.size ?? .zero)
            contentSize = imageView.frame.size
            fitted = .zero
            setNeedsLayout()
        }
    }

    var isAtRest: Bool { zoomScale <= minimumZoomScale * 1.01 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        bouncesZoom = true
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.require(toFail: double)
        addGestureRecognizer(single)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fitted { fit() }
        // Centering the image view itself keeps pinch and double-tap anchors where UIScrollView puts them.
        imageView.frame.origin = Self.centeredOrigin(content: imageView.frame.size, bounds: bounds.size)
    }

    func resetZoom() {
        if !isAtRest { zoomScale = minimumZoomScale }
    }

    private func fit() {
        fitted = bounds.size
        guard let size = image?.size, let scales = Self.scales(image: size, bounds: bounds.size) else { return }
        minimumZoomScale = scales.minimum
        maximumZoomScale = scales.maximum
        zoomScale = scales.minimum
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        imageView.frame.origin = Self.centeredOrigin(content: imageView.frame.size, bounds: bounds.size)
    }

    @objc private func tapped() { onTap?() }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard image != nil else { return }
        if isAtRest {
            zoom(to: Self.zoomRect(around: tap.location(in: imageView), scale: Self.doubleTapScale(
                minimum: minimumZoomScale, maximum: maximumZoomScale), bounds: bounds.size), animated: true)
        } else {
            setZoomScale(minimumZoomScale, animated: true)
        }
    }

    // The whole photo fits at the minimum; the maximum reaches four times that, or one point per pixel if larger.
    static func scales(image: CGSize, bounds: CGSize) -> (minimum: CGFloat, maximum: CGFloat)? {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let minimum = min(bounds.width / image.width, bounds.height / image.height)
        return (minimum, max(minimum * 4, 1))
    }

    static func doubleTapScale(minimum: CGFloat, maximum: CGFloat) -> CGFloat { min(maximum, minimum * 2.5) }

    static func zoomRect(around point: CGPoint, scale: CGFloat, bounds: CGSize) -> CGRect {
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        return CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
    }

    static func centeredOrigin(content: CGSize, bounds: CGSize) -> CGPoint {
        CGPoint(x: max(0, (bounds.width - content.width) / 2), y: max(0, (bounds.height - content.height) / 2))
    }

    static func fittedFrame(image: CGSize, bounds: CGRect) -> CGRect? {
        guard let scale = scales(image: image, bounds: bounds.size)?.minimum else { return nil }
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}

final class InsightsPhotoPageController: UIViewController {
    let index: Int
    let photo: DawarichInsights.Photo
    let zoomView = InsightsPhotoZoomView()
    var onTap: (() -> Void)?
    var onShowOnMap: (() -> Void)?
    var onClose: (() -> Void)?
    private let library: InsightsPhotoLibrary
    private let spinner = UIActivityIndicatorView(style: .large)
    private let failure = UIStackView()
    private let badge = UIImageView(image: UIImage(systemName: "play.circle.fill"))
    private var loading = false

    init(index: Int, photo: DawarichInsights.Photo, library: InsightsPhotoLibrary) {
        self.index = index
        self.photo = photo
        self.library = library
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        zoomView.frame = view.bounds
        zoomView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        zoomView.onTap = { [weak self] in self?.onTap?() }
        zoomView.isAccessibilityElement = true
        zoomView.accessibilityTraits = .image
        zoomView.accessibilityLabel = photo.accessibilityLabel
        zoomView.accessibilityHint = photo.isVideo ? "Video still. Playback is not available." : nil
        var actions = [UIAccessibilityCustomAction(name: "Close") { [weak self] _ in self?.onClose?(); return true }]
        if photo.date != nil {
            actions.insert(UIAccessibilityCustomAction(name: "Show on Map") { [weak self] _ in
                self?.onShowOnMap?(); return true
            }, at: 0)
        }
        zoomView.accessibilityCustomActions = actions
        view.addSubview(zoomView)

        badge.tintColor = UIColor.white.withAlphaComponent(0.9)
        badge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 56, weight: .regular)
        badge.layer.shadowColor = UIColor.black.cgColor
        badge.layer.shadowOpacity = 0.35
        badge.layer.shadowRadius = 6
        badge.layer.shadowOffset = .zero
        badge.isHidden = true
        badge.isAccessibilityElement = false

        spinner.color = .white
        spinner.hidesWhenStopped = true

        let message = UILabel()
        message.text = "This photo didn’t load."
        message.font = .preferredFont(forTextStyle: .subheadline)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = UIColor.white.withAlphaComponent(0.8)
        message.textAlignment = .center
        message.numberOfLines = 0
        var configuration = UIButton.Configuration.bordered()
        configuration.title = "Retry"
        configuration.image = UIImage(systemName: "arrow.clockwise")
        configuration.imagePadding = 6
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .white
        let retry = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.load(force: true) })
        retry.accessibilityLabel = "Retry photo" + (photo.title.isEmpty ? "" : ", " + photo.title)
        failure.axis = .vertical
        failure.alignment = .center
        failure.spacing = 12
        failure.addArrangedSubview(message)
        failure.addArrangedSubview(retry)
        failure.isHidden = true

        for item in [badge, spinner, failure] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
            NSLayoutConstraint.activate([
                item.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                item.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        }
        failure.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48).isActive = true
        load(force: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // A neighbour evicted from the library while off screen decodes again as it returns.
        if zoomView.image == nil, !loading, failure.isHidden { load(force: false) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        zoomView.resetZoom()
    }

    private func load(force: Bool) {
        guard !loading else { return }
        loading = true
        failure.isHidden = true
        spinner.startAnimating()
        let pixels = InsightsPhotoLibrary.screenPixels(for: view)
        Task { [weak self, library, photo] in
            let image = await library.image(for: photo, pixels: pixels, force: force)
            guard let self else { return }
            loading = false
            spinner.stopAnimating()
            zoomView.image = image
            failure.isHidden = image != nil
            badge.isHidden = image == nil || !photo.isVideo
        }
    }
}

// MARK: - Viewer

// Full-screen pages over the list a photo was opened from. From iOS 18 it grows out of the thumbnail and UIKit's
// zoom transition owns the swipe-down dismissal; earlier systems and Reduce Motion cross-dissolve, with a drag
// that moves the page and fades the backdrop on UIKit's own frames.
final class InsightsPhotoViewerController: UIViewController, UIPageViewControllerDataSource,
                                           UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    let state: InsightsPhotoViewerState
    private let library: InsightsPhotoLibrary
    private let source: @MainActor (String) -> UIView?
    private let onShowOnMap: (HistoryPinnedPhoto) -> Void
    private let backdrop = UIView()
    private let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal,
                                             options: [.interPageSpacing: 20])
    private let topScrim = InsightsPhotoScrim(top: true)
    private let bottomScrim = InsightsPhotoScrim(top: false)
    private var bars: [UIView] = []
    private var chromeHidden = false
    private var dragsToDismiss = false
    private lazy var dismissPan = UIPanGestureRecognizer(target: self, action: #selector(dismissPanned(_:)))

    init(pin: HistoryPinnedPhoto, source: @escaping @MainActor (String) -> UIView?,
         onShowOnMap: @escaping (HistoryPinnedPhoto) -> Void) {
        state = InsightsPhotoViewerState(photos: pin.photos, index: pin.index)
        library = pin.library
        self.source = source
        self.onShowOnMap = onShowOnMap
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
        if #available(iOS 18.0, *), !UIAccessibility.isReduceMotionEnabled {
            modalPresentationStyle = .fullScreen
            let options = UIViewController.Transition.ZoomOptions()
            // Zoomed photos pan, and sideways drags page; neither may start the dismissal.
            options.interactiveDismissShouldBegin = { [weak self] context in
                guard let self else { return true }
                return self.currentPage?.zoomView.isAtRest != false && abs(context.velocity.dy) >= abs(context.velocity.dx)
            }
            options.alignmentRectProvider = { [weak self] _ in self?.photoFrame ?? .null }
            preferredTransition = .zoom(options: options) { [weak self] _ in
                guard let self else { return nil }
                return self.source(self.state.photo.identity)
            }
        } else {
            modalPresentationStyle = .overFullScreen
            modalTransitionStyle = .crossDissolve
            modalPresentationCapturesStatusBarAppearance = true
            dragsToDismiss = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    static func present(_ pin: HistoryPinnedPhoto, from anchor: UIView? = nil,
                        source: (@MainActor (String) -> UIView?)? = nil,
                        onShowOnMap: @escaping (HistoryPinnedPhoto) -> Void) -> InsightsPhotoViewerController? {
        let source = source ?? { InsightsPhotoSources.view(for: $0) }
        guard let presenter = presenter(from: anchor ?? source(pin.photo.identity)),
              !(presenter is InsightsPhotoViewerController) else { return nil }
        let viewer = InsightsPhotoViewerController(pin: pin, source: source, onShowOnMap: onShowOnMap)
        presenter.present(viewer, animated: true)
        return viewer
    }

    // Opens on `photo` within the list it was tapped in; Show on Map hands the Tracker a request carrying both.
    static func open(_ photo: DawarichInsights.Photo, in photos: [DawarichInsights.Photo], model: DawarichInsightsModel,
                     onNavigate: @escaping (HistoryNavigationRequest) -> Void) {
        guard let index = photos.firstIndex(where: { $0.identity == photo.identity }),
              let pin = HistoryPinnedPhoto(photos: photos, index: index, library: model.photoLibrary) else { return }
        present(pin) { pin in
            if let request = HistoryNavigationRequest.photo(pin) { onNavigate(request) }
        }
    }

    private static func presenter(from view: UIView?) -> UIViewController? {
        let window = view?.window ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.windows.first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    override var prefersStatusBarHidden: Bool { chromeHidden }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    var currentPage: InsightsPhotoPageController? { pager.viewControllers?.first as? InsightsPhotoPageController }

    private var photoFrame: CGRect? {
        guard let size = currentPage?.zoomView.image?.size else { return nil }
        return InsightsPhotoZoomView.fittedFrame(image: size, bounds: view.bounds)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true
        backdrop.backgroundColor = .black
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        pager.dataSource = self
        pager.delegate = self
        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        show(state.paging.index, animated: false)

        for scrim in [topScrim, bottomScrim] {
            scrim.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(scrim)
        }
        let top = host(InsightsPhotoTopBar(state: state, close: { [weak self] in self?.close() }))
        let bottom = host(InsightsPhotoBottomBar(state: state, showOnMap: { [weak self] in self?.showOnMap() }))
        bars = [top, bottom, topScrim, bottomScrim]
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            bottom.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topScrim.topAnchor.constraint(equalTo: view.topAnchor),
            topScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topScrim.bottomAnchor.constraint(equalTo: top.bottomAnchor, constant: 36),
            bottomScrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomScrim.topAnchor.constraint(equalTo: bottom.topAnchor, constant: -36),
        ])
        if dragsToDismiss {
            dismissPan.delegate = self
            pager.view.addGestureRecognizer(dismissPan)
        }
    }

    private func host<Content: View>(_ content: Content) -> UIView {
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        return host.view
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    // MARK: Pages

    func show(_ index: Int, animated: Bool) {
        guard let page = page(at: index) else { return }
        let forward = index >= state.paging.index
        state.select(index)
        pager.setViewControllers([page], direction: forward ? .forward : .reverse, animated: animated)
    }

    func page(at index: Int?) -> InsightsPhotoPageController? {
        guard let index, state.photos.indices.contains(index) else { return nil }
        let page = InsightsPhotoPageController(index: index, photo: state.photos[index], library: library)
        page.onTap = { [weak self] in self?.toggleChrome() }
        page.onShowOnMap = { [weak self] in self?.showOnMap() }
        page.onClose = { [weak self] in self?.close() }
        // Neighbours decode before they slide in.
        page.loadViewIfNeeded()
        return page
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? InsightsPhotoPageController else { return nil }
        return self.page(at: InsightsPhotoPaging.neighbor(of: page.index, by: -1, count: state.photos.count))
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? InsightsPhotoPageController else { return nil }
        return self.page(at: InsightsPhotoPaging.neighbor(of: page.index, by: 1, count: state.photos.count))
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        if completed, let page = currentPage { state.select(page.index) }
    }

    // MARK: Actions

    private func toggleChrome() {
        // VoiceOver reaches Close and Show on Map through the bars.
        guard chromeHidden || !UIAccessibility.isVoiceOverRunning else { return }
        chromeHidden.toggle()
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.bars.forEach { $0.alpha = self.chromeHidden ? 0 : 1 }
            self.setNeedsStatusBarAppearanceUpdate()
        }
    }

    func close() { dismiss(animated: true) }

    func showOnMap() {
        guard let pin = HistoryPinnedPhoto(photos: state.photos, index: state.paging.index, library: library),
              pin.photo.date != nil else { return }
        dismiss(animated: true) { [onShowOnMap] in onShowOnMap(pin) }
    }

    // MARK: Drag to dismiss

    static func dismissProgress(translation: CGFloat, height: CGFloat) -> CGFloat {
        min(1, max(0, translation / max(1, height * 0.5)))
    }

    static func dismisses(translation: CGFloat, velocity: CGFloat, height: CGFloat) -> Bool {
        translation > height * 0.18 || (velocity > 900 && translation > 0)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan else { return true }
        let velocity = dismissPan.velocity(in: view)
        return currentPage?.zoomView.isAtRest != false && velocity.y > abs(velocity.x)
    }

    // Paging and photo panning wait until this drag has declined, so a downward drag moves only the page.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === dismissPan && other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    @objc private func dismissPanned(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: view).y
        switch pan.state {
        case .changed:
            let progress = Self.dismissProgress(translation: translation, height: view.bounds.height)
            let scale = 1 - progress * 0.2
            pager.view.transform = CGAffineTransform(translationX: 0, y: translation >= 0 ? translation : translation * 0.25)
                .scaledBy(x: scale, y: scale)
            backdrop.alpha = 1 - progress * 0.85
            if !chromeHidden { bars.forEach { $0.alpha = max(0, 1 - progress * 3) } }
        case .ended where Self.dismisses(translation: translation, velocity: pan.velocity(in: view).y,
                                         height: view.bounds.height):
            close()
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.pager.view.transform = .identity
                self.backdrop.alpha = 1
                if !self.chromeHidden { self.bars.forEach { $0.alpha = 1 } }
            }
        default: break
        }
    }
}

private final class InsightsPhotoScrim: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    init(top: Bool) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        let dark = UIColor.black.withAlphaComponent(0.55).cgColor, clear = UIColor.black.withAlphaComponent(0).cgColor
        (layer as? CAGradientLayer)?.colors = top ? [dark, clear] : [clear, dark]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private struct InsightsPhotoTopBar: View {
    let state: InsightsPhotoViewerState
    let close: () -> Void

    var body: some View {
        let photo = state.photo
        HStack(spacing: 10) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassCapsule()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("wherewolf.photo.close")
            VStack(spacing: 1) {
                Text(photo.title.isEmpty ? photo.when : photo.title).font(.headline)
                if !photo.title.isEmpty {
                    Text(photo.when).font(.subheadline).opacity(0.8)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Text(state.paging.position).font(.subheadline.weight(.semibold)).monospacedDigit()
                .fixedSize().frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Photo \(state.paging.position)")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, MapChrome.edge).padding(.vertical, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

private struct InsightsPhotoBottomBar: View {
    let state: InsightsPhotoViewerState
    let showOnMap: () -> Void

    var body: some View {
        let photo = state.photo
        VStack(spacing: 10) {
            if photo.isVideo {
                Label("Video — still only", systemImage: "video.fill").font(.footnote).foregroundStyle(.white.opacity(0.85))
            }
            Button(action: showOnMap) {
                Label("Show on Map", systemImage: "map.fill").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .glassButtonStyle(prominent: true, tint: .blue)
            .controlSize(.large)
            .disabled(photo.date == nil)
            .accessibilityHint("Shows where you were in Tracker.")
            .accessibilityIdentifier("wherewolf.photo.map")
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

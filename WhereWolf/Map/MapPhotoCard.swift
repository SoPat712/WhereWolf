import SwiftUI
import UIKit

// The photo opened from Insights, pinned at the Tracker map's top left until Live. Camera fits leave it out of
// their clear rect: following keeps the marker mid-screen, and an overview's corner under the card costs less
// than shrinking every fit.
struct MapPhotoCard: UIViewRepresentable {
    let pin: HistoryPinnedPhoto
    let onOpen: (UIView) -> Void
    let onClose: () -> Void

    func makeUIView(context: Context) -> MapPhotoCardView { MapPhotoCardView() }

    func updateUIView(_ view: MapPhotoCardView, context: Context) {
        view.onOpen = onOpen
        view.onClose = onClose
        view.show(pin)
    }
}

final class MapPhotoCardView: UIView {
    static let identifier = "wherewolf.map.photo"
    static let cornerRadius: CGFloat = 16
    var onOpen: ((UIView) -> Void)?
    var onClose: (() -> Void)?
    let card = UIControl()
    let closeButton = UIButton(type: .custom)
    private let content = UIView()
    private let clip = UIView()
    private let imageView = UIImageView()
    private let placeholder = UIImageView(image: UIImage(systemName: "photo"))
    private let caption = UILabel()
    private let captionBackground = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let badge = UIImageView(image: UIImage(systemName: "play.fill"))
    private let closeGlyph = UIImageView(image: UIImage(systemName: "xmark.circle.fill"))
    private var pin: HistoryPinnedPhoto?
    private var aspect: CGFloat = 1
    private var entered = false
    private var task: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = Self.identifier
        addSubview(content)
        content.addSubview(card)
        content.addSubview(closeButton)

        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.22
        card.layer.shadowRadius = 8
        card.layer.shadowOffset = CGSize(width: 0, height: 3)
        card.isAccessibilityElement = true
        card.accessibilityTraits = [.button, .image]
        card.accessibilityHint = "Opens the photo."
        card.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Remove from Map") { [weak self] _ in
            self?.onClose?()
            return true
        }]
        card.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onOpen?(self.card)
        }, for: .touchUpInside)
        card.addAction(UIAction { [weak self] _ in self?.clip.alpha = 0.85 }, for: [.touchDown, .touchDragEnter])
        card.addAction(UIAction { [weak self] _ in self?.clip.alpha = 1 },
                       for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])

        clip.isUserInteractionEnabled = false
        clip.backgroundColor = .secondarySystemBackground
        clip.layer.cornerRadius = Self.cornerRadius
        clip.layer.cornerCurve = .continuous
        clip.layer.masksToBounds = true
        clip.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor
        card.addSubview(clip)

        placeholder.tintColor = .tertiaryLabel
        placeholder.contentMode = .center
        placeholder.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title3)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        clip.addSubview(placeholder)
        clip.addSubview(imageView)

        caption.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .semibold))
        caption.adjustsFontForContentSizeCategory = true
        caption.maximumContentSizeCategory = .extraExtraLarge
        caption.adjustsFontSizeToFitWidth = true
        caption.minimumScaleFactor = 0.7
        caption.textColor = .white
        captionBackground.layer.masksToBounds = true
        captionBackground.contentView.addSubview(caption)
        clip.addSubview(captionBackground)

        badge.tintColor = .white
        badge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        badge.contentMode = .center
        badge.layer.shadowColor = UIColor.black.cgColor
        badge.layer.shadowOpacity = 0.4
        badge.layer.shadowRadius = 2
        badge.layer.shadowOffset = .zero
        clip.addSubview(badge)

        closeGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, UIColor.black.withAlphaComponent(0.55)]))
        closeGlyph.contentMode = .center
        clip.addSubview(closeGlyph)
        closeButton.accessibilityLabel = "Remove Photo from Map"
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        accessibilityElements = [card, closeButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func caption(for photo: DawarichInsights.Photo, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = photo.date else { return photo.day }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }

    func show(_ pin: HistoryPinnedPhoto) {
        guard pin != self.pin else { return }
        self.pin = pin
        let photo = pin.photo
        card.accessibilityLabel = photo.accessibilityLabel
        caption.text = Self.caption(for: photo)
        badge.isHidden = !photo.isVideo
        task?.cancel()
        task = nil
        if let image = pin.library.cached(photo, pixels: InsightsPhotoLibrary.cardPixels) {
            set(image, animated: false)
        } else {
            imageView.image = nil
            aspect = photo.orientation == .portrait ? 3.0 / 4 : photo.orientation == .landscape ? 4.0 / 3 : 1
            task = Task { [weak self] in
                let image = await pin.library.image(for: photo, pixels: InsightsPhotoLibrary.cardPixels)
                guard let self, !Task.isCancelled, self.pin == pin, let image else { return }
                self.set(image, animated: true)
            }
        }
        setNeedsLayout()
    }

    private func set(_ image: UIImage, animated: Bool) {
        aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
        let update = {
            self.imageView.image = image
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
        guard animated, window != nil else { update(); return }
        UIView.transition(with: card, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: update)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = MapChrome.photoCardSize(aspect: aspect)
        content.bounds = bounds
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
        card.frame = CGRect(origin: .zero, size: size)
        card.layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: Self.cornerRadius).cgPath
        clip.frame = card.bounds
        clip.layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        imageView.frame = clip.bounds
        placeholder.frame = clip.bounds
        closeGlyph.frame = CGRect(x: size.width - 30, y: 4, width: 26, height: 26)
        closeButton.frame = CGRect(x: size.width - 44, y: 0, width: 44, height: 44)
        badge.frame = CGRect(x: size.width - 24, y: size.height - 24, width: 18, height: 18)
        let text = caption.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 20))
        let height = ceil(text.height) + 6
        let width = min(ceil(text.width) + 14, size.width - 12 - (badge.isHidden ? 0 : 20))
        captionBackground.frame = CGRect(x: 6, y: size.height - height - 6, width: width, height: height)
        captionBackground.layer.cornerRadius = height / 2
        caption.frame = captionBackground.bounds.insetBy(dx: 7, dy: 0)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !entered else { return }
        entered = true
        content.alpha = 0
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { self.content.alpha = 1 }
            return
        }
        content.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0,
                       options: .allowUserInteraction) {
            self.content.alpha = 1
            self.content.transform = .identity
        }
    }

    // Only the card's own shape takes touches; the rest of its box belongs to the map.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        UIBezierPath(roundedRect: card.frame, cornerRadius: Self.cornerRadius).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        return super.hitTest(point, with: event)
    }
}

import UIKit

// The one drawing of the timeline: a time bubble on a fixed needle, a lane of stays and movement (or a bar per
// day, month or year), and a row of times and dates. Everything in the lane belongs to a moment and scrolls with
// it; nothing is held at an edge, and the ends fade so nothing is cut there either.
final class HistoryTimelineTrack: UIView {
    static let height: CGFloat = 84
    static let bubbleHeight: CGFloat = 20
    static let lane = (top: CGFloat(24), height: CGFloat(36))
    static let labelTop: CGFloat = 67
    static let edgeFade: CGFloat = 14
    static let tripLimit = 8
    static let arrivalFadeDuration: TimeInterval = 0.22

    var tickCount = 0
    var pointCount = 0
    var position: Double = 0
    var scale = HistoryRulerCoarseDrag.Scale()
    var detents = HistoryRulerCoarseDrag.Detents(tickCount: 1, rulerWidth: 350)
    var snappedStop: Int?
    var highlight: ClosedRange<Int>?
    var interval: TimeInterval?
    var levels = HistoryRulerLevels()
    var drawTime: TimeInterval = 0
    var trips: [ClosedRange<Date>] = []
    var needleTime = Date()
    var mapping: HistoryRulerAxis.Mapping {
        landmarks?.rulerAxis.mapping(pointsPerBar: scale.pointsPerTick, pointCount: tickCount, interval: interval)
            ?? .init(pointCount: tickCount)
    }
    private(set) var hitTargets: [HistoryRulerHitTarget] = []
    var onHitTargetsChanged: (() -> Void)?
    var landmarks: HistoryLandmarks? {
        didSet {
            guard oldValue !== landmarks else { return }
            labelLevel = nil
        }
    }
    private var knownServerDays: Set<Date>?
    private var labelLevel: Int?
    private var widths: [String: CGFloat] = [:]
    private var icons: [String: UIImage] = [:]
    private let labelFont = UIFont.systemFont(ofSize: 11, weight: .medium)
    private let strongFont = UIFont.systemFont(ofSize: 11, weight: .bold)
    private let nameFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
    private let bubbleFont = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    // MARK: Arrivals

    // Downloaded days change from empty or pale marks to full ones. A resting track dissolves between the two drawings;
    // one in motion just draws the new marks.
    func prepareArrivals(_ days: Set<Date>, active: Bool, reduceMotion: Bool) {
        let added = knownServerDays.map { !days.subtracting($0).isEmpty } ?? false
        knownServerDays = days
        if reduceMotion { finishArrival() }
        guard added, active, !reduceMotion, window != nil else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Self.arrivalFadeDuration
        layer.add(fade, forKey: kCATransition)
    }

    // Core Animation files every CATransition under its own key, whatever key it is added with.
    func finishArrival() { if layer.animation(forKey: kCATransition) != nil { layer.removeAnimation(forKey: kCATransition) } }

    // MARK: Geometry

    // One drawing asks for hundreds of places at one scale and needle.
    private var drawn: (mapping: HistoryRulerAxis.Mapping, needle: Double)?

    private func x(at index: Double) -> CGFloat {
        let (mapping, needle) = drawn ?? { ($0, $0.reverseCoordinate(at: position)) }(self.mapping)
        let index = min(Double(max(0, pointCount - 1)), max(0, index))
        return bounds.midX + scale.screenOffset(of: Double(tickCount) - mapping.coordinate(at: index), at: needle)
    }

    private func x(at index: Int) -> CGFloat { x(at: Double(index)) }

    var laneFrame: CGRect { CGRect(x: 0, y: Self.lane.top, width: bounds.width, height: Self.lane.height) }

    private var pixelsPerDay: Double {
        HistoryRulerLevels.pixelsPerDay(secondsPerBar: (interval ?? 0) * scale.pointsPerTick, spacing: scale.spacing)
    }

    private struct Window {
        let range: ClosedRange<Double>
        let barRange: ClosedRange<Double>
        let axisPosition: Double
    }

    private func visibleWindow() -> Window {
        let mapping = mapping
        let selected = mapping.coordinate(at: Double(tickCount) - position)
        let halfWindow = Double((bounds.width / 2 + 100) / scale.spacing) * scale.pointsPerTick
        let maximum = Double(max(0, tickCount - 1))
        let lower = min(maximum, max(0, mapping.index(at: selected - halfWindow)))
        let range = lower...min(maximum, max(lower, mapping.index(at: selected + halfWindow)))
        let axisPosition = mapping.reverseCoordinate(at: position)
        let firstBar = min(Double(tickCount), max(0, axisPosition - halfWindow))
        let barRange = firstBar...min(Double(tickCount), max(firstBar, axisPosition + halfWindow))
        return Window(range: range, barRange: barRange, axisPosition: axisPosition)
    }

    private func stretch(_ range: ClosedRange<Int>, title: String) -> HistoryRulerStretch {
        let timeRange: ClosedRange<Date>? = landmarks.map {
            $0.rulerTimestamp(at: range.lowerBound)...$0.rulerTimestamp(at: range.upperBound)
        }
        return .init(range: Double(range.lowerBound)...Double(range.upperBound), title: title, timeRange: timeRange)
    }

    private func stretch(_ stop: HistoryStop) -> HistoryRulerStretch {
        .init(range: Double(stop.id)...Double(stop.end), title: stop.title,
              timeRange: stop.arrival.addingTimeInterval(-1_200)...stop.departure.addingTimeInterval(1_200))
    }

    @discardableResult
    private func measure(_ text: String, font: UIFont) -> CGFloat {
        let key = "\(font.pointSize)|\(font === strongFont ? 1 : 0)|\(text)"
        if let width = widths[key] { return width }
        if widths.count >= 256 { widths.removeAll(keepingCapacity: true) }
        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        widths[key] = width
        return width
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        var targets: [HistoryRulerHitTarget] = []
        defer { if hitTargets != targets { hitTargets = targets; onHitTargetsChanged?() } }
        guard pointCount > 0, let landmarks else { drawEmpty(context); return }
        let mapping = mapping
        drawn = (mapping, mapping.reverseCoordinate(at: position))
        defer { drawn = nil }
        let window = visibleWindow()
        let layers = levels.layers(now: drawTime)
        if let current = layers.last, current.level <= .stops, layers.allSatisfy({ $0.level <= .stops }) {
            // The two fine levels are one drawing; only the marks of single points come and go between them.
            let ticks = current.level == .points ? current.alpha : layers.count > 1 ? 1 - current.alpha : 0
            drawStays(window, landmarks: landmarks, context: context, ticks: CGFloat(ticks), labels: true, targets: &targets)
        } else {
            for layer in layers {
                context.saveGState()
                context.setAlpha(CGFloat(layer.alpha))
                switch layer.level {
                case .points, .stops:
                    drawStays(window, landmarks: landmarks, context: context, ticks: layer.level == .points ? 1 : 0,
                              labels: layer.labels, targets: &targets)
                case .days: drawDays(window, landmarks: landmarks, context: context, labels: layer.labels, targets: &targets)
                case .months:
                    drawPeriods(landmarks.monthCells, frame: .month, window: window, landmarks: landmarks, context: context,
                                labels: layer.labels, targets: &targets)
                case .years:
                    drawPeriods(landmarks.yearCells, frame: .year, window: window, landmarks: landmarks, context: context,
                                labels: layer.labels, targets: &targets)
                }
                context.restoreGState()
            }
        }
        fadeEdges(context)
        drawNeedle(level: levels.current ?? .points)
    }

    private func fadeEdges(_ context: CGContext) {
        guard bounds.width > Self.edgeFade * 4,
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                  colors: [UIColor.black.cgColor, UIColor.clear.cgColor] as CFArray, locations: [0, 1]) else { return }
        context.saveGState()
        context.setBlendMode(.destinationOut)
        for (edge, inner) in [(CGFloat(0), Self.edgeFade), (bounds.width, bounds.width - Self.edgeFade)] {
            context.saveGState()
            context.clip(to: CGRect(x: min(edge, inner), y: 0, width: Self.edgeFade, height: bounds.height))
            context.drawLinearGradient(gradient, start: CGPoint(x: edge, y: 0), end: CGPoint(x: inner, y: 0), options: [])
            context.restoreGState()
        }
        context.restoreGState()
    }

    private func drawNeedle(level: HistoryRulerLevel) {
        let text = bubbleText(level: level)
        let width = measure(text, font: bubbleFont) + 18
        let bubble = CGRect(x: bounds.midX - width / 2, y: 0, width: width, height: Self.bubbleHeight)
        UIColor.systemBlue.setFill()
        UIBezierPath(roundedRect: CGRect(x: bounds.midX - 1.5, y: Self.bubbleHeight - 4, width: 3,
                                         height: laneFrame.maxY + 3 - Self.bubbleHeight + 4), cornerRadius: 1.5).fill()
        UIBezierPath(roundedRect: bubble, cornerRadius: Self.bubbleHeight / 2).fill()
        (text as NSString).draw(at: CGPoint(x: bubble.minX + 9, y: bubble.midY - bubbleFont.lineHeight / 2),
                                withAttributes: [.font: bubbleFont, .foregroundColor: UIColor.white])
    }

    // The date is in the row above, so a day shows the time alone; longer stretches add the day.
    private struct BubbleKey: Equatable { let minute: Int; let kind: Int; let locale: Locale; let zone: TimeZone }
    private var bubbleCache: (key: BubbleKey, text: String)?

    func bubbleText(level: HistoryRulerLevel) -> String {
        guard position > 0 else { return "Now" }
        let kind = level <= .stops ? 0 : level == .days ? 1 : 2
        let key = BubbleKey(minute: Int(floor(needleTime.timeIntervalSince1970 / 60)), kind: kind, locale: .current, zone: .current)
        if let bubbleCache, bubbleCache.key == key { return bubbleCache.text }
        let formatter = kind == 0 ? timeFormatter : kind == 1 ? weekdayTimeFormatter : monthDayFormatter
        let text = formatter.string(from: needleTime)
        bubbleCache = (key, text)
        return text
    }

    // MARK: Stays and movement

    private struct Cut { let left: CGFloat; let right: CGFloat }

    private func drawStays(_ window: Window, landmarks: HistoryLandmarks, context: CGContext, ticks: CGFloat, labels: Bool,
                           targets: inout [HistoryRulerHitTarget]) {
        let range = window.range, lane = laneFrame, width = bounds.width
        if let trip = highlight, trip.lowerBound <= Int(range.upperBound), trip.upperBound >= Int(range.lowerBound) {
            let left = max(-20, x(at: trip.lowerBound) - 4), right = min(width + 20, x(at: trip.upperBound) + 4)
            if right - left >= 1 {
                let frame = CGRect(x: left, y: lane.minY - 2, width: right - left, height: lane.height + 4)
                UIColor.systemRed.withAlphaComponent(0.22).setFill()
                UIBezierPath(roundedRect: frame, cornerRadius: min(12, frame.width / 2)).fill()
                targets.append(.init(frame: frame, stretch: stretch(trip, title: "trip"), priority: 2))
            }
        }
        let coarseDays = landmarks.isServerRuler && (interval ?? 0) * scale.pointsPerTick >= 86_400
        let stops = coarseDays ? [] : landmarks.visibleStops(in: range).filter { $0.departure.timeIntervalSince($0.arrival) >= 300 }
        var cuts: [Cut] = []

        // Days the server holds and this phone has not downloaded: one pale block, or the server's own stays, paler.
        for day in landmarks.visibleLoadingDays(in: range) {
            let left = max(-20, x(at: day.range.lowerBound)), right = min(width + 20, x(at: day.range.upperBound))
            guard right - left >= 1 else { continue }
            cuts.append(Cut(left: left, right: right))
            let bare = !stops.contains { Double($0.end) >= day.range.lowerBound && Double($0.id) <= day.range.upperBound }
            guard bare, right - left >= 10 else { continue }
            let frame = CGRect(x: x(at: day.range.lowerBound) + 2, y: lane.minY,
                               width: x(at: day.range.upperBound) - x(at: day.range.lowerBound) - 4, height: lane.height)
            block(frame, alpha: 0.06)
            drawCentered(day.label, symbol: day.isOnServer ? "icloud" : nil, in: frame)
        }

        // Dashes where nothing was recorded, blue where a flight explains it.
        let gaps = landmarks.visibleGaps(in: range).filter { $0.index < pointCount }
        func dash(_ indices: ClosedRange<Int>, title: String, color: UIColor) {
            let from = x(at: indices.lowerBound), to = x(at: indices.upperBound)
            let span = max(6, to - from), left = (from + to - span) / 2
            cuts.append(Cut(left: left, right: left + span))
            let dashes = UIBezierPath()
            dashes.move(to: CGPoint(x: max(-20, left + 1), y: lane.midY))
            dashes.addLine(to: CGPoint(x: min(width + 20, left + span - 1), y: lane.midY))
            dashes.lineWidth = 3
            // Dashes belong to the time they cover, also where the stretch begins off the edge.
            dashes.setLineDash([3, 3], count: 2, phase: max(0, -20 - left - 1).truncatingRemainder(dividingBy: 6))
            color.setStroke()
            dashes.stroke()
            targets.append(.init(frame: CGRect(x: left, y: lane.minY, width: span, height: lane.height),
                                 stretch: stretch(indices, title: title), priority: 3))
        }
        for gap in gaps {
            dash((gap.index - 1)...gap.index, title: gap.title, color: gap.flight == nil ? .tertiaryLabel : .systemBlue)
        }
        for empty in landmarks.visibleEmptyRanges(in: range) { dash(empty, title: "No data", color: .tertiaryLabel) }

        let needle = Double(tickCount) - position
        var placed: [(stop: HistoryStop, frame: CGRect)] = []
        for stop in stops {
            var left = x(at: stop.id), right = x(at: stop.end)
            if right - left < 24 { let middle = (left + right) / 2; left = middle - 12; right = middle + 12 }
            if let last = placed.last, left < last.frame.maxX + 2 { left = last.frame.maxX + 2 }
            guard right - left >= 8, right >= -20, left <= width + 20 else { continue }
            placed.append((stop, CGRect(x: left, y: lane.minY, width: right - left, height: lane.height)))
            cuts.append(Cut(left: left - 2, right: right + 2))
        }

        drawMovement(between: cuts)
        if ticks > 0 { drawTicks(window, landmarks: landmarks, context: context, alpha: ticks) }
        for (stop, frame) in placed {
            let known = landmarks.loadingDay(at: Double(stop.id)) == nil
            let selected = needle >= Double(stop.id) && (needle <= Double(stop.end) || position <= 0 && stop.end >= pointCount - 1)
            drawStay(stop, in: frame, known: known, fill: snappedStop == stop.id ? 0.3 : selected ? 0.2 : 0.12)
            targets.append(.init(frame: frame, stretch: stretch(stop), priority: 1))
        }
        drawTrips(range, landmarks: landmarks)
        if labels { drawTimes(in: range, gaps: gaps, landmarks: landmarks, context: context, targets: &targets) }
    }

    // One blue line from the first fix to the newest, open wherever something else explains the time.
    private func drawMovement(between cuts: [Cut]) {
        let left = max(-20, x(at: 0)), right = min(bounds.width + 20, x(at: max(0, pointCount - 1)))
        UIColor.systemBlue.setFill()
        var edge = left
        func line(to end: CGFloat) {
            let end = min(end, right)
            guard end - edge >= 1 else { return }
            UIBezierPath(roundedRect: CGRect(x: edge, y: laneFrame.midY - 1.5, width: end - edge, height: 3), cornerRadius: 1.5).fill()
        }
        for cut in cuts.sorted(by: { $0.left < $1.left }) {
            line(to: cut.left)
            edge = max(edge, cut.right)
        }
        line(to: right)
        let start = x(at: 0)
        if start > -4, start < bounds.width + 4 {
            UIBezierPath(ovalIn: CGRect(x: start - 4, y: laneFrame.midY - 4, width: 8, height: 8)).fill()
        }
    }

    // At the finest scale each mark is one recorded point, so a long stay still shows the track moving.
    private func drawTicks(_ window: Window, landmarks: HistoryLandmarks, context: CGContext, alpha: CGFloat) {
        let baseline = laneFrame.maxY - 3
        let newest = x(at: pointCount - 1) + 0.5
        context.setLineWidth(1)
        for bar in detents.bracket(at: scale.pointsPerTick).bars(in: window.barRange) {
            let x = bounds.midX + scale.screenOffset(of: bar.position, at: window.axisPosition)
            guard x <= newest else { continue }
            let major = CGFloat(bar.majorAlpha / bar.alpha)
            let strength = max(0.22 * bar.alpha, 0.4 * bar.majorAlpha)
            context.setStrokeColor(UIColor.label.withAlphaComponent(CGFloat(strength) * alpha).cgColor)
            context.move(to: CGPoint(x: x, y: baseline - 4 - 3 * major))
            context.addLine(to: CGPoint(x: x, y: baseline))
            context.strokePath()
        }
    }

    private func block(_ frame: CGRect, alpha: CGFloat) {
        UIColor.label.withAlphaComponent(alpha).setFill()
        UIBezierPath(roundedRect: frame, cornerRadius: min(11, frame.width / 2)).fill()
    }

    private func drawStay(_ stop: HistoryStop, in frame: CGRect, known: Bool, fill: CGFloat) {
        block(frame, alpha: known ? fill : fill / 2)
        let color = UIColor(WifiPlace.tint(for: stop.color)), side: CGFloat = 22
        guard frame.width >= side + 2 else {
            let dot = min(8, frame.width - 2)
            color.withAlphaComponent(known ? 1 : 0.5).setFill()
            UIBezierPath(ovalIn: CGRect(x: frame.midX - dot / 2, y: frame.midY - dot / 2, width: dot, height: dot)).fill()
            return
        }
        // At the arrival, where it scrolls with the stay; centered while the stay has room for nothing else. A stay with
        // room for its name twice has it at the departure too, so either end of a night at home says whose it is.
        let lone = frame.width < side + 30, name = measure(stop.title, font: nameFont)
        let tag = side + 6 + name
        drawIcon(stop, in: CGRect(x: lone ? frame.midX - side / 2 : frame.minX + 7, y: frame.midY - side / 2, width: side, height: side), known: known)
        guard !lone else { return }
        drawName(stop.title, at: frame.minX + 7 + side + 6, room: frame.width - side - 21, width: name, in: frame, known: known)
        guard frame.width >= tag * 2 + 60 else { return }
        let end = frame.maxX - 10 - tag
        drawIcon(stop, in: CGRect(x: end, y: frame.midY - side / 2, width: side, height: side), known: known)
        drawName(stop.title, at: end + side + 6, room: name, width: name, in: frame, known: known)
    }

    private func drawName(_ name: String, at x: CGFloat, room: CGFloat, width: CGFloat, in frame: CGRect, known: Bool) {
        guard room >= min(width, 44), x < bounds.width, x + width > 0 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (name as NSString).draw(in: CGRect(x: x, y: frame.midY - nameFont.lineHeight / 2, width: room, height: ceil(nameFont.lineHeight)),
            withAttributes: [.font: nameFont, .foregroundColor: known ? UIColor.label : .secondaryLabel, .paragraphStyle: paragraph])
    }

    private func drawIcon(_ stop: HistoryStop, in frame: CGRect, known: Bool) {
        guard frame.maxX > 0, frame.minX < bounds.width else { return }
        let color = UIColor(WifiPlace.tint(for: stop.color))
        color.withAlphaComponent(known ? 1 : 0.45).setFill()
        UIBezierPath(ovalIn: frame).fill()
        guard let image = symbol(stop.symbol, size: 11, color: .white) else { return }
        let fit = min(1, 14 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        image.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height))
    }

    private func symbol(_ name: String, size: CGFloat, color: UIColor) -> UIImage? {
        let key = "\(name)|\(size)|\(color.hash)"
        if let image = icons[key] { return image }
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
        if icons.count >= 64 { icons.removeAll(keepingCapacity: true) }
        icons[key] = image
        return image
    }

    private func drawCentered(_ text: String, symbol name: String?, in frame: CGRect) {
        let image = name.flatMap { symbol($0, size: 11, color: .secondaryLabel) }
        let width = measure(text, font: labelFont) + (image.map { $0.size.width + 5 } ?? 0)
        guard frame.width >= width + 16 else { return }
        var x = frame.midX - width / 2
        if let image {
            image.draw(at: CGPoint(x: x, y: frame.midY - image.size.height / 2))
            x += image.size.width + 5
        }
        (text as NSString).draw(at: CGPoint(x: x, y: frame.midY - labelFont.lineHeight / 2),
                                withAttributes: [.font: labelFont, .foregroundColor: UIColor.secondaryLabel])
    }

    // Recorded trips underline the lane while they are few enough to find one by; an automation that starts a trip
    // for every drive would underline all of it.
    private func drawTrips(_ range: ClosedRange<Double>, landmarks: HistoryLandmarks) {
        guard !trips.isEmpty else { return }
        let from = landmarks.rulerTimestamp(at: Int(range.lowerBound)), to = landmarks.rulerTimestamp(at: Int(range.upperBound.rounded(.up)))
        let shown = trips.filter { $0.upperBound > from && $0.lowerBound < to }
        guard !shown.isEmpty, shown.count <= Self.tripLimit else { return }
        UIColor.systemRed.setFill()
        for trip in shown {
            let a = x(at: landmarks.rulerIndex(at: trip.lowerBound)), b = x(at: landmarks.rulerIndex(at: trip.upperBound))
            let width = max(4, b - a), left = (a + b - width) / 2
            UIBezierPath(roundedRect: CGRect(x: left, y: laneFrame.maxY + 2, width: width, height: 2.5), cornerRadius: 1.25).fill()
        }
    }

    // MARK: Bars

    private struct Bar {
        let range: ClosedRange<Double>
        let share: CGFloat
        let selected: Bool
        let filled: Bool
        // Time is missing from it.
        let broken: Bool
        let stretch: HistoryRulerStretch
    }

    private func draw(_ bar: Bar) -> CGRect? {
        let left = x(at: bar.range.lowerBound), right = x(at: bar.range.upperBound), width = right - left
        guard right >= -20, left <= bounds.width + 20, width >= 1 else { return nil }
        let gap = min(6, max(0.5, width * 0.14)), lane = laneFrame
        let height = max(3, lane.height * bar.share)
        let frame = CGRect(x: left + gap, y: lane.maxY - height, width: max(1, width - gap * 2), height: height)
        let radius = min(4, frame.width / 2, frame.height / 2)
        UIColor.label.withAlphaComponent(bar.filled ? bar.selected ? 1 : 0.42 : bar.selected ? 0.5 : 0.18).setFill()
        UIBezierPath(roundedRect: frame, cornerRadius: radius).fill()
        if bar.filled, bar.broken, height >= 12, frame.width >= 4, let context = UIGraphicsGetCurrentContext() {
            context.clear(CGRect(x: frame.minX - 1, y: frame.maxY - 7, width: frame.width + 2, height: 2))
        }
        return CGRect(x: left, y: lane.minY - 4, width: width, height: bounds.height - lane.minY + 4)
    }

    private struct BarLabel {
        let text: String
        let center: CGFloat
        let strong: Bool
        let priority: HistoryRulerLabelLayout.Priority
    }

    private func draw(_ labels: [BarLabel]) {
        let candidates = labels.indices.map { index -> HistoryRulerLabelLayout.Candidate in
            let label = labels[index], width = measure(label.text, font: label.strong ? strongFont : labelFont)
            return .init(id: index, priority: label.priority, frame: CGRect(x: label.center - width / 2, y: Self.labelTop, width: width, height: 14))
        }
        for placement in HistoryRulerLabelLayout.resolve(candidates) {
            let label = labels[placement.id]
            (label.text as NSString).draw(at: placement.frame.origin,
                withAttributes: [.font: label.strong ? strongFont : labelFont, .foregroundColor: label.strong ? UIColor.label : .secondaryLabel])
        }
    }

    private func drawDays(_ window: Window, landmarks: HistoryLandmarks, context: CGContext, labels: Bool,
                          targets: inout [HistoryRulerHitTarget]) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: position > 0 ? needleTime : landmarks.dayCells.last?.day ?? Date())
        // Every day has a name while each has room for it; a month names its weeks.
        let roomy = pixelsPerDay >= 30
        var names: [BarLabel] = []
        for cell in landmarks.visibleDayCells(in: window.range) {
            let selected = cell.day == today
            let stretch = landmarks.stretch(frame: .day, at: cell.day.addingTimeInterval(43_200))
                ?? .init(range: cell.range, title: "Day", timeRange: cell.day...cell.day.addingTimeInterval(86_400), frame: .day)
            let share = HistoryRulerCells.share(distance: cell.distance, farthest: landmarks.dayScale, floor: 20_000)
            guard let frame = draw(Bar(range: cell.range, share: CGFloat(share), selected: selected, filled: cell.state == .loaded,
                                       broken: cell.hasGap, stretch: stretch)) else { continue }
            targets.append(.init(frame: frame, stretch: stretch, priority: 1))
            guard labels else { continue }
            let number = calendar.component(.day, from: cell.day), weekday = calendar.component(.weekday, from: cell.day)
            if roomy {
                let text = number == 1 ? monthDayFormatter.string(from: cell.day)
                    : "\(calendar.veryShortWeekdaySymbols[weekday - 1]) \(number)"
                names.append(.init(text: text, center: frame.midX, strong: selected, priority: number == 1 ? .month : .day))
            } else if number == 1 {
                names.append(.init(text: calendar.component(.month, from: cell.day) == 1 ? monthYearFormatter.string(from: cell.day)
                    : monthFormatter.string(from: cell.day), center: frame.midX, strong: true, priority: .month))
            } else if weekday == calendar.firstWeekday {
                names.append(.init(text: "\(number)", center: frame.midX, strong: false, priority: .day))
            }
        }
        draw(names)
    }

    private func drawPeriods(_ allCells: [HistoryPeriodCell], frame periodFrame: HistoryRulerFrame, window: Window,
                             landmarks: HistoryLandmarks, context: CGContext, labels: Bool, targets: inout [HistoryRulerHitTarget]) {
        let calendar = Calendar.current
        let farthest = periodFrame == .month ? landmarks.monthScale : landmarks.yearScale
        // One spelling for the whole row; the current month's short bar would otherwise read as a letter beside names.
        let named = pixelsPerDay * 30 >= 26
        var names: [BarLabel] = []
        for cell in landmarks.visiblePeriodCells(allCells, in: window.range) {
            let time = position > 0 ? needleTime : allCells.last?.start ?? Date()
            let selected = time >= cell.start && time < cell.end
            let stretch = HistoryRulerStretch(range: cell.range, title: periodFrame.rawValue, timeRange: cell.start...cell.end, frame: periodFrame)
            let share = HistoryRulerCells.share(distance: cell.distance, farthest: farthest, floor: 80_000)
            guard let frame = draw(Bar(range: cell.range, share: CGFloat(share), selected: selected,
                                       filled: landmarks.dayCells[cell.days].contains { $0.state == .loaded }, broken: false,
                                       stretch: stretch)) else { continue }
            targets.append(.init(frame: frame, stretch: stretch, priority: 1))
            guard labels else { continue }
            let year = String(calendar.component(.year, from: cell.start))
            if periodFrame == .year {
                names.append(.init(text: year, center: frame.midX, strong: selected, priority: .year))
            } else if calendar.component(.month, from: cell.start) == 1 {
                names.append(.init(text: year, center: frame.midX, strong: true, priority: .year))
            } else {
                let name = monthFormatter.string(from: cell.start), text = named ? name : String(name.prefix(1))
                let center = max(frame.midX, frame.minX + measure(text, font: selected ? strongFont : labelFont) / 2)
                names.append(.init(text: text, center: center, strong: selected, priority: .month))
            }
        }
        // Where the place you sleep changed; the row below names it.
        UIColor.label.setFill()
        for move in landmarks.homeMoves {
            let x = x(at: move.index)
            guard x >= 0, x <= bounds.width else { continue }
            UIBezierPath(roundedRect: CGRect(x: x - 1, y: laneFrame.maxY + 1, width: 2, height: 6), cornerRadius: 1).fill()
        }
        draw(names)
    }

    // MARK: Empty

    private func drawEmpty(_ context: CGContext) {
        UIColor.label.withAlphaComponent(0.12).setFill()
        UIBezierPath(roundedRect: CGRect(x: 20, y: laneFrame.maxY + 6, width: max(0, bounds.width - 40), height: 3), cornerRadius: 1.5).fill()
        let title = "No history yet", subtitle = "Points appear here as WhereWolf records them"
        let titleFont = UIFont.systemFont(ofSize: 15, weight: .semibold), subtitleFont = UIFont.systemFont(ofSize: 12)
        (title as NSString).draw(at: CGPoint(x: bounds.midX - measure(title, font: titleFont) / 2, y: 14),
                                 withAttributes: [.font: titleFont, .foregroundColor: UIColor.label])
        (subtitle as NSString).draw(at: CGPoint(x: bounds.midX - measure(subtitle, font: subtitleFont) / 2, y: 36),
                                    withAttributes: [.font: subtitleFont, .foregroundColor: UIColor.secondaryLabel])
    }

    // MARK: Times and dates

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
    private let monthFormatter = formatter("MMM")
    private let monthYearFormatter = formatter("MMM yyyy")
    private let monthDayFormatter = formatter("MMM d")
    private let weekdayTimeFormatter = formatter("EEE d jmm")
    private let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter
    }()

    private func drawTimes(in range: ClosedRange<Double>, gaps: [HistoryGap], landmarks: HistoryLandmarks,
                           context: CGContext, targets: inout [HistoryRulerHitTarget]) {
        struct Label {
            let text: String
            let symbol: UIImage?
            let font: UIFont
            let color: UIColor
            let tick: CGFloat?
            let stretch: HistoryRulerStretch?
        }
        var labels: [Label] = []
        var candidates: [HistoryRulerLabelLayout.Candidate] = []
        func add(_ text: String, at x: CGFloat, priority: HistoryRulerLabelLayout.Priority, symbol: UIImage? = nil,
                 strong: Bool = false, color: UIColor = .secondaryLabel, tick: CGFloat? = nil, stretch: HistoryRulerStretch? = nil) {
            let font = strong ? strongFont : labelFont
            let width = measure(text, font: font) + (symbol.map { $0.size.width + 3 } ?? 0)
            guard x + width > -4, x < bounds.width + 4 else { return }
            candidates.append(.init(id: labels.count, priority: priority, frame: CGRect(x: x, y: Self.labelTop, width: width, height: 14)))
            labels.append(Label(text: text, symbol: symbol, font: font, color: color, tick: tick, stretch: stretch))
        }
        let mapping = mapping
        let markRange = mapping.weight > 0 ? range.lowerBound...min(Double(pointCount), range.upperBound + 1) : range
        for (marks, priority, frame) in [(landmarks.years, HistoryRulerLabelLayout.Priority.year, HistoryRulerFrame.year),
                                          (landmarks.months, .month, .month)] {
            var edge = -CGFloat.infinity
            for mark in HistoryLandmarks.visibleMarks(marks, in: markRange) {
                let x = x(at: landmarks.markPosition(mark, mapping: mapping))
                guard x >= edge else { continue }
                edge = x + 60
                add(landmarks.text(for: mark), at: x + 4, priority: priority, strong: true, color: .label, tick: x,
                    stretch: landmarks.stretch(frame: frame, at: mark.time))
            }
        }
        let visibleDays = Array(HistoryLandmarks.visibleMarks(landmarks.days, in: markRange))
        let visibleDayXs = visibleDays.map { x(at: landmarks.markPosition($0, mapping: mapping)) }
        let kept = HistoryRulerDayLines.merged(visibleDayXs)
        let days = kept.map { visibleDays[$0] }, dayXs = kept.map { visibleDayXs[$0] }
        let dayNames = HistoryRulerDayLines.names(xs: dayXs, full: days.map { measure(landmarks.text(for: $0), font: strongFont) },
            letter: days.map { measure(landmarks.letter(for: $0), font: strongFont) }, ranks: days.map(landmarks.weekdayRank))
        for index in days.indices {
            let gap = min(index > 0 ? dayXs[index] - dayXs[index - 1] : .infinity,
                          index + 1 < days.count ? dayXs[index + 1] - dayXs[index] : .infinity)
            UIColor.label.withAlphaComponent(0.25 * HistoryRulerDayLines.opacity(gap: gap)).setFill()
            UIBezierPath(rect: CGRect(x: dayXs[index] - 0.5, y: laneFrame.minY - 2, width: 1, height: bounds.height - laneFrame.minY)).fill()
            guard dayNames[index] != .none else { continue }
            // Use the boundary's actual date even while its fine-scale label sits at the next fix.
            add(dayNames[index] == .full ? landmarks.text(for: days[index]) : landmarks.letter(for: days[index]),
                at: dayXs[index] + 4, priority: .day, strong: true, color: .label,
                stretch: landmarks.stretch(frame: .day, at: days[index].time))
        }
        if range.lowerBound <= 0 {
            let first = landmarks.rulerTimestamp(at: 0)
            let today = Calendar.current.isDateInToday(first)
            add("Started " + (today ? timeFormatter : dateFormatter).string(from: first), at: x(at: 0) + 4, priority: .started)
        }
        for gap in gaps {
            let center = (x(at: gap.index - 1) + x(at: gap.index)) / 2
            let image = gap.flight == nil ? nil : symbol("airplane", size: 10, color: .systemBlue)
            let width = measure(gap.label, font: labelFont) + (image.map { $0.size.width + 3 } ?? 0)
            add(gap.label, at: center - width / 2, priority: .gap, symbol: image, color: gap.flight == nil ? .secondaryLabel : .systemBlue,
                stretch: stretch((gap.index - 1)...gap.index, title: gap.title))
        }
        let proposed = landmarks.timeLevel(in: markRange, pointsPerBar: scale.pointsPerTick, spacing: Double(scale.spacing), mapping: mapping)
        // Require a little extra room before restoring a finer label interval.
        if let previous = labelLevel, proposed < previous {
            let finer = landmarks.timeLevel(in: markRange, pointsPerBar: scale.pointsPerTick * 1.08,
                                            spacing: Double(scale.spacing), mapping: mapping)
            if finer < previous { labelLevel = finer }
        } else { labelLevel = proposed }
        let level = labelLevel ?? proposed
        // Midnight is the day's own line. Where the coarsest times crowd, noon wins, and a time whose text would
        // cross into the next day is left out, so a pinch adds and removes times without trading one for another.
        let midnights = Set(visibleDays.map(\.time))
        let times = HistoryLandmarks.visibleMarks(landmarks.timeMarks[level], in: markRange).filter { !midnights.contains($0.time) }
        let coarsest = level == landmarks.timeMarks.count - 1
        var timeXs: [CGFloat] = []
        for mark in coarsest ? times.filter(landmarks.isNoon) + times.filter({ !landmarks.isNoon($0) }) : times {
            let x = x(at: landmarks.markPosition(mark, mapping: mapping))
            guard !timeXs.contains(where: { abs($0 - x) < 60 }) else { continue }
            let text = landmarks.text(for: mark)
            let next = HistoryLandmarks.lowerBound(dayXs.count) { dayXs[$0] > x }
            guard next == dayXs.count || dayXs[next] - x >= measure(text, font: labelFont) + 7 else { continue }
            timeXs.append(x)
            add(text, at: x + 4, priority: .time, tick: x)
        }
        for placement in HistoryRulerLabelLayout.resolve(candidates) {
            let label = labels[placement.id]
            if let stretch = label.stretch { targets.append(.init(frame: placement.frame, stretch: stretch, priority: 0)) }
            if let x = label.tick {
                UIColor.tertiaryLabel.setFill()
                UIBezierPath(rect: CGRect(x: x - 0.5, y: Self.labelTop - 1, width: 1, height: 12)).fill()
            }
            var origin = placement.frame.origin
            if let image = label.symbol {
                image.draw(at: CGPoint(x: origin.x, y: placement.frame.midY - image.size.height / 2))
                origin.x += image.size.width + 3
            }
            (label.text as NSString).draw(at: origin, withAttributes: [.font: label.font, .foregroundColor: label.color])
        }
    }
}

import XCTest
import SwiftUI
@testable import WhereWolf

@MainActor
final class InsightsPhotoViewerTests: XCTestCase {
    private func decode(_ json: String) throws -> [DawarichInsights.Photo] {
        try JSONDecoder().decode([DawarichInsights.Photo].self, from: Data(json.utf8))
    }

    private func photo(_ id: String, type: String = "image") -> DawarichInsights.Photo {
        DawarichInsights.Photo(id: id, source: "immich", localDateTime: "2025-07-04T12:00:00",
                               capturedAt: "2025-07-04T12:00:00Z", city: "Example Garden", country: "Germany", type: type)
    }

    private func jpeg(width: CGFloat, height: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            .jpegData(withCompressionQuality: 0.8) { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
    }

    func testPhotoDecodesCoordinatesAndOrientationFromNumbersOrStrings() throws {
        let photos = try decode(#"""
        [{"id":"a","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":52.52,"longitude":13.405,"orientation":"landscape"},
         {"id":"b","source":"photoprism","localDateTime":"2025-07-04T12:00:00","latitude":" -33.86 ","longitude":"151.2","orientation":"Portrait"},
         {"id":"c","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":48,"longitude":2,"orientation":6},
         {"id":"d","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":0,"longitude":13.4,"orientation":"1"}]
        """#)
        XCTAssertEqual(photos.map(\.latitude), [52.52, -33.86, 48, 0])
        XCTAssertEqual(photos.map(\.longitude), [13.405, 151.2, 2, 13.4])
        XCTAssertEqual(photos.map(\.orientation), [.landscape, .portrait, .portrait, .landscape])
        let fixture = try XCTUnwrap(DawarichInsightsFixtures.snapshot().photos.first)
        XCTAssertEqual(fixture.latitude, 52.52)
        XCTAssertEqual(fixture.longitude, 13.405)
        XCTAssertEqual(fixture.orientation, .landscape)
    }

    func testPhotoKeepsDecodingWithMissingOrInvalidCoordinates() throws {
        let photos = try decode(#"""
        [{"id":"a","source":"immich","localDateTime":"2025-07-04T12:00:00"},
         {"id":"b","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":null,"longitude":null,"orientation":null},
         {"id":"c","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":91,"longitude":13,"orientation":"sideways"},
         {"id":"d","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":52,"longitude":"east","orientation":9},
         {"id":"e","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":52,"orientation":""},
         {"id":"f","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":0,"longitude":0,"orientation":true},
         {"id":"g","source":"immich","localDateTime":"2025-07-04T12:00:00","latitude":52,"longitude":-181}]
        """#)
        XCTAssertEqual(photos.map(\.id), ["a", "b", "c", "d", "e", "f", "g"])
        XCTAssertTrue(photos.allSatisfy { $0.latitude == nil && $0.longitude == nil && $0.orientation == nil })
        XCTAssertThrowsError(try decode(#"[{"source":"immich","localDateTime":"2025-07-04T12:00:00"}]"#))
    }

    func testPagingClampsItsStartAndStopsAtBothEnds() {
        XCTAssertEqual(InsightsPhotoPaging(count: 5, start: 9).index, 4)
        XCTAssertEqual(InsightsPhotoPaging(count: 5, start: -3).index, 0)
        XCTAssertEqual(InsightsPhotoPaging(count: 0, start: 2).index, 0)
        var paging = InsightsPhotoPaging(count: 3, start: 1)
        XCTAssertEqual(paging.position, "2 of 3")
        paging.select(2)
        XCTAssertEqual(paging.position, "3 of 3")
        paging.select(3)
        paging.select(-1)
        XCTAssertEqual(paging.index, 2)
        XCTAssertEqual(InsightsPhotoPaging.neighbor(of: 1, by: -1, count: 3), 0)
        XCTAssertEqual(InsightsPhotoPaging.neighbor(of: 1, by: 1, count: 3), 2)
        XCTAssertNil(InsightsPhotoPaging.neighbor(of: 0, by: -1, count: 3))
        XCTAssertNil(InsightsPhotoPaging.neighbor(of: 2, by: 1, count: 3))
        XCTAssertNil(InsightsPhotoPaging.neighbor(of: 0, by: 1, count: 1))
        XCTAssertNil(InsightsPhotoPaging.neighbor(of: 4, by: -1, count: 3))
    }

    func testViewerStartsOnTheTappedPhotoAndPagesOnlyWithinItsList() throws {
        let library = InsightsPhotoLibrary()
        let photos = [photo("first"), photo("second", type: "video"), photo("third")]
        XCTAssertNil(HistoryPinnedPhoto(photos: photos, index: 3, library: library))
        XCTAssertNil(HistoryPinnedPhoto(photos: [], index: 0, library: library))
        let pin = try XCTUnwrap(HistoryPinnedPhoto(photos: photos, index: 1, library: library))
        XCTAssertEqual(pin.photo.id, "second")
        let viewer = InsightsPhotoViewerController(pin: pin, source: { _ in nil }, onShowOnMap: { _ in })
        viewer.loadViewIfNeeded()
        XCTAssertEqual(viewer.state.paging.position, "2 of 3")
        let current = try XCTUnwrap(viewer.currentPage)
        XCTAssertEqual(current.photo.id, "second")
        XCTAssertEqual(current.zoomView.accessibilityLabel, photos[1].accessibilityLabel)
        XCTAssertEqual(current.zoomView.accessibilityCustomActions?.map(\.name), ["Show on Map", "Close"])
        let pager = try XCTUnwrap(viewer.children.compactMap { $0 as? UIPageViewController }.first)
        let before = try XCTUnwrap(viewer.pageViewController(pager, viewControllerBefore: current) as? InsightsPhotoPageController)
        let after = try XCTUnwrap(viewer.pageViewController(pager, viewControllerAfter: current) as? InsightsPhotoPageController)
        XCTAssertEqual([before.photo.id, after.photo.id], ["first", "third"])
        XCTAssertNil(viewer.pageViewController(pager, viewControllerBefore: before))
        XCTAssertNil(viewer.pageViewController(pager, viewControllerAfter: after))
        viewer.show(2, animated: false)
        XCTAssertEqual(viewer.state.photo.id, "third")
        XCTAssertEqual(viewer.currentPage?.index, 2)
        viewer.show(7, animated: false)
        XCTAssertEqual(viewer.state.paging.position, "3 of 3")
    }

    func testZoomFitsThePhotoAndDoubleTapZoomsAroundItsPoint() throws {
        let bounds = CGSize(width: 390, height: 844)
        let scales = try XCTUnwrap(InsightsPhotoZoomView.scales(image: CGSize(width: 1_440, height: 1_080), bounds: bounds))
        XCTAssertEqual(scales.minimum, 390.0 / 1_440, accuracy: 0.0001)
        XCTAssertEqual(scales.maximum, scales.minimum * 4, accuracy: 0.0001)
        let small = try XCTUnwrap(InsightsPhotoZoomView.scales(image: CGSize(width: 100, height: 400), bounds: bounds))
        XCTAssertEqual(small.minimum, 2.11, accuracy: 0.0001)
        XCTAssertEqual(small.maximum, 8.44, accuracy: 0.0001)
        XCTAssertNil(InsightsPhotoZoomView.scales(image: .zero, bounds: bounds))
        XCTAssertNil(InsightsPhotoZoomView.scales(image: CGSize(width: 10, height: 10), bounds: .zero))
        XCTAssertEqual(InsightsPhotoZoomView.doubleTapScale(minimum: 0.25, maximum: 1), 0.625)
        XCTAssertEqual(InsightsPhotoZoomView.doubleTapScale(minimum: 0.5, maximum: 1), 1)
        XCTAssertEqual(InsightsPhotoZoomView.zoomRect(around: CGPoint(x: 700, y: 500), scale: 0.5, bounds: bounds),
                       CGRect(x: 310, y: -344, width: 780, height: 1_688))
        XCTAssertEqual(InsightsPhotoZoomView.centeredOrigin(content: CGSize(width: 390, height: 292), bounds: bounds),
                       CGPoint(x: 0, y: 276))
        XCTAssertEqual(InsightsPhotoZoomView.centeredOrigin(content: CGSize(width: 900, height: 900), bounds: bounds), .zero)
        let fitted = try XCTUnwrap(InsightsPhotoZoomView.fittedFrame(image: CGSize(width: 1_440, height: 1_080),
                                                                     bounds: CGRect(origin: .zero, size: bounds)))
        XCTAssertEqual(fitted.width, 390, accuracy: 0.001)
        XCTAssertEqual(fitted.midY, 422, accuracy: 0.001)

        let view = InsightsPhotoZoomView(frame: CGRect(origin: .zero, size: bounds))
        XCTAssertTrue(view.isAtRest)
        view.image = try XCTUnwrap(UIImage(data: jpeg(width: 1_440, height: 1_080)))
        view.layoutIfNeeded()
        XCTAssertEqual(view.zoomScale, scales.minimum, accuracy: 0.0001)
        XCTAssertTrue(view.isAtRest)
        XCTAssertEqual(view.imageView.frame.midY, 422, accuracy: 0.5)
        XCTAssertEqual(view.imageView.frame.width, 390, accuracy: 0.5)
        view.setZoomScale(scales.maximum, animated: false)
        XCTAssertFalse(view.isAtRest)
        XCTAssertEqual(view.imageView.frame.origin.x, 0, accuracy: 0.5)
        view.resetZoom()
        XCTAssertTrue(view.isAtRest)
    }

    func testDragDismissesPastAFifthOfTheScreenOrOnADownwardFlick() {
        XCTAssertEqual(InsightsPhotoViewerController.dismissProgress(translation: -40, height: 800), 0)
        XCTAssertEqual(InsightsPhotoViewerController.dismissProgress(translation: 200, height: 800), 0.5)
        XCTAssertEqual(InsightsPhotoViewerController.dismissProgress(translation: 900, height: 800), 1)
        XCTAssertFalse(InsightsPhotoViewerController.dismisses(translation: 100, velocity: 200, height: 800))
        XCTAssertTrue(InsightsPhotoViewerController.dismisses(translation: 150, velocity: 0, height: 800))
        XCTAssertTrue(InsightsPhotoViewerController.dismisses(translation: 30, velocity: 1_200, height: 800))
        XCTAssertFalse(InsightsPhotoViewerController.dismisses(translation: -30, velocity: 1_200, height: 800))
    }

    func testLibraryDecodesTheCachedBytesOncePerSizeAndKeepsAFewImages() async throws {
        var loads: [String] = [], forced: [Bool] = [], revision = 0
        let data = jpeg(width: 800, height: 600)
        let library = InsightsPhotoLibrary(revision: { revision }, source: { photo, force in
            loads.append(photo.id)
            forced.append(force)
            return photo.id == "bad" ? Data([1, 2, 3]) : photo.id == "missing" ? nil : data
        })
        let first = photo("first")
        let loadedSmall = await library.image(for: first, pixels: 400)
        let small = try XCTUnwrap(loadedSmall)
        XCTAssertEqual(small.size, CGSize(width: 400, height: 300))
        let again = await library.image(for: first, pixels: 400)
        XCTAssertTrue(again === small)
        XCTAssertEqual(loads, ["first"])
        XCTAssertTrue(library.cached(first, pixels: 200) === small)
        XCTAssertNil(library.cached(first, pixels: 2_000))
        let loadedLarge = await library.image(for: first, pixels: 2_000)
        let large = try XCTUnwrap(loadedLarge)
        XCTAssertEqual(large.size, CGSize(width: 800, height: 600), "A larger request never upscales the preview")
        XCTAssertEqual(library.count, 1)
        let bad = await library.image(for: photo("bad"), pixels: 400)
        let missing = await library.image(for: photo("missing"), pixels: 400)
        XCTAssertNil(bad)
        XCTAssertNil(missing)
        XCTAssertEqual(library.count, 1)

        for index in 0..<InsightsPhotoLibrary.capacity {
            _ = await library.image(for: photo("more-\(index)"), pixels: 400)
        }
        XCTAssertEqual(library.count, InsightsPhotoLibrary.capacity)
        XCTAssertNil(library.cached(first, pixels: 400), "The oldest image leaves first")
        XCTAssertNotNil(library.cached(photo("more-0"), pixels: 400))

        revision = 1
        XCTAssertNil(library.cached(photo("more-0"), pixels: 400), "A refresh reads the thumbnail again")
        loads = []
        forced = []
        _ = await library.image(for: photo("more-0"), pixels: 400)
        _ = await library.image(for: photo("more-0"), pixels: 400, force: true)
        XCTAssertEqual(loads, ["more-0", "more-0"])
        XCTAssertEqual(forced, [false, true])
        library.clear()
        XCTAssertEqual(library.count, 0)
    }

    func testClearDuringALoadDropsItsResult() async {
        var library: InsightsPhotoLibrary?
        let data = jpeg(width: 80, height: 60)
        library = InsightsPhotoLibrary(source: { _, _ in
            library?.clear()
            return data
        })
        let image = await library?.image(for: photo("cleared"), pixels: 80)
        XCTAssertNil(image)
        XCTAssertEqual(library?.count, 0)
    }

    func testPreviewLibraryDrawsInventedArtworkWithoutASource() async throws {
        let library = InsightsPhotoLibrary(preview: true, source: { _, _ in
            XCTFail("Preview photos never load bytes")
            return nil
        })
        let loaded = await library.image(for: photo("sample-garden"), pixels: 400)
        let image = try XCTUnwrap(loaded)
        XCTAssertEqual(image.size, CGSize(width: 1_200, height: 900))
        XCTAssertTrue(library.cached(photo("sample-garden"), pixels: 400) === image)
    }

    func testCardKeepsThePhotoShapeAndClearsTheCreditAndReplayPanel() {
        let side = MapChrome.photoCardSide
        XCTAssertEqual(MapChrome.photoCardSize(aspect: 1), CGSize(width: side, height: side))
        XCTAssertEqual(MapChrome.photoCardSize(aspect: 16.0 / 9), CGSize(width: side, height: (side * 0.75).rounded()))
        XCTAssertEqual(MapChrome.photoCardSize(aspect: 0.4), CGSize(width: (side * 0.75).rounded(), height: side))
        XCTAssertEqual(MapChrome.photoCardSize(aspect: .nan), CGSize(width: side, height: side))
        XCTAssertEqual(MapChrome.photoCardSize(aspect: 0), CGSize(width: side, height: side))
        // 390- and 402-point phones, then a phone with a short status bar.
        for safeTop in [47.0, 62.0, 20.0] as [CGFloat] {
            let credit = CGRect(x: 0, y: MapChrome.attributionTop(safeTop: safeTop), width: 390, height: MapChrome.attributionHeight)
            let card = CGRect(x: MapChrome.edge, y: safeTop + MapChrome.photoCardTop(safeTop: safeTop), width: side, height: side)
            let replayPanel = CGRect(x: MapChrome.replayStatusClearance, y: safeTop + MapChrome.topInset, width: 390, height: 400)
            XCTAssertEqual(card.minY, credit.maxY + MapChrome.attributionGap)
            XCTAssertFalse(card.intersects(credit))
            XCTAssertFalse(card.intersects(replayPanel))
            XCTAssertGreaterThanOrEqual(replayPanel.minX - card.maxX, 6)
        }
    }

    func testCardCaptionNamesTheYearOnlyForAnotherYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let subject = photo("caption")
        let sameYear = MapPhotoCardView.caption(for: subject, now: DawarichInsights.parseDate("2025-09-01T12:00:00Z")!, calendar: calendar)
        let later = MapPhotoCardView.caption(for: subject, now: DawarichInsights.parseDate("2026-09-01T12:00:00Z")!, calendar: calendar)
        XCTAssertFalse(sameYear.contains("2025"))
        XCTAssertTrue(later.contains("2025"))
        let undated = DawarichInsights.Photo(id: "u", source: "immich", localDateTime: "unknown", capturedAt: nil,
                                             city: nil, country: nil, type: nil)
        XCTAssertEqual(MapPhotoCardView.caption(for: undated), "unknown")
    }
}

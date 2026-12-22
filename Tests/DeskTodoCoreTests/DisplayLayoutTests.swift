import XCTest
@testable import DeskTodoCore

final class DisplayLayoutTests: XCTestCase {
    private let accuracy: CGFloat = 0.001

    // MARK: - FontScale

    func testFontScaleDefaultAndPercent() {
        XCTAssertEqual(FontScale.defaultValue, 1.0)
        XCTAssertEqual(FontScale.minimum, 0.75)
        XCTAssertEqual(FontScale.maximum, 2.0)
        XCTAssertEqual(FontScale.step, 0.05)
        XCTAssertEqual(FontScale.percent(for: 1.0), 100)
        XCTAssertEqual(FontScale.percent(for: 0.75), 75)
        XCTAssertEqual(FontScale.percent(for: 1.25), 125)
        XCTAssertEqual(FontScale.percent(for: 2.0), 200)
        XCTAssertEqual(FontScale.normalized(nil), 1.0)
    }

    func testFontScaleClampsToRangeAndSnapsToFivePercentSteps() {
        XCTAssertEqual(FontScale.clamped(0.1), 0.75)
        XCTAssertEqual(FontScale.clamped(5.0), 2.0)
        XCTAssertEqual(FontScale.clamped(.nan), 1.0, accuracy: 0.0001)
        XCTAssertEqual(FontScale.clamped(1.33), 1.35, accuracy: 0.0001)
        XCTAssertEqual(FontScale.clamped(1.32), 1.30, accuracy: 0.0001)
        XCTAssertEqual(FontScale.scale(fromPercent: 133), 1.35, accuracy: 0.0001)
        XCTAssertEqual(FontScale.scale(fromPercent: 10), 0.75, accuracy: 0.0001)
        XCTAssertEqual(FontScale.scale(fromPercent: 400), 2.0, accuracy: 0.0001)
    }

    func testFontScaleIncreaseDecreaseRespectBounds() {
        XCTAssertEqual(FontScale.increased(1.0), 1.05, accuracy: 0.0001)
        XCTAssertEqual(FontScale.decreased(1.0), 0.95, accuracy: 0.0001)
        XCTAssertEqual(FontScale.increased(2.0), 2.0, accuracy: 0.0001)
        XCTAssertEqual(FontScale.decreased(0.75), 0.75, accuracy: 0.0001)
        var value = FontScale.defaultValue
        for _ in 0..<40 { value = FontScale.increased(value) }
        XCTAssertEqual(value, 2.0, accuracy: 0.0001)
        for _ in 0..<60 { value = FontScale.decreased(value) }
        XCTAssertEqual(value, 0.75, accuracy: 0.0001)
    }

    // MARK: - Minimum / maximum window size

    func testMinimumSizeMatchesLegacyAt100PercentAndGrowsWithFontScale() {
        let legacy = DisplayWindowLayout.minimumSize(fontScale: 1.0)
        XCTAssertEqual(legacy.width, 320, accuracy: accuracy)
        XCTAssertEqual(legacy.height, 380, accuracy: accuracy)
        let small = DisplayWindowLayout.minimumSize(fontScale: 0.75)
        let large = DisplayWindowLayout.minimumSize(fontScale: 2.0)
        XCTAssertLessThanOrEqual(small.width, legacy.width)
        XCTAssertLessThanOrEqual(small.height, legacy.height)
        XCTAssertGreaterThan(small.width, 0)
        XCTAssertGreaterThan(small.height, 0)
        XCTAssertGreaterThan(large.width, legacy.width)
        XCTAssertGreaterThan(large.height, legacy.height)
        var previous = CGSize.zero
        for percent in stride(from: 75, through: 200, by: 5) {
            let size = DisplayWindowLayout.minimumSize(fontScale: Double(percent) / 100)
            XCTAssertGreaterThanOrEqual(size.width, previous.width)
            XCTAssertGreaterThanOrEqual(size.height, previous.height)
            previous = size
        }
    }

    func testMaximumSizeUsesVisibleFrameWithoutLegacyCap() {
        let big = CGRect(x: 0, y: 0, width: 1920, height: 1050)
        let maxBig = DisplayWindowLayout.maximumSize(visibleFrame: big)
        XCTAssertEqual(maxBig.width, 1920 - DisplayWindowLayout.edgeMargin * 2, accuracy: accuracy)
        XCTAssertEqual(maxBig.height, 1050 - DisplayWindowLayout.edgeMargin * 2, accuracy: accuracy)
        XCTAssertGreaterThan(maxBig.width, 560)
        XCTAssertGreaterThan(maxBig.height, 900)

        let small = CGRect(x: -1280, y: 0, width: 1280, height: 775)
        let maxSmall = DisplayWindowLayout.maximumSize(visibleFrame: small)
        XCTAssertEqual(maxSmall.width, 1280 - 16, accuracy: accuracy)
        XCTAssertEqual(maxSmall.height, 775 - 16, accuracy: accuracy)
    }

    func testDefaultFrameFitsTopRightAndRespectsLargeFontMinimum() {
        let visible = CGRect(x: 0, y: 24, width: 1440, height: 875)
        let normal = DisplayWindowLayout.defaultFrame(in: visible, fontScale: 1.0)
        XCTAssertEqual(normal.size.width, 376, accuracy: accuracy)
        XCTAssertEqual(normal.size.height, 620, accuracy: accuracy)
        XCTAssertEqual(normal.maxX, visible.maxX - 28, accuracy: accuracy)
        XCTAssertEqual(normal.maxY, visible.maxY - 28, accuracy: accuracy)

        let large = DisplayWindowLayout.defaultFrame(in: visible, fontScale: 2.0)
        let minLarge = DisplayWindowLayout.minimumSize(fontScale: 2.0)
        XCTAssertGreaterThanOrEqual(large.width, minLarge.width)
        XCTAssertGreaterThanOrEqual(large.height, minLarge.height)
        XCTAssertLessThanOrEqual(large.maxX, visible.maxX - DisplayWindowLayout.edgeMargin + accuracy)
        XCTAssertLessThanOrEqual(large.maxY, visible.maxY - DisplayWindowLayout.edgeMargin + accuracy)
    }

    func testClampedEnforcesMinMaxAndVisibleBounds() {
        let visible = CGRect(x: 100, y: 50, width: 1000, height: 700)
        let tiny = DisplayWindowLayout.clamped(
            CGRect(x: -500, y: -500, width: 10, height: 10),
            to: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(tiny.width, 320, accuracy: accuracy)
        XCTAssertEqual(tiny.height, 380, accuracy: accuracy)
        XCTAssertGreaterThanOrEqual(tiny.minX, visible.minX + DisplayWindowLayout.edgeMargin - accuracy)
        XCTAssertGreaterThanOrEqual(tiny.minY, visible.minY + DisplayWindowLayout.edgeMargin - accuracy)

        let huge = DisplayWindowLayout.clamped(
            CGRect(x: 0, y: 0, width: 5000, height: 5000),
            to: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(huge.width, 1000 - DisplayWindowLayout.edgeMargin * 2, accuracy: accuracy)
        XCTAssertEqual(huge.height, 700 - DisplayWindowLayout.edgeMargin * 2, accuracy: accuracy)
        XCTAssertLessThanOrEqual(huge.maxX, visible.maxX - DisplayWindowLayout.edgeMargin + accuracy)
        XCTAssertLessThanOrEqual(huge.maxY, visible.maxY - DisplayWindowLayout.edgeMargin + accuracy)
    }

    func testSmallVisibleFrameCapsEffectiveMinimumToAvailableArea() {
        let smallerThanMin = CGRect(x: 0, y: 0, width: 260, height: 300)
        let effective = DisplayWindowLayout.effectiveMinimumSize(
            fontScale: 2.0,
            visibleFrame: smallerThanMin
        )
        let maximum = DisplayWindowLayout.maximumSize(visibleFrame: smallerThanMin)
        XCTAssertEqual(effective.width, maximum.width, accuracy: accuracy)
        XCTAssertEqual(effective.height, maximum.height, accuracy: accuracy)
        let clamped = DisplayWindowLayout.clamped(
            CGRect(x: 10, y: 10, width: 80, height: 80),
            to: smallerThanMin,
            fontScale: 2.0
        )
        XCTAssertEqual(clamped.width, maximum.width, accuracy: accuracy)
        XCTAssertEqual(clamped.height, maximum.height, accuracy: accuracy)
    }

    // MARK: - Restore, multi-display and resolution changes

    func testInitialFrameRestoresLargeSavedFrame() {
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1050)
        let saved = CGRect(x: 60, y: 40, width: 1200, height: 950)
        let frame = DisplayWindowLayout.initialFrame(
            saved: saved,
            visibleFrames: [visible],
            mainVisibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(frame, saved)
    }

    func testInitialFrameFallsBackOffscreenToMainDefault() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let frame = DisplayWindowLayout.initialFrame(
            saved: CGRect(x: -40000, y: -40000, width: 700, height: 600),
            visibleFrames: [visible],
            mainVisibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(frame, DisplayWindowLayout.defaultFrame(in: visible, fontScale: 1.0))
    }

    func testInitialFramePicksBestMatchingScreenOnMultiDisplay() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1050)
        let right = CGRect(x: 0, y: 0, width: 2560, height: 1400)
        // Mostly on the right display, slightly overlapping the left one.
        let saved = CGRect(x: -150, y: 100, width: 500, height: 420)
        let frame = DisplayWindowLayout.initialFrame(
            saved: saved,
            visibleFrames: [left, right],
            mainVisibleFrame: right,
            fontScale: 1.0
        )
        XCTAssertEqual(frame.width, 500, accuracy: accuracy)
        XCTAssertEqual(frame.height, 420, accuracy: accuracy)
        XCTAssertEqual(frame.minX, right.minX + DisplayWindowLayout.edgeMargin, accuracy: accuracy)
        XCTAssertEqual(
            DisplayWindowLayout.bestScreenIndex(for: saved, visibleFrames: [left, right]),
            1
        )

        // Clearly on the left display.
        let leftSaved = CGRect(x: -1500, y: 100, width: 500, height: 420)
        let leftFrame = DisplayWindowLayout.initialFrame(
            saved: leftSaved,
            visibleFrames: [left, right],
            mainVisibleFrame: right,
            fontScale: 1.0
        )
        XCTAssertEqual(leftFrame, leftSaved)
        XCTAssertEqual(
            DisplayWindowLayout.bestScreenIndex(for: leftSaved, visibleFrames: [left, right]),
            0
        )
    }

    func testInitialFrameClampsWhenSavedDisplayResolutionShrinks() {
        let original = CGRect(x: 0, y: 0, width: 2560, height: 1400)
        let shrunk = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let saved = CGRect(x: 1200, y: 800, width: 1100, height: 560)
        let frame = DisplayWindowLayout.initialFrame(
            saved: saved,
            visibleFrames: [shrunk],
            mainVisibleFrame: shrunk,
            fontScale: 1.0
        )
        let maximum = DisplayWindowLayout.maximumSize(visibleFrame: shrunk)
        XCTAssertLessThanOrEqual(frame.width, maximum.width + accuracy)
        XCTAssertLessThanOrEqual(frame.height, maximum.height + accuracy)
        XCTAssertLessThanOrEqual(frame.maxX, shrunk.maxX - DisplayWindowLayout.edgeMargin + accuracy)
        XCTAssertLessThanOrEqual(frame.maxY, shrunk.maxY - DisplayWindowLayout.edgeMargin + accuracy)
        XCTAssertGreaterThanOrEqual(frame.minX, shrunk.minX + DisplayWindowLayout.edgeMargin - accuracy)
        XCTAssertGreaterThanOrEqual(frame.minY, shrunk.minY + DisplayWindowLayout.edgeMargin - accuracy)
    }

    func testRefittedFrameMovesDisconnectedDisplayToMain() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let frame = DisplayWindowLayout.refittedFrame(
            CGRect(x: -3000, y: -2000, width: 520, height: 480),
            visibleFrames: [main],
            mainVisibleFrame: main,
            fontScale: 1.0
        )
        XCTAssertEqual(frame.width, 520, accuracy: accuracy)
        XCTAssertEqual(frame.height, 480, accuracy: accuracy)
        XCTAssertGreaterThanOrEqual(frame.minX, main.minX + DisplayWindowLayout.edgeMargin - accuracy)
        XCTAssertLessThanOrEqual(frame.maxX, main.maxX - DisplayWindowLayout.edgeMargin + accuracy)
        XCTAssertGreaterThanOrEqual(frame.minY, main.minY + DisplayWindowLayout.edgeMargin - accuracy)
        XCTAssertLessThanOrEqual(frame.maxY, main.maxY - DisplayWindowLayout.edgeMargin + accuracy)
    }

    func testRefittedFrameClampsAfterResolutionChange() {
        let reset = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let frame = DisplayWindowLayout.refittedFrame(
            CGRect(x: 40, y: 30, width: 1800, height: 1100),
            visibleFrames: [reset],
            mainVisibleFrame: reset,
            fontScale: 2.0
        )
        let maximum = DisplayWindowLayout.maximumSize(visibleFrame: reset)
        let minimum = DisplayWindowLayout.minimumSize(fontScale: 2.0)
        XCTAssertLessThanOrEqual(frame.width, maximum.width + accuracy)
        XCTAssertLessThanOrEqual(frame.height, maximum.height + accuracy)
        XCTAssertGreaterThanOrEqual(frame.width, min(minimum.width, maximum.width) - accuracy)
        XCTAssertGreaterThanOrEqual(frame.height, min(minimum.height, maximum.height) - accuracy)
    }

    // MARK: - Independent resize

    func testResizedFrameHorizontalAndVerticalIndependent() {
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1050)
        let start = CGRect(x: 100, y: 400, width: 400, height: 460)
        let wider = DisplayWindowLayout.resizedFrame(
            from: start,
            delta: CGSize(width: 260, height: 0),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(wider.width, 660, accuracy: accuracy)
        XCTAssertEqual(wider.height, 460, accuracy: accuracy)
        XCTAssertEqual(wider.minX, start.minX, accuracy: accuracy)
        XCTAssertEqual(wider.maxY, start.maxY, accuracy: accuracy)

        let taller = DisplayWindowLayout.resizedFrame(
            from: start,
            delta: CGSize(width: 0, height: 180),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(taller.width, 400, accuracy: accuracy)
        XCTAssertEqual(taller.height, 640, accuracy: accuracy)
        XCTAssertEqual(taller.minX, start.minX, accuracy: accuracy)
        XCTAssertEqual(taller.maxY, start.maxY, accuracy: accuracy)

        let diagonal = DisplayWindowLayout.resizedFrame(
            from: start,
            delta: CGSize(width: -80, height: -120),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(diagonal.width, 320, accuracy: accuracy)
        XCTAssertEqual(diagonal.height, 380, accuracy: accuracy)
        XCTAssertEqual(diagonal.minX, start.minX, accuracy: accuracy)
        XCTAssertEqual(diagonal.maxY, start.maxY, accuracy: accuracy)
    }

    func testResizedFrameRespectsScreenBoundsAndFontMinimum() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let start = CGRect(x: 20, y: 20, width: 420, height: 420)
        let grown = DisplayWindowLayout.resizedFrame(
            from: start,
            delta: CGSize(width: 5000, height: 5000),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(grown.width, visible.maxX - DisplayWindowLayout.edgeMargin - start.minX, accuracy: accuracy)
        XCTAssertEqual(grown.height, start.maxY - visible.minY - DisplayWindowLayout.edgeMargin, accuracy: accuracy)
        XCTAssertGreaterThan(grown.width, 560)

        let shrunk = DisplayWindowLayout.resizedFrame(
            from: start,
            delta: CGSize(width: -5000, height: -5000),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(shrunk.width, 320, accuracy: accuracy)
        XCTAssertEqual(shrunk.height, 380, accuracy: accuracy)

        let shrunkLargeFont = DisplayWindowLayout.resizedFrame(
            from: start,
            delta: CGSize(width: -5000, height: -5000),
            visibleFrame: visible,
            fontScale: 2.0
        )
        let minLarge = DisplayWindowLayout.minimumSize(fontScale: 2.0)
        XCTAssertEqual(shrunkLargeFont.width, minLarge.width, accuracy: accuracy)
        XCTAssertEqual(shrunkLargeFont.height, minLarge.height, accuracy: accuracy)
    }

    func testResizedFrameOnSecondaryDisplayUsesItsVisibleBounds() {
        let secondary = CGRect(x: -1470, y: -956, width: 1470, height: 924)
        let start = CGRect(x: -900, y: 100, width: 500, height: 450)
        let grown = DisplayWindowLayout.resizedFrame(
            from: start,
            delta: CGSize(width: 5000, height: 0),
            visibleFrame: secondary,
            fontScale: 1.0
        )
        XCTAssertEqual(
            grown.width,
            secondary.maxX - DisplayWindowLayout.edgeMargin - start.minX,
            accuracy: accuracy
        )
        XCTAssertEqual(grown.height, start.height, accuracy: accuracy)
        XCTAssertLessThan(grown.width, 1470)
    }

    // MARK: - Pointer drag direction (screen coordinates grow upward)

    func testPointerDeltaDraggingDownMakesWindowTaller() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let start = CGRect(x: 200, y: 400, width: 400, height: 460)

        // Dragging the bottom-right grip downward: pointer y decreases.
        let draggedDown = DisplayWindowLayout.resizedFrame(
            from: start,
            pointerDelta: CGSize(width: 0, height: -140),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(draggedDown.height, 600, accuracy: accuracy)
        XCTAssertEqual(draggedDown.width, 400, accuracy: accuracy)
        XCTAssertEqual(draggedDown.minX, start.minX, accuracy: accuracy)
        XCTAssertEqual(draggedDown.maxY, start.maxY, accuracy: accuracy)
        XCTAssertEqual(draggedDown.minY, start.minY - 140, accuracy: accuracy)

        // Dragging upward shrinks the window; the top edge stays anchored.
        let draggedUp = DisplayWindowLayout.resizedFrame(
            from: draggedDown,
            pointerDelta: CGSize(width: 0, height: 110),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(draggedUp.height, 490, accuracy: accuracy)
        XCTAssertEqual(draggedUp.minX, start.minX, accuracy: accuracy)
        XCTAssertEqual(draggedUp.maxY, start.maxY, accuracy: accuracy)
    }

    func testPointerDeltaResizesHorizontallyAndVerticallyIndependently() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let start = CGRect(x: 200, y: 400, width: 400, height: 460)

        let rightOnly = DisplayWindowLayout.resizedFrame(
            from: start,
            pointerDelta: CGSize(width: 180, height: 0),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(rightOnly.width, 580, accuracy: accuracy)
        XCTAssertEqual(rightOnly.height, 460, accuracy: accuracy)

        let downOnly = DisplayWindowLayout.resizedFrame(
            from: start,
            pointerDelta: CGSize(width: 0, height: -180),
            visibleFrame: visible,
            fontScale: 1.0
        )
        XCTAssertEqual(downOnly.width, 400, accuracy: accuracy)
        XCTAssertEqual(downOnly.height, 640, accuracy: accuracy)
    }

    func testPointerDeltaFromLargeFontMinimumStillGrowsDownward() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let fontScale = 2.0
        let minimum = DisplayWindowLayout.minimumSize(fontScale: fontScale)
        let start = CGRect(
            x: 200,
            y: visible.maxY - 28 - minimum.height,
            width: minimum.width,
            height: minimum.height
        )

        // Dragging upward at the minimum size cannot get shorter.
        let shrinkAttempt = DisplayWindowLayout.resizedFrame(
            from: start,
            pointerDelta: CGSize(width: 0, height: 120),
            visibleFrame: visible,
            fontScale: fontScale
        )
        XCTAssertEqual(shrinkAttempt.height, minimum.height, accuracy: accuracy)
        XCTAssertEqual(shrinkAttempt.maxY, start.maxY, accuracy: accuracy)

        // Dragging downward must still grow taller instead of staying pinned.
        let growAttempt = DisplayWindowLayout.resizedFrame(
            from: start,
            pointerDelta: CGSize(width: 0, height: -120),
            visibleFrame: visible,
            fontScale: fontScale
        )
        XCTAssertEqual(growAttempt.height, minimum.height + 120, accuracy: accuracy)
        XCTAssertEqual(growAttempt.maxY, start.maxY, accuracy: accuracy)
        XCTAssertEqual(growAttempt.minY, start.minY - 120, accuracy: accuracy)
        XCTAssertGreaterThan(growAttempt.height, minimum.height)
    }
}

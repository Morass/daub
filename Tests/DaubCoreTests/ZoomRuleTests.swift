import CoreGraphics
import DaubCore
import XCTest

final class ZoomRuleTests: XCTestCase {
    func testAWheelNotchMovesOnePresetEachWay() {
        XCTAssertEqual(ZoomRule.stepped(from: 1, direction: 1), 2)
        XCTAssertEqual(ZoomRule.stepped(from: 1, direction: -1), 0.5)
        XCTAssertEqual(ZoomRule.stepped(from: 32, direction: 1), 32)
        XCTAssertEqual(ZoomRule.stepped(from: 0.25, direction: -1), 0.25)
    }

    func testOffTheLadderAWheelNotchLandsOnTheNeighbouringPreset() {
        XCTAssertEqual(ZoomRule.stepped(from: 1.37, direction: 1), 2)
        XCTAssertEqual(ZoomRule.stepped(from: 1.37, direction: -1), 1)
    }

    func testAFittedPictureBelowTheFloorIsNotYankedUpByASmallZoomOut() {
        XCTAssertEqual(ZoomRule.scaled(from: 0.08, by: 0.9), 0.08)
        XCTAssertEqual(ZoomRule.scaled(from: 0.08, by: 1.1), 0.08 * 1.1, accuracy: 1e-9)
    }

    func testZoomingInFromADeepFitCanZoomBackOutToTheFit() {
        let fit: CGFloat = 0.08
        let inward = ZoomRule.scaled(from: fit, by: 2, floor: fit)
        XCTAssertEqual(inward, 0.16, accuracy: 1e-9)
        XCTAssertEqual(ZoomRule.scaled(from: inward, by: 0.5, floor: fit), 0.08, accuracy: 1e-9)
        XCTAssertEqual(ZoomRule.scaled(from: inward, by: 0.1, floor: fit), 0.08, accuracy: 1e-9)
        XCTAssertEqual(ZoomRule.scaled(from: 1, by: 0.01, floor: 0.6), 0.25)
        XCTAssertEqual(ZoomRule.scaled(from: 1, by: 0.01, floor: 0), 0.01)
    }

    func testContinuousZoomIsClampedAndIgnoresNonsense() {
        XCTAssertEqual(ZoomRule.scaled(from: 30, by: 4), 32)
        XCTAssertEqual(ZoomRule.scaled(from: 0.3, by: 0.1), 0.25)
        XCTAssertEqual(ZoomRule.scaled(from: 2, by: .nan), 2)
        XCTAssertEqual(ZoomRule.scaled(from: 2, by: -1), 2)
    }

    func testPreciseScrollHundredPointsDoublesAndIsSymmetric() {
        XCTAssertEqual(ZoomRule.factor(forPreciseDelta: 100), 2, accuracy: 1e-9)
        XCTAssertEqual(ZoomRule.factor(forPreciseDelta: -100), 0.5, accuracy: 1e-9)
        XCTAssertEqual(ZoomRule.factor(forPreciseDelta: 0), 1)
        XCTAssertEqual(ZoomRule.factor(forPreciseDelta: .infinity), 1)
        XCTAssertEqual(ZoomRule.factor(forPreciseDelta: 1e9), 4, accuracy: 1e-9)
    }

    func testAFreeSpinningWheelStillMovesOneNotch() {
        XCTAssertEqual(ZoomRule.notches(forLineDelta: 12), 1)
        XCTAssertEqual(ZoomRule.notches(forLineDelta: -0.5), -1)
        XCTAssertEqual(ZoomRule.notches(forLineDelta: 0.01), 0)
    }

    func testThePixelUnderThePointerStaysUnderIt() {
        let anchor = CGPoint(x: 100, y: 50)
        let pointer = CGPoint(x: 300, y: 200)
        let origin = CGPoint(x: 32, y: 32)
        let scroll = ZoomRule.scrollOrigin(anchor: anchor, zoom: 4, canvasOrigin: origin,
                                           pointerInViewport: pointer)
        // Where the anchor pixel ends up on screen, relative to the viewport.
        let onScreen = CGPoint(x: origin.x + anchor.x * 4 - scroll.x,
                               y: origin.y + anchor.y * 4 - scroll.y)
        XCTAssertEqual(onScreen, pointer)
        XCTAssertEqual(scroll, CGPoint(x: 132, y: 32))
    }
}

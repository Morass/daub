import CoreGraphics

/// How the scroll wheel and the trackpad change the zoom, and where the picture has to
/// be scrolled afterwards so the pixel under the pointer stays under the pointer.
///
/// Pure, so the rules are pinned by tests without a window or a real input device.
public enum ZoomRule {
    public static let steps: [CGFloat] = [0.25, 0.5, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32]
    public static let maximum: CGFloat = 32
    public static let minimum: CGFloat = 0.25

    /// The next preset up (`direction > 0`) or down. Off the ladder — after a fit or a
    /// pinch — it goes to the neighbouring preset, never past it.
    public static func stepped(from zoom: CGFloat, direction: Int) -> CGFloat {
        if direction > 0 { return steps.first { $0 > zoom + 0.001 } ?? zoom }
        if direction < 0 { return steps.last { $0 < zoom - 0.001 } ?? zoom }
        return zoom
    }

    /// Continuous zoom by `factor` for trackpad scrolls and pinches, never below `floor`
    /// or 25%, whichever is lower. The caller passes the zoom that fits the picture in
    /// the window, so a big screenshot fitted at 8% can be zoomed in and back out to 8%
    /// without the first nudge yanking it up to 25%.
    public static func scaled(from zoom: CGFloat, by factor: CGFloat,
                              floor: CGFloat = minimum) -> CGFloat {
        guard factor.isFinite, factor > 0, zoom.isFinite, zoom > 0 else { return zoom }
        let lowest = min(minimum, floor.isFinite ? max(0.01, floor) : minimum, zoom)
        return max(lowest, min(maximum, zoom * factor))
    }

    /// The scale factor for one precise (trackpad / Magic Mouse) scroll event. One
    /// hundred points of travel doubles or halves the zoom; positive `delta` zooms in.
    public static func factor(forPreciseDelta delta: CGFloat) -> CGFloat {
        guard delta.isFinite else { return 1 }
        return CGFloat(pow(2.0, Double(max(-200, min(200, delta))) / 100))
    }

    /// Notches from a line-based wheel event, positive to zoom in. A free-spinning wheel
    /// reports large deltas; it still moves one preset at a time per event.
    public static func notches(forLineDelta delta: CGFloat) -> Int {
        guard delta.isFinite, abs(delta) >= 0.1 else { return 0 }
        return delta > 0 ? 1 : -1
    }

    /// The scroll origin that keeps `anchor` (a point in canvas pixels) under the pointer.
    ///
    /// - canvasOrigin: where the canvas's bottom-left corner sits in the scrolled
    ///   document *after* the zoom changed.
    /// - pointerInViewport: the pointer's offset from the visible area's origin.
    public static func scrollOrigin(anchor: CGPoint, zoom: CGFloat, canvasOrigin: CGPoint,
                                    pointerInViewport: CGPoint) -> CGPoint {
        CGPoint(x: canvasOrigin.x + anchor.x * zoom - pointerInViewport.x,
                y: canvasOrigin.y + anchor.y * zoom - pointerInViewport.y)
    }
}

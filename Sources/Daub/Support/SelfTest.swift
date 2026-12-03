import AppKit
import DaubCore
import SwiftUI

/// End-to-end checks that drive the real app through the real clipboard, because the
/// paste path lives in the app target where `swift test` cannot reach it.
///
///     DAUB_SELFTEST=clipboard build/Daub.app/Contents/MacOS/Daub
///
/// Prints one line per check and exits non-zero on the first failure. `make selftest`
/// wraps it. It drives a private pasteboard, not the system clipboard, so running it does
/// not throw away whatever the user had copied.
@MainActor
enum SelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["DAUB_SELFTEST"] == "clipboard" else { return }
        // One hop through the run loop so SwiftUI has built the chrome and the canvas view
        // exists — the paste path goes through it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { run() }
    }

    private static var failures = 0

    /// A board of our own. Everything under test takes the pasteboard as a parameter for
    /// exactly this reason.
    private static let board = NSPasteboard(name: NSPasteboard.Name("Daub.selftest"))

    private static func run() {
        Editor.showsAlerts = false
        guard let editor = Editor.current, let canvas = editor.canvas else {
            note("FAIL  no editor or canvas")
            exit(1)
        }

        checkSettingsSurviveRelaunch()

        // 1. A whole picture imported from the clipboard sizes the canvas to it.
        put(image(width: 2400, height: 1600, colour: .systemBlue))
        editor.newFromClipboard(from: board)
        check(editor.canvasSize == CGSize(width: 2400, height: 1600),
              "New from Clipboard sizes the canvas to the clipboard image",
              "got \(editor.canvasSize)")
        check(editor.zoom < 1, "a picture larger than the window is zoomed to fit",
              "zoom \(editor.zoom)")
        check(editor.isDirty, "imported pixels count as unsaved work", "not dirty")
        check(!editor.document.hasAlpha,
              "a picture with no transparency comes in opaque", "hasAlpha true")

        // 2. Pasting into a smaller canvas grows the canvas instead of clipping.
        reset(editor, width: 1024, height: 768)
        put(image(width: 2000, height: 1500, colour: .systemRed))
        canvas.pasteFromClipboard(from: board)
        check(editor.canvasSize == CGSize(width: 2000, height: 1500),
              "a paste larger than the canvas grows the canvas", "got \(editor.canvasSize)")
        check(canvas.hasFloatingSelection, "the paste is floating, ready to be dragged", "no float")

        canvas.commitFloatingSelection()
        let topLeft = editor.document.bitmap.pixel(x: 0, y: editor.document.height - 1)
        check(topLeft.r > 200 && topLeft.g < 120,
              "the pasted image lands in the top-left corner", "corner pixel \(topLeft)")

        // 3. Grow and paste undo together, as one step.
        editor.undo()
        check(editor.canvasSize == CGSize(width: 1024, height: 768),
              "one undo puts back both the pixels and the canvas size", "got \(editor.canvasSize)")
        let restored = editor.document.bitmap.pixel(x: 0, y: editor.document.height - 1)
        check(restored.r > 200 && restored.g > 200 && restored.b > 200,
              "the canvas is white again after the undo", "corner pixel \(restored)")

        // 4. Redo after that undo brings the pasted picture back, canvas and all.
        editor.redo()
        check(editor.canvasSize == CGSize(width: 2000, height: 1500),
              "redo puts the grown canvas back", "got \(editor.canvasSize)")
        let redone = editor.document.bitmap.pixel(x: 0, y: editor.document.height - 1)
        check(redone.r > 200 && redone.g < 120,
              "redo puts the pasted pixels back, not an empty canvas", "corner pixel \(redone)")

        // 5. Escape cancels a paste that grew the canvas — including the growth.
        reset(editor, width: 1024, height: 768)
        put(image(width: 2000, height: 1500, colour: .systemRed))
        canvas.pasteFromClipboard(from: board)
        canvas.keyDown(with: escapeKey())
        check(editor.canvasSize == CGSize(width: 1024, height: 768),
              "Escape after a grown paste puts the canvas size back",
              "got \(editor.canvasSize)")
        let cancelled = editor.document.bitmap.pixel(x: 0, y: editor.document.height - 1)
        check(cancelled.r > 200 && cancelled.g > 200 && cancelled.b > 200,
              "Escape leaves no pasted pixels behind", "corner pixel \(cancelled)")

        // 6. Undoing with the paste still floating keeps it in the history.
        reset(editor, width: 1024, height: 768)
        put(image(width: 1400, height: 900, colour: .systemRed))
        canvas.pasteFromClipboard(from: board)
        editor.undo()
        check(editor.canvasSize == CGSize(width: 1024, height: 768),
              "undo while the paste is still floating removes it", "got \(editor.canvasSize)")
        editor.redo()
        check(editor.canvasSize == CGSize(width: 1400, height: 900),
              "and redo brings that floating paste back", "got \(editor.canvasSize)")

        // 7. Cancelling a paste leaves a saved picture saved.
        reset(editor, width: 1024, height: 768)
        put(image(width: 2000, height: 1500, colour: .systemRed))
        canvas.pasteFromClipboard(from: board)
        canvas.keyDown(with: escapeKey())
        check(!editor.isDirty && !editor.document.isDirty,
              "a cancelled paste does not leave the picture marked edited",
              "still dirty")

        // 8. Transparency survives the trip through the clipboard.
        put(halfTransparentImage())
        editor.document.isDirty = false
        editor.isDirty = false
        editor.newFromClipboard(from: board)
        check(editor.document.hasAlpha,
              "an imported picture keeps its transparency", "hasAlpha false")
        let clear = editor.document.bitmap.pixel(x: 1, y: 1)
        check(clear.a == 0, "transparent pixels are still transparent, not white",
              "corner pixel \(clear)")

        // 9. A small paste leaves the canvas alone.
        reset(editor, width: 1024, height: 768)
        put(image(width: 200, height: 100, colour: .systemGreen))
        canvas.pasteFromClipboard(from: board)
        check(editor.canvasSize == CGSize(width: 1024, height: 768),
              "a paste that already fits does not resize the picture", "got \(editor.canvasSize)")

        // 10. The byte budget drops the oldest step rather than growing without end.
        reset(editor, width: 1200, height: 900)
        let budgeted = PaintDocument(width: 1200, height: 900)
        for _ in 0..<40 {
            budgeted.apply(.rotateRight)     // a whole-canvas step: it cannot be a patch
        }
        check(budgeted.history.byteCount <= budgeted.history.byteBudget,
              "whole-canvas steps stay inside the undo memory budget",
              "\(budgeted.history.byteCount / 1_048_576) MB over a budget of \(budgeted.history.byteBudget / 1_048_576) MB")
        check(budgeted.history.canUndo, "and the history keeps at least one step", "no undo left")

        // 11. A canvas past the pixel limit is refused, not allocated.
        reset(editor, width: 1024, height: 768)
        editor.resizeCanvas(width: 32768, height: 32768, scaleContents: false)
        check(editor.canvasSize == CGSize(width: 1024, height: 768),
              "a resize past the pixel limit is refused instead of allocating 4 GB",
              "got \(editor.canvasSize)")

        // 12. Every tool's undo puts back exactly what it changed. With verification on,
        // each step keeps a full snapshot beside its patch and the two are compared after
        // the undo — which is what catches a tool that draws somewhere it did not declare.
        PaintDocument.verifiesUndo = true
        let drags: [(String, Tool)] = [
            ("pencil", .pencil), ("brush", .brush), ("eraser", .eraser), ("airbrush", .airbrush),
            ("line", .line), ("rectangle", .rectangle), ("rounded rectangle", .roundedRectangle),
            ("ellipse", .ellipse), ("gradient", .gradient),
        ]
        for (name, tool) in drags {
            reset(editor, width: 400, height: 300)
            paint(editor, canvas)                       // something to undo back to
            editor.tool = tool
            drag(canvas, from: CGPoint(x: 40, y: 40), to: CGPoint(x: 300, y: 220))
            let changed = editor.document.history.canUndo
            editor.undo()
            check(changed && PaintDocument.takeVerificationFailures().isEmpty,
                  "undo puts back every pixel the \(name) drew", "see above")
        }

        // The tools that work from a click rather than a drag.
        reset(editor, width: 400, height: 300)
        paint(editor, canvas)
        editor.tool = .fill
        click(canvas, at: CGPoint(x: 200, y: 150))
        editor.undo()
        check(PaintDocument.takeVerificationFailures().isEmpty,
              "undo puts back every pixel the fill covered", "see above")

        reset(editor, width: 400, height: 300)
        paint(editor, canvas)
        editor.tool = .clone
        click(canvas, at: CGPoint(x: 60, y: 60), option: true)      // set the source
        drag(canvas, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 260, y: 190))
        editor.undo()
        check(PaintDocument.takeVerificationFailures().isEmpty,
              "undo puts back every pixel the clone stamp covered", "see above")

        // Text: the box is a real subview, so type into it and stamp it. The second string
        // is a tower of combining marks, which paints far outside its own line box — the
        // case that proves the capture follows the glyphs and not the typographic metrics.
        for (name, string) in [("text", "Daub"),
                               ("text that paints outside its line box",
                                "x" + String(repeating: "\u{030D}", count: 30)),
                               ("wrapped text in a dragged box", "a box of words that wraps over lines")] {
            reset(editor, width: 400, height: 300)
            editor.tool = .text
            if name.hasPrefix("wrapped") {
                drag(canvas, from: CGPoint(x: 40, y: 250), to: CGPoint(x: 160, y: 200))
            } else {
                click(canvas, at: CGPoint(x: 60, y: 120))
            }
            guard let box = canvas.textBox else {
                check(false, "the text tool opens a box to type in", "no box appeared")
                continue
            }
            box.textView.insertText(string, replacementRange: box.textView.selectedRange())
            canvas.commitText()
            editor.undo()
            check(PaintDocument.takeVerificationFailures().isEmpty,
                  "undo puts back every pixel the \(name) covered", "see above")
        }

        // Whole-picture operations, including the ones that change the canvas size.
        reset(editor, width: 400, height: 300)
        paint(editor, canvas)
        let doc2 = editor.document
        doc2.clear(with: .systemBlue); editor.undo()
        doc2.apply(.invert); editor.undo()
        doc2.apply(.flipHorizontal); editor.undo()
        doc2.apply(.flipVertical); editor.undo()
        doc2.apply(.rotateRight); editor.undo()
        doc2.replaceColour(.white, with: .systemPink, tolerance: 20); editor.undo()
        doc2.crop(to: CGRect(x: 10, y: 10, width: 100, height: 80)); editor.undo()
        doc2.resizeCanvas(to: 700, 500, fill: .white); editor.undo()
        doc2.scaleImage(to: 200, 150); editor.undo()
        check(PaintDocument.takeVerificationFailures().isEmpty,
              "undo puts back every pixel of a whole-picture operation", "see above")
        check(editor.canvasSize == CGSize(width: 400, height: 300),
              "and the canvas is back to the size it started at", "got \(editor.canvasSize)")
        PaintDocument.verifiesUndo = false

        // 13. What that history costs: tiles under the strokes, no canvas anywhere.
        reset(editor, width: 2000, height: 1500)
        let doc3 = editor.document
        editor.tool = .pencil
        for step in 0..<32 {
            drag(canvas, from: CGPoint(x: 20 + step * 5, y: 20), to: CGPoint(x: 20 + step * 5, y: 60))
        }
        let canvasBytes = doc3.width * doc3.height * Bitmap.bytesPerPixel
        check(doc3.history.depth == 32, "thirty-two strokes are thirty-two undo steps",
              "depth \(doc3.history.depth)")
        check(doc3.history.byteCount < canvasBytes / 4,
              "a history of strokes costs a fraction of one canvas",
              "\(doc3.history.byteCount / 1024) KB against a canvas of \(canvasBytes / 1_048_576) MB")

        // 13a. A fat diagonal brush stroke: the capture squares are spaced along the path,
        // so a wide stroke's edges have to fall inside them.
        reset(editor, width: 600, height: 600)
        PaintDocument.verifiesUndo = true
        editor.strokeWidth = 100
        editor.tool = .brush
        drag(canvas, from: CGPoint(x: 120, y: 120), to: CGPoint(x: 480, y: 480))
        editor.undo()
        check(PaintDocument.takeVerificationFailures().isEmpty,
              "undo puts back every pixel of a 100-wide diagonal stroke", "see above")

        // 13b. ⌘Z in the middle of a drag. The stroke must not go on painting into a step
        // that is no longer being journalled.
        reset(editor, width: 400, height: 400)
        editor.tool = .brush
        editor.strokeWidth = 20
        if let down = mouse(.leftMouseDown, canvas, at: CGPoint(x: 50, y: 50)),
           let moved = mouse(.leftMouseDragged, canvas, at: CGPoint(x: 150, y: 150)),
           let more = mouse(.leftMouseDragged, canvas, at: CGPoint(x: 250, y: 250)),
           let up = mouse(.leftMouseUp, canvas, at: CGPoint(x: 350, y: 350)) {
            canvas.mouseDown(with: down)
            canvas.mouseDragged(with: moved)
            editor.undo()                       // mid-drag
            canvas.mouseDragged(with: more)
            canvas.mouseUp(with: up)
            let later = editor.document.bitmap.pixel(x: 300, y: 300)
            check(later.r > 200 && later.g > 200 && later.b > 200,
                  "an undo in the middle of a drag ends the stroke rather than letting it "
                  + "paint into a step nobody is recording",
                  "pixel \(later) — the drag went on painting")
            let earlier = editor.document.bitmap.pixel(x: 100, y: 100)
            check(earlier.r > 200 && earlier.g > 200 && earlier.b > 200,
                  "and the half of the stroke that was already painted is undone",
                  "pixel \(earlier)")
        }
        editor.strokeWidth = 4
        PaintDocument.verifiesUndo = false

        // 14. A hairline from corner to corner has the bounding box of the whole picture
        // and covers a thousandth of it. The step must cost what it covers.
        reset(editor, width: 2000, height: 1500)
        let doc4 = editor.document
        editor.tool = .line
        drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 1990, y: 1490))
        check(doc4.history.byteCount < doc4.width * doc4.height * Bitmap.bytesPerPixel / 5,
              "a diagonal line costs the pixels along it, not its bounding box",
              "\(doc4.history.byteCount / 1024) KB")
        editor.undo()
        let corner = doc4.bitmap.pixel(x: 1000, y: 750)
        check(corner.r > 200 && corner.g > 200 && corner.b > 200,
              "and undoing it still clears the whole line", "middle pixel \(corner)")

        // 15. One black pixel swapped on a white canvas costs one tile, not the canvas.
        reset(editor, width: 2000, height: 1500)
        let doc5 = editor.document
        doc5.bitmap.setPixel(x: 900, y: 700, to: RGBA(r: 0, g: 0, b: 0))
        doc5.replaceColour(.black, with: .systemPink, tolerance: 0)
        check(doc5.history.byteCount <= 4 * Bitmap.snapshotTileSize * Bitmap.snapshotTileSize * 4,
              "swapping one pixel's colour costs one tile",
              "\(doc5.history.byteCount / 1024) KB")

        // 16. One translucent brush stroke must apply its opacity once. Repeated drag
        // events at the same point used to stack round caps into a dark dot.
        reset(editor, width: 160, height: 80)
        editor.tool = .brush
        editor.strokeWidth = 16
        editor.brushOpacity = 0.25
        editor.primary = .black
        let points = [CGPoint(x: 20, y: 40), CGPoint(x: 40, y: 40),
                      CGPoint(x: 60, y: 40)] + Array(repeating: CGPoint(x: 60, y: 40), count: 10)
                      + [CGPoint(x: 80, y: 40)]
        if let down = mouse(.leftMouseDown, canvas, at: points[0]),
           let up = mouse(.leftMouseUp, canvas, at: points.last!) {
            canvas.mouseDown(with: down)
            for point in points.dropFirst() {
                if let moved = mouse(.leftMouseDragged, canvas, at: point) {
                    canvas.mouseDragged(with: moved)
                }
            }
            canvas.mouseUp(with: up)
        }
        let even = editor.document.bitmap.pixel(x: 50, y: 40)
        let paused = editor.document.bitmap.pixel(x: 60, y: 40)
        check(abs(Int(even.r) - Int(paused.r)) <= 5 && paused.r > 180,
              "a paused translucent brush stays as light as the rest of its stroke",
              "moving \(even), paused \(paused)")

        // 9. The cursor outlines the tool's real width at the current zoom.
        editor.zoom = 1
        editor.tool = .brush
        editor.strokeWidth = 12
        let brushAt1 = canvas.tipCursor()
        editor.zoom = 4
        let brushAt4 = canvas.tipCursor()
        check(brushAt1.map { $0.image.size.width } == 16 && brushAt4.map { $0.image.size.width } == 52,
              "the brush cursor is as wide as the stroke, and grows with zoom",
              "widths \(String(describing: brushAt1?.image.size)) \(String(describing: brushAt4?.image.size))")
        check(brushAt4.map { $0.hotSpot == NSPoint(x: 26, y: 26) } == true,
              "the brush cursor paints from its centre", "hot spot \(String(describing: brushAt4?.hotSpot))")
        editor.zoom = 1
        editor.tool = .airbrush
        editor.sprayRadius = 14
        check(canvas.tipCursor().map { $0.image.size.width } == 33,
              "the airbrush cursor spans the whole spray area", "\(String(describing: canvas.tipCursor()?.image.size))")
        editor.tool = .pencil
        editor.pencilSize = 1
        check(canvas.tipCursor() == nil, "a one-pixel pencil keeps the crosshair", "got an outline")
        if let dir = ProcessInfo.processInfo.environment["DAUB_SELFTEST_CURSORS"] {
            let shots: [(Tool, CGFloat, String)] = [(.brush, 4, "brush"), (.airbrush, 3, "airbrush"), (.eraser, 2, "eraser")]
            for (tool, zoom, name) in shots {
                editor.tool = tool
                editor.zoom = zoom
                if let image = canvas.tipCursor()?.image, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
                }
            }
        }

        checkText(editor, canvas)
        checkScrollZoom(editor, canvas)

        FileHandle.standardError.write(Data("selftest: \(failures == 0 ? "all checks passed" : "\(failures) failed")\n".utf8))
        exit(failures == 0 ? 0 : 1)
    }


    // MARK: - Driving the tools

    /// A synthetic mouse event at a point in *canvas* coordinates.
    private static func mouse(_ type: NSEvent.EventType, _ canvas: CanvasView, at p: CGPoint,
                              option: Bool = false) -> NSEvent? {
        let inView = CGPoint(x: p.x * canvas.zoom, y: p.y * canvas.zoom)
        let inWindow = canvas.convert(inView, to: nil)
        return NSEvent.mouseEvent(with: type, location: inWindow,
                                  modifierFlags: option ? [.option] : [],
                                  timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0,
                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }

    private static func drag(_ canvas: CanvasView, from a: CGPoint, to b: CGPoint) {
        guard let down = mouse(.leftMouseDown, canvas, at: a),
              let move = mouse(.leftMouseDragged, canvas, at: CGPoint(x: (a.x + b.x) / 2,
                                                                     y: (a.y + b.y) / 2)),
              let end = mouse(.leftMouseUp, canvas, at: b) else { return }
        canvas.mouseDown(with: down)
        canvas.mouseDragged(with: move)
        canvas.mouseUp(with: end)
    }

    private static func click(_ canvas: CanvasView, at p: CGPoint, option: Bool = false) {
        guard let down = mouse(.leftMouseDown, canvas, at: p, option: option),
              let up = mouse(.leftMouseUp, canvas, at: p, option: option) else { return }
        canvas.mouseDown(with: down)
        canvas.mouseUp(with: up)
    }

    /// Something for the next operation to change, so an undo has work to do.
    private static func paint(_ editor: Editor, _ canvas: CanvasView) {
        editor.tool = .brush
        drag(canvas, from: CGPoint(x: 30, y: 30), to: CGPoint(x: 340, y: 240))
        editor.document.isDirty = false
        editor.isDirty = false
    }

    // MARK: - Text tool

    private static func typeText(_ canvas: CanvasView, _ string: String) {
        guard let tv = canvas.textBox?.textView else { return }
        tv.insertText(string, replacementRange: tv.selectedRange())
    }

    /// The box around every pixel that is not the white background, or nil.
    private static func ink(_ doc: PaintDocument) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<doc.height {
            for x in 0..<doc.width {
                let p = doc.bitmap.pixel(x: x, y: y)
                if p.r < 200 || p.g < 200 || p.b < 200 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        return maxX < 0 ? nil : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private static func pixels(_ doc: PaintDocument) -> Data {
        guard let image = doc.bitmap.makeImage(), let data = image.dataProvider?.data else { return Data() }
        return data as Data
    }

    private static func commandReturn(_ canvas: CanvasView) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                         windowNumber: canvas.window?.windowNumber ?? 0, context: nil,
                         characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                         keyCode: 36)!
    }

    private static func checkText(_ editor: Editor, _ canvas: CanvasView) {
        let sentence = "The quick brown fox jumps over the lazy dog and keeps on running"
        editor.zoom = 1
        editor.fontName = "Helvetica Neue"
        editor.fontSize = 28
        editor.primary = .black
        let line = editor.textFont.ascender - editor.textFont.descender + editor.textFont.leading

        // A click gives one line that runs as long as you type and never breaks by itself.
        reset(editor, width: 1400, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 20, y: 150))
        typeText(canvas, sentence)
        let free = canvas.textBox?.textRect ?? .zero
        check(free.height < line * 1.5 && free.width > 600,
              "a clicked text line does not wrap by itself, however long it gets",
              "box \(free), line height \(line)")
        canvas.commitText()
        let freeInk = ink(editor.document)
        check(freeInk.map { $0.height < line * 1.5 && $0.width > 600 } == true,
              "and it is stamped as the one line it was typed on", "ink \(String(describing: freeInk))")
        check(freeInk.map { abs($0.midY - 150) < line * 0.6 } == true,
              "the first line sits on the point that was clicked", "ink \(String(describing: freeInk))")

        // A drag sets where the lines end: they wrap at its width, on screen and in the picture.
        reset(editor, width: 600, height: 400)
        editor.tool = .text
        drag(canvas, from: CGPoint(x: 40, y: 360), to: CGPoint(x: 240, y: 300))
        typeText(canvas, sentence)
        let boxed = canvas.textBox?.textRect ?? .zero
        check(boxed.width == 200 && boxed.height > line * 2.5,
              "a dragged text box wraps its lines at the width it was dragged to", "box \(boxed)")
        canvas.commitText()
        let boxedInk = ink(editor.document)
        check(boxedInk.map { $0.minX >= 38 && $0.maxX <= 242 && $0.maxY <= 362 && $0.height > line * 2.5 } == true,
              "and the stamped text stays inside that width, on the same lines",
              "ink \(String(describing: boxedInk))")

        // Dragging the box's side re-wraps it.
        reset(editor, width: 900, height: 400)
        editor.tool = .text
        drag(canvas, from: CGPoint(x: 40, y: 360), to: CGPoint(x: 240, y: 300))
        typeText(canvas, sentence)
        if let box = canvas.textBox {
            let before = box.textRect
            let edge = box.convert(CGPoint(x: box.bounds.maxX - 3, y: box.bounds.midY), to: nil)
            let move = { (type: NSEvent.EventType, dx: CGFloat) in
                NSEvent.mouseEvent(with: type, location: CGPoint(x: edge.x + dx, y: edge.y), modifierFlags: [],
                                   timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            box.mouseDown(with: move(.leftMouseDown, 0))
            box.mouseDragged(with: move(.leftMouseDragged, 200))
            box.mouseUp(with: move(.leftMouseUp, 400))
            let after = box.textRect
            check(after.width == 600 && after.height < before.height && after.minX == before.minX
                    && after.maxY == before.maxY,
                  "dragging the side of a text box widens it and re-wraps the text",
                  "before \(before), after \(after)")
        } else {
            check(false, "dragging the side of a text box widens it", "no box")
        }
        canvas.cancelText()

        // Return is a new line, not the end of the text; ⌘Return stamps it.
        reset(editor, width: 600, height: 400)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 300))
        typeText(canvas, "first")
        canvas.textBox?.textView.insertNewline(nil)
        typeText(canvas, "second")
        check(canvas.textBox?.string == "first\nsecond",
              "Return starts a new line in the text box", "text \(String(describing: canvas.textBox?.string))")
        let twoLines = canvas.textBox?.textRect.height ?? 0
        check(twoLines > line * 1.5, "and the box grows to hold it", "height \(twoLines)")
        _ = canvas.textBox?.textView.performKeyEquivalent(with: commandReturn(canvas))
        check(canvas.textBox == nil && editor.document.history.canUndo,
              "⌘Return stamps the text", "box still open: \(canvas.textBox != nil)")
        check(ink(editor.document).map { $0.height > line * 1.5 } == true,
              "both lines are in the picture", "ink \(String(describing: ink(editor.document)))")

        // A colour picked mid-word: the sidebar takes the focus, the box must stay open, take
        // the colour at once, and keep it for what is typed after.
        reset(editor, width: 600, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 150))
        typeText(canvas, "Hello ")
        canvas.window?.makeFirstResponder(nil)          // the click on a swatch
        check(canvas.textBox != nil, "clicking away to the colours does not stamp the text", "box gone")
        editor.primary = Color(.sRGB, red: 1, green: 0, blue: 0)
        canvas.syncTextStyle()
        check(canvas.window?.firstResponder === canvas.textBox?.textView,
              "and typing carries on in the box afterwards", "focus \(String(describing: canvas.window?.firstResponder))")
        typeText(canvas, "world")
        let storage = canvas.textBox?.textView.textStorage
        let redAt = { (i: Int) -> Bool in
            guard let c = (storage?.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor)?
                .usingColorSpace(.sRGB) else { return false }
            return c.redComponent > 0.9 && c.greenComponent < 0.1
        }
        check(redAt(0) && redAt(8), "a colour picked while typing recolours the text already typed and what follows",
              "first \(redAt(0)), later \(redAt(8))")
        canvas.commitText()
        var reddish = 0, blackish = 0
        for y in 0..<editor.document.height {
            for x in 0..<editor.document.width {
                let p = editor.document.bitmap.pixel(x: x, y: y)
                if p.r > 200 && p.g < 60 { reddish += 1 }
                if p.r < 60 && p.g < 60 && p.b < 60 { blackish += 1 }
            }
        }
        check(reddish > 50 && blackish == 0, "and the stamped text is in the new colour",
              "red \(reddish), black \(blackish)")
        editor.primary = .black

        // With some of it selected, a colour only changes the selection.
        reset(editor, width: 600, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 150))
        typeText(canvas, "AB CD")
        canvas.textBox?.textView.setSelectedRange(NSRange(location: 0, length: 2))
        editor.primary = Color(.sRGB, red: 0, green: 0, blue: 1)
        canvas.syncTextStyle()
        let colourAt = { (i: Int) -> NSColor? in
            (canvas.textBox?.textView.textStorage?.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor)?
                .usingColorSpace(.sRGB)
        }
        check((colourAt(0)?.blueComponent ?? 0) > 0.9 && (colourAt(3)?.blueComponent ?? 1) < 0.1,
              "a colour picked with text selected changes only the selection",
              "first \(String(describing: colourAt(0))), last \(String(describing: colourAt(3)))")
        canvas.cancelText()
        editor.primary = .black

        // Size and font picked mid-typing restyle the box too.
        reset(editor, width: 800, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 150))
        typeText(canvas, "Bigger")
        let small = canvas.textBox?.textRect.height ?? 0
        editor.fontSize = 72
        editor.fontName = "Menlo"
        canvas.syncTextStyle()
        let font = canvas.textBox?.textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        check(font?.pointSize == 72 && font?.familyName == "Menlo" && (canvas.textBox?.textRect.height ?? 0) > small * 2,
              "a size and font picked while typing restyle the text and the box",
              "font \(String(describing: font)), height \(small) → \(canvas.textBox?.textRect.height ?? 0)")
        canvas.cancelText()
        editor.fontSize = 28
        editor.fontName = "Helvetica Neue"

        // What is on screen is what is stamped, at any zoom.
        var stamps: [Data] = []
        for zoom: CGFloat in [1, 3] {
            reset(editor, width: 300, height: 200)
            editor.zoom = zoom
            canvas.applyZoom()
            editor.tool = .text
            drag(canvas, from: CGPoint(x: 20, y: 180), to: CGPoint(x: 140, y: 120))
            typeText(canvas, "Same words at any zoom")
            canvas.commitText()
            stamps.append(pixels(editor.document))
        }
        editor.zoom = 1
        canvas.applyZoom()
        check(stamps.count == 2 && stamps[0] == stamps[1],
              "text typed at 300% stamps the same pixels as at 100%", "the two pictures differ")

        // ⌘Z while typing takes back typing, then the box, and only then the picture.
        reset(editor, width: 400, height: 300)
        paint(editor, canvas)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 260))
        typeText(canvas, "abc")
        editor.undo()
        check(canvas.textBox?.string == "", "undo while typing takes back the typing",
              "text \(String(describing: canvas.textBox?.string))")
        editor.redo()
        check(canvas.textBox?.string == "abc", "and redo puts it back",
              "text \(String(describing: canvas.textBox?.string))")
        editor.undo()
        editor.undo()
        let stroke = editor.document.bitmap.pixel(x: 185, y: 135)
        check(canvas.textBox == nil && stroke.r < 230,
              "the next undo closes the empty box and leaves the picture alone",
              "box \(canvas.textBox != nil), stroke pixel \(stroke)")

        // Escape throws the text away and leaves no step behind.
        reset(editor, width: 400, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 150))
        typeText(canvas, "gone")
        canvas.textBox?.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        check(canvas.textBox == nil && !editor.document.history.canUndo && ink(editor.document) == nil,
              "Escape cancels the text without touching the picture", "something was left")

        // A click outside the box stamps it and does nothing else.
        reset(editor, width: 400, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 250))
        typeText(canvas, "done")
        click(canvas, at: CGPoint(x: 200, y: 80))
        check(canvas.textBox == nil && editor.document.history.depth == 1,
              "clicking outside the box stamps the text without opening another box",
              "box \(canvas.textBox != nil), depth \(editor.document.history.depth)")

        // A colour picked a moment before the stamp, before SwiftUI has pushed it to the box.
        reset(editor, width: 400, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 150))
        typeText(canvas, "late")
        editor.primary = Color(.sRGB, red: 1, green: 0, blue: 0)
        canvas.commitText()
        let lateInk = ink(editor.document)
        let lateRed = lateInk.map { r in
            (Int(r.minX)..<Int(r.maxX)).contains { x in
                (Int(r.minY)..<Int(r.maxY)).contains { y in
                    let p = editor.document.bitmap.pixel(x: x, y: y)
                    return p.r > 200 && p.g < 60
                }
            }
        } ?? false
        check(lateRed, "a colour picked just before stamping is the colour stamped", "no red pixels")
        editor.primary = .black

        // A tall, narrow drag is a narrow box, not a click.
        reset(editor, width: 400, height: 400)
        editor.tool = .text
        drag(canvas, from: CGPoint(x: 100, y: 350), to: CGPoint(x: 103, y: 100))
        typeText(canvas, "narrow words")
        check(canvas.textBox.map { $0.textRect.width < 20 && $0.textRect.height > line * 2.5 } == true,
              "a tall narrow drag opens a narrow box that wraps",
              "box \(String(describing: canvas.textBox?.textRect))")
        canvas.cancelText()

        // Asking whether to save must leave the text editable: the user may press Cancel.
        reset(editor, width: 400, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 150))
        typeText(canvas, "unsaved")
        check(editor.hasUnsavedWork && canvas.textBox != nil && !editor.document.history.canUndo,
              "text still being typed counts as unsaved work without being stamped",
              "unsaved \(editor.hasUnsavedWork), box \(canvas.textBox != nil)")
        canvas.cancelText()

        // Switching tool stamps it too.
        reset(editor, width: 400, height: 300)
        editor.tool = .text
        click(canvas, at: CGPoint(x: 40, y: 250))
        typeText(canvas, "kept")
        editor.tool = .brush
        check(canvas.textBox == nil && ink(editor.document) != nil,
              "switching tool stamps the text rather than losing it", "no text in the picture")

        // A picture of an open box, for a person to look at.
        if let dir = ProcessInfo.processInfo.environment["DAUB_SELFTEST_SHOTS"] {
            reset(editor, width: 700, height: 420)
            editor.zoom = 1.5
            canvas.applyZoom()
            editor.tool = .text
            drag(canvas, from: CGPoint(x: 40, y: 380), to: CGPoint(x: 330, y: 300))
            typeText(canvas, "A box you drag out wraps its lines at its own width. ")
            editor.primary = Color(.sRGB, red: 0.85, green: 0.1, blue: 0.1)
            canvas.syncTextStyle()
            canvas.textBox?.textView.setSelectedRange(NSRange(location: canvas.textBox?.string.count ?? 0, length: 0))
            typeText(canvas, "Pick a colour mid-sentence and it shows at once.")
            canvas.window?.displayIfNeeded()
            Screenshot.capture(to: URL(fileURLWithPath: dir).appendingPathComponent("text-box.png"))
            canvas.cancelText()
            editor.zoom = 1
            editor.primary = .black
        }
    }


    // MARK: - Zooming with the scroll wheel

    private static func scroll(lines: Int32 = 0, points: Int32 = 0, flags: CGEventFlags,
                               momentum: Int64 = 0) -> NSEvent? {
        let units: CGScrollEventUnit = points != 0 ? .pixel : .line
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                               wheel1: points != 0 ? points : lines, wheel2: 0, wheel3: 0)
        else {
            check(false, "a synthetic scroll event can be made", "CGEvent returned nil")
            return nil
        }
        cg.flags = flags
        if momentum != 0 { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum) }
        guard let event = NSEvent(cgEvent: cg) else {
            check(false, "a synthetic scroll event can be made", "NSEvent returned nil")
            return nil
        }
        return event
    }

    /// Window point of a canvas pixel, and the canvas pixel under a window point.
    private static func windowPoint(_ canvas: CanvasView, _ p: CGPoint) -> CGPoint {
        canvas.convert(CGPoint(x: p.x * canvas.zoom, y: p.y * canvas.zoom), to: nil)
    }

    private static func pixelUnder(_ canvas: CanvasView, _ w: CGPoint) -> CGPoint {
        let v = canvas.convert(w, from: nil)
        return CGPoint(x: v.x / canvas.zoom, y: v.y / canvas.zoom)
    }

    private static func setZoom(_ editor: Editor, _ canvas: CanvasView, _ zoom: CGFloat) {
        editor.zoom = zoom
        canvas.applyZoom()
    }

    private static func checkScrollZoom(_ editor: Editor, _ canvas: CanvasView) {
        reset(editor, width: 1600, height: 1200)
        setZoom(editor, canvas, 1)
        guard let scrollView = canvas.enclosingScrollView as? CanvasScrollView else {
            check(false, "the canvas sits in the zooming scroll view", "wrong scroll view")
            return
        }
        let clip = scrollView.contentView
        let anchor = CGPoint(x: 700, y: 500)
        canvas.scrollToVisible(CGRect(x: anchor.x - 100, y: anchor.y - 100, width: 200, height: 200))

        // Routing: through the scroll view, the way the window delivers a real scroll.
        // AppKit does not pan for a synthetic wheel event, so what is checked is the hand-off:
        // the canvas declines it and the zoom is untouched.
        guard let plain = scroll(lines: -3, flags: []) else { return }
        scrollView.scrollWheel(with: plain)
        check(!canvas.zoomScroll(plain, at: canvas.convert(.zero, to: nil)) && editor.zoom == 1,
              "a scroll with no modifier is left to pan and does not zoom", "zoom \(editor.zoom)")
        guard let routed = scroll(lines: 3, flags: .maskCommand) else { return }
        scrollView.scrollWheel(with: routed)
        check(editor.zoom != 1, "a ⌘-scroll reaching the scroll view zooms", "zoom \(editor.zoom)")

        // One notch, one preset, in the direction the hand moved: a line delta of +3 is the
        // wheel turned away from the user, unless the device reports itself inverted.
        setZoom(editor, canvas, 1)
        canvas.scrollToVisible(CGRect(x: anchor.x - 100, y: anchor.y - 100, width: 200, height: 200))
        let w = windowPoint(canvas, anchor)
        guard let wheel = scroll(lines: 3, flags: .maskCommand) else { return }
        canvas.zoomScroll(wheel, at: w)
        let expected: CGFloat = wheel.isDirectionInvertedFromDevice ? 0.5 : 2
        check(editor.zoom == expected, "one ⌘-wheel notch away from you moves one preset in",
              "zoom \(editor.zoom), expected \(expected)")
        let drift = pixelUnder(canvas, w)
        check(abs(drift.x - anchor.x) < 1 && abs(drift.y - anchor.y) < 1,
              "the pixel under the pointer stays under it as the wheel zooms",
              "now \(drift), was \(anchor), scroll \(clip.bounds.origin)")

        setZoom(editor, canvas, 2)
        canvas.scrollToVisible(CGRect(x: anchor.x * 2 - 100, y: anchor.y * 2 - 100, width: 200, height: 200))
        let w2 = windowPoint(canvas, anchor)
        for flag in [CGEventFlags.maskAlternate, .maskControl] {
            let was = editor.zoom
            guard let e = scroll(lines: -3, flags: flag) else { return }
            check(canvas.zoomScroll(e, at: w2) && editor.zoom != was,
                  "⌥ and ⌃ with the wheel zoom too (\(flag == .maskAlternate ? "⌥" : "⌃"))",
                  "zoom stayed \(editor.zoom)")
        }

        setZoom(editor, canvas, 1)
        guard let smooth = scroll(points: 20, flags: .maskCommand) else { return }
        canvas.zoomScroll(smooth, at: windowPoint(canvas, anchor))
        check(smooth.hasPreciseScrollingDeltas && editor.zoom != 1
              && !ZoomRule.steps.contains(editor.zoom),
              "a trackpad scroll with ⌘ zooms smoothly, between the presets",
              "precise \(smooth.hasPreciseScrollingDeltas), zoom \(editor.zoom)")

        // The coasting tail of a zoom flick does not turn into a pan when ⌘ is let go.
        guard let coast = scroll(points: 20, flags: [], momentum: 2) else { return }
        let zoomed = editor.zoom
        let wCoast = windowPoint(canvas, anchor)
        check(canvas.zoomScroll(coast, at: wCoast) && editor.zoom == zoomed,
              "momentum after a ⌘-trackpad zoom is swallowed, not panned",
              "passed on: \(editor.zoom)")
        guard let coastEnd = scroll(points: 0, flags: [], momentum: 3),
              let laterPan = scroll(points: 20, flags: [], momentum: 2) else { return }
        canvas.zoomScroll(coastEnd, at: wCoast)
        check(!canvas.zoomScroll(laterPan, at: wCoast),
              "after the zoom's momentum ends, a plain flick pans again", "still swallowed")

        // A big picture fitted deep below 25% zooms in and back out to its fit.
        reset(editor, width: 8000, height: 6000)
        canvas.zoomToFitIfTooLarge()
        canvas.applyZoom()
        let fit = editor.zoom
        guard let inward = scroll(points: 60, flags: .maskCommand),
              let outward = scroll(points: -120, flags: .maskCommand) else { return }
        canvas.zoomScroll(inward, at: windowPoint(canvas, CGPoint(x: 4000, y: 3000)))
        let mid = editor.zoom
        canvas.zoomScroll(outward, at: windowPoint(canvas, CGPoint(x: 4000, y: 3000)))
        check(fit < 0.25 && mid != fit && abs(editor.zoom - fit) < 0.0001,
              "a deep fit zoomed in with the trackpad zooms back out to the fit",
              "fit \(fit), in \(mid), back \(editor.zoom)")

        // Zooming in the middle of a stroke would join it to a different pixel.
        reset(editor, width: 400, height: 300)
        setZoom(editor, canvas, 1)
        editor.tool = .brush
        guard let down = mouse(.leftMouseDown, canvas, at: CGPoint(x: 50, y: 50)),
              let up = mouse(.leftMouseUp, canvas, at: CGPoint(x: 50, y: 50)),
              let midDrag = scroll(lines: 3, flags: .maskCommand) else { return }
        canvas.mouseDown(with: down)
        canvas.zoomScroll(midDrag, at: down.locationInWindow)
        check(editor.zoom == 1, "the wheel does not zoom while a stroke is being drawn",
              "zoom \(editor.zoom)")
        canvas.mouseUp(with: up)

        setZoom(editor, canvas, 1)
    }

    // MARK: - Helpers


    /// Back to a clean, undirtied document without the unsaved-work alert a headless run
    /// could never answer.
    private static func reset(_ editor: Editor, width: Int, height: Int) {
        editor.canvas?.deselect()
        editor.document.isDirty = false
        editor.isDirty = false
        editor.newDocument(width: width, height: height)
        editor.document.isDirty = false
        editor.isDirty = false
    }

    private static func image(width: Int, height: Int, colour: NSColor) -> CGImage {
        let bitmap = Bitmap(width: width, height: height, fill: colour.cgColor)
        return bitmap.makeImage()!
    }

    /// Left half solid, right half empty — the shape of a window screenshot's corners.
    private static func halfTransparentImage() -> CGImage {
        let bitmap = Bitmap(width: 40, height: 40)
        bitmap.context.setFillColor(NSColor.systemRed.cgColor)
        bitmap.context.fill(CGRect(x: 20, y: 0, width: 20, height: 40))
        return bitmap.makeImage()!
    }

    private static func put(_ image: CGImage) {
        ImageFile.writeToPasteboard(image, to: board)
    }

    private static func escapeKey() -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: 0, context: nil, characters: "\u{1b}",
                         charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    }

    /// Every toolbox setting, changed through the editor the way the UI changes it, comes
    /// back in a second editor reading the same store — the next launch, crash or not.
    private static func checkSettingsSurviveRelaunch() {
        let suite = "Daub.selftest.settings"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = Editor(settings: ToolSettingsStore(defaults: defaults), becomesCurrent: false)
        first.tool = .ellipse
        first.primary = Color(.sRGB, red: 0.2, green: 0.4, blue: 0.6)
        first.secondary = Color(.sRGB, red: 0.9, green: 0.1, blue: 0.3)
        first.strokeWidth = 21
        first.pencilSize = 4
        first.eraserSize = 44
        first.sprayRadius = 30
        first.sprayDensity = 55
        first.tolerance = 37
        first.brushOpacity = 0.35
        first.shapeStyle = .filled
        first.antialias = false
        first.fontSize = 64
        first.fontName = "Menlo"
        first.showGrid = false
        let expected = first.toolSettings

        let next = Editor(settings: ToolSettingsStore(defaults: UserDefaults(suiteName: suite)!),
                          becomesCurrent: false)
        // SwiftUI keeps colours in single precision, so they come back within a hair of
        // what was saved, never exactly; every other setting must match exactly.
        var restored = next.toolSettings
        let close = zip(restored.primary + restored.secondary, expected.primary + expected.secondary)
            .allSatisfy { abs($0 - $1) < 1e-4 }
        restored.primary = expected.primary
        restored.secondary = expected.secondary
        check(close && restored == expected,
              "every tool setting comes back on the next launch",
              "saved \(expected), restored \(next.toolSettings)")
        check(next.tool == .ellipse && next.brushOpacity == 0.35,
              "the last tool and its opacity are the ones restored",
              "tool \(next.tool), opacity \(next.brushOpacity)")

        let fresh = Editor(settings: nil, becomesCurrent: false)
        check(fresh.toolSettings == ToolSettings(),
              "an editor with no store starts from the defaults", "got \(fresh.toolSettings)")
    }

    private static func check(_ passed: Bool, _ what: String, _ detail: @autoclosure () -> String) {
        if passed {
            note("ok    \(what)")
        } else {
            failures += 1
            note("FAIL  \(what) — \(detail())")
        }
    }

    private static func note(_ message: String) {
        FileHandle.standardError.write(Data("selftest: \(message)\n".utf8))
    }
}

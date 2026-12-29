@preconcurrency import PencilKit
import UIKit

/// Committed ink layer backed by `CATiledLayer` for razor-sharp rendering at arbitrary PDF zoom levels.
/// Only visible 512×512 tiles are rasterized asynchronously at `min(8.0, max(screenScale, ctmScale))`,
/// completely eliminating 2x–6x bitmap stretch blur without allocating huge full-page backing buffers.
final class StudyOSInkTiledView: UIView {
    override class var layerClass: AnyClass {
        CATiledLayer.self
    }

    var tiledLayer: CATiledLayer {
        // swiftlint:disable:next force_cast
        layer as! CATiledLayer
    }

    private let stateLock = NSLock()
    private var _drawing: PKDrawing = PKDrawing()
    private var _baseScreenScale: CGFloat = 2.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false

        let scale = min(3.0, max(2.0, UIScreen.main.scale))
        _baseScreenScale = scale
        contentScaleFactor = scale

        let tl = tiledLayer
        tl.tileSize = CGSize(width: 512, height: 512)
        tl.levelsOfDetail = 4
        tl.levelsOfDetailBias = 3
        tl.isOpaque = false
        tl.backgroundColor = UIColor.clear.cgColor
        tl.contentsScale = scale
        tl.shouldRasterize = false
        tl.drawsAsynchronously = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let screenScale = window?.screen.scale {
            let clamped = min(3.0, max(2.0, screenScale))
            stateLock.lock()
            _baseScreenScale = clamped
            stateLock.unlock()
            contentScaleFactor = clamped
            tiledLayer.contentsScale = clamped
        }
    }

    func updateDrawing(_ drawing: PKDrawing, invalidateRect: CGRect? = nil) {
        stateLock.lock()
        _drawing = drawing
        stateLock.unlock()

        if let rect = invalidateRect, !rect.isNull, !rect.isEmpty {
            tiledLayer.setNeedsDisplay(rect.insetBy(dx: -12, dy: -12))
        } else {
            tiledLayer.setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        // Intentionally empty; rendering is driven asynchronously per tile in draw(_ layer:in ctx:).
    }

    override func draw(_ layer: CALayer, in ctx: CGContext) {
        let clipRect = ctx.boundingBoxOfClipPath
        guard !clipRect.isNull, !clipRect.isEmpty, clipRect.width > 0, clipRect.height > 0 else {
            return
        }

        stateLock.lock()
        let drawingSnapshot = _drawing
        let screenScale = _baseScreenScale
        stateLock.unlock()

        guard !drawingSnapshot.strokes.isEmpty else {
            return
        }
        // Fast reject tiles that do not intersect any stroke bounds.
        if !drawingSnapshot.bounds.insetBy(dx: -16, dy: -16).intersects(clipRect) {
            return
        }

        // Compute true zoom scale directly from the CoreGraphics transform matrix.
        let ctmScale = max(1.0, hypot(ctx.ctm.a, ctx.ctm.b))
        let effectiveScale = min(8.0, max(screenScale, ctmScale))

        // Two-pass GoodNotes-style layering: Highlight Behind Ink (markers below crisp pen strokes).
        let markerStrokes = drawingSnapshot.strokes.filter { $0.ink.inkType == .marker }
        let inkStrokes = drawingSnapshot.strokes.filter { $0.ink.inkType != .marker }

        UIGraphicsPushContext(ctx)
        if !markerStrokes.isEmpty {
            let markerDrawing = PKDrawing(strokes: markerStrokes)
            if markerDrawing.bounds.insetBy(dx: -16, dy: -16).intersects(clipRect) {
                let markerImg = markerDrawing.image(from: clipRect, scale: effectiveScale)
                markerImg.draw(in: clipRect)
            }
        }
        if !inkStrokes.isEmpty {
            let inkDrawing = PKDrawing(strokes: inkStrokes)
            if inkDrawing.bounds.insetBy(dx: -16, dy: -16).intersects(clipRect) {
                let inkImg = inkDrawing.image(from: clipRect, scale: effectiveScale)
                inkImg.draw(in: clipRect)
            }
        }
        UIGraphicsPopContext()
    }
}

/// Dual-layer hybrid PDF page overlay:
/// - Bottom: `StudyOSInkTiledView` (`CATiledLayer`) displaying committed strokes razor-sharp at any zoom.
/// - Top: Lightweight transparent `PKCanvasView` capturing live Apple Pencil strokes at native 240Hz.
final class StudyOSPageOverlayView: UIView {
    let tiledView = StudyOSInkTiledView(frame: .zero)
    let liveCanvas = PKCanvasView()

    private(set) var committedDrawing: PKDrawing = PKDrawing()
    private(set) var isErasingSession: Bool = false
    private(set) var isInteractiveEditMode: Bool = false
    private(set) var isMutatingCanvasProgrammatically: Bool = false

    private var undoStack: [PKDrawing] = []
    private var redoStack: [PKDrawing] = []
    private static let maxUndoDepth = 40

    var combinedDrawing: PKDrawing {
        if isErasingSession {
            return liveCanvas.drawing
        }
        let liveStrokes = liveCanvas.drawing.strokes
        guard !liveStrokes.isEmpty else { return committedDrawing }
        return PKDrawing(strokes: committedDrawing.strokes + liveStrokes)
    }

    var canUndo: Bool { !undoStack.isEmpty || (liveCanvas.undoManager?.canUndo ?? false) }
    var canRedo: Bool { !redoStack.isEmpty || (liveCanvas.undoManager?.canRedo ?? false) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false

        tiledView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tiledView.frame = bounds
        addSubview(tiledView)

        liveCanvas.backgroundColor = .clear
        liveCanvas.isOpaque = false
        liveCanvas.isScrollEnabled = false
        liveCanvas.minimumZoomScale = 1.0
        liveCanvas.maximumZoomScale = 1.0
        liveCanvas.delaysContentTouches = false
        liveCanvas.canCancelContentTouches = true
        liveCanvas.isMultipleTouchEnabled = true
        liveCanvas.panGestureRecognizer.isEnabled = false
        liveCanvas.pinchGestureRecognizer?.isEnabled = false
        liveCanvas.bounces = false
        liveCanvas.bouncesZoom = false
        liveCanvas.alwaysBounceVertical = false
        liveCanvas.alwaysBounceHorizontal = false
        liveCanvas.contentInsetAdjustmentBehavior = .never
        liveCanvas.layer.shouldRasterize = false
        liveCanvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        liveCanvas.frame = bounds
        addSubview(liveCanvas)
    }

    func applyDrawingPolicy(_ policy: PKCanvasViewDrawingPolicy) {
        if liveCanvas.drawingPolicy != policy {
            liveCanvas.drawingPolicy = policy
        }
        liveCanvas.panGestureRecognizer.isEnabled = false
        liveCanvas.pinchGestureRecognizer?.isEnabled = false
        liveCanvas.drawingGestureRecognizer.allowedTouchTypes = (policy == .pencilOnly)
            ? [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            : [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
    }

    func loadCommittedDrawing(_ drawing: PKDrawing) {
        undoStack.removeAll()
        redoStack.removeAll()
        committedDrawing = drawing
        tiledView.updateDrawing(drawing, invalidateRect: nil)
        if isInteractiveEditMode {
            isErasingSession = true
            tiledView.isHidden = true
            setLiveCanvasDrawing(drawing)
        } else {
            isErasingSession = false
            tiledView.isHidden = false
            setLiveCanvasDrawing(PKDrawing())
        }
    }

    /// Eagerly syncs committed strokes into `liveCanvas` while Eraser or Lasso is active
    /// so PencilKit hit-testing works on the very first touch across consecutive strokes.
    func setInteractiveEditMode(_ enabled: Bool) {
        guard isInteractiveEditMode != enabled else { return }
        isInteractiveEditMode = enabled
        if enabled {
            beginErasingSession()
        } else {
            _ = finalizeErasingSession()
        }
    }

    func beginErasingSession() {
        guard !isErasingSession else { return }
        // First fold any pending live ink strokes into committedDrawing.
        if !liveCanvas.drawing.strokes.isEmpty {
            let pending = liveCanvas.drawing
            let merged = PKDrawing(strokes: committedDrawing.strokes + pending.strokes)
            pushUndoSnapshot(committedDrawing)
            committedDrawing = merged
        }
        isErasingSession = true
        setLiveCanvasDrawing(committedDrawing)
        tiledView.isHidden = true
    }

    /// Commits any pending live strokes (or eraser session edits) into `committedDrawing`
    /// and returns the dirty bounding rect that needs tile invalidation, or `nil` if nothing changed.
    @discardableResult
    func finalizeErasingSession() -> CGRect? {
        guard isErasingSession else { return nil }
        let updated = liveCanvas.drawing
        let dirtyRect = committedDrawing.bounds.union(updated.bounds)
        let didChange = updated.strokes.count != committedDrawing.strokes.count || updated.bounds != committedDrawing.bounds
        if didChange {
            pushUndoSnapshot(committedDrawing)
            committedDrawing = updated
        }
        isErasingSession = false
        tiledView.isHidden = false
        tiledView.updateDrawing(committedDrawing, invalidateRect: dirtyRect.isNull ? nil : dirtyRect)
        setLiveCanvasDrawing(PKDrawing())
        return didChange ? dirtyRect : nil
    }

    @discardableResult
    func commitPendingEdits() -> CGRect? {
        if isErasingSession {
            // While Eraser/Lasso remains selected, snapshot edits into committedDrawing
            // WITHOUT clearing liveCanvas so consecutive erase/lasso drags keep working.
            if isInteractiveEditMode {
                let updated = liveCanvas.drawing
                let dirtyRect = committedDrawing.bounds.union(updated.bounds)
                let didChange = updated.strokes.count != committedDrawing.strokes.count || updated.bounds != committedDrawing.bounds
                if didChange {
                    pushUndoSnapshot(committedDrawing)
                    committedDrawing = updated
                    tiledView.updateDrawing(committedDrawing, invalidateRect: dirtyRect.isNull ? nil : dirtyRect)
                    return dirtyRect
                }
                return nil
            }
            return finalizeErasingSession()
        }

        var liveStrokes = liveCanvas.drawing.strokes
        guard !liveStrokes.isEmpty else { return nil }

        // GoodNotes Draw-and-Hold Ink-to-Shape: if a single stroke pauses at the end, snap to clean vector shape.
        var dirtyRect = liveCanvas.drawing.bounds
        if liveStrokes.count == 1,
           let candidate = liveStrokes.first,
           candidate.ink.inkType != .marker,
           StudyOSShapeRecognizer.didHoldAtEnd(of: candidate),
           let recognized = StudyOSShapeRecognizer.recognize(candidate) {
            let shapeDrawing = PKDrawing(strokes: recognized.strokes)
            dirtyRect = dirtyRect.union(shapeDrawing.bounds)
            liveStrokes = recognized.strokes
        }

        pushUndoSnapshot(committedDrawing)
        committedDrawing = PKDrawing(strokes: committedDrawing.strokes + liveStrokes)
        tiledView.updateDrawing(committedDrawing, invalidateRect: dirtyRect.isNull ? nil : dirtyRect)
        setLiveCanvasDrawing(PKDrawing())
        return dirtyRect
    }

    @discardableResult
    func performUndo() -> Bool {
        _ = commitPendingEdits()
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(committedDrawing)
        let dirtyRect = committedDrawing.bounds.union(previous.bounds)
        committedDrawing = previous
        tiledView.updateDrawing(previous, invalidateRect: dirtyRect.isNull ? nil : dirtyRect)
        if isInteractiveEditMode {
            isErasingSession = true
            tiledView.isHidden = true
            setLiveCanvasDrawing(previous)
        } else {
            tiledView.isHidden = false
        }
        return true
    }

    @discardableResult
    func performRedo() -> Bool {
        _ = commitPendingEdits()
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(committedDrawing)
        let dirtyRect = committedDrawing.bounds.union(next.bounds)
        committedDrawing = next
        tiledView.updateDrawing(next, invalidateRect: dirtyRect.isNull ? nil : dirtyRect)
        if isInteractiveEditMode {
            isErasingSession = true
            tiledView.isHidden = true
            setLiveCanvasDrawing(next)
        } else {
            tiledView.isHidden = false
        }
        return true
    }

    func clearAll() {
        let oldBounds = combinedDrawing.bounds
        undoStack.removeAll()
        redoStack.removeAll()
        isErasingSession = false
        committedDrawing = PKDrawing()
        tiledView.isHidden = false
        tiledView.updateDrawing(committedDrawing, invalidateRect: oldBounds.isNull ? nil : oldBounds)
        setLiveCanvasDrawing(PKDrawing())
    }

    private func pushUndoSnapshot(_ snapshot: PKDrawing) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxUndoDepth {
            undoStack.removeFirst(undoStack.count - Self.maxUndoDepth)
        }
        redoStack.removeAll()
    }

    private func setLiveCanvasDrawing(_ drawing: PKDrawing) {
        isMutatingCanvasProgrammatically = true
        liveCanvas.drawing = drawing
        liveCanvas.undoManager?.removeAllActions()
        isMutatingCanvasProgrammatically = false
    }
}

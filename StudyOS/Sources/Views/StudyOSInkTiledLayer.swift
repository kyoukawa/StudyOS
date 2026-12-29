import os
@preconcurrency import PencilKit
import UIKit

/// Committed ink layer backed by `CATiledLayer` for razor-sharp rendering at arbitrary PDF zoom levels.
/// Pre-splits highlighter (`.marker`) and crisp ink strokes into an immutable `RenderSnapshot` on update
/// so asynchronous tile rendering in `draw(_:in:)` performs zero array filtering or allocations.
final class StudyOSInkTiledView: UIView {
    override class var layerClass: AnyClass {
        CATiledLayer.self
    }

    var tiledLayer: CATiledLayer {
        // swiftlint:disable:next force_cast
        layer as! CATiledLayer
    }

    private struct RenderSnapshot {
        var markerDrawing: PKDrawing = PKDrawing()
        var inkDrawing: PKDrawing = PKDrawing()
        var combinedBounds: CGRect = .null
        var markerBounds: CGRect = .null
        var inkBounds: CGRect = .null
        var hasStrokes: Bool = false
        var baseScreenScale: CGFloat = 2.0

        static func make(from drawing: PKDrawing, baseScreenScale: CGFloat) -> RenderSnapshot {
            guard !drawing.strokes.isEmpty else {
                return RenderSnapshot(baseScreenScale: baseScreenScale)
            }
            var markers: [PKStroke] = []
            var inks: [PKStroke] = []
            markers.reserveCapacity(drawing.strokes.count / 4)
            inks.reserveCapacity(drawing.strokes.count)
            for stroke in drawing.strokes {
                if stroke.ink.inkType == .marker {
                    markers.append(stroke)
                } else {
                    inks.append(stroke)
                }
            }
            let markerDrawing = markers.isEmpty ? PKDrawing() : PKDrawing(strokes: markers)
            let inkDrawing = inks.isEmpty ? PKDrawing() : PKDrawing(strokes: inks)
            let markerBounds = markers.isEmpty ? .null : markerDrawing.bounds.insetBy(dx: -16, dy: -16)
            let inkBounds = inks.isEmpty ? .null : inkDrawing.bounds.insetBy(dx: -16, dy: -16)
            let combinedBounds = markerBounds.union(inkBounds)
            return RenderSnapshot(
                markerDrawing: markerDrawing,
                inkDrawing: inkDrawing,
                combinedBounds: combinedBounds,
                markerBounds: markerBounds,
                inkBounds: inkBounds,
                hasStrokes: true,
                baseScreenScale: baseScreenScale
            )
        }
    }

    private let snapshotLock = OSAllocatedUnfairLock(initialState: RenderSnapshot())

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
        snapshotLock.withLock { $0.baseScreenScale = scale }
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
            snapshotLock.withLock { $0.baseScreenScale = clamped }
            contentScaleFactor = clamped
            tiledLayer.contentsScale = clamped
        }
    }

    func updateDrawing(_ drawing: PKDrawing, invalidateRect: CGRect? = nil) {
        snapshotLock.withLock { state in
            state = RenderSnapshot.make(from: drawing, baseScreenScale: state.baseScreenScale)
        }
        if let rect = invalidateRect, !rect.isNull, !rect.isEmpty {
            tiledLayer.setNeedsDisplay(rect.insetBy(dx: -12, dy: -12))
        } else {
            tiledLayer.setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        // Driven asynchronously per 512×512 tile in draw(_ layer:in ctx:).
    }

    override func draw(_ layer: CALayer, in ctx: CGContext) {
        let clipRect = ctx.boundingBoxOfClipPath
        guard !clipRect.isNull, !clipRect.isEmpty, clipRect.width > 0, clipRect.height > 0 else {
            return
        }

        let snapshot = snapshotLock.withLock { $0 }
        guard snapshot.hasStrokes, !snapshot.combinedBounds.isNull, snapshot.combinedBounds.intersects(clipRect) else {
            return
        }

        let ctmScale = max(1.0, hypot(ctx.ctm.a, ctx.ctm.b))
        let effectiveScale = min(8.0, max(snapshot.baseScreenScale, ctmScale))

        // Two-pass GoodNotes-style layering: Highlight Behind Ink (zero per-tile allocations).
        UIGraphicsPushContext(ctx)
        if !snapshot.markerBounds.isNull && snapshot.markerBounds.intersects(clipRect) {
            snapshot.markerDrawing.image(from: clipRect, scale: effectiveScale).draw(in: clipRect)
        }
        if !snapshot.inkBounds.isNull && snapshot.inkBounds.intersects(clipRect) {
            snapshot.inkDrawing.image(from: clipRect, scale: effectiveScale).draw(in: clipRect)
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
        syncEditLayer(with: drawing)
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
        if !liveCanvas.drawing.strokes.isEmpty {
            let merged = PKDrawing(strokes: committedDrawing.strokes + liveCanvas.drawing.strokes)
            pushUndoSnapshot(committedDrawing)
            committedDrawing = merged
        }
        isErasingSession = true
        setLiveCanvasDrawing(committedDrawing)
        tiledView.isHidden = true
    }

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
        syncEditLayer(with: previous)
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
        syncEditLayer(with: next)
        return true
    }

    func clearAll() {
        let oldBounds = combinedDrawing.bounds
        undoStack.removeAll()
        redoStack.removeAll()
        committedDrawing = PKDrawing()
        tiledView.updateDrawing(committedDrawing, invalidateRect: oldBounds.isNull ? nil : oldBounds)
        if isInteractiveEditMode {
            isErasingSession = true
            tiledView.isHidden = true
            setLiveCanvasDrawing(PKDrawing())
        } else {
            isErasingSession = false
            tiledView.isHidden = false
            setLiveCanvasDrawing(PKDrawing())
        }
    }

    private func syncEditLayer(with drawing: PKDrawing) {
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

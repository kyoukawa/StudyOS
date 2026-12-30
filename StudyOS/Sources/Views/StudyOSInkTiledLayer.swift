import os
// Imported strictly for Section 1.5 PKDrawing compatibility shims (zero PKCanvasView/PKToolPicker).
@preconcurrency import PencilKit
import UIKit

/// Committed vector ink layer backed by `CATiledLayer` (512×512 tiles) for razor-sharp rendering
/// at arbitrary PDF zoom levels. Stores an immutable `StudyInkDocument` snapshot under
/// `OSAllocatedUnfairLock` so background tile threads in `draw(_:in:)` make zero UIKit calls
/// and zero per-tile `UIImage` allocations.
final class StudyOSInkTiledView: UIView {
    override class var layerClass: AnyClass {
        CATiledLayer.self
    }

    var tiledLayer: CATiledLayer {
        // swiftlint:disable:next force_cast
        layer as! CATiledLayer
    }

    private struct RenderSnapshot {
        var document: StudyInkDocument = StudyInkDocument()
        var combinedBounds: CGRect = .null
        var hasStrokes: Bool = false
        var baseScreenScale: CGFloat = 2.0

        static func make(from document: StudyInkDocument, baseScreenScale: CGFloat) -> RenderSnapshot {
            guard !document.strokes.isEmpty else {
                return RenderSnapshot(baseScreenScale: baseScreenScale)
            }
            var indexed = document
            indexed.rebuildIndex()
            let bounds = indexed.combinedBounds.insetBy(dx: -24.0, dy: -24.0)
            return RenderSnapshot(
                document: indexed,
                combinedBounds: bounds,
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

        let rawScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2.0
        let scale = min(3.0, max(2.0, rawScale))
        snapshotLock.withLock { $0.baseScreenScale = scale }
        contentScaleFactor = scale

        let tl = tiledLayer
        tl.tileSize = CGSize(width: 512, height: 512)
        tl.levelsOfDetail = 4
        tl.levelsOfDetailBias = 3
        tl.isOpaque = false
        tl.backgroundColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
        tl.contentsScale = scale
        tl.shouldRasterize = false
        tl.drawsAsynchronously = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let screenScale = window?.windowScene?.screen.scale ?? window?.screen.scale ?? traitCollection.displayScale
        if screenScale > 0 {
            let clamped = min(3.0, max(2.0, screenScale))
            snapshotLock.withLock { $0.baseScreenScale = clamped }
            contentScaleFactor = clamped
            tiledLayer.contentsScale = clamped
        }
    }

    func updateDocument(_ doc: StudyInkDocument, invalidateRect: CGRect? = nil) {
        snapshotLock.withLock { state in
            state = RenderSnapshot.make(from: doc, baseScreenScale: state.baseScreenScale)
        }
        if let rect = invalidateRect, !rect.isNull, !rect.isInfinite, !rect.isEmpty {
            tiledLayer.setNeedsDisplay(rect.insetBy(dx: -16.0, dy: -16.0))
        } else {
            tiledLayer.setNeedsDisplay()
        }
    }

    /// Backward-compatibility shim converting legacy `PKDrawing` via `StudyInkCodec`.
    func updateDrawing(_ drawing: PKDrawing, invalidateRect: CGRect? = nil) {
        updateDocument(StudyInkCodec.fromPKDrawing(drawing), invalidateRect: invalidateRect)
    }

    override func draw(_ rect: CGRect) {
        // Driven asynchronously per 512×512 tile in draw(_ layer:in ctx:).
    }

    override func draw(_ layer: CALayer, in ctx: CGContext) {
        let clipRect = ctx.boundingBoxOfClipPath
        guard !clipRect.isNull, !clipRect.isInfinite, !clipRect.isEmpty,
              clipRect.width > 0, clipRect.height > 0 else {
            return
        }

        let snapshot = snapshotLock.withLock { $0 }
        guard snapshot.hasStrokes,
              !snapshot.combinedBounds.isNull,
              snapshot.combinedBounds.intersects(clipRect) else {
            return
        }

        let ctmScale = max(1.0, hypot(ctx.ctm.a, ctx.ctm.b))
        let effectiveScale = min(8.0, max(snapshot.baseScreenScale, ctmScale))

        // Pure CoreGraphics two-pass Highlight Behind Ink directly into the tile CGContext.
        // Zero UIKit calls and zero per-tile UIImage allocations.
        ctx.saveGState()
        StudyInkRenderer.draw(snapshot.document, in: ctx, clipRect: clipRect, scale: effectiveScale)
        ctx.restoreGState()
    }
}

/// Dual-layer PDF page overlay:
/// - Bottom: `StudyOSInkTiledView` (`CATiledLayer`) displaying committed vector ink at any zoom (`isHidden = false` always).
/// - Top: Pure native `StudyInkCanvasView` capturing 240Hz wet ink, erasing, and lasso interactions.
final class StudyOSPageOverlayView: UIView {
    let tiledView = StudyOSInkTiledView(frame: .zero)
    let liveCanvas = StudyInkCanvasView(frame: .zero)

    private(set) var currentDocument: StudyInkDocument = StudyInkDocument()

    var activeTool: StudyActiveTool {
        get { liveCanvas.activeTool }
        set { liveCanvas.activeTool = newValue }
    }

    var onDocumentChanged: ((StudyInkDocument, CGRect?) -> Void)?
    var onUndoStateChanged: ((Bool, Bool) -> Void)?
    var onExtractSelectionSnapshot: ((UIImage) -> Void)?
    var onInteractionBegan: (() -> Void)?
    var onPencilStrokeBegan: (() -> Void)?
    var onPencilStrokeEnded: (() -> Void)?

    var committedDrawing: PKDrawing {
        StudyInkCodec.toPKDrawing(currentDocument)
    }

    var combinedDrawing: PKDrawing {
        StudyInkCodec.toPKDrawing(currentDocument)
    }

    var canUndo: Bool { liveCanvas.canUndo }
    var canRedo: Bool { liveCanvas.canRedo }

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
        tiledView.isHidden = false
        addSubview(tiledView)

        liveCanvas.usesExternalCommittedLayer = true
        liveCanvas.backgroundColor = .clear
        liveCanvas.isOpaque = false
        liveCanvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        liveCanvas.frame = bounds
        liveCanvas.onDocumentChanged = { [weak self] updatedDoc, dirtyRect in
            guard let self else { return }
            self.currentDocument = updatedDoc
            self.tiledView.isHidden = false
            self.tiledView.updateDocument(updatedDoc, invalidateRect: dirtyRect)
            self.onDocumentChanged?(updatedDoc, dirtyRect)
        }
        liveCanvas.onUndoStateChanged = { [weak self] canUndo, canRedo in
            self?.onUndoStateChanged?(canUndo, canRedo)
        }
        liveCanvas.onExtractSelectionSnapshot = { [weak self] image in
            self?.onExtractSelectionSnapshot?(image)
        }
        liveCanvas.onInteractionBegan = { [weak self] in
            self?.onInteractionBegan?()
        }
        liveCanvas.onPencilStrokeBegan = { [weak self] in
            self?.onPencilStrokeBegan?()
        }
        liveCanvas.onPencilStrokeEnded = { [weak self] in
            self?.onPencilStrokeEnded?()
        }
        addSubview(liveCanvas)
    }

    func applyDrawingPolicy(pencilOnly: Bool) {
        liveCanvas.applyDrawingPolicy(pencilOnly: pencilOnly)
    }

    func loadDocument(_ doc: StudyInkDocument) {
        currentDocument = doc
        tiledView.isHidden = false
        tiledView.updateDocument(doc, invalidateRect: nil)
        liveCanvas.loadDocument(doc, clearUndoStack: true)
    }

    /// Merges live ink updates committed from another window/pane viewing the same PDF page
    /// without interrupting ongoing wet strokes, wiping local undo history, or echoing `onDocumentChanged`.
    @discardableResult
    func applyRemoteMergedDocument(_ remoteDoc: StudyInkDocument) -> Bool {
        let dirty = liveCanvas.mergeRemoteDocument(remoteDoc)
        let updated = liveCanvas.document
        guard updated != currentDocument || dirty != nil else { return false }
        currentDocument = updated
        tiledView.isHidden = false
        tiledView.updateDocument(updated, invalidateRect: dirty)
        return true
    }

    /// Clears the page silently when another window explicitly triggers "清空本页".
    func applyRemoteClear() {
        currentDocument = StudyInkDocument()
        tiledView.isHidden = false
        tiledView.updateDocument(currentDocument, invalidateRect: nil)
        liveCanvas.loadDocument(currentDocument, clearUndoStack: true)
    }

    /// Backward-compatibility shim loading a legacy `PKDrawing`.
    func loadCommittedDrawing(_ drawing: PKDrawing) {
        loadDocument(StudyInkCodec.fromPKDrawing(drawing))
    }

    @discardableResult
    func performUndo() -> Bool {
        liveCanvas.performUndo()
    }

    @discardableResult
    func performRedo() -> Bool {
        liveCanvas.performRedo()
    }

    func clearAll() {
        let hadStrokes = !currentDocument.isEmpty
        liveCanvas.clearAll()
        tiledView.isHidden = false
        if !hadStrokes {
            currentDocument = StudyInkDocument()
            tiledView.updateDocument(currentDocument, invalidateRect: nil)
        }
    }
}

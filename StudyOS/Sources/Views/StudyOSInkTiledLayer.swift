import os
// Imported strictly for Section 1.5 PKDrawing compatibility shims (zero PKCanvasView/PKToolPicker).
@preconcurrency import PencilKit
import UIKit

/// `CATiledLayer` subclass with zero fade-in animation so newly rasterized tiles never flash.
final class StudyOSZeroFadeTiledLayer: CATiledLayer {
    override class func fadeDuration() -> CFTimeInterval {
        0.0
    }
}

/// Committed vector ink layer backed by `StudyOSZeroFadeTiledLayer` (512×512 tiles) for razor-sharp
/// rendering at arbitrary PDF zoom levels, paired with an incremental vector staging overlay so new
/// strokes commit with zero tile invalidation and zero flicker.
///
/// Strict mutual exclusion invariant:
/// - `snapshotLock` ALWAYS holds `bakedDocument` (strokes `0..<bakedDocument.strokes.count`).
/// - Staged `CAShapeLayer`s (`stagedInkContainer` / `markerUnderlayLayer`) ALWAYS hold the tail
///   strokes `bakedDocument.strokes.count..<doc.strokes.count`.
/// Therefore a zoom-triggered tile redraw NEVER double-draws a staged stroke.
final class StudyOSInkTiledView: UIView {
    override class var layerClass: AnyClass {
        StudyOSZeroFadeTiledLayer.self
    }

    var tiledLayer: CATiledLayer {
        // swiftlint:disable:next force_cast
        layer as! CATiledLayer
    }

    /// Optional underlay owned by the host container (`StudyOSPageOverlayView` / `SidecarInkHostView`),
    /// placed strictly BELOW `tiledView` so incrementally staged highlighter strokes stay behind ink.
    weak var markerUnderlayLayer: CALayer?

    /// When `false` (default), offscreen views without a window bake directly via `draw(_:in:)`
    /// so headless rendering tests exercise the tiled rasterization path.
    var allowsOffscreenIncrementalStaging: Bool = false

    private(set) var bakeGeneration: Int = 0
    internal private(set) var lastFullBakeInvalidatedRect: CGRect?

    private static let maxStagedStrokeCount = 64

    private let stagedInkContainer = CALayer()
    private var bakedDocument = StudyInkDocument()
    private var stagedStrokes: [StudyStroke] = []
    private var stagedPenLayers: [CALayer] = []
    private var stagedMarkerGroupLayers: [StudyColorRGBA: CALayer] = [:]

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
        tl.drawsAsynchronously = false

        stagedInkContainer.frame = bounds
        stagedInkContainer.backgroundColor = nil
        stagedInkContainer.isOpaque = false
        layer.addSublayer(stagedInkContainer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stagedInkContainer.frame = bounds
        for groupLayer in stagedMarkerGroupLayers.values {
            groupLayer.frame = bounds
        }
        CATransaction.commit()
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
        if canStageIncrementally(doc, invalidateRect: invalidateRect) {
            applyIncrementalStaging(for: doc)
            return
        }

        // Full bake path: compute invalidation covering incoming rect and all staged strokes before clearing.
        var fullBakeRect: CGRect? = nil
        var needsFullLayerInvalidation = false

        if let rect = invalidateRect, !rect.isNull, !rect.isInfinite, !rect.isEmpty {
            fullBakeRect = rect
        } else {
            needsFullLayerInvalidation = true
        }

        if !stagedStrokes.isEmpty {
            for stroke in stagedStrokes {
                let strokeBox = stroke.boundingBox
                if strokeBox.isNull || strokeBox.isInfinite || strokeBox.isEmpty {
                    needsFullLayerInvalidation = true
                    break
                }
                if let current = fullBakeRect {
                    fullBakeRect = current.union(strokeBox)
                } else {
                    fullBakeRect = strokeBox
                }
            }
        }

        // Flush staging, update baked snapshot, and invalidate tiles.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clearStagedLayers()
        CATransaction.commit()

        bakedDocument = doc
        bakeGeneration &+= 1
        snapshotLock.withLock { state in
            state = RenderSnapshot.make(from: doc, baseScreenScale: state.baseScreenScale)
        }

        if !needsFullLayerInvalidation, let rect = fullBakeRect, !rect.isNull, !rect.isInfinite, !rect.isEmpty {
            let expanded = rect.insetBy(dx: -16.0, dy: -16.0)
            lastFullBakeInvalidatedRect = expanded
            tiledLayer.setNeedsDisplay(expanded)
        } else {
            lastFullBakeInvalidatedRect = nil
            tiledLayer.setNeedsDisplay()
        }
    }

    /// Backward-compatibility shim converting legacy `PKDrawing` via `StudyInkCodec`.
    func updateDrawing(_ drawing: PKDrawing, invalidateRect: CGRect? = nil) {
        updateDocument(StudyInkCodec.fromPKDrawing(drawing), invalidateRect: invalidateRect)
    }

    override func draw(_ rect: CGRect) {
        // Driven per 512×512 tile in draw(_ layer:in ctx:).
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

    // MARK: - Incremental Vector Staging Helpers

    private func canStageIncrementally(_ doc: StudyInkDocument, invalidateRect: CGRect?) -> Bool {
        guard window != nil || allowsOffscreenIncrementalStaging else { return false }
        guard invalidateRect != nil else { return false }

        let bakedCount = bakedDocument.strokes.count
        guard doc.strokes.count >= bakedCount else { return false }

        let tailCount = doc.strokes.count - bakedCount
        guard tailCount <= Self.maxStagedStrokeCount else { return false }

        for idx in 0..<bakedCount {
            let baked = bakedDocument.strokes[idx]
            let incoming = doc.strokes[idx]
            if baked.id != incoming.id || baked.updatedAt != incoming.updatedAt {
                return false
            }
        }

        if markerUnderlayLayer == nil {
            for idx in bakedCount..<doc.strokes.count where doc.strokes[idx].brush == .marker {
                return false
            }
        }

        return true
    }

    private func applyIncrementalStaging(for doc: StudyInkDocument) {
        let bakedCount = bakedDocument.strokes.count
        let newTail = Array(doc.strokes[bakedCount...])
        let baseScale = snapshotLock.withLock { $0.baseScreenScale }
        let renderScale = max(2.0, min(4.0, baseScale * 1.5))

        var matchesStagedPrefix = stagedStrokes.count <= newTail.count
        if matchesStagedPrefix {
            for idx in 0..<stagedStrokes.count {
                if stagedStrokes[idx].id != newTail[idx].id ||
                    stagedStrokes[idx].updatedAt != newTail[idx].updatedAt {
                    matchesStagedPrefix = false
                    break
                }
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let startIndex: Int
        if matchesStagedPrefix {
            startIndex = stagedStrokes.count
        } else {
            clearStagedLayers()
            startIndex = 0
        }

        for idx in startIndex..<newTail.count {
            appendStagedLayer(for: newTail[idx], scale: renderScale)
        }

        stagedStrokes = newTail
    }

    private func clearStagedLayers() {
        for layer in stagedPenLayers {
            layer.removeFromSuperlayer()
        }
        stagedPenLayers.removeAll()

        for groupLayer in stagedMarkerGroupLayers.values {
            groupLayer.removeFromSuperlayer()
        }
        stagedMarkerGroupLayers.removeAll()

        stagedStrokes.removeAll()
    }

    private func appendStagedLayer(for stroke: StudyStroke, scale: CGFloat) {
        let ribbonPath = StudyInkRenderer.buildRibbonPath(for: stroke, scale: scale)
        guard !ribbonPath.isEmpty else { return }

        switch stroke.brush {
        case .ballpoint, .fountain:
            let shape = CAShapeLayer()
            shape.fillRule = .nonZero
            shape.strokeColor = nil
            shape.fillColor = Self.srgbCGColor(stroke.color)
            shape.path = ribbonPath
            stagedInkContainer.addSublayer(shape)
            stagedPenLayers.append(shape)

        case .pencil:
            let baseAlpha = max(0.05, min(1.0, CGFloat(stroke.color.a)))
            let ribbon = CAShapeLayer()
            ribbon.fillRule = .nonZero
            ribbon.strokeColor = nil
            ribbon.fillColor = Self.srgbCGColor(stroke.color, overrideAlpha: baseAlpha * 0.68)
            ribbon.path = ribbonPath
            stagedInkContainer.addSublayer(ribbon)
            stagedPenLayers.append(ribbon)

            let corePath = StudyInkRenderer.buildCorePath(for: stroke, scale: scale)
            if !corePath.isEmpty {
                let widthScale = Self.effectiveTransformScale(stroke.transform)
                let core = CAShapeLayer()
                core.fillColor = nil
                core.strokeColor = Self.srgbCGColor(stroke.color, overrideAlpha: baseAlpha * 0.34)
                core.lineWidth = max(0.6, CGFloat(stroke.baseWidth) * widthScale * 0.42)
                core.lineCap = .round
                core.lineJoin = .round
                core.path = corePath
                stagedInkContainer.addSublayer(core)
                stagedPenLayers.append(core)
            }

        case .marker:
            guard let underlay = markerUnderlayLayer else { return }
            let groupLayer = ensureMarkerGroupLayer(for: stroke.color, in: underlay)
            let shape = CAShapeLayer()
            shape.fillRule = .nonZero
            shape.strokeColor = nil
            shape.fillColor = Self.srgbCGColor(stroke.color, overrideAlpha: 1.0)
            shape.path = ribbonPath
            groupLayer.addSublayer(shape)
        }
    }

    private func ensureMarkerGroupLayer(for color: StudyColorRGBA, in underlay: CALayer) -> CALayer {
        if let existing = stagedMarkerGroupLayers[color] {
            return existing
        }
        let groupLayer = CALayer()
        groupLayer.frame = bounds
        groupLayer.backgroundColor = nil
        groupLayer.isOpaque = false
        groupLayer.allowsGroupOpacity = true
        let alpha = min(0.55, max(0.08, CGFloat(color.a)))
        groupLayer.opacity = Float(alpha)
        underlay.addSublayer(groupLayer)
        stagedMarkerGroupLayers[color] = groupLayer
        return groupLayer
    }

    private static func effectiveTransformScale(_ t: CGAffineTransform) -> CGFloat {
        let sx = hypot(t.a, t.b)
        let sy = hypot(t.c, t.d)
        return max(0.05, sqrt(max(0.0025, sx * sy)))
    }

    private static func srgbCGColor(_ color: StudyColorRGBA, overrideAlpha: CGFloat? = nil) -> CGColor {
        let r = max(0.0, min(1.0, CGFloat(color.r.isFinite ? color.r : 0)))
        let g = max(0.0, min(1.0, CGFloat(color.g.isFinite ? color.g : 0)))
        let b = max(0.0, min(1.0, CGFloat(color.b.isFinite ? color.b : 0)))
        let a = overrideAlpha ?? max(0.0, min(1.0, CGFloat(color.a.isFinite ? color.a : 1)))
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}

/// Three-layer PDF page overlay:
/// - Bottom (0): `markerUnderlayView` hosting grouped translucent highlighter strokes staged behind ink.
/// - Middle (1): `StudyOSInkTiledView` (`StudyOSZeroFadeTiledLayer`) displaying baked vector tiles + staged pen strokes.
/// - Top (2): Pure native `StudyInkCanvasView` capturing 240Hz wet ink, erasing, and lasso interactions.
final class StudyOSPageOverlayView: UIView {
    let markerUnderlayView = UIView(frame: .zero)
    let tiledView = StudyOSInkTiledView(frame: .zero)
    let liveCanvas = StudyInkCanvasView(frame: .zero)

    private(set) var currentDocument: StudyInkDocument = StudyInkDocument()

    var activeTool: StudyActiveTool {
        get { liveCanvas.activeTool }
        set { liveCanvas.activeTool = newValue }
    }

    var fountainPenTuning: StudyFountainPenTuning {
        get { liveCanvas.fountainPenTuning }
        set { liveCanvas.fountainPenTuning = newValue }
    }

    var onDocumentChanged: ((StudyInkDocument, CGRect?) -> Void)?
    var onUndoStateChanged: ((Bool, Bool) -> Void)?
    var onExtractSelectionSnapshot: ((UIImage) -> Void)?
    var onAskSelectionSnapshot: ((UIImage, CGRect) -> Void)?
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

    override func layoutSubviews() {
        super.layoutSubviews()
        markerUnderlayView.frame = bounds
        tiledView.frame = bounds
        liveCanvas.frame = bounds
    }

    private func configure() {
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false

        markerUnderlayView.isOpaque = false
        markerUnderlayView.backgroundColor = .clear
        markerUnderlayView.isUserInteractionEnabled = false
        markerUnderlayView.clipsToBounds = false
        markerUnderlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        markerUnderlayView.frame = bounds
        addSubview(markerUnderlayView)

        tiledView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tiledView.frame = bounds
        tiledView.isHidden = false
        tiledView.markerUnderlayLayer = markerUnderlayView.layer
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
        liveCanvas.onAskSelectionSnapshot = { [weak self] image, normalizedRect in
            self?.onAskSelectionSnapshot?(image, normalizedRect)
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

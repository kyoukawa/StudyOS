import CoreGraphics
import Foundation
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Pure native `UIView` 240Hz vector ink canvas (zero `PKCanvasView`, zero `PKToolPicker`, not a `UIScrollView`).
/// Handles coalesced + predicted wet ink, hardware pencil-only filtering so finger pan/pinch/zoom
/// pass straight through to `PDFView`, Draw-and-Hold 0.28s shape snapping, direct vector erasing,
/// interactive marching-ants Lasso with drag/scale/recolor/duplicate/extract/delete capsule menu,
/// and a 50-step Undo/Redo stack.
final class StudyInkCanvasView: UIView, UIGestureRecognizerDelegate {
    // MARK: - Public Contract

    var document: StudyInkDocument {
        get { _document }
        set {
            _document = newValue
            if !newValue.strokes.isEmpty {
                _document.rebuildIndex()
            }
            if !usesExternalCommittedLayer {
                setNeedsDisplay()
            }
        }
    }

    var activeTool: StudyActiveTool = .pen(brush: .fountain, colorRGBA: .black, width: 2.2) {
        didSet {
            if oldValue != activeTool {
                cancelHoldTimer()
                if case .lasso = activeTool {
                    // keep lasso ready
                } else {
                    clearSelection()
                }
                eraserCursorPoint = nil
                setNeedsDisplay()
            }
        }
    }

    var pencilOnly: Bool = true {
        didSet {
            updateAllowedTouchTypes()
        }
    }

    var drawAndHoldEnabled: Bool = true

    /// When true, only active wet ink, eraser cursor, and lasso overlay are drawn in this view;
    /// committed strokes are rendered underneath by `StudyOSInkTiledView`.
    var usesExternalCommittedLayer: Bool = false {
        didSet {
            if oldValue != usesExternalCommittedLayer {
                setNeedsDisplay()
            }
        }
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var onDocumentChanged: ((StudyInkDocument, CGRect?) -> Void)?
    var onUndoStateChanged: ((Bool, Bool) -> Void)?
    var onExtractSelectionSnapshot: ((UIImage) -> Void)?
    var onSelectionActiveChanged: ((Bool) -> Void)?
    var onInteractionBegan: (() -> Void)?

    // MARK: - Internal State

    private var _document: StudyInkDocument = StudyInkDocument()
    private var undoStack: [StudyInkDocument] = []
    private var redoStack: [StudyInkDocument] = []
    private static let maxUndoDepth = 50

    private let inkRecognizer = StudyInkStrokeGestureRecognizer()
    private var pointFilter = OneEuroFilter2D(minCutoff: 1.8, beta: 0.03, dCutoff: 1.0)
    private let hapticGenerator = UIImpactFeedbackGenerator(style: .light)

    // Active stroke capture
    private var isDrawingStroke = false
    private var activeBrush: StudyBrushKind = .fountain
    private var activeColor: StudyColorRGBA = .black
    private var activeBaseWidth: Float = 2.2
    private var activePoints: [StudyStrokePoint] = []
    private var activePredictedPoints: [StudyStrokePoint] = []
    private var activeSnappedStrokes: [StudyStroke]?
    private var activeWetBounds: CGRect = .null

    // Draw-and-Hold state
    private var holdTimer: DispatchWorkItem?
    private var holdAnchorPoint: CGPoint = .zero
    private var holdAnchorTimestamp: TimeInterval = 0
    private var didSnapCurrentStroke = false

    // Direct vector eraser state
    private var isErasing = false
    private var lastErasePoint: CGPoint?
    private var eraseDidPushUndo = false
    private var eraserCursorPoint: CGPoint?

    // Lasso state
    private var isDrawingLasso = false
    private var lassoPathPoints: [CGPoint] = []
    private var selectedIndices: Set<Int> = []
    private var selectionBounds: CGRect = .null
    private var isDraggingSelection = false
    private var lastSelectionDragPoint: CGPoint = .zero
    private var selectionDragDidMutate = false
    private var selectionUndoSnapshot: StudyInkDocument?

    private var isScalingSelection = false
    private var scaleAnchorOrigin: CGPoint = .zero
    private var scaleStartBounds: CGRect = .null
    private var scaleStartDocument: StudyInkDocument?
    private var scaleStartIndices: [Int] = []
    private var scaleUndoSnapshot: StudyInkDocument?

    // Lasso overlays (marching ants + corner scale handle + floating capsule pill menu)
    private let lassoLoopLayer = CAShapeLayer()
    private let selectionBoxLayer = CAShapeLayer()
    private let scaleHandleView = UIView()
    private let lassoMenuView = UIView()
    private let scalePanRecognizer = UIPanGestureRecognizer()

    private static let lassoMenuHeight: CGFloat = 46
    private static let scaleHandleVisualSize: CGFloat = 18
    private static let scaleHandleHitSize: CGFloat = 44

    private static let quickRecolorPalette: [StudyColorRGBA] = [
        .black,
        .red,
        .blue,
        StudyColorRGBA(r: 0.12, g: 0.44, b: 0.29, a: 1.0)
    ]

    // MARK: - Init & Lifecycle

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        holdTimer?.cancel()
    }

    override func removeFromSuperview() {
        cancelHoldTimer()
        super.removeFromSuperview()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if !selectedIndices.isEmpty {
            updateSelectionOverlayGeometry()
        }
    }

    private func configure() {
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false
        contentMode = .redraw

        inkRecognizer.owner = self
        inkRecognizer.delegate = self
        inkRecognizer.cancelsTouchesInView = true
        inkRecognizer.delaysTouchesBegan = false
        inkRecognizer.delaysTouchesEnded = false
        addGestureRecognizer(inkRecognizer)
        updateAllowedTouchTypes()

        configureLassoOverlays()
    }

    private func configureLassoOverlays() {
        let accentCG = CGColor(srgbRed: 0.145, green: 0.329, blue: 0.502, alpha: 0.92)
        let haloCG = CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.65)

        for shape in [lassoLoopLayer, selectionBoxLayer] {
            shape.fillColor = nil
            shape.strokeColor = accentCG
            shape.lineWidth = 1.6
            shape.lineDashPattern = [6, 4]
            shape.lineJoin = .round
            shape.lineCap = .round
            shape.shadowColor = haloCG
            shape.shadowOffset = .zero
            shape.shadowRadius = 1.2
            shape.shadowOpacity = 0.8
            shape.isHidden = true
            layer.addSublayer(shape)
        }

        // Corner scale handle with >= 44pt hit zone, clean 18pt visual knob.
        scaleHandleView.frame = CGRect(x: 0, y: 0, width: Self.scaleHandleHitSize, height: Self.scaleHandleHitSize)
        scaleHandleView.backgroundColor = .clear
        scaleHandleView.isHidden = true
        scaleHandleView.accessibilityLabel = "缩放所选笔迹"

        let knob = UIView(frame: CGRect(
            x: (Self.scaleHandleHitSize - Self.scaleHandleVisualSize) * 0.5,
            y: (Self.scaleHandleHitSize - Self.scaleHandleVisualSize) * 0.5,
            width: Self.scaleHandleVisualSize,
            height: Self.scaleHandleVisualSize
        ))
        knob.isUserInteractionEnabled = false
        knob.backgroundColor = UIColor(cgColor: CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.98))
        knob.layer.cornerRadius = Self.scaleHandleVisualSize * 0.5
        knob.layer.borderColor = accentCG
        knob.layer.borderWidth = 2.0
        knob.layer.shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        knob.layer.shadowOpacity = 0.16
        knob.layer.shadowRadius = 3
        knob.layer.shadowOffset = CGSize(width: 0, height: 1)
        scaleHandleView.addSubview(knob)

        scalePanRecognizer.addTarget(self, action: #selector(handleScalePan(_:)))
        scalePanRecognizer.maximumNumberOfTouches = 1
        scaleHandleView.addGestureRecognizer(scalePanRecognizer)
        addSubview(scaleHandleView)

        configureLassoMenu()
    }

    private func configureLassoMenu() {
        lassoMenuView.backgroundColor = UIColor(cgColor: CGColor(srgbRed: 0.985, green: 0.988, blue: 0.992, alpha: 0.97))
        lassoMenuView.layer.cornerRadius = Self.lassoMenuHeight * 0.5
        lassoMenuView.layer.borderWidth = 0.75
        lassoMenuView.layer.borderColor = CGColor(srgbRed: 0.12, green: 0.15, blue: 0.20, alpha: 0.14)
        lassoMenuView.layer.shadowColor = CGColor(srgbRed: 0.05, green: 0.08, blue: 0.12, alpha: 1.0)
        lassoMenuView.layer.shadowOpacity = 0.14
        lassoMenuView.layer.shadowRadius = 10
        lassoMenuView.layer.shadowOffset = CGSize(width: 0, height: 4)
        lassoMenuView.isHidden = true

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        lassoMenuView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: lassoMenuView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: lassoMenuView.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: lassoMenuView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: lassoMenuView.bottomAnchor)
        ])

        for (index, swatch) in Self.quickRecolorPalette.enumerated() {
            let btn = UIButton(type: .system)
            btn.tag = index
            btn.accessibilityLabel = "改色"
            btn.widthAnchor.constraint(equalToConstant: 30).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 44).isActive = true

            let dot = UIView()
            dot.isUserInteractionEnabled = false
            dot.backgroundColor = swatch.uiColor
            dot.layer.cornerRadius = 9
            dot.layer.borderWidth = 1.0
            dot.layer.borderColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9)
            dot.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 18),
                dot.heightAnchor.constraint(equalToConstant: 18),
                dot.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: btn.centerYAnchor)
            ])

            btn.addTarget(self, action: #selector(didTapRecolorSwatch(_:)), for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        let divider = UIView()
        divider.backgroundColor = UIColor(cgColor: CGColor(srgbRed: 0.12, green: 0.15, blue: 0.20, alpha: 0.14))
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 20).isActive = true
        stack.addArrangedSubview(divider)

        let inkTint = UIColor(cgColor: CGColor(srgbRed: 0.12, green: 0.16, blue: 0.22, alpha: 1.0))
        let dangerTint = UIColor(cgColor: CGColor(srgbRed: 0.706, green: 0.137, blue: 0.094, alpha: 1.0))

        let duplicateBtn = makeMenuIconButton(
            systemName: "plus.square.on.square",
            tint: inkTint,
            label: "复制",
            action: #selector(didTapDuplicateSelection)
        )
        let extractBtn = makeMenuIconButton(
            systemName: "rectangle.portrait.and.arrow.right",
            tint: inkTint,
            label: "提取到草稿",
            action: #selector(didTapExtractSelection)
        )
        let deleteBtn = makeMenuIconButton(
            systemName: "trash",
            tint: dangerTint,
            label: "删除",
            action: #selector(didTapDeleteSelection)
        )

        stack.addArrangedSubview(duplicateBtn)
        stack.addArrangedSubview(extractBtn)
        stack.addArrangedSubview(deleteBtn)

        addSubview(lassoMenuView)
    }

    private func makeMenuIconButton(
        systemName: String,
        tint: UIColor,
        label: String,
        action: Selector
    ) -> UIButton {
        let btn = UIButton(type: .system)
        let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        btn.setImage(UIImage(systemName: systemName, withConfiguration: config), for: .normal)
        btn.tintColor = tint
        btn.accessibilityLabel = label
        btn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        btn.addTarget(self, action: action, for: .touchUpInside)
        return btn
    }

    private func updateAllowedTouchTypes() {
        if pencilOnly {
            inkRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        } else {
            inkRecognizer.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
        }
    }

    // MARK: - Public Methods

    func applyDrawingPolicy(pencilOnly: Bool) {
        self.pencilOnly = pencilOnly
    }

    func loadDocument(_ doc: StudyInkDocument, clearUndoStack: Bool = true) {
        cancelHoldTimer()
        resetActiveGestureState()
        clearSelection()

        _document = doc
        if !_document.strokes.isEmpty {
            _document.rebuildIndex()
        }

        if clearUndoStack {
            undoStack.removeAll()
            redoStack.removeAll()
            onUndoStateChanged?(false, false)
        }
        setNeedsDisplay()
    }

    private static func makeCRDTTransition(from before: StudyInkDocument, to target: StudyInkDocument) -> StudyInkDocument {
        let now = Date().timeIntervalSince1970
        var resolved = target
        for (id, ts) in before.deletedStrokeIDs {
            resolved.deletedStrokeIDs[id] = max(resolved.deletedStrokeIDs[id] ?? ts, ts)
        }
        let targetIDs = Set(resolved.strokes.map(\.id))
        for removed in before.strokes where !targetIDs.contains(removed.id) {
            let tombTS = max(now, removed.updatedAt + 0.001, resolved.deletedStrokeIDs[removed.id] ?? 0)
            resolved.deletedStrokeIDs[removed.id] = tombTS
        }
        for idx in resolved.strokes.indices {
            let id = resolved.strokes[idx].id
            if let tombTS = resolved.deletedStrokeIDs.removeValue(forKey: id) {
                if resolved.strokes[idx].updatedAt <= tombTS {
                    resolved.strokes[idx].updatedAt = max(now, tombTS + 0.001)
                }
            }
        }
        return resolved
    }

    /// Merges remote strokes/tombstones from a sibling window editing the same PDF page
    /// without firing `onDocumentChanged` or interrupting an active wet stroke.
    @discardableResult
    func mergeRemoteDocument(_ remoteDoc: StudyInkDocument) -> CGRect? {
        let merged = StudyInkMerger.merge(local: _document, remote: remoteDoc)
        guard merged != _document else { return nil }
        if !isDraggingSelection && !isScalingSelection && !isDrawingLasso && !selectedIndices.isEmpty {
            clearSelection()
        }
        let dirty = unionBounds(_document.combinedBounds, merged.combinedBounds)
        _document = merged
        if !_document.strokes.isEmpty {
            _document.rebuildIndex()
        }
        if !usesExternalCommittedLayer {
            setNeedsDisplay()
        }
        return dirty.isNull ? nil : dirty
    }

    @discardableResult
    func performUndo() -> Bool {
        cancelHoldTimer()
        resetActiveGestureState()
        clearSelection()

        guard let previous = undoStack.popLast() else { return false }
        let before = _document
        redoStack.append(before)
        let transitioned = Self.makeCRDTTransition(from: before, to: previous)
        let dirty = unionBounds(before.combinedBounds, transitioned.combinedBounds)
        _document = transitioned
        if !_document.strokes.isEmpty {
            _document.rebuildIndex()
        }
        onUndoStateChanged?(canUndo, canRedo)
        onDocumentChanged?(_document, dirty)
        setNeedsDisplay()
        return true
    }

    @discardableResult
    func performRedo() -> Bool {
        cancelHoldTimer()
        resetActiveGestureState()
        clearSelection()

        guard let next = redoStack.popLast() else { return false }
        let before = _document
        undoStack.append(before)
        let transitioned = Self.makeCRDTTransition(from: before, to: next)
        let dirty = unionBounds(before.combinedBounds, transitioned.combinedBounds)
        _document = transitioned
        if !_document.strokes.isEmpty {
            _document.rebuildIndex()
        }
        onUndoStateChanged?(canUndo, canRedo)
        onDocumentChanged?(_document, dirty)
        setNeedsDisplay()
        return true
    }

    func clearAll() {
        cancelHoldTimer()
        resetActiveGestureState()
        clearSelection()

        let hadStrokes = !_document.isEmpty
        let oldBounds = _document.combinedBounds
        undoStack.removeAll()
        redoStack.removeAll()
        _document = StudyInkDocument()
        onUndoStateChanged?(false, false)
        if hadStrokes {
            onDocumentChanged?(_document, oldBounds.isNull ? nil : oldBounds)
        }
        setNeedsDisplay()
    }

    func clearSelection() {
        let wasActive = !selectedIndices.isEmpty
        isDrawingLasso = false
        isDraggingSelection = false
        isScalingSelection = false
        lassoPathPoints.removeAll()
        selectedIndices.removeAll()
        selectionBounds = .null
        selectionUndoSnapshot = nil
        scaleStartDocument = nil
        scaleUndoSnapshot = nil
        scaleStartIndices.removeAll()

        stopMarchingAnts(lassoLoopLayer)
        stopMarchingAnts(selectionBoxLayer)
        lassoLoopLayer.isHidden = true
        selectionBoxLayer.isHidden = true
        scaleHandleView.isHidden = true
        lassoMenuView.isHidden = true

        if wasActive {
            onSelectionActiveChanged?(false)
        }
    }

    // MARK: - Drawing (Wet Ink + Optional Committed Layer + Eraser Cursor)

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let scale = currentDisplayScale()

        if !usesExternalCommittedLayer && !_document.isEmpty {
            StudyInkRenderer.draw(_document, in: ctx, clipRect: rect, scale: scale)
        }

        // Active wet ink stroke (or live snapped shape preview).
        if isDrawingStroke {
            if let snapped = activeSnappedStrokes {
                for stroke in snapped {
                    StudyInkRenderer.drawStroke(stroke, in: ctx, scale: scale)
                }
            } else if !activePoints.isEmpty {
                var previewPoints = activePoints
                if !activePredictedPoints.isEmpty {
                    previewPoints.append(contentsOf: activePredictedPoints)
                }
                let preview = StudyStroke(
                    id: Self.previewStrokeID,
                    brush: activeBrush,
                    color: activeColor,
                    baseWidth: activeBaseWidth,
                    points: previewPoints,
                    transform: .identity,
                    updatedAt: 0
                )
                StudyInkRenderer.drawStroke(preview, in: ctx, scale: scale)
            }
        }

        // Subtle eraser radius cursor while actively erasing.
        if isErasing, let cursor = eraserCursorPoint, case let .eraser(_, radius) = activeTool {
            ctx.saveGState()
            let ringRect = CGRect(x: cursor.x - radius, y: cursor.y - radius, width: radius * 2.0, height: radius * 2.0)
            ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.25))
            ctx.fillEllipse(in: ringRect)
            ctx.setStrokeColor(CGColor(srgbRed: 0.22, green: 0.26, blue: 0.34, alpha: 0.65))
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: ringRect)
            ctx.restoreGState()
        }
    }

    private static let previewStrokeID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === inkRecognizer {
            if let view = touch.view {
                if view.isDescendant(of: lassoMenuView) || view.isDescendant(of: scaleHandleView) {
                    return false
                }
            }
            if pencilOnly && touch.type != .pencil {
                return false
            }
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        return false
    }

    // MARK: - Ink / Eraser / Lasso Touch Pipeline

    fileprivate func handleStrokeBegan(_ touch: UITouch, event: UIEvent) {
        onInteractionBegan?()
        let loc = touch.preciseLocation(in: self)
        switch activeTool {
        case let .pen(brush, colorRGBA, width):
            clearSelection()
            beginPenStroke(touch: touch, event: event, brush: brush, color: colorRGBA, width: width)

        case let .eraser(mode, radius):
            clearSelection()
            isErasing = true
            eraseDidPushUndo = false
            lastErasePoint = loc
            eraserCursorPoint = loc
            let coalesced = event.coalescedTouches(for: touch) ?? [touch]
            for sample in coalesced {
                let p = sample.preciseLocation(in: self)
                applyEraserSegment(from: lastErasePoint ?? p, to: p, mode: mode, radius: radius)
                lastErasePoint = p
                eraserCursorPoint = p
            }
            requestCursorRedraw(around: loc, radius: radius)

        case .lasso:
            if !selectedIndices.isEmpty && selectionBounds.insetBy(dx: -12, dy: -12).contains(loc) {
                isDraggingSelection = true
                lastSelectionDragPoint = loc
                selectionDragDidMutate = false
                selectionUndoSnapshot = _document
            } else {
                clearSelection()
                isDrawingLasso = true
                lassoPathPoints = [loc]
                updateLassoLoopLayer()
            }
        }
    }

    fileprivate func handleStrokeMoved(_ touch: UITouch, event: UIEvent) {
        switch activeTool {
        case .pen:
            guard isDrawingStroke else { return }
            movePenStroke(touch: touch, event: event)

        case let .eraser(mode, radius):
            guard isErasing else { return }
            let oldCursor = eraserCursorPoint
            let coalesced = event.coalescedTouches(for: touch) ?? [touch]
            for sample in coalesced {
                let p = sample.preciseLocation(in: self)
                applyEraserSegment(from: lastErasePoint ?? p, to: p, mode: mode, radius: radius)
                lastErasePoint = p
                eraserCursorPoint = p
            }
            if let prev = oldCursor {
                requestCursorRedraw(around: prev, radius: radius)
            }
            if let cur = eraserCursorPoint {
                requestCursorRedraw(around: cur, radius: radius)
            }

        case .lasso:
            let loc = touch.preciseLocation(in: self)
            if isDraggingSelection {
                let dx = loc.x - lastSelectionDragPoint.x
                let dy = loc.y - lastSelectionDragPoint.y
                guard abs(dx) > 0.1 || abs(dy) > 0.1 else { return }
                lastSelectionDragPoint = loc
                let indices = Array(selectedIndices).sorted()
                let delta = CGAffineTransform(translationX: dx, y: dy)
                if let dirty = _document.updateStrokes(at: indices, transform: delta) {
                    selectionDragDidMutate = true
                    selectionBounds = selectionBounds.offsetBy(dx: dx, dy: dy)
                    updateSelectionOverlayGeometry()
                    onDocumentChanged?(_document, dirty)
                    if !usesExternalCommittedLayer {
                        setNeedsDisplay(dirty.insetBy(dx: -16, dy: -16))
                    }
                }
            } else if isDrawingLasso {
                if let last = lassoPathPoints.last, hypot(loc.x - last.x, loc.y - last.y) < 2.5 {
                    return
                }
                lassoPathPoints.append(loc)
                updateLassoLoopLayer()
            }
        }
    }

    fileprivate func handleStrokeEnded(_ touch: UITouch, event: UIEvent) {
        switch activeTool {
        case .pen:
            guard isDrawingStroke else { return }
            endPenStroke(touch: touch, event: event)

        case let .eraser(_, radius):
            guard isErasing else { return }
            let oldCursor = eraserCursorPoint
            isErasing = false
            lastErasePoint = nil
            eraserCursorPoint = nil
            eraseDidPushUndo = false
            if let prev = oldCursor {
                requestCursorRedraw(around: prev, radius: radius)
            }

        case .lasso:
            if isDraggingSelection {
                isDraggingSelection = false
                if selectionDragDidMutate, let snap = selectionUndoSnapshot {
                    pushUndo(snap)
                }
                selectionDragDidMutate = false
                selectionUndoSnapshot = nil
            } else if isDrawingLasso {
                finishLassoLoop()
            }
        }
    }

    fileprivate func handleStrokeCancelled() {
        cancelHoldTimer()
        if isDrawingStroke {
            let dirty = activeWetBounds
            resetActiveGestureState()
            if !dirty.isNull && !dirty.isEmpty {
                setNeedsDisplay(dirty.insetBy(dx: -16, dy: -16))
            }
        } else if isErasing {
            let prev = eraserCursorPoint
            isErasing = false
            lastErasePoint = nil
            eraserCursorPoint = nil
            eraseDidPushUndo = false
            if let prev, case let .eraser(_, radius) = activeTool {
                requestCursorRedraw(around: prev, radius: radius)
            }
        } else if isDraggingSelection {
            isDraggingSelection = false
            selectionDragDidMutate = false
            selectionUndoSnapshot = nil
        } else if isDrawingLasso {
            clearSelection()
        }
    }

    // MARK: - Pen Capture & Draw-and-Hold

    private func beginPenStroke(
        touch: UITouch,
        event: UIEvent,
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        width: CGFloat
    ) {
        cancelHoldTimer()
        pointFilter.reset()

        isDrawingStroke = true
        didSnapCurrentStroke = false
        activeSnappedStrokes = nil
        activeBrush = brush
        activeColor = color
        activeBaseWidth = max(0.5, Float(width))
        activePoints.removeAll(keepingCapacity: true)
        activePredictedPoints.removeAll(keepingCapacity: true)
        activeWetBounds = .null

        let coalesced = event.coalescedTouches(for: touch) ?? [touch]
        for sample in coalesced {
            appendStrokePoint(from: sample)
        }
        updatePredictedPoints(from: event.predictedTouches(for: touch) ?? [])

        if let first = activePoints.first {
            holdAnchorPoint = first.location
            holdAnchorTimestamp = first.timestamp
        }
        if drawAndHoldEnabled {
            hapticGenerator.prepare()
            scheduleHoldTimer()
        }

        let bounds = computeActiveWetBounds()
        activeWetBounds = bounds
        if !bounds.isNull {
            setNeedsDisplay(bounds.insetBy(dx: -16, dy: -16))
        }
    }

    private func movePenStroke(touch: UITouch, event: UIEvent) {
        let prevDirty = activeWetBounds
        let coalesced = event.coalescedTouches(for: touch) ?? [touch]
        var movedFar = false

        for sample in coalesced {
            if let pt = appendStrokePoint(from: sample) {
                if !didSnapCurrentStroke && hypot(pt.x - Float(holdAnchorPoint.x), pt.y - Float(holdAnchorPoint.y)) > 10.0 {
                    holdAnchorPoint = pt.location
                    holdAnchorTimestamp = pt.timestamp
                    movedFar = true
                }
            }
        }

        if didSnapCurrentStroke {
            activePredictedPoints.removeAll(keepingCapacity: true)
            return
        }

        updatePredictedPoints(from: event.predictedTouches(for: touch) ?? [])

        if drawAndHoldEnabled && movedFar {
            scheduleHoldTimer()
        }

        let newDirty = computeActiveWetBounds()
        activeWetBounds = newDirty
        let redraw = unionBounds(prevDirty, newDirty)
        if !redraw.isNull && !redraw.isEmpty {
            setNeedsDisplay(redraw.insetBy(dx: -16, dy: -16))
        }
    }

    private func endPenStroke(touch: UITouch, event: UIEvent) {
        cancelHoldTimer()
        let prevDirty = activeWetBounds

        if !didSnapCurrentStroke {
            let coalesced = event.coalescedTouches(for: touch) ?? [touch]
            for sample in coalesced {
                appendStrokePoint(from: sample)
            }
        }
        activePredictedPoints.removeAll(keepingCapacity: true)

        let committedStrokes: [StudyStroke]
        if let snapped = activeSnappedStrokes, !snapped.isEmpty {
            committedStrokes = snapped
        } else if !activePoints.isEmpty {
            let now = Date().timeIntervalSince1970
            let rawStroke = StudyStroke(
                id: UUID(),
                brush: activeBrush,
                color: activeColor,
                baseWidth: activeBaseWidth,
                points: activePoints,
                transform: .identity,
                updatedAt: now
            )
            // Final stationary hold check on lift in case lift occurred right after timer threshold.
            if drawAndHoldEnabled &&
                StudyOSShapeRecognizer.didHoldAtEnd(of: activePoints, minHoldDuration: 0.28, maxDrift: 10.0),
               let recognized = StudyOSShapeRecognizer.recognize(rawStroke) {
                committedStrokes = recognized.strokes
            } else {
                committedStrokes = [rawStroke]
            }
        } else {
            committedStrokes = []
        }

        resetActiveGestureState()

        if !committedStrokes.isEmpty {
            pushUndo(_document)
            var dirty = prevDirty
            for s in committedStrokes {
                _document.append(s)
                dirty = unionBounds(dirty, s.boundingBox)
            }
            let paddedDirty = dirty.isNull ? nil : dirty.insetBy(dx: -16, dy: -16)
            onDocumentChanged?(_document, paddedDirty)
            if let paddedDirty, !paddedDirty.isEmpty {
                setNeedsDisplay(paddedDirty)
            } else {
                setNeedsDisplay()
            }
        } else if !prevDirty.isNull {
            setNeedsDisplay(prevDirty.insetBy(dx: -16, dy: -16))
        }
    }

    @discardableResult
    private func appendStrokePoint(from touch: UITouch) -> StudyStrokePoint? {
        let rawLoc = touch.preciseLocation(in: self)
        guard rawLoc.x.isFinite, rawLoc.y.isFinite else { return nil }

        let ts = touch.timestamp
        let filtered = pointFilter.filter(point: rawLoc, timestamp: ts)
        let normForce = normalizedForce(for: touch)
        let altitude = Float(touch.altitudeAngle)
        let azimuth = Float(touch.azimuthAngle(in: self))
        let prev = activePoints.last
        let dynamicWidth = computeWidth(
            brush: activeBrush,
            baseWidth: activeBaseWidth,
            force: normForce,
            altitude: altitude,
            location: filtered,
            timestamp: ts,
            previous: prev
        )

        if let prev {
            let dist = hypot(filtered.x - CGFloat(prev.x), filtered.y - CGFloat(prev.y))
            if dist < 0.25 && (ts - prev.timestamp) < 0.008 {
                return nil
            }
        }

        let pt = StudyStrokePoint(
            x: Float(filtered.x),
            y: Float(filtered.y),
            timestamp: ts,
            force: normForce,
            altitude: altitude,
            azimuth: azimuth,
            width: dynamicWidth
        )
        activePoints.append(pt)
        return pt
    }

    private func updatePredictedPoints(from predicted: [UITouch]) {
        activePredictedPoints.removeAll(keepingCapacity: true)
        guard !predicted.isEmpty, let last = activePoints.last else { return }
        activePredictedPoints.reserveCapacity(predicted.count)
        for sample in predicted {
            let loc = sample.preciseLocation(in: self)
            guard loc.x.isFinite, loc.y.isFinite else { continue }
            activePredictedPoints.append(
                StudyStrokePoint(
                    x: Float(loc.x),
                    y: Float(loc.y),
                    timestamp: sample.timestamp,
                    force: last.force,
                    altitude: last.altitude,
                    azimuth: last.azimuth,
                    width: last.width
                )
            )
        }
    }

    private func normalizedForce(for touch: UITouch) -> Float {
        if touch.maximumPossibleForce > 0.01 {
            return min(1.0, max(0.08, Float(touch.force / touch.maximumPossibleForce)))
        }
        return 1.0
    }

    private func computeWidth(
        brush: StudyBrushKind,
        baseWidth: Float,
        force: Float,
        altitude: Float,
        location: CGPoint,
        timestamp: TimeInterval,
        previous: StudyStrokePoint?
    ) -> Float {
        switch brush {
        case .ballpoint:
            return max(0.5, baseWidth * (0.86 + 0.28 * force))

        case .fountain:
            var velocityFactor: Float = 1.0
            if let prev = previous {
                let dt = max(0.002, timestamp - prev.timestamp)
                let speed = Float(hypot(location.x - CGFloat(prev.x), location.y - CGFloat(prev.y)) / dt)
                velocityFactor = max(0.76, min(1.12, 1.12 - speed / 2800.0))
            }
            let pressureCurve = pow(max(0.08, force), 0.82)
            return max(0.45, baseWidth * (0.48 + 1.10 * pressureCurve) * velocityFactor)

        case .marker:
            let tilt = max(0.0, 1.0 - altitude / (Float.pi * 0.5))
            return max(2.0, baseWidth * (1.0 + 0.30 * tilt))

        case .pencil:
            let tilt = max(0.0, 1.0 - altitude / (Float.pi * 0.5))
            return max(0.6, baseWidth * (0.68 + 0.62 * force) * (1.0 + 0.45 * tilt))
        }
    }

    private func scheduleHoldTimer() {
        cancelHoldTimer()
        let item = DispatchWorkItem { [weak self] in
            self?.attemptDrawAndHoldSnap()
        }
        holdTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: item)
    }

    private func cancelHoldTimer() {
        holdTimer?.cancel()
        holdTimer = nil
    }

    private func attemptDrawAndHoldSnap() {
        guard isDrawingStroke, !didSnapCurrentStroke, activePoints.count >= 6 else { return }

        // Append a synthetic trailing stationary sample with the elapsed timestamp so
        // `didHoldAtEnd` succeeds even when Apple Pencil sends zero move events while held still.
        var candidatePoints = activePoints
        if let last = candidatePoints.last {
            let syntheticTime = max(last.timestamp + 0.29, holdAnchorTimestamp + 0.29)
            candidatePoints.append(
                StudyStrokePoint(
                    x: last.x,
                    y: last.y,
                    timestamp: syntheticTime,
                    force: last.force,
                    altitude: last.altitude,
                    azimuth: last.azimuth,
                    width: last.width
                )
            )
        }

        guard StudyOSShapeRecognizer.didHoldAtEnd(of: candidatePoints, minHoldDuration: 0.28, maxDrift: 10.0) else {
            return
        }

        let candidateStroke = StudyStroke(
            id: UUID(),
            brush: activeBrush,
            color: activeColor,
            baseWidth: activeBaseWidth,
            points: candidatePoints,
            transform: .identity,
            updatedAt: Date().timeIntervalSince1970
        )

        guard let recognized = StudyOSShapeRecognizer.recognize(candidateStroke) else {
            return
        }

        let prevDirty = activeWetBounds
        didSnapCurrentStroke = true
        activeSnappedStrokes = recognized.strokes
        activePredictedPoints.removeAll(keepingCapacity: true)
        hapticGenerator.impactOccurred()

        let newDirty = computeActiveWetBounds()
        activeWetBounds = newDirty
        let redraw = unionBounds(prevDirty, newDirty)
        if !redraw.isNull && !redraw.isEmpty {
            setNeedsDisplay(redraw.insetBy(dx: -16, dy: -16))
        }
    }

    private func resetActiveGestureState() {
        isDrawingStroke = false
        didSnapCurrentStroke = false
        activeSnappedStrokes = nil
        activePoints.removeAll(keepingCapacity: true)
        activePredictedPoints.removeAll(keepingCapacity: true)
        activeWetBounds = .null
    }

    private func computeActiveWetBounds() -> CGRect {
        if let snapped = activeSnappedStrokes {
            var rect: CGRect = .null
            for s in snapped {
                rect = unionBounds(rect, s.boundingBox)
            }
            return rect
        }
        guard let first = activePoints.first else { return .null }
        var minX = CGFloat(first.x)
        var maxX = minX
        var minY = CGFloat(first.y)
        var maxY = minY
        for p in activePoints {
            let x = CGFloat(p.x), y = CGFloat(p.y)
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
        for p in activePredictedPoints {
            let x = CGFloat(p.x), y = CGFloat(p.y)
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
        let pad = CGFloat(activeBaseWidth) * 2.0 + 6.0
        return CGRect(x: minX - pad, y: minY - pad, width: max(1, maxX - minX + pad * 2.0), height: max(1, maxY - minY + pad * 2.0))
    }

    // MARK: - Direct Vector Erasing

    private func applyEraserSegment(from a: CGPoint, to b: CGPoint, mode: StudyEraserMode, radius: CGFloat) {
        let before = eraseDidPushUndo ? nil : _document
        let dirty: CGRect?
        switch mode {
        case .stroke:
            dirty = _document.eraseWholeStrokes(from: a, to: b, radius: radius)
        case .partial:
            dirty = _document.erasePartial(from: a, to: b, radius: radius)
        }
        guard let dirty else { return }

        if let before, !eraseDidPushUndo {
            eraseDidPushUndo = true
            pushUndo(before)
        }
        onDocumentChanged?(_document, dirty.insetBy(dx: -12, dy: -12))
        if !usesExternalCommittedLayer {
            setNeedsDisplay(dirty.insetBy(dx: -16, dy: -16))
        }
    }

    private func requestCursorRedraw(around center: CGPoint, radius: CGFloat) {
        let pad = radius + 6.0
        setNeedsDisplay(CGRect(x: center.x - pad, y: center.y - pad, width: pad * 2.0, height: pad * 2.0))
    }

    // MARK: - Lasso Selection, Scale & Floating Pill Actions

    private func updateLassoLoopLayer() {
        guard lassoPathPoints.count >= 2 else { return }
        let path = CGMutablePath()
        path.move(to: lassoPathPoints[0])
        for i in 1..<lassoPathPoints.count {
            path.addLine(to: lassoPathPoints[i])
        }
        lassoLoopLayer.path = path
        if lassoLoopLayer.isHidden {
            lassoLoopLayer.isHidden = false
            startMarchingAnts(lassoLoopLayer)
        }
    }

    private func finishLassoLoop() {
        isDrawingLasso = false
        stopMarchingAnts(lassoLoopLayer)
        lassoLoopLayer.isHidden = true
        lassoLoopLayer.path = nil

        guard lassoPathPoints.count >= 3 else {
            lassoPathPoints.removeAll()
            return
        }

        let hits = _document.strokeIndicesContained(inPolygon: lassoPathPoints)
        lassoPathPoints.removeAll()
        guard !hits.isEmpty else { return }

        selectedIndices = Set(hits)
        recomputeSelectionBounds()
        updateSelectionOverlayGeometry()
        selectionBoxLayer.isHidden = false
        startMarchingAnts(selectionBoxLayer)
        scaleHandleView.isHidden = false
        lassoMenuView.isHidden = false
        onSelectionActiveChanged?(true)
    }

    private func recomputeSelectionBounds() {
        var box: CGRect = .null
        for idx in selectedIndices where idx >= 0 && idx < _document.strokes.count {
            box = unionBounds(box, _document.strokes[idx].boundingBox)
        }
        selectionBounds = box.isNull ? .null : box.insetBy(dx: -8, dy: -8)
    }

    private func updateSelectionOverlayGeometry() {
        guard !selectedIndices.isEmpty, !selectionBounds.isNull, !selectionBounds.isEmpty else {
            selectionBoxLayer.isHidden = true
            scaleHandleView.isHidden = true
            lassoMenuView.isHidden = true
            return
        }

        let rounded = UIBezierPath(roundedRect: selectionBounds, cornerRadius: 8)
        selectionBoxLayer.path = rounded.cgPath
        scaleHandleView.center = CGPoint(x: selectionBounds.maxX, y: selectionBounds.maxY)

        let menuSize = lassoMenuView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let menuWidth = max(252, menuSize.width)
        let menuHeight = Self.lassoMenuHeight

        let safeBounds = bounds.insetBy(dx: 8, dy: 8)
        let preferredX = selectionBounds.midX - menuWidth * 0.5
        let clampedX = min(max(safeBounds.minX, preferredX), max(safeBounds.minX, safeBounds.maxX - menuWidth))

        let aboveY = selectionBounds.minY - menuHeight - 12
        let belowY = selectionBounds.maxY + 12
        let chosenY: CGFloat
        if aboveY >= safeBounds.minY {
            chosenY = aboveY
        } else if belowY + menuHeight <= safeBounds.maxY {
            chosenY = belowY
        } else {
            chosenY = max(safeBounds.minY, min(safeBounds.maxY - menuHeight, selectionBounds.minY + 8))
        }

        lassoMenuView.frame = CGRect(x: clampedX, y: chosenY, width: menuWidth, height: menuHeight)
    }

    @objc private func handleScalePan(_ recognizer: UIPanGestureRecognizer) {
        guard !selectedIndices.isEmpty else { return }
        let loc = recognizer.location(in: self)

        switch recognizer.state {
        case .began:
            isScalingSelection = true
            scaleAnchorOrigin = CGPoint(x: selectionBounds.minX, y: selectionBounds.minY)
            scaleStartBounds = selectionBounds
            scaleStartDocument = _document
            scaleStartIndices = Array(selectedIndices).sorted()
            scaleUndoSnapshot = _document

        case .changed:
            guard isScalingSelection, let baseDoc = scaleStartDocument else { return }
            let startW = max(16.0, scaleStartBounds.width)
            let startH = max(16.0, scaleStartBounds.height)
            let curW = max(16.0, loc.x - scaleAnchorOrigin.x)
            let curH = max(16.0, loc.y - scaleAnchorOrigin.y)
            let rawScale = max(curW / startW, curH / startH)
            let s = min(4.0, max(0.25, rawScale))

            let tx = scaleAnchorOrigin.x
            let ty = scaleAnchorOrigin.y
            let transform = CGAffineTransform(translationX: tx, y: ty)
                .scaledBy(x: s, y: s)
                .translatedBy(x: -tx, y: -ty)

            let prevBounds = _document.combinedBounds
            var updatedDoc = baseDoc
            let dirtyUpdate = updatedDoc.updateStrokes(at: scaleStartIndices, transform: transform)
            _document = updatedDoc
            recomputeSelectionBounds()
            updateSelectionOverlayGeometry()

            let dirty = unionBounds(dirtyUpdate ?? .null, unionBounds(prevBounds, _document.combinedBounds))
            onDocumentChanged?(_document, dirty.isNull ? nil : dirty)
            if !usesExternalCommittedLayer {
                setNeedsDisplay()
            }

        case .ended, .cancelled:
            if isScalingSelection, let snap = scaleUndoSnapshot, snap != _document {
                pushUndo(snap)
            }
            isScalingSelection = false
            scaleStartDocument = nil
            scaleUndoSnapshot = nil
            scaleStartIndices.removeAll()

        default:
            break
        }
    }

    @objc private func didTapRecolorSwatch(_ sender: UIButton) {
        guard !selectedIndices.isEmpty,
              sender.tag >= 0,
              sender.tag < Self.quickRecolorPalette.count else { return }
        let newColor = Self.quickRecolorPalette[sender.tag]
        let indices = Array(selectedIndices).sorted()
        let before = _document
        if let dirty = _document.recolorStrokes(at: indices, color: newColor) {
            pushUndo(before)
            onDocumentChanged?(_document, dirty.insetBy(dx: -12, dy: -12))
            if !usesExternalCommittedLayer {
                setNeedsDisplay(dirty.insetBy(dx: -16, dy: -16))
            }
        }
    }

    @objc private func didTapDuplicateSelection() {
        guard !selectedIndices.isEmpty else { return }
        let indices = Array(selectedIndices).sorted()
        let offset = CGAffineTransform(translationX: 18, y: 18)
        let now = Date().timeIntervalSince1970

        pushUndo(_document)
        var newIndices: Set<Int> = []
        var dirty: CGRect = .null

        for idx in indices where idx >= 0 && idx < _document.strokes.count {
            let src = _document.strokes[idx]
            let clone = StudyStroke(
                id: UUID(),
                brush: src.brush,
                color: src.color,
                baseWidth: src.baseWidth,
                points: src.points,
                transform: src.transform.concatenating(offset),
                updatedAt: now
            )
            let newIdx = _document.strokes.count
            _document.append(clone)
            newIndices.insert(newIdx)
            dirty = unionBounds(dirty, clone.boundingBox)
        }

        selectedIndices = newIndices
        recomputeSelectionBounds()
        updateSelectionOverlayGeometry()
        onDocumentChanged?(_document, dirty.isNull ? nil : dirty.insetBy(dx: -12, dy: -12))
        if !usesExternalCommittedLayer {
            setNeedsDisplay()
        }
    }

    @objc private func didTapExtractSelection() {
        guard !selectedIndices.isEmpty, !selectionBounds.isNull else { return }
        let selectedStrokes = Array(selectedIndices).sorted().compactMap { idx -> StudyStroke? in
            guard idx >= 0 && idx < _document.strokes.count else { return nil }
            return _document.strokes[idx]
        }
        guard !selectedStrokes.isEmpty else { return }

        var tempDoc = StudyInkDocument(strokes: selectedStrokes)
        tempDoc.rebuildIndex()
        let cropBounds = selectionBounds.insetBy(dx: -8, dy: -8)
        if let image = StudyInkRenderer.renderImage(tempDoc, bounds: cropBounds, scale: 2.0, opaqueWhite: false) {
            onExtractSelectionSnapshot?(image)
        }
    }

    @objc private func didTapDeleteSelection() {
        guard !selectedIndices.isEmpty else { return }
        let before = _document
        let indices = selectedIndices
        clearSelection()
        if let dirty = _document.removeStrokes(at: indices) {
            pushUndo(before)
            onDocumentChanged?(_document, dirty.insetBy(dx: -12, dy: -12))
            if !usesExternalCommittedLayer {
                setNeedsDisplay(dirty.insetBy(dx: -16, dy: -16))
            }
        }
    }

    private func startMarchingAnts(_ shapeLayer: CAShapeLayer) {
        let animation = CABasicAnimation(keyPath: "lineDashPhase")
        animation.fromValue = 0
        animation.toValue = 20
        animation.duration = 0.75
        animation.repeatCount = .infinity
        shapeLayer.add(animation, forKey: "marchingAnts")
    }

    private func stopMarchingAnts(_ shapeLayer: CAShapeLayer) {
        shapeLayer.removeAnimation(forKey: "marchingAnts")
    }

    // MARK: - Undo/Redo Helpers

    private func pushUndo(_ snapshot: StudyInkDocument) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxUndoDepth {
            undoStack.removeFirst(undoStack.count - Self.maxUndoDepth)
        }
        redoStack.removeAll()
        onUndoStateChanged?(canUndo, canRedo)
    }

    private func currentDisplayScale() -> CGFloat {
        if let s = window?.windowScene?.screen.scale, s > 0 {
            return min(3.0, max(2.0, s))
        }
        if let s = window?.screen.scale, s > 0 {
            return min(3.0, max(2.0, s))
        }
        return min(3.0, max(2.0, traitCollection.displayScale > 0 ? traitCollection.displayScale : 2.0))
    }

    private func unionBounds(_ a: CGRect, _ b: CGRect) -> CGRect {
        if a.isNull { return b }
        if b.isNull { return a }
        return a.union(b)
    }
}

/// Minimal `UIGestureRecognizer` delivering coalesced + predicted touch events directly to `StudyInkCanvasView`.
/// Uses `allowedTouchTypes = [.pencil]` in pencil-only mode so finger pan/pinch/double-tap pass straight through to `PDFView`.
private final class StudyInkStrokeGestureRecognizer: UIGestureRecognizer {
    weak var owner: StudyInkCanvasView?
    private var trackedTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let owner else {
            state = .failed
            return
        }
        if trackedTouch != nil {
            // Fail gracefully on multi-touch when finger drawing is enabled so pinch/zoom wins.
            if !owner.pencilOnly {
                owner.handleStrokeCancelled()
                trackedTouch = nil
                state = .cancelled
            }
            return
        }
        guard let touch = touches.first else { return }
        if owner.pencilOnly && touch.type != .pencil {
            ignore(touch, for: event)
            return
        }
        trackedTouch = touch
        state = .began
        owner.handleStrokeBegan(touch, event: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked = trackedTouch, touches.contains(tracked), let owner else { return }
        state = .changed
        owner.handleStrokeMoved(tracked, event: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked = trackedTouch, touches.contains(tracked) else { return }
        owner?.handleStrokeEnded(tracked, event: event)
        trackedTouch = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked = trackedTouch, touches.contains(tracked) else { return }
        owner?.handleStrokeCancelled()
        trackedTouch = nil
        state = .cancelled
    }

    override func reset() {
        super.reset()
        trackedTouch = nil
    }
}

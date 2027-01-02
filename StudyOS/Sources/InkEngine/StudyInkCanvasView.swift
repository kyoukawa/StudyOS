import CoreGraphics
import Foundation
import QuartzCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Pure native `UIView` 240Hz vector ink canvas (zero `PKCanvasView`, zero `PKToolPicker`, not a `UIScrollView`).
/// Renders active wet ink & eraser cursor through reusable `CAShapeLayer` instances with zero idle backing store
/// (`draw(_:)` is intentionally omitted so no per-page `CABackingStore` is allocated).
/// Supports incremental UUID-based CRDT Undo/Redo (safe for concurrent dual-window editing),
/// two-step Draw-and-Hold shape snapping undo, direct vector erasing, and interactive Lasso editing.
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
                syncFallbackCommittedLayer(invalidateRect: nil)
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
                if case let .shape(kind, colorRGBA, width) = activeTool {
                    if var currentDraft = draftShape {
                        currentDraft.kind = kind
                        currentDraft.color = colorRGBA
                        currentDraft.width = width
                        draftShape = currentDraft
                        updateDraftShapeVisuals()
                    }
                } else {
                    commitDraftShapeIfNeeded()
                }
                eraserCursorPoint = nil
                updateEraserCursorLayer()
            }
        }
    }

    var pencilOnly: Bool = true {
        didSet {
            updateAllowedTouchTypes()
        }
    }

    var drawAndHoldEnabled: Bool = true

    /// When true, only active wet ink, eraser cursor, and lasso overlay live in this view;
    /// committed strokes are rendered underneath by `StudyOSInkTiledView`.
    /// When false (standalone usage), a lazy internal `StudyOSInkTiledView` is inserted at index 0.
    var usesExternalCommittedLayer: Bool = false {
        didSet {
            guard oldValue != usesExternalCommittedLayer else { return }
            if usesExternalCommittedLayer {
                fallbackTiledView?.removeFromSuperview()
                fallbackTiledView = nil
            } else {
                syncFallbackCommittedLayer(invalidateRect: nil)
            }
        }
    }

    var canUndo: Bool { !undoStack.isEmpty || draftShape != nil }
    var canRedo: Bool { !redoStack.isEmpty }

    var onDocumentChanged: ((StudyInkDocument, CGRect?) -> Void)?
    var onUndoStateChanged: ((Bool, Bool) -> Void)?
    var onExtractSelectionSnapshot: ((UIImage) -> Void)?
    var onAskSelectionSnapshot: ((UIImage, CGRect) -> Void)?
    var onSelectionActiveChanged: ((Bool) -> Void)?
    var onInteractionBegan: (() -> Void)?
    var onPencilStrokeBegan: (() -> Void)?
    var onPencilStrokeEnded: (() -> Void)?

    // MARK: - Incremental CRDT Undo Stack

    private enum InkUndoCommand {
        case addStrokes([StudyStroke])
        case removeStrokes([StudyStroke])
        case replaceStrokes(removed: [StudyStroke], added: [StudyStroke])
        case transformStrokes(before: [StudyStroke], after: [StudyStroke])
        case recolorStrokes(before: [StudyStroke], after: [StudyStroke])
    }

    private var _document: StudyInkDocument = StudyInkDocument()
    private var undoStack: [InkUndoCommand] = []
    private var redoStack: [InkUndoCommand] = []
    private var lastMutationTimestamp: TimeInterval = 0
    private static let maxUndoDepth = 50

    var fountainPenTuning: StudyFountainPenTuning = .default

    // MARK: - Gesture & Layer State

    private let inkRecognizer = StudyInkStrokeGestureRecognizer()
    private var pointFilter: OneEuroFilter2D? = OneEuroFilter2D(minCutoff: 1.8, beta: 0.03, dCutoff: 1.0)
    private let hapticGenerator = UIImpactFeedbackGenerator(style: .light)
    private var isTrackingPencilTouch = false

    // Lazy fallback committed layer used only when `usesExternalCommittedLayer == false`.
    private var fallbackTiledView: StudyOSInkTiledView?

    // Zero-idle-VRAM wet ink & eraser cursor layers (no CABackingStore).
    private let wetLayerContainer = CALayer()
    private let wetPrimaryShapeLayer = CAShapeLayer()
    private let wetCoreShapeLayer = CAShapeLayer()
    private var wetSnappedLayerPool: [CAShapeLayer] = []
    private let eraserCursorLayer = CAShapeLayer()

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

    // Standalone Shape (`图形`) tool state (live drag-to-place + move/resize handles)
    private struct DraftShapeSession {
        var kind: StudyVectorShapeKind
        var start: CGPoint
        var end: CGPoint
        var color: StudyColorRGBA
        var width: CGFloat
    }

    private enum ShapeDragMode {
        case none
        case creating
        case moving(lastPoint: CGPoint)
        case draggingStart
        case draggingEnd
        case resizingBox(anchor: CGPoint)
    }

    private var draftShape: DraftShapeSession?
    private var shapeDragMode: ShapeDragMode = .none
    private let shapeGuideBoxLayer = CAShapeLayer()
    private var shapeHandleLayers: [CAShapeLayer] = []
    private static let shapeHandleVisualRadius: CGFloat = 6.5
    private static let shapeHandleHitRadius: CGFloat = 26.0

    // Direct vector eraser state (aggregated into a single undo command per gesture)
    private var isErasing = false
    private var lastErasePoint: CGPoint?
    private var eraserCursorPoint: CGPoint?
    private var eraseRemovedByID: [UUID: StudyStroke] = [:]
    private var eraseAddedIDs: Set<UUID> = []
    private var eraseAddedByID: [UUID: StudyStroke] = [:]

    // Lasso state (UUID-keyed snapshots preserve concurrent remote strokes)
    private var isDrawingLasso = false
    private var lassoPathPoints: [CGPoint] = []
    private var selectedIndices: Set<Int> = []
    private var selectionBounds: CGRect = .null
    private var isDraggingSelection = false
    private var lastSelectionDragPoint: CGPoint = .zero
    private var selectionDragDidMutate = false
    private var dragInitialStrokesByID: [UUID: StudyStroke] = [:]

    private var isScalingSelection = false
    private var scaleAnchorOrigin: CGPoint = .zero
    private var scaleStartBounds: CGRect = .null
    private var scaleInitialStrokesByID: [UUID: StudyStroke] = [:]
    private var scaleTargetOrder: [UUID] = []

    // Lasso overlays (marching ants + corner scale handle + floating capsule pill menu)
    private let lassoLoopLayer = CAShapeLayer()
    private let selectionBoxLayer = CAShapeLayer()
    private let scaleHandleView = UIView()
    private let scaleKnobView = UIView()
    private let lassoMenuView = UIView()
    private let lassoMenuDivider = UIView()
    private var lassoActionButtons: [UIButton] = []
    private var lassoAskButton: UIButton?
    private var lassoDeleteButton: UIButton?
    private var lassoSwatchDots: [UIView] = []
    private let scalePanRecognizer = UIPanGestureRecognizer()

    private static let lassoMenuHeight: CGFloat = 46
    private static let scaleHandleVisualSize: CGFloat = 18
    private static let scaleHandleHitSize: CGFloat = 44
    private static let previewStrokeID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && !usesExternalCommittedLayer && !_document.isEmpty {
            syncFallbackCommittedLayer(invalidateRect: nil)
        }
    }

    override func removeFromSuperview() {
        cancelHoldTimer()
        commitDraftShapeIfNeeded()
        finishPencilTouchTrackingIfNeeded()
        super.removeFromSuperview()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        wetLayerContainer.frame = bounds
        if let tv = fallbackTiledView {
            tv.frame = bounds
        }
        if !selectedIndices.isEmpty {
            updateSelectionOverlayGeometry()
        }
    }

    private func configure() {
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false

        configureWetInkLayers()

        inkRecognizer.owner = self
        inkRecognizer.delegate = self
        inkRecognizer.cancelsTouchesInView = true
        inkRecognizer.delaysTouchesBegan = false
        inkRecognizer.delaysTouchesEnded = false
        addGestureRecognizer(inkRecognizer)
        updateAllowedTouchTypes()

        configureLassoOverlays()
    }

    private func configureWetInkLayers() {
        wetLayerContainer.frame = bounds
        wetLayerContainer.backgroundColor = nil
        wetLayerContainer.isOpaque = false
        layer.addSublayer(wetLayerContainer)

        wetPrimaryShapeLayer.fillRule = .nonZero
        wetPrimaryShapeLayer.strokeColor = nil
        wetPrimaryShapeLayer.isHidden = true
        wetLayerContainer.addSublayer(wetPrimaryShapeLayer)

        wetCoreShapeLayer.fillColor = nil
        wetCoreShapeLayer.lineCap = .round
        wetCoreShapeLayer.lineJoin = .round
        wetCoreShapeLayer.isHidden = true
        wetLayerContainer.addSublayer(wetCoreShapeLayer)

        shapeGuideBoxLayer.fillColor = nil
        shapeGuideBoxLayer.lineWidth = 1.25
        shapeGuideBoxLayer.lineDashPattern = [5, 4]
        shapeGuideBoxLayer.lineCap = .round
        shapeGuideBoxLayer.isHidden = true
        layer.addSublayer(shapeGuideBoxLayer)

        shapeHandleLayers.removeAll()
        for _ in 0..<4 {
            let handle = CAShapeLayer()
            handle.lineWidth = 2.0
            handle.shadowRadius = 2.5
            handle.shadowOffset = CGSize(width: 0, height: 1)
            handle.shadowOpacity = 0.22
            handle.isHidden = true
            layer.addSublayer(handle)
            shapeHandleLayers.append(handle)
        }

        eraserCursorLayer.fillColor = CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.25)
        eraserCursorLayer.strokeColor = CGColor(srgbRed: 0.22, green: 0.26, blue: 0.34, alpha: 0.65)
        eraserCursorLayer.lineWidth = 1.25
        eraserCursorLayer.isHidden = true
        layer.addSublayer(eraserCursorLayer)
    }

    private func ensureFallbackTiledView() -> StudyOSInkTiledView {
        if let existing = fallbackTiledView {
            return existing
        }
        let tv = StudyOSInkTiledView(frame: bounds)
        tv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tv.isHidden = false
        insertSubview(tv, at: 0)
        fallbackTiledView = tv
        return tv
    }

    private func syncFallbackCommittedLayer(invalidateRect: CGRect?) {
        guard !usesExternalCommittedLayer else { return }
        if _document.isEmpty && fallbackTiledView == nil {
            return
        }
        let tv = ensureFallbackTiledView()
        tv.isHidden = false
        tv.updateDocument(_document, invalidateRect: invalidateRect)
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

        scaleKnobView.frame = CGRect(
            x: (Self.scaleHandleHitSize - Self.scaleHandleVisualSize) * 0.5,
            y: (Self.scaleHandleHitSize - Self.scaleHandleVisualSize) * 0.5,
            width: Self.scaleHandleVisualSize,
            height: Self.scaleHandleVisualSize
        )
        scaleKnobView.isUserInteractionEnabled = false
        scaleKnobView.layer.cornerRadius = Self.scaleHandleVisualSize * 0.5
        scaleKnobView.layer.borderWidth = 2.0
        scaleKnobView.layer.shadowRadius = 3
        scaleKnobView.layer.shadowOffset = CGSize(width: 0, height: 1)
        scaleHandleView.addSubview(scaleKnobView)

        scalePanRecognizer.addTarget(self, action: #selector(handleScalePan(_:)))
        scalePanRecognizer.maximumNumberOfTouches = 1
        scaleHandleView.addGestureRecognizer(scalePanRecognizer)
        addSubview(scaleHandleView)

        configureLassoMenu()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: StudyInkCanvasView, _) in
            self.applyLassoDynamicColors()
        }
        applyLassoDynamicColors()
    }

    private func applyLassoDynamicColors() {
        let tc = traitCollection
        let isDark = tc.userInterfaceStyle == .dark

        let accentColor = isDark
            ? UIColor(red: 0x5B / 255.0, green: 0x9B / 255.0, blue: 0xD5 / 255.0, alpha: 0.94)
            : UIColor(red: 0.145, green: 0.329, blue: 0.502, alpha: 0.92)
        let accentCG = accentColor.cgColor
        let haloCG = (isDark
            ? UIColor.black.withAlphaComponent(0.72)
            : UIColor.white.withAlphaComponent(0.65)
        ).cgColor

        for shape in [lassoLoopLayer, selectionBoxLayer, shapeGuideBoxLayer] {
            shape.strokeColor = accentCG
            shape.shadowColor = haloCG
        }

        let handleFillCG = UIColor.systemBackground.resolvedColor(with: tc).cgColor
        for handle in shapeHandleLayers {
            handle.fillColor = handleFillCG
            handle.strokeColor = accentCG
            handle.shadowColor = UIColor.black.cgColor
        }

        let separatorCG = UIColor.separator.resolvedColor(with: tc).cgColor
        let shadowCG = UIColor.black.cgColor

        scaleKnobView.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.96)
        scaleKnobView.layer.borderColor = accentCG
        scaleKnobView.layer.shadowColor = shadowCG
        scaleKnobView.layer.shadowOpacity = isDark ? 0.38 : 0.16

        lassoMenuView.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        lassoMenuView.layer.borderColor = separatorCG
        lassoMenuView.layer.shadowColor = shadowCG
        lassoMenuView.layer.shadowOpacity = isDark ? 0.36 : 0.14

        lassoMenuDivider.backgroundColor = UIColor.separator

        for dot in lassoSwatchDots {
            dot.layer.borderColor = separatorCG
        }

        for btn in lassoActionButtons {
            btn.tintColor = UIColor.label
        }
        lassoAskButton?.tintColor = UIColor.tintColor
        lassoDeleteButton?.tintColor = UIColor.systemRed
    }

    private func configureLassoMenu() {
        lassoMenuView.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        lassoMenuView.layer.cornerRadius = Self.lassoMenuHeight * 0.5
        lassoMenuView.layer.borderWidth = 0.75
        lassoMenuView.layer.shadowRadius = 10
        lassoMenuView.layer.shadowOffset = CGSize(width: 0, height: 4)
        lassoMenuView.isHidden = true

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        lassoMenuView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: lassoMenuView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: lassoMenuView.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: lassoMenuView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: lassoMenuView.bottomAnchor)
        ])

        lassoSwatchDots.removeAll()
        for (index, swatch) in Self.quickRecolorPalette.enumerated() {
            let btn = UIButton(type: .system)
            btn.tag = index
            btn.accessibilityLabel = "改色"
            btn.widthAnchor.constraint(equalToConstant: 28).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 44).isActive = true

            let dot = UIView()
            dot.isUserInteractionEnabled = false
            dot.backgroundColor = swatch.uiColor
            dot.layer.cornerRadius = 9
            dot.layer.borderWidth = 1.0
            dot.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(dot)
            lassoSwatchDots.append(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 18),
                dot.heightAnchor.constraint(equalToConstant: 18),
                dot.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: btn.centerYAnchor)
            ])

            btn.addTarget(self, action: #selector(didTapRecolorSwatch(_:)), for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        lassoMenuDivider.backgroundColor = UIColor.separator
        lassoMenuDivider.translatesAutoresizingMaskIntoConstraints = false
        lassoMenuDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        lassoMenuDivider.heightAnchor.constraint(equalToConstant: 20).isActive = true
        stack.addArrangedSubview(lassoMenuDivider)

        let duplicateBtn = makeMenuIconButton(
            systemName: "plus.square.on.square",
            tint: UIColor.label,
            label: "复制",
            action: #selector(didTapDuplicateSelection)
        )
        let extractBtn = makeMenuIconButton(
            systemName: "rectangle.portrait.and.arrow.right",
            tint: UIColor.label,
            label: "提取到草稿",
            action: #selector(didTapExtractSelection)
        )
        let askBtn = makeMenuIconButton(
            systemName: "questionmark.bubble",
            tint: UIColor.tintColor,
            label: "追问",
            action: #selector(didTapAskSelection)
        )
        let deleteBtn = makeMenuIconButton(
            systemName: "trash",
            tint: UIColor.systemRed,
            label: "删除",
            action: #selector(didTapDeleteSelection)
        )

        lassoActionButtons = [duplicateBtn, extractBtn]
        lassoAskButton = askBtn
        lassoDeleteButton = deleteBtn

        stack.addArrangedSubview(duplicateBtn)
        stack.addArrangedSubview(extractBtn)
        stack.addArrangedSubview(askBtn)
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
        clearWetInkLayers()
        eraserCursorPoint = nil
        updateEraserCursorLayer()

        _document = doc
        if !_document.strokes.isEmpty {
            _document.rebuildIndex()
        }

        if clearUndoStack {
            undoStack.removeAll()
            redoStack.removeAll()
            onUndoStateChanged?(false, false)
        }
        syncFallbackCommittedLayer(invalidateRect: nil)
    }

    /// Merges remote strokes/tombstones from a sibling window editing the same PDF page
    /// without firing `onDocumentChanged`, wiping local undo history, or interrupting wet strokes.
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
        if isDraggingSelection {
            refreshSelectedIndices(for: Set(dragInitialStrokesByID.keys))
        } else if isScalingSelection {
            refreshSelectedIndices(for: Set(scaleInitialStrokesByID.keys))
        }
        let resultDirty = dirty.isNull ? nil : dirty
        syncFallbackCommittedLayer(invalidateRect: resultDirty)
        return resultDirty
    }

    @discardableResult
    func performUndo() -> Bool {
        if draftShape != nil {
            cancelDraftShape()
            onUndoStateChanged?(canUndo, canRedo)
            return true
        }
        cancelHoldTimer()
        resetActiveGestureState()
        clearSelection()
        clearWetInkLayers()
        eraserCursorPoint = nil
        updateEraserCursorLayer()

        guard let command = undoStack.popLast() else { return false }
        redoStack.append(command)
        let dirty = applyUndoCommand(command, isUndo: true)
        let paddedDirty = dirty.isNull ? nil : dirty.insetBy(dx: -16, dy: -16)
        onUndoStateChanged?(canUndo, canRedo)
        syncFallbackCommittedLayer(invalidateRect: paddedDirty)
        onDocumentChanged?(_document, paddedDirty)
        return true
    }

    @discardableResult
    func performRedo() -> Bool {
        cancelDraftShape()
        cancelHoldTimer()
        resetActiveGestureState()
        clearSelection()
        clearWetInkLayers()
        eraserCursorPoint = nil
        updateEraserCursorLayer()

        guard let command = redoStack.popLast() else { return false }
        undoStack.append(command)
        let dirty = applyUndoCommand(command, isUndo: false)
        let paddedDirty = dirty.isNull ? nil : dirty.insetBy(dx: -16, dy: -16)
        onUndoStateChanged?(canUndo, canRedo)
        syncFallbackCommittedLayer(invalidateRect: paddedDirty)
        onDocumentChanged?(_document, paddedDirty)
        return true
    }

    func clearAll() {
        cancelDraftShape()
        cancelHoldTimer()
        resetActiveGestureState()
        clearSelection()
        clearWetInkLayers()
        eraserCursorPoint = nil
        updateEraserCursorLayer()

        let hadStrokes = !_document.isEmpty
        let oldBounds = _document.combinedBounds
        var tombstones = _document.deletedStrokeIDs
        let now = nextMutationTimestamp()
        for stroke in _document.strokes {
            let tombTS = max(now, stroke.updatedAt + 0.001, tombstones[stroke.id] ?? 0)
            tombstones[stroke.id] = tombTS
            lastMutationTimestamp = max(lastMutationTimestamp, tombTS)
        }
        undoStack.removeAll()
        redoStack.removeAll()
        _document = StudyInkDocument(
            schemaVersion: _document.schemaVersion,
            strokes: [],
            deletedStrokeIDs: tombstones
        )
        onUndoStateChanged?(false, false)
        let dirty = oldBounds.isNull ? nil : oldBounds.insetBy(dx: -16, dy: -16)
        syncFallbackCommittedLayer(invalidateRect: dirty)
        if hadStrokes {
            onDocumentChanged?(_document, dirty)
        }
    }

    func clearSelection() {
        let wasActive = !selectedIndices.isEmpty
        isDrawingLasso = false
        isDraggingSelection = false
        isScalingSelection = false
        lassoPathPoints.removeAll()
        selectedIndices.removeAll()
        selectionBounds = .null
        dragInitialStrokesByID.removeAll()
        scaleInitialStrokesByID.removeAll()
        scaleTargetOrder.removeAll()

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

    /// Commits a stroke sequence through the exact same pipeline as `endPenStroke`
    /// (including Draw-and-Hold detection and two-step shape undo). Returns `true` if snapped.
    @discardableResult
    func commitPointsForTesting(
        _ points: [StudyStrokePoint],
        brush: StudyBrushKind = .ballpoint,
        color: StudyColorRGBA = .black,
        baseWidth: Float = 2.4
    ) -> Bool {
        commitPenPoints(
            points,
            brush: brush,
            color: color,
            baseWidth: baseWidth,
            preSnappedStrokes: nil,
            prevDirty: .null
        )
    }

    // MARK: - Incremental CRDT Command Execution

    private func nextMutationTimestamp() -> TimeInterval {
        let now = Date().timeIntervalSince1970
        let ts = max(now, lastMutationTimestamp + 0.001)
        lastMutationTimestamp = ts
        return ts
    }

    private func applyUndoCommand(_ command: InkUndoCommand, isUndo: Bool) -> CGRect {
        switch command {
        case let .addStrokes(strokes):
            return isUndo ? removeStrokesByID(strokes) : restoreStrokes(strokes)

        case let .removeStrokes(strokes):
            return isUndo ? restoreStrokes(strokes) : removeStrokesByID(strokes)

        case let .replaceStrokes(removed, added):
            if isUndo {
                let d1 = removeStrokesByID(added)
                let d2 = restoreStrokes(removed)
                return unionBounds(d1, d2)
            } else {
                let d1 = removeStrokesByID(removed)
                let d2 = restoreStrokes(added)
                return unionBounds(d1, d2)
            }

        case let .transformStrokes(before, after):
            return applyExactStrokeStates(isUndo ? before : after)

        case let .recolorStrokes(before, after):
            return applyExactStrokeStates(isUndo ? before : after)
        }
    }

    private func removeStrokesByID(_ targets: [StudyStroke]) -> CGRect {
        guard !targets.isEmpty else { return .null }
        let targetIDs = Set(targets.map(\.id))
        let ts = nextMutationTimestamp()
        var dirty: CGRect = .null

        var kept: [StudyStroke] = []
        kept.reserveCapacity(_document.strokes.count)
        for stroke in _document.strokes {
            if targetIDs.contains(stroke.id) {
                dirty = unionBounds(dirty, stroke.boundingBox)
                let tombTS = max(ts, stroke.updatedAt + 0.001, _document.deletedStrokeIDs[stroke.id] ?? 0)
                _document.deletedStrokeIDs[stroke.id] = tombTS
                lastMutationTimestamp = max(lastMutationTimestamp, tombTS)
            } else {
                kept.append(stroke)
            }
        }

        // Ensure tombstones are recorded and monotonic even if a target was already removed remotely.
        for stroke in targets {
            let existingTomb = _document.deletedStrokeIDs[stroke.id] ?? 0
            let tombTS = max(ts, stroke.updatedAt + 0.001, existingTomb)
            if _document.deletedStrokeIDs[stroke.id] == nil || tombTS > existingTomb {
                _document.deletedStrokeIDs[stroke.id] = tombTS
                lastMutationTimestamp = max(lastMutationTimestamp, tombTS)
            }
        }

        _document.strokes = kept
        _document.rebuildIndex()
        return dirty
    }

    private func restoreStrokes(_ targets: [StudyStroke]) -> CGRect {
        guard !targets.isEmpty else { return .null }
        var dirty: CGRect = .null
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(_document.strokes.count)
        for (idx, s) in _document.strokes.enumerated() {
            indexByID[s.id] = idx
        }

        for stroke in targets {
            let tombTS = _document.deletedStrokeIDs.removeValue(forKey: stroke.id) ?? 0
            let existingTS = indexByID[stroke.id].map { _document.strokes[$0].updatedAt } ?? 0
            let baseTS = nextMutationTimestamp()
            let freshTS = max(baseTS, tombTS + 0.001, existingTS + 0.001, stroke.updatedAt + 0.001)
            lastMutationTimestamp = max(lastMutationTimestamp, freshTS)

            var restored = stroke
            restored.updatedAt = freshTS
            restored.recomputeBounds()
            dirty = unionBounds(dirty, restored.boundingBox)

            if let existingIdx = indexByID[stroke.id] {
                dirty = unionBounds(dirty, _document.strokes[existingIdx].boundingBox)
                _document.strokes[existingIdx] = restored
            } else {
                indexByID[stroke.id] = _document.strokes.count
                _document.strokes.append(restored)
            }
        }

        _document.rebuildIndex()
        return dirty
    }

    private func applyExactStrokeStates(_ targets: [StudyStroke]) -> CGRect {
        guard !targets.isEmpty else { return .null }
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(_document.strokes.count)
        for (idx, s) in _document.strokes.enumerated() {
            indexByID[s.id] = idx
        }

        var dirty: CGRect = .null
        var mutated = false
        for target in targets {
            guard let idx = indexByID[target.id] else { continue }
            let existing = _document.strokes[idx]
            let tombTS = _document.deletedStrokeIDs[target.id] ?? 0
            let ts = max(nextMutationTimestamp(), existing.updatedAt + 0.001, target.updatedAt + 0.001, tombTS + 0.001)
            lastMutationTimestamp = max(lastMutationTimestamp, ts)

            var updated = target
            updated.updatedAt = ts
            updated.recomputeBounds()
            dirty = unionBounds(dirty, existing.boundingBox)
            dirty = unionBounds(dirty, updated.boundingBox)
            _document.strokes[idx] = updated
            mutated = true
        }

        if mutated {
            _document.rebuildIndex()
        }
        return dirty
    }

    // MARK: - Zero-Idle-VRAM Wet Ink & Eraser Layer Updates

    private func updateWetInkLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard isDrawingStroke else {
            hideAllWetInkLayers()
            return
        }

        let scale = currentDisplayScale()

        if let snapped = activeSnappedStrokes, !snapped.isEmpty {
            wetPrimaryShapeLayer.isHidden = true
            wetPrimaryShapeLayer.path = nil
            wetCoreShapeLayer.isHidden = true
            wetCoreShapeLayer.path = nil

            while wetSnappedLayerPool.count < snapped.count {
                let shape = CAShapeLayer()
                shape.fillRule = .nonZero
                shape.strokeColor = nil
                shape.isHidden = true
                wetLayerContainer.addSublayer(shape)
                wetSnappedLayerPool.append(shape)
            }

            for (idx, stroke) in snapped.enumerated() {
                let shape = wetSnappedLayerPool[idx]
                shape.path = StudyInkRenderer.buildRibbonPath(for: stroke, scale: scale)
                shape.fillColor = wetFillCGColor(for: stroke.color, brush: stroke.brush)
                shape.strokeColor = nil
                shape.isHidden = false
            }

            if wetSnappedLayerPool.count > snapped.count {
                for idx in snapped.count..<wetSnappedLayerPool.count {
                    wetSnappedLayerPool[idx].isHidden = true
                    wetSnappedLayerPool[idx].path = nil
                }
            }
            return
        }

        for shape in wetSnappedLayerPool {
            shape.isHidden = true
            shape.path = nil
        }

        guard !activePoints.isEmpty else {
            wetPrimaryShapeLayer.isHidden = true
            wetPrimaryShapeLayer.path = nil
            wetCoreShapeLayer.isHidden = true
            wetCoreShapeLayer.path = nil
            return
        }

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

        wetPrimaryShapeLayer.path = StudyInkRenderer.buildRibbonPath(for: preview, scale: scale)
        wetPrimaryShapeLayer.fillColor = wetFillCGColor(for: activeColor, brush: activeBrush)
        wetPrimaryShapeLayer.isHidden = false

        if activeBrush == .pencil {
            let baseAlpha = max(0.05, min(1.0, CGFloat(activeColor.a)))
            wetCoreShapeLayer.path = StudyInkRenderer.buildCorePath(for: preview, scale: scale)
            wetCoreShapeLayer.strokeColor = srgbCGColor(activeColor, overrideAlpha: baseAlpha * 0.34)
            wetCoreShapeLayer.lineWidth = max(0.6, CGFloat(activeBaseWidth) * 0.42)
            wetCoreShapeLayer.isHidden = false
        } else {
            wetCoreShapeLayer.isHidden = true
            wetCoreShapeLayer.path = nil
        }
    }

    private func clearWetInkLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hideAllWetInkLayers()
        CATransaction.commit()
    }

    private func hideAllWetInkLayers() {
        wetPrimaryShapeLayer.isHidden = true
        wetPrimaryShapeLayer.path = nil
        wetCoreShapeLayer.isHidden = true
        wetCoreShapeLayer.path = nil
        for shape in wetSnappedLayerPool {
            shape.isHidden = true
            shape.path = nil
        }
    }

    private func updateEraserCursorLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard isErasing, let cursor = eraserCursorPoint, case let .eraser(_, radius) = activeTool else {
            eraserCursorLayer.isHidden = true
            eraserCursorLayer.path = nil
            return
        }

        let ringRect = CGRect(
            x: cursor.x - radius,
            y: cursor.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )
        eraserCursorLayer.path = CGPath(ellipseIn: ringRect, transform: nil)
        eraserCursorLayer.isHidden = false
    }

    private func wetFillCGColor(for color: StudyColorRGBA, brush: StudyBrushKind) -> CGColor {
        switch brush {
        case .ballpoint, .fountain:
            return srgbCGColor(color)
        case .marker:
            let alpha = min(0.55, max(0.08, CGFloat(color.a)))
            return srgbCGColor(color, overrideAlpha: alpha)
        case .pencil:
            let baseAlpha = max(0.05, min(1.0, CGFloat(color.a)))
            return srgbCGColor(color, overrideAlpha: baseAlpha * 0.68)
        }
    }

    private func srgbCGColor(_ color: StudyColorRGBA, overrideAlpha: CGFloat? = nil) -> CGColor {
        let r = max(0.0, min(1.0, CGFloat(color.r.isFinite ? color.r : 0)))
        let g = max(0.0, min(1.0, CGFloat(color.g.isFinite ? color.g : 0)))
        let b = max(0.0, min(1.0, CGFloat(color.b.isFinite ? color.b : 0)))
        let a = overrideAlpha ?? max(0.0, min(1.0, CGFloat(color.a.isFinite ? color.a : 1)))
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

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
        if touch.type == .pencil {
            if isTrackingPencilTouch {
                onPencilStrokeEnded?()
            }
            isTrackingPencilTouch = true
            onPencilStrokeBegan?()
        }
        onInteractionBegan?()
        let loc = touch.preciseLocation(in: self)
        switch activeTool {
        case let .pen(brush, colorRGBA, width):
            clearSelection()
            beginPenStroke(touch: touch, event: event, brush: brush, color: colorRGBA, width: width)

        case let .shape(kind, colorRGBA, width):
            clearSelection()
            beginShapeInteraction(at: loc, kind: kind, color: colorRGBA, width: width)

        case let .eraser(mode, radius):
            clearSelection()
            isErasing = true
            resetEraseAggregation()
            lastErasePoint = loc
            eraserCursorPoint = loc
            let coalesced = event.coalescedTouches(for: touch) ?? [touch]
            for sample in coalesced {
                let p = sample.preciseLocation(in: self)
                applyEraserSegment(from: lastErasePoint ?? p, to: p, mode: mode, radius: radius)
                lastErasePoint = p
                eraserCursorPoint = p
            }
            updateEraserCursorLayer()

        case .lasso:
            if !selectedIndices.isEmpty && selectionBounds.insetBy(dx: -12, dy: -12).contains(loc) {
                isDraggingSelection = true
                lastSelectionDragPoint = loc
                selectionDragDidMutate = false
                dragInitialStrokesByID.removeAll()
                for idx in selectedIndices where idx >= 0 && idx < _document.strokes.count {
                    let s = _document.strokes[idx]
                    dragInitialStrokesByID[s.id] = s
                }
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

        case .shape:
            let loc = touch.preciseLocation(in: self)
            moveShapeInteraction(to: loc)

        case let .eraser(mode, radius):
            guard isErasing else { return }
            let coalesced = event.coalescedTouches(for: touch) ?? [touch]
            for sample in coalesced {
                let p = sample.preciseLocation(in: self)
                applyEraserSegment(from: lastErasePoint ?? p, to: p, mode: mode, radius: radius)
                lastErasePoint = p
                eraserCursorPoint = p
            }
            updateEraserCursorLayer()

        case .lasso:
            let loc = touch.preciseLocation(in: self)
            if isDraggingSelection {
                let dx = loc.x - lastSelectionDragPoint.x
                let dy = loc.y - lastSelectionDragPoint.y
                guard abs(dx) > 0.1 || abs(dy) > 0.1 else { return }
                lastSelectionDragPoint = loc
                refreshSelectedIndices(for: Set(dragInitialStrokesByID.keys))
                let indices = Array(selectedIndices).sorted()
                guard !indices.isEmpty else { return }
                let prevUpdatedAtByID = Dictionary(
                    indices.map { (_document.strokes[$0].id, _document.strokes[$0].updatedAt) },
                    uniquingKeysWith: { max($0, $1) }
                )
                let delta = CGAffineTransform(translationX: dx, y: dy)
                if let dirty = _document.updateStrokes(at: indices, transform: delta) {
                    let baseTS = nextMutationTimestamp()
                    for idx in indices where idx >= 0 && idx < _document.strokes.count {
                        let id = _document.strokes[idx].id
                        let prevTS = prevUpdatedAtByID[id] ?? 0
                        let tombTS = _document.deletedStrokeIDs[id] ?? 0
                        let freshTS = max(baseTS, prevTS + 0.001, tombTS + 0.001)
                        if _document.strokes[idx].updatedAt < freshTS {
                            _document.strokes[idx].updatedAt = freshTS
                        }
                        lastMutationTimestamp = max(lastMutationTimestamp, _document.strokes[idx].updatedAt)
                    }
                    selectionDragDidMutate = true
                    selectionBounds = selectionBounds.offsetBy(dx: dx, dy: dy)
                    updateSelectionOverlayGeometry()
                    let padded = dirty.insetBy(dx: -16, dy: -16)
                    syncFallbackCommittedLayer(invalidateRect: padded)
                    onDocumentChanged?(_document, padded)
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
        defer { finishPencilTouchTrackingIfNeeded() }

        switch activeTool {
        case .pen:
            guard isDrawingStroke else { return }
            endPenStroke(touch: touch, event: event)

        case .shape:
            endShapeInteraction()

        case .eraser:
            guard isErasing else { return }
            finalizeEraseUndo()
            isErasing = false
            lastErasePoint = nil
            eraserCursorPoint = nil
            updateEraserCursorLayer()

        case .lasso:
            if isDraggingSelection {
                finalizeDragUndo()
                isDraggingSelection = false
                selectionDragDidMutate = false
                dragInitialStrokesByID.removeAll()
            } else if isDrawingLasso {
                finishLassoLoop()
            }
        }
    }

    fileprivate func handleStrokeCancelled() {
        defer { finishPencilTouchTrackingIfNeeded() }
        cancelHoldTimer()

        if isDrawingStroke {
            resetActiveGestureState()
            clearWetInkLayers()
        } else if case .creating = shapeDragMode {
            cancelDraftShape()
            onUndoStateChanged?(canUndo, canRedo)
        } else if case .none = shapeDragMode {
            // Keep existing idle draft shape if any
        } else {
            shapeDragMode = .none
        }

        if isErasing {
            finalizeEraseUndo()
            isErasing = false
            lastErasePoint = nil
            eraserCursorPoint = nil
            updateEraserCursorLayer()
        } else if isDraggingSelection {
            finalizeDragUndo()
            isDraggingSelection = false
            selectionDragDidMutate = false
            dragInitialStrokesByID.removeAll()
        } else if isDrawingLasso {
            clearSelection()
        }
    }

    private func finishPencilTouchTrackingIfNeeded() {
        guard isTrackingPencilTouch else { return }
        isTrackingPencilTouch = false
        onPencilStrokeEnded?()
    }

    // MARK: - Standalone Shape Tool (Drag-to-Place, Move & Resize Handles)

    var hasActiveDraftShape: Bool { draftShape != nil }

    var activeDraftShapeBounds: CGRect? {
        guard let draft = draftShape else { return nil }
        let strokes = buildDraftShapeStrokes(for: draft)
        guard !strokes.isEmpty else { return nil }
        return strokes.reduce(CGRect.null) { unionBounds($0, $1.boundingBox) }
    }

    func placeDraftShapeForTesting(
        kind: StudyVectorShapeKind,
        from start: CGPoint,
        to end: CGPoint,
        color: StudyColorRGBA,
        width: CGFloat
    ) {
        commitDraftShapeIfNeeded()
        draftShape = DraftShapeSession(kind: kind, start: start, end: end, color: color, width: width)
        shapeDragMode = .none
        updateDraftShapeVisuals()
        onUndoStateChanged?(canUndo, canRedo)
    }

    func moveDraftShapeForTesting(dx: CGFloat, dy: CGFloat) {
        guard var draft = draftShape else { return }
        draft.start = CGPoint(x: draft.start.x + dx, y: draft.start.y + dy)
        draft.end = CGPoint(x: draft.end.x + dx, y: draft.end.y + dy)
        draftShape = draft
        updateDraftShapeVisuals()
    }

    func resizeDraftShapeForTesting(toEnd end: CGPoint) {
        guard var draft = draftShape else { return }
        draft.end = end
        draftShape = draft
        updateDraftShapeVisuals()
    }

    @discardableResult
    func commitDraftShapeIfNeeded() -> Bool {
        guard let draft = draftShape else { return false }
        let strokes = buildDraftShapeStrokes(for: draft)
        draftShape = nil
        shapeDragMode = .none

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hideDraftShapeOverlays()
        hideAllWetInkLayers()
        CATransaction.commit()

        guard !strokes.isEmpty else {
            onUndoStateChanged?(canUndo, canRedo)
            return false
        }

        var committed: [StudyStroke] = []
        committed.reserveCapacity(strokes.count)
        var dirty: CGRect = .null
        for var stroke in strokes {
            stroke.id = UUID()
            stroke.updatedAt = nextMutationTimestamp()
            stroke.recomputeBounds()
            committed.append(stroke)
            _document.append(stroke)
            dirty = unionBounds(dirty, stroke.boundingBox)
        }

        pushUndo(.addStrokes(committed))
        let paddedDirty = dirty.isNull ? nil : dirty.insetBy(dx: -16, dy: -16)
        syncFallbackCommittedLayer(invalidateRect: paddedDirty)
        onDocumentChanged?(_document, paddedDirty)
        return true
    }

    private func cancelDraftShape() {
        draftShape = nil
        shapeDragMode = .none
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hideDraftShapeOverlays()
        hideAllWetInkLayers()
        CATransaction.commit()
    }

    private func beginShapeInteraction(
        at loc: CGPoint,
        kind: StudyVectorShapeKind,
        color: StudyColorRGBA,
        width: CGFloat
    ) {
        if let existing = draftShape {
            if let hitMode = hitTestDraftShape(existing, at: loc) {
                shapeDragMode = hitMode
                return
            }
            // User tapped/dragged outside the placed draft shape: finalize it and begin a new shape.
            commitDraftShapeIfNeeded()
        }

        draftShape = DraftShapeSession(
            kind: kind,
            start: loc,
            end: loc,
            color: color,
            width: width
        )
        shapeDragMode = .creating
        updateDraftShapeVisuals()
        onUndoStateChanged?(canUndo, canRedo)
    }

    private func moveShapeInteraction(to loc: CGPoint) {
        guard var draft = draftShape else { return }
        switch shapeDragMode {
        case .none:
            return
        case .creating:
            draft.end = loc
        case .draggingStart:
            draft.start = loc
        case .draggingEnd:
            draft.end = loc
        case let .resizingBox(anchor):
            draft.start = anchor
            draft.end = loc
        case let .moving(lastPoint):
            let dx = loc.x - lastPoint.x
            let dy = loc.y - lastPoint.y
            draft.start = CGPoint(x: draft.start.x + dx, y: draft.start.y + dy)
            draft.end = CGPoint(x: draft.end.x + dx, y: draft.end.y + dy)
            shapeDragMode = .moving(lastPoint: loc)
        }
        draftShape = draft
        updateDraftShapeVisuals()
    }

    private func endShapeInteraction() {
        defer { shapeDragMode = .none }
        guard var draft = draftShape else { return }

        if draft.kind.isEndpointDefined {
            draft.end = StudyVectorShapeBuilder.snappedEndpoint(from: draft.start, to: draft.end)
            draftShape = draft
        }

        let span = hypot(draft.end.x - draft.start.x, draft.end.y - draft.start.y)
        if case .creating = shapeDragMode, span < 8.0 {
            cancelDraftShape()
            onUndoStateChanged?(canUndo, canRedo)
            return
        }

        updateDraftShapeVisuals()
        onUndoStateChanged?(canUndo, canRedo)
    }

    private func hitTestDraftShape(_ draft: DraftShapeSession, at point: CGPoint) -> ShapeDragMode? {
        if draft.kind.isEndpointDefined {
            let snappedEnd = StudyVectorShapeBuilder.snappedEndpoint(from: draft.start, to: draft.end)
            if hypot(point.x - draft.start.x, point.y - draft.start.y) <= Self.shapeHandleHitRadius {
                return .draggingStart
            }
            if hypot(point.x - snappedEnd.x, point.y - snappedEnd.y) <= Self.shapeHandleHitRadius {
                return .draggingEnd
            }
            if Self.distanceFromPoint(point, toSegmentFrom: draft.start, to: snappedEnd) <= 18.0 {
                return .moving(lastPoint: point)
            }
            return nil
        }

        let rect = StudyVectorShapeBuilder.normalizedRect(from: draft.start, to: draft.end)
        let corners: [(point: CGPoint, opposite: CGPoint)] = [
            (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)),
            (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY)),
            (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY))
        ]
        for corner in corners {
            if hypot(point.x - corner.point.x, point.y - corner.point.y) <= Self.shapeHandleHitRadius {
                return .resizingBox(anchor: corner.opposite)
            }
        }
        if rect.insetBy(dx: -14, dy: -14).contains(point) {
            return .moving(lastPoint: point)
        }
        return nil
    }

    private func buildDraftShapeStrokes(for draft: DraftShapeSession) -> [StudyStroke] {
        StudyVectorShapeBuilder.buildStrokes(
            kind: draft.kind,
            from: draft.start,
            to: draft.end,
            color: draft.color,
            width: draft.width,
            brush: .ballpoint,
            snapAngles: true,
            timestamp: 0
        )
    }

    private func updateDraftShapeVisuals() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let draft = draftShape else {
            hideDraftShapeOverlays()
            hideAllWetInkLayers()
            return
        }

        let strokes = buildDraftShapeStrokes(for: draft)
        let scale = max(window?.screen.scale ?? 2.0, 2.0)

        wetPrimaryShapeLayer.isHidden = true
        wetPrimaryShapeLayer.path = nil
        wetCoreShapeLayer.isHidden = true
        wetCoreShapeLayer.path = nil

        while wetSnappedLayerPool.count < strokes.count {
            let shape = CAShapeLayer()
            shape.fillRule = .nonZero
            shape.strokeColor = nil
            shape.isHidden = true
            wetLayerContainer.addSublayer(shape)
            wetSnappedLayerPool.append(shape)
        }
        for (idx, stroke) in strokes.enumerated() {
            let layer = wetSnappedLayerPool[idx]
            layer.path = StudyInkRenderer.buildRibbonPath(for: stroke, scale: scale)
            layer.fillColor = wetFillCGColor(for: stroke.color, brush: stroke.brush)
            layer.isHidden = false
        }
        if wetSnappedLayerPool.count > strokes.count {
            for idx in strokes.count..<wetSnappedLayerPool.count {
                wetSnappedLayerPool[idx].isHidden = true
                wetSnappedLayerPool[idx].path = nil
            }
        }

        let handlePoints: [CGPoint]
        if draft.kind.isEndpointDefined {
            let snappedEnd = StudyVectorShapeBuilder.snappedEndpoint(from: draft.start, to: draft.end)
            handlePoints = [draft.start, snappedEnd]
            shapeGuideBoxLayer.isHidden = true
            shapeGuideBoxLayer.path = nil
        } else {
            let rect = StudyVectorShapeBuilder.normalizedRect(from: draft.start, to: draft.end)
            if rect.width >= 4 || rect.height >= 4 {
                shapeGuideBoxLayer.path = CGPath(roundedRect: rect.insetBy(dx: -4, dy: -4), cornerWidth: 4, cornerHeight: 4, transform: nil)
                shapeGuideBoxLayer.isHidden = false
            } else {
                shapeGuideBoxLayer.isHidden = true
                shapeGuideBoxLayer.path = nil
            }
            handlePoints = [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY)
            ]
        }

        let r = Self.shapeHandleVisualRadius
        for (idx, handleLayer) in shapeHandleLayers.enumerated() {
            if idx < handlePoints.count {
                let pt = handlePoints[idx]
                handleLayer.path = CGPath(
                    ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2.0, height: r * 2.0),
                    transform: nil
                )
                handleLayer.isHidden = false
            } else {
                handleLayer.isHidden = true
                handleLayer.path = nil
            }
        }
    }

    private func hideDraftShapeOverlays() {
        shapeGuideBoxLayer.isHidden = true
        shapeGuideBoxLayer.path = nil
        for handle in shapeHandleLayers {
            handle.isHidden = true
            handle.path = nil
        }
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + dx * t), p.y - (a.y + dy * t))
    }

    // MARK: - Pen Capture & Draw-and-Hold

    static func makePointFilter(for brush: StudyBrushKind, tuning: StudyFountainPenTuning) -> OneEuroFilter2D? {
        if brush == .fountain {
            return OneEuroFilter2D.forStabilization(tuning.stabilization)
        }
        return OneEuroFilter2D(minCutoff: 1.8, beta: 0.03, dCutoff: 1.0)
    }

    static func filterInputPoint(
        _ rawLocation: CGPoint,
        timestamp: TimeInterval,
        filter: inout OneEuroFilter2D?
    ) -> CGPoint {
        guard var activeFilter = filter else {
            return rawLocation
        }
        let filtered = activeFilter.filter(point: rawLocation, timestamp: timestamp)
        filter = activeFilter
        return filtered
    }

    static func computeFountainWidth(
        baseWidth: Float,
        force: Float,
        azimuth: Float,
        speed: Float,
        tuning: StudyFountainPenTuning
    ) -> Float {
        let clampedForce = max(0.08, min(1.0, force))
        let pressureWeight = Float(tuning.pressureSensitivity)
        let tipWeight = Float(tuning.tipSharpness)

        // At 50% tipSharpness, speed modulation closely matches classic fountain pen taper;
        // 0% yields minimal speed thinning, 100% yields sharper fast-stroke taper.
        let maxDrop = 0.08 + 0.56 * tipWeight
        let peakGain = 1.02 + 0.20 * tipWeight
        let velocityFactor = max(peakGain - maxDrop, min(peakGain, peakGain - (speed / 2800.0) * maxDrop))

        // At 0% pressureSensitivity width is uniform; at 50% balanced; at 100% highly expressive.
        let pressureCurve = pow(clampedForce, 0.82)
        let pressureMin: Float = 1.0 - 0.60 * pressureWeight
        let pressureSpan: Float = 1.50 * pressureWeight
        let pressureFactor = pressureMin + pressureSpan * pressureCurve

        // Subtle calligraphic width variation for slight/flat nib profiles.
        let flatnessMod = tuning.nibFlatness.aspectModulation
        let nibFactor: Float = flatnessMod > 0 ? (1.0 - flatnessMod * abs(sin(azimuth - Float.pi * 0.25))) : 1.0

        return max(0.45, baseWidth * pressureFactor * velocityFactor * nibFactor)
    }

    private func beginPenStroke(
        touch: UITouch,
        event: UIEvent,
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        width: CGFloat
    ) {
        cancelHoldTimer()
        pointFilter = Self.makePointFilter(for: brush, tuning: fountainPenTuning)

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

        activeWetBounds = computeActiveWetBounds()
        updateWetInkLayers()
    }

    private func movePenStroke(touch: UITouch, event: UIEvent) {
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

        activeWetBounds = computeActiveWetBounds()
        updateWetInkLayers()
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

        let rawPoints = activePoints
        let brush = activeBrush
        let color = activeColor
        let width = activeBaseWidth
        let preSnapped = activeSnappedStrokes

        resetActiveGestureState()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        _ = commitPenPoints(
            rawPoints,
            brush: brush,
            color: color,
            baseWidth: width,
            preSnappedStrokes: preSnapped,
            prevDirty: prevDirty
        )
        hideAllWetInkLayers()
        CATransaction.commit()
    }

    @discardableResult
    private func commitPenPoints(
        _ rawPoints: [StudyStrokePoint],
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        baseWidth: Float,
        preSnappedStrokes: [StudyStroke]?,
        prevDirty: CGRect
    ) -> Bool {
        guard !rawPoints.isEmpty || !(preSnappedStrokes?.isEmpty ?? true) else {
            return false
        }

        let rawTS = nextMutationTimestamp()
        let rawStroke = StudyStroke(
            id: UUID(),
            brush: brush,
            color: color,
            baseWidth: max(0.5, baseWidth),
            points: rawPoints,
            transform: .identity,
            updatedAt: rawTS
        )

        var resolvedSnapped: [StudyStroke]?
        if let pre = preSnappedStrokes, !pre.isEmpty {
            resolvedSnapped = pre
        } else if drawAndHoldEnabled &&
                    !rawPoints.isEmpty &&
                    StudyOSShapeRecognizer.didHoldAtEnd(of: rawPoints, minHoldDuration: 0.28, maxDrift: 10.0),
                  let recognized = StudyOSShapeRecognizer.recognize(rawStroke),
                  !recognized.strokes.isEmpty {
            resolvedSnapped = recognized.strokes
        }

        if let snappedInput = resolvedSnapped, !snappedInput.isEmpty {
            // Two-step Undo:
            // Step 1 records the original freehand stroke.
            // Step 2 tombstones the freehand stroke and replaces it with snapped geometric strokes.
            undoStack.append(.addStrokes([rawStroke]))

            let tombTS = max(nextMutationTimestamp(), rawStroke.updatedAt + 0.001, _document.deletedStrokeIDs[rawStroke.id] ?? 0)
            _document.deletedStrokeIDs[rawStroke.id] = tombTS
            lastMutationTimestamp = max(lastMutationTimestamp, tombTS)

            var dirty = unionBounds(prevDirty, rawStroke.boundingBox)
            var snappedStrokes: [StudyStroke] = []
            snappedStrokes.reserveCapacity(snappedInput.count)

            for item in snappedInput {
                var stroke = item
                stroke.id = UUID()
                let sTS = max(nextMutationTimestamp(), tombTS + 0.001)
                stroke.updatedAt = sTS
                lastMutationTimestamp = max(lastMutationTimestamp, sTS)
                stroke.recomputeBounds()
                snappedStrokes.append(stroke)
                _document.append(stroke)
                dirty = unionBounds(dirty, stroke.boundingBox)
            }

            pushUndo(.replaceStrokes(removed: [rawStroke], added: snappedStrokes))
            let paddedDirty = dirty.isNull ? nil : dirty.insetBy(dx: -16, dy: -16)
            syncFallbackCommittedLayer(invalidateRect: paddedDirty)
            onDocumentChanged?(_document, paddedDirty)
            return true
        }

        _document.append(rawStroke)
        pushUndo(.addStrokes([rawStroke]))
        let dirty = unionBounds(prevDirty, rawStroke.boundingBox)
        let paddedDirty = dirty.isNull ? nil : dirty.insetBy(dx: -16, dy: -16)
        syncFallbackCommittedLayer(invalidateRect: paddedDirty)
        onDocumentChanged?(_document, paddedDirty)
        return false
    }

    @discardableResult
    private func appendStrokePoint(from touch: UITouch) -> StudyStrokePoint? {
        let rawLoc = touch.preciseLocation(in: self)
        guard rawLoc.x.isFinite, rawLoc.y.isFinite else { return nil }

        let ts = touch.timestamp
        let filtered = Self.filterInputPoint(rawLoc, timestamp: ts, filter: &pointFilter)
        let normForce = normalizedForce(for: touch)
        let altitude = Float(touch.altitudeAngle)
        let azimuth = Float(touch.azimuthAngle(in: self))
        let prev = activePoints.last
        let dynamicWidth = computeWidth(
            brush: activeBrush,
            baseWidth: activeBaseWidth,
            force: normForce,
            altitude: altitude,
            azimuth: azimuth,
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
        azimuth: Float,
        location: CGPoint,
        timestamp: TimeInterval,
        previous: StudyStrokePoint?
    ) -> Float {
        switch brush {
        case .ballpoint:
            return max(0.5, baseWidth * (0.86 + 0.28 * force))

        case .fountain:
            var speed: Float = 0.0
            if let prev = previous {
                let dt = max(0.002, timestamp - prev.timestamp)
                speed = Float(hypot(location.x - CGFloat(prev.x), location.y - CGFloat(prev.y)) / dt)
            }
            return Self.computeFountainWidth(
                baseWidth: baseWidth,
                force: force,
                azimuth: azimuth,
                speed: speed,
                tuning: fountainPenTuning
            )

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

        // Append a synthetic trailing stationary sample on a copy so `activePoints` remains
        // strictly raw (free of synthetic tail points) for two-step Undo.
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

        didSnapCurrentStroke = true
        activeSnappedStrokes = recognized.strokes
        activePredictedPoints.removeAll(keepingCapacity: true)
        hapticGenerator.impactOccurred()

        activeWetBounds = computeActiveWetBounds()
        updateWetInkLayers()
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

    // MARK: - Direct Vector Erasing (Aggregated Incremental Undo)

    private func resetEraseAggregation() {
        eraseRemovedByID.removeAll()
        eraseAddedIDs.removeAll()
        eraseAddedByID.removeAll()
    }

    private func finalizeEraseUndo() {
        let removed = Array(eraseRemovedByID.values)
        let added = Array(eraseAddedByID.values)
        resetEraseAggregation()
        guard !removed.isEmpty || !added.isEmpty else { return }
        if added.isEmpty {
            pushUndo(.removeStrokes(removed))
        } else {
            pushUndo(.replaceStrokes(removed: removed, added: added))
        }
    }

    private func applyEraserSegment(from a: CGPoint, to b: CGPoint, mode: StudyEraserMode, radius: CGFloat) {
        let candidateIndices = _document.spatialGrid.query(from: a, to: b, radius: max(radius, 0.5))
        guard !candidateIndices.isEmpty else { return }

        var beforeCandidateMap: [UUID: StudyStroke] = [:]
        beforeCandidateMap.reserveCapacity(candidateIndices.count)
        for idx in candidateIndices where idx >= 0 && idx < _document.strokes.count {
            let s = _document.strokes[idx]
            beforeCandidateMap[s.id] = s
        }
        let beforeIDs = Set(_document.strokes.map(\.id))

        let dirty: CGRect?
        switch mode {
        case .stroke:
            dirty = _document.eraseWholeStrokes(from: a, to: b, radius: radius)
        case .partial:
            dirty = _document.erasePartial(from: a, to: b, radius: radius)
        }
        guard let dirty else { return }

        let afterIDs = Set(_document.strokes.map(\.id))
        let eraseTS = nextMutationTimestamp()
        var maxRemovedTS = eraseTS
        for (id, oldStroke) in beforeCandidateMap where !afterIDs.contains(id) {
            let existingTomb = _document.deletedStrokeIDs[id] ?? 0
            let tombTS = max(eraseTS, oldStroke.updatedAt + 0.001, existingTomb)
            _document.deletedStrokeIDs[id] = tombTS
            lastMutationTimestamp = max(lastMutationTimestamp, tombTS)
            maxRemovedTS = max(maxRemovedTS, tombTS)
            if eraseAddedIDs.remove(id) != nil {
                eraseAddedByID.removeValue(forKey: id)
            } else if eraseRemovedByID[id] == nil {
                eraseRemovedByID[id] = oldStroke
            }
        }
        let maxOldCandidateTS = beforeCandidateMap.values.map(\.updatedAt).max() ?? 0
        let fragBaseTS = max(nextMutationTimestamp(), maxRemovedTS + 0.001, maxOldCandidateTS + 0.001)
        for idx in _document.strokes.indices where !beforeIDs.contains(_document.strokes[idx].id) {
            let id = _document.strokes[idx].id
            let tombTS = _document.deletedStrokeIDs[id] ?? 0
            let prevTS = _document.strokes[idx].updatedAt
            let freshTS = max(fragBaseTS, prevTS + 0.001, tombTS + 0.001)
            _document.strokes[idx].updatedAt = freshTS
            lastMutationTimestamp = max(lastMutationTimestamp, freshTS)
            eraseAddedIDs.insert(id)
            eraseAddedByID[id] = _document.strokes[idx]
        }

        let padded = dirty.insetBy(dx: -12, dy: -12)
        syncFallbackCommittedLayer(invalidateRect: padded)
        onDocumentChanged?(_document, padded)
    }

    // MARK: - Lasso Selection, Scale & Floating Pill Actions

    private func refreshSelectedIndices(for ids: Set<UUID>) {
        var rebuilt: Set<Int> = []
        for (idx, stroke) in _document.strokes.enumerated() where ids.contains(stroke.id) {
            rebuilt.insert(idx)
        }
        selectedIndices = rebuilt
    }

    private func finalizeDragUndo() {
        guard selectionDragDidMutate, !dragInitialStrokesByID.isEmpty else { return }
        var before: [StudyStroke] = []
        var after: [StudyStroke] = []
        for stroke in _document.strokes {
            guard let initial = dragInitialStrokesByID[stroke.id] else { continue }
            if initial.transform != stroke.transform {
                before.append(initial)
                after.append(stroke)
            }
        }
        if !before.isEmpty {
            pushUndo(.transformStrokes(before: before, after: after))
        }
    }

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
        let safeBounds = bounds.insetBy(dx: 8, dy: 8)
        let menuWidth = min(max(256, menuSize.width), max(140, safeBounds.width))
        let menuHeight = Self.lassoMenuHeight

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
            scaleInitialStrokesByID.removeAll()
            scaleTargetOrder.removeAll()
            for idx in Array(selectedIndices).sorted() where idx >= 0 && idx < _document.strokes.count {
                let s = _document.strokes[idx]
                scaleInitialStrokesByID[s.id] = s
                scaleTargetOrder.append(s.id)
            }

        case .changed:
            guard isScalingSelection, !scaleInitialStrokesByID.isEmpty else { return }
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

            // Mutate only the targeted UUIDs on top of the live `_document`, preserving any
            // concurrent remote strokes merged during the drag.
            let ts = nextMutationTimestamp()
            var dirty: CGRect = .null
            var updatedIndices: Set<Int> = []
            for idx in _document.strokes.indices {
                let id = _document.strokes[idx].id
                guard let initial = scaleInitialStrokesByID[id] else { continue }
                dirty = unionBounds(dirty, _document.strokes[idx].boundingBox)
                var scaled = initial
                scaled.transform = initial.transform.concatenating(transform)
                let tombTS = _document.deletedStrokeIDs[id] ?? 0
                scaled.updatedAt = max(ts, _document.strokes[idx].updatedAt + 0.001, tombTS + 0.001)
                lastMutationTimestamp = max(lastMutationTimestamp, scaled.updatedAt)
                scaled.recomputeBounds()
                _document.strokes[idx] = scaled
                dirty = unionBounds(dirty, scaled.boundingBox)
                updatedIndices.insert(idx)
            }
            _document.rebuildIndex()
            selectedIndices = updatedIndices
            recomputeSelectionBounds()
            updateSelectionOverlayGeometry()

            let paddedDirty = dirty.isNull ? nil : dirty.insetBy(dx: -16, dy: -16)
            syncFallbackCommittedLayer(invalidateRect: paddedDirty)
            onDocumentChanged?(_document, paddedDirty)

        case .ended, .cancelled:
            if isScalingSelection && !scaleInitialStrokesByID.isEmpty {
                var before: [StudyStroke] = []
                var after: [StudyStroke] = []
                for id in scaleTargetOrder {
                    guard let initial = scaleInitialStrokesByID[id],
                          let current = _document.strokes.first(where: { $0.id == id }) else {
                        continue
                    }
                    if initial.transform != current.transform {
                        before.append(initial)
                        after.append(current)
                    }
                }
                if !before.isEmpty {
                    pushUndo(.transformStrokes(before: before, after: after))
                }
            }
            isScalingSelection = false
            scaleInitialStrokesByID.removeAll()
            scaleTargetOrder.removeAll()

        default:
            break
        }
    }

    @objc private func didTapRecolorSwatch(_ sender: UIButton) {
        guard !selectedIndices.isEmpty,
              sender.tag >= 0,
              sender.tag < Self.quickRecolorPalette.count else { return }
        let newColor = Self.quickRecolorPalette[sender.tag]
        let indices = Array(selectedIndices).sorted().filter { $0 >= 0 && $0 < _document.strokes.count }
        guard !indices.isEmpty else { return }
        let before = indices.map { _document.strokes[$0] }
        if let dirty = _document.recolorStrokes(at: indices, color: newColor) {
            let baseTS = nextMutationTimestamp()
            for (offset, idx) in indices.enumerated() {
                let id = _document.strokes[idx].id
                let prevTS = before[offset].updatedAt
                let tombTS = _document.deletedStrokeIDs[id] ?? 0
                let freshTS = max(baseTS, prevTS + 0.001, tombTS + 0.001)
                if _document.strokes[idx].updatedAt < freshTS {
                    _document.strokes[idx].updatedAt = freshTS
                }
                lastMutationTimestamp = max(lastMutationTimestamp, _document.strokes[idx].updatedAt)
            }
            let after = indices.map { _document.strokes[$0] }
            pushUndo(.recolorStrokes(before: before, after: after))
            let padded = dirty.insetBy(dx: -12, dy: -12)
            syncFallbackCommittedLayer(invalidateRect: padded)
            onDocumentChanged?(_document, padded)
        }
    }

    @objc private func didTapDuplicateSelection() {
        guard !selectedIndices.isEmpty else { return }
        let indices = Array(selectedIndices).sorted()
        let offset = CGAffineTransform(translationX: 18, y: 18)

        var newIndices: Set<Int> = []
        var clones: [StudyStroke] = []
        var dirty: CGRect = .null

        for idx in indices where idx >= 0 && idx < _document.strokes.count {
            let src = _document.strokes[idx]
            let cloneID = UUID()
            let tombTS = _document.deletedStrokeIDs[cloneID] ?? 0
            let cloneTS = max(nextMutationTimestamp(), src.updatedAt + 0.001, tombTS + 0.001)
            lastMutationTimestamp = max(lastMutationTimestamp, cloneTS)
            let clone = StudyStroke(
                id: cloneID,
                brush: src.brush,
                color: src.color,
                baseWidth: src.baseWidth,
                points: src.points,
                transform: src.transform.concatenating(offset),
                updatedAt: cloneTS
            )
            let newIdx = _document.strokes.count
            _document.append(clone)
            clones.append(clone)
            newIndices.insert(newIdx)
            dirty = unionBounds(dirty, clone.boundingBox)
        }

        guard !clones.isEmpty else { return }
        pushUndo(.addStrokes(clones))
        selectedIndices = newIndices
        recomputeSelectionBounds()
        updateSelectionOverlayGeometry()
        let padded = dirty.isNull ? nil : dirty.insetBy(dx: -12, dy: -12)
        syncFallbackCommittedLayer(invalidateRect: padded)
        onDocumentChanged?(_document, padded)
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

    @objc private func didTapAskSelection() {
        guard !selectedIndices.isEmpty, !selectionBounds.isNull else { return }
        if let result = SelectionCropGeometry.renderCroppedInkSelection(
            inkDocument: _document,
            canvasSize: bounds.size,
            selectionRect: selectionBounds,
            padding: 18.0,
            scale: 2.0
        ) {
            onAskSelectionSnapshot?(result.image, result.normalizedRect)
        }
    }

    @objc private func didTapDeleteSelection() {
        guard !selectedIndices.isEmpty else { return }
        let indices = selectedIndices
        let removed = Array(indices).sorted().compactMap { idx -> StudyStroke? in
            guard idx >= 0 && idx < _document.strokes.count else { return nil }
            return _document.strokes[idx]
        }
        clearSelection()
        if let dirty = _document.removeStrokes(at: indices) {
            let baseTS = nextMutationTimestamp()
            for stroke in removed {
                let existingTomb = _document.deletedStrokeIDs[stroke.id] ?? 0
                let tombTS = max(baseTS, stroke.updatedAt + 0.001, existingTomb)
                _document.deletedStrokeIDs[stroke.id] = tombTS
                lastMutationTimestamp = max(lastMutationTimestamp, tombTS)
            }
            if !removed.isEmpty {
                pushUndo(.removeStrokes(removed))
            }
            let padded = dirty.insetBy(dx: -12, dy: -12)
            syncFallbackCommittedLayer(invalidateRect: padded)
            onDocumentChanged?(_document, padded)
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

    private func pushUndo(_ command: InkUndoCommand) {
        undoStack.append(command)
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

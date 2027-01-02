import Combine
import PDFKit
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

@MainActor
final class PDFReaderController: ObservableObject {
    @Published var isContinuousScroll: Bool = true
    @Published var currentPageIndex: Int = 0
    @Published var totalPages: Int = 0
    @Published var isScratchpadOpen: Bool = false
    @Published var scratchPageIndex: Int = 0
    @Published var scratchPageTotal: Int = 1
    @Published var outlineNodes: [PDFOutlineNode] = []
    @Published var documentToken: UUID = UUID()
    @Published var selectedWidthTier: Int = UserDefaults.standard.integer(forKey: "studyos.inkWidthTier")
    @Published var isEraserActive: Bool = false
    @Published var isLassoActive: Bool = false
    @Published var eraserMode: StudyEraserMode = .partial
    @Published var isZoomLocked: Bool = false {
        didSet {
            guard oldValue != isZoomLocked else { return }
            onZoomLockChanged?(isZoomLocked)
        }
    }
    @Published var activeSearchHighlight: (pageIndex: Int, wordBox: StudyOCRWordBox?)? = nil

    let toolStore: StudyInkToolStore
    private var toolCancellables: Set<AnyCancellable> = []

    weak var pdfView: PDFView?
    weak var activeCanvasView: StudyInkCanvasView?
    weak var scratchCanvasView: StudyInkCanvasView?

    var currentDocument: PDFDocument? {
        pdfView?.document
    }

    var onClearPage: (() -> Void)?
    var onGoToPage: ((Int) -> Void)?
    var onGoToDestination: ((PDFDestination) -> Void)?
    var onGoToPreviousPage: (() -> Void)?
    var onGoToNextPage: (() -> Void)?
    var onZoomToFit: (() -> Void)?
    var onRenderSnapshot: (() -> UIImage?)?
    var onReloadDocument: (() -> Void)?
    var onFlushPendingSaves: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onInkDirtyForSync: ((Set<Int>) -> Void)?
    var onOpenScratchPage: (() -> Void)?
    var onZoomLockChanged: ((Bool) -> Void)?
    var onHighlightSearchHit: ((Int, StudyOCRWordBox?) -> Void)?

    func highlightSearchHit(pageIndex: Int, wordBox: StudyOCRWordBox?) {
        activeSearchHighlight = (pageIndex, wordBox)
        onHighlightSearchHit?(pageIndex, wordBox)
    }

    init(toolStore: StudyInkToolStore = .shared) {
        self.toolStore = toolStore
        syncFlags(from: toolStore.activeTool, eraserMode: toolStore.eraserMode)

        toolStore.$activeTool
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tool in
                guard let self else { return }
                self.syncFlags(from: tool, eraserMode: self.toolStore.eraserMode)
            }
            .store(in: &toolCancellables)

        toolStore.$eraserMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                guard let self else { return }
                self.eraserMode = mode
            }
            .store(in: &toolCancellables)
    }

    private func syncFlags(from tool: StudyActiveTool, eraserMode: StudyEraserMode) {
        self.eraserMode = eraserMode
        switch tool {
        case .eraser(let mode, _):
            self.eraserMode = mode
            self.isEraserActive = true
            self.isLassoActive = false
        case .lasso:
            self.isEraserActive = false
            self.isLassoActive = true
        case .pen, .shape:
            self.isEraserActive = false
            self.isLassoActive = false
        }
    }

    func undo() {
        if let onUndo {
            onUndo()
        } else {
            activeCanvasView?.performUndo()
        }
    }

    func redo() {
        if let onRedo {
            onRedo()
        } else {
            activeCanvasView?.performRedo()
        }
    }

    func clearPage() {
        onClearPage?()
    }

    func goToPage(_ index: Int) {
        onGoToPage?(index)
    }

    func goToDestination(_ destination: PDFDestination) {
        onGoToDestination?(destination)
    }

    func goToPreviousPage() {
        onGoToPreviousPage?()
    }

    func goToNextPage() {
        onGoToNextPage?()
    }

    func zoomToFit() {
        onZoomToFit?()
    }

    func toggleScrollMode() {
        isContinuousScroll.toggle()
    }

    func renderCurrentPageSnapshot() -> UIImage? {
        onRenderSnapshot?()
    }

    func reloadDocument() {
        onReloadDocument?()
    }

    func flushPendingSaves() {
        onFlushPendingSaves?()
    }

    func openOrCreateScratchPage() {
        onOpenScratchPage?()
    }

    private func penWidth(for tier: Int) -> CGFloat {
        tier == 1 ? 3.2 : 1.8
    }

    func setPenWidthTier(_ tier: Int) {
        let clamped = (tier == 1) ? 1 : 0
        selectedWidthTier = clamped
        UserDefaults.standard.set(clamped, forKey: "studyos.inkWidthTier")
        let width = penWidth(for: clamped)
        let targetSlot: Int
        if let currentSlot = toolStore.activeSlotIndex, (0..<3).contains(currentSlot) {
            targetSlot = currentSlot
        } else {
            targetSlot = 0
        }
        toolStore.updatePenSlot(targetSlot, width: width)
        toolStore.selectPenSlot(targetSlot)
    }

    func toggleEraser() {
        toolStore.toggleEraser()
    }

    func setEraserMode(_ mode: StudyEraserMode) {
        eraserMode = mode
        toolStore.setEraserMode(mode)
    }

    func toggleLasso() {
        toolStore.toggleLasso()
    }

    func selectPresetTool(color: UIColor, isHighlighter: Bool = false) {
        let rgba = StudyColorRGBA(uiColor: color)
        if isHighlighter {
            toolStore.selectMarker(color: rgba, width: max(14.0, toolStore.markerWidth))
            return
        }
        let slotIndex: Int
        if let currentSlot = toolStore.activeSlotIndex, (0..<3).contains(currentSlot) {
            slotIndex = currentSlot
        } else {
            slotIndex = 0
        }
        toolStore.updatePenSlot(slotIndex, color: rgba, width: penWidth(for: selectedWidthTier))
        toolStore.selectPenSlot(slotIndex)
    }
}

/// Non-interfering touch observer that notifies multi-pane workbench focus immediately
/// on finger or Apple Pencil touch-down without delaying or cancelling 240Hz ink or scroll gestures.
private final class StudyOSFocusPassthroughRecognizer: UIGestureRecognizer {
    var onTouchBegan: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouchBegan?()
        state = .failed
    }
}

struct PDFAnnotatorView: View {
    let documentNode: DocumentNode
    @ObservedObject var controller: PDFReaderController
    @Binding var pencilOnly: Bool
    @Binding var twoColumnDraft: Bool
    @Binding var showToolPicker: Bool
    let onPDFUpdated: (Int) -> Void
    var toolStore: StudyInkToolStore = .shared
    var onExtractSelectionToScratchpad: ((UIImage) -> Void)? = nil
    var onAskSelectionSnapshot: ((UIImage, CGRect, Int) -> Void)? = nil
    var requestedPageIndex: Int? = nil
    var isFocusedPane: Bool = true
    var onPageLocationChanged: ((Int, Int, String) -> Void)? = nil
    var onSelectionTextChanged: ((String) -> Void)? = nil
    var onUserInteraction: (() -> Void)? = nil

    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @State private var currentPageIndex: Int = 0
    @State private var totalPages: Int = 0
    @State private var activeScratchPage: ScratchPageMeta?

    var body: some View {
        PDFInkRepresentable(
            documentNode: documentNode,
            pencilOnly: pencilOnly,
            showToolPicker: showToolPicker,
            requestedPageIndex: requestedPageIndex ?? workspaceStore.activeContext.pageIndex,
            isFocusedPane: isFocusedPane,
            controller: controller,
            toolStore: toolStore,
            onPageChanged: { index, total, pageText in
                currentPageIndex = index
                totalPages = total
                onPageLocationChanged?(index, total, pageText)
                if isFocusedPane {
                    workspaceStore.updateContext(
                        pageIndex: index,
                        totalPages: total,
                        pageTextSnippet: pageText
                    )
                }
            },
            onSelectionChanged: { selectedText in
                onSelectionTextChanged?(selectedText)
                if isFocusedPane {
                    workspaceStore.updateContext(
                        pageIndex: currentPageIndex,
                        totalPages: totalPages,
                        selectedText: selectedText
                    )
                }
            },
            onPDFUpdated: { realignedCount in
                onPDFUpdated(realignedCount)
            },
            onExtractSelectionToScratchpad: onExtractSelectionToScratchpad,
            onAskSelectionSnapshot: onAskSelectionSnapshot,
            onUserInteraction: onUserInteraction
        )
        .ignoresSafeArea(edges: [.bottom])
        .onAppear {
            controller.onOpenScratchPage = {
                let existing = DrawingStore.shared.scratchPages(
                    for: documentNode.logicalKey,
                    anchorPageIndex: currentPageIndex
                )
                if let first = existing.first {
                    activeScratchPage = first
                } else {
                    activeScratchPage = DrawingStore.shared.addScratchPage(
                        documentKey: documentNode.logicalKey,
                        anchorPageIndex: currentPageIndex
                    )
                }
            }
        }
        .sheet(item: $activeScratchPage) { meta in
            ScratchPageSheetView(
                scratchMeta: meta,
                pencilOnly: pencilOnly,
                toolStore: toolStore,
                onClose: { activeScratchPage = nil },
                onDelete: {
                    DrawingStore.shared.deleteScratchPage(id: meta.id, documentKey: documentNode.logicalKey)
                    activeScratchPage = nil
                }
            )
        }
    }
}

private final class StudyOSFitAwarePDFView: PDFView {
    var onBoundsSizeChanged: ((CGSize) -> Void)?
    private var lastReportedBoundsSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 10, size.height > 10 else { return }
        if abs(size.width - lastReportedBoundsSize.width) > 1.0
            || abs(size.height - lastReportedBoundsSize.height) > 1.0 {
            lastReportedBoundsSize = size
            onBoundsSizeChanged?(size)
        }
    }
}

private struct PDFInkRepresentable: UIViewRepresentable {
    let documentNode: DocumentNode
    let pencilOnly: Bool
    let showToolPicker: Bool
    let requestedPageIndex: Int
    let isFocusedPane: Bool
    let controller: PDFReaderController
    let toolStore: StudyInkToolStore
    let onPageChanged: (Int, Int, String) -> Void
    let onSelectionChanged: (String) -> Void
    let onPDFUpdated: (Int) -> Void
    let onExtractSelectionToScratchpad: ((UIImage) -> Void)?
    var onAskSelectionSnapshot: ((UIImage, CGRect, Int) -> Void)? = nil
    let onUserInteraction: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = StudyOSFitAwarePDFView()
        pdfView.onBoundsSizeChanged = { [weak coordinator = context.coordinator, weak pdfView] _ in
            guard let coordinator, let pdfView else { return }
            DispatchQueue.main.async {
                coordinator.handleBoundsSizeChanged(for: pdfView)
            }
        }
        let isContinuous = controller.isContinuousScroll
        pdfView.displayMode = isContinuous ? .singlePageContinuous : .singlePage
        pdfView.displayDirection = isContinuous ? .vertical : .horizontal
        pdfView.displaysAsBook = false
        pdfView.displayBox = .cropBox
        pdfView.usePageViewController(false)
        pdfView.autoScales = true
        pdfView.backgroundColor = UIColor.secondarySystemBackground
        pdfView.isInMarkupMode = false

        // Attach overlay provider BEFORE assigning pdfView.document
        pdfView.pageOverlayViewProvider = context.coordinator

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        doubleTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        doubleTap.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(doubleTap)

        let twoFingerUndo = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTwoFingerUndo(_:))
        )
        twoFingerUndo.numberOfTouchesRequired = 2
        twoFingerUndo.numberOfTapsRequired = 1
        twoFingerUndo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerUndo.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(twoFingerUndo)

        let threeFingerRedo = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleThreeFingerRedo(_:))
        )
        threeFingerRedo.numberOfTouchesRequired = 3
        threeFingerRedo.numberOfTapsRequired = 1
        threeFingerRedo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        threeFingerRedo.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(threeFingerRedo)

        let focusObserver = StudyOSFocusPassthroughRecognizer(target: nil, action: nil)
        focusObserver.onTouchBegan = { [weak coordinator = context.coordinator] in
            coordinator?.notifyUserInteraction()
        }
        pdfView.addGestureRecognizer(focusObserver)

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = context.coordinator
        pdfView.addInteraction(pencilInteraction)

        if let scrollView = Self.findPDFScrollView(in: pdfView) {
            Self.configureScrollView(scrollView, pencilOnly: pencilOnly)
            if let pinch = scrollView.pinchGestureRecognizer {
                twoFingerUndo.require(toFail: pinch)
                threeFingerRedo.require(toFail: pinch)
            }
        }

        context.coordinator.pdfView = pdfView
        context.coordinator.lastIsContinuousScroll = isContinuous
        context.coordinator.lastPencilOnly = pencilOnly
        controller.pdfView = pdfView

        controller.onClearPage = { [weak coordinator = context.coordinator] in
            coordinator?.clearCurrentPageDrawing()
        }
        controller.onGoToPage = { [weak coordinator = context.coordinator] index in
            coordinator?.goToPage(index)
        }
        controller.onGoToDestination = { [weak coordinator = context.coordinator] destination in
            coordinator?.goToDestination(destination)
        }
        controller.onGoToPreviousPage = { [weak coordinator = context.coordinator] in
            coordinator?.goToPreviousPage()
        }
        controller.onGoToNextPage = { [weak coordinator = context.coordinator] in
            coordinator?.goToNextPage()
        }
        controller.onZoomToFit = { [weak coordinator = context.coordinator] in
            coordinator?.zoomToFit()
        }
        controller.onRenderSnapshot = { [weak coordinator = context.coordinator] in
            coordinator?.renderCurrentAnnotatedPage()
        }
        controller.onFlushPendingSaves = { [weak coordinator = context.coordinator] in
            coordinator?.flushAllPendingSaves()
        }
        controller.onReloadDocument = { [weak coordinator = context.coordinator] in
            coordinator?.reloadCurrentDocumentFromDisk()
        }
        controller.onUndo = { [weak coordinator = context.coordinator] in
            coordinator?.performUndoOnCurrentPage()
        }
        controller.onRedo = { [weak coordinator = context.coordinator] in
            coordinator?.performRedoOnCurrentPage()
        }
        controller.onZoomLockChanged = { [weak coordinator = context.coordinator] locked in
            coordinator?.applyZoomLock(locked)
        }
        controller.onHighlightSearchHit = { [weak coordinator = context.coordinator] pageIndex, wordBox in
            coordinator?.highlightSearchHit(pageIndex: pageIndex, wordBox: wordBox)
        }

        context.coordinator.setupObservers(pdfView: pdfView)
        context.coordinator.bindToolStore(toolStore)
        context.coordinator.loadDocument(node: documentNode, initialPage: requestedPageIndex)

        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        let coordinator = context.coordinator
        let wasFocused = coordinator.lastIsFocusedPane
        coordinator.parent = self
        coordinator.lastIsFocusedPane = isFocusedPane
        coordinator.bindToolStore(toolStore)
        if isFocusedPane && !wasFocused {
            coordinator.syncUndoStateForCurrentPage()
        }

        let desiredContinuous = controller.isContinuousScroll
        if coordinator.lastIsContinuousScroll != desiredContinuous {
            let preservePage = coordinator.currentPageIndex
            coordinator.flushAllPendingSaves()
            coordinator.lastIsContinuousScroll = desiredContinuous
            pdfView.displayMode = desiredContinuous ? .singlePageContinuous : .singlePage
            pdfView.displayDirection = desiredContinuous ? .vertical : .horizontal
            pdfView.autoScales = !controller.isZoomLocked
            if coordinator.needsScaleLimitsUpdate(for: pdfView) {
                coordinator.updateScaleLimits(for: pdfView)
            }
            if let page = pdfView.document?.page(at: preservePage) {
                pdfView.go(to: page)
            }
        }

        if coordinator.lastPencilOnly != pencilOnly {
            coordinator.lastPencilOnly = pencilOnly
            coordinator.applyDrawingPolicy(pencilOnly: pencilOnly)
            if let scrollView = Self.findPDFScrollView(in: pdfView) {
                Self.configureScrollView(scrollView, pencilOnly: pencilOnly)
            }
        }

        let fingerprintChanged = coordinator.currentFingerprint != documentNode.contentFingerprint
        let keyChanged = coordinator.currentDocumentKey != documentNode.logicalKey
        if keyChanged || fingerprintChanged {
            coordinator.loadDocument(node: documentNode, initialPage: requestedPageIndex)
        } else if requestedPageIndex != coordinator.lastRequestedPageIndex
                    && requestedPageIndex != coordinator.currentPageIndex {
            coordinator.goToPage(requestedPageIndex)
        }
        coordinator.lastRequestedPageIndex = requestedPageIndex

        if coordinator.needsScaleLimitsUpdate(for: pdfView) {
            coordinator.updateScaleLimits(for: pdfView, preserveManualZoom: true)
        }
        coordinator.applyZoomLock(controller.isZoomLocked)
    }

    static func configureScrollView(_ scrollView: UIScrollView, pencilOnly: Bool) {
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.panGestureRecognizer.minimumNumberOfTouches = pencilOnly ? 1 : 2
        scrollView.panGestureRecognizer.allowedTouchTypes = pencilOnly
            ? [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            : [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
    }

    static func findPDFScrollView(in pdfView: PDFView) -> UIScrollView? {
        func search(_ view: UIView) -> UIScrollView? {
            if let scrollView = view as? UIScrollView {
                return scrollView
            }
            for subview in view.subviews {
                if let found = search(subview) {
                    return found
                }
            }
            return nil
        }
        return search(pdfView)
    }

    static func dismantleUIView(_ pdfView: PDFView, coordinator: Coordinator) {
        coordinator.cancelPencilScrollLock()
        coordinator.flushAllPendingSaves()
        coordinator.teardownObservers()
        pdfView.pageOverlayViewProvider = nil
    }

    final class Coordinator: NSObject, PDFPageOverlayViewProvider, UIPencilInteractionDelegate {
        let editorID = UUID()
        var parent: PDFInkRepresentable
        weak var pdfView: PDFView?

        private(set) var currentDocumentKey: String = ""
        private(set) var currentFingerprint: String = ""
        private(set) var currentPageIndex: Int = 0
        var lastRequestedPageIndex: Int = 0
        var lastIsContinuousScroll: Bool = true
        var lastIsFocusedPane: Bool = true
        var lastPencilOnly: Bool?
        private var lastScaleBoundsSize: CGSize = .zero
        private var lastScaleDisplayMode: PDFDisplayMode?
        private var autoFitScale: CGFloat = 0
        private var lockedScaleFactor: CGFloat? = nil
        private var wasZoomLocked: Bool = false
        private var loadGeneration: Int = 0
        private var loadTask: Task<Void, Never>?
        private var ocrIndexTask: Task<Void, Never>?
        private var scrollReEnableWorkItem: DispatchWorkItem?
        private var isPencilScrollLocked: Bool = false
        private var searchHighlightLayer: CALayer?
        private var searchHighlightDismissWorkItem: DispatchWorkItem?

        private var currentURL: URL?
        private var observers: [NSObjectProtocol] = []
        private var toolStoreCancellable: AnyCancellable?
        private var eInkCancellable: AnyCancellable?
        private weak var boundToolStore: StudyInkToolStore?
        private let eInkDocumentDelegate = StudyEInkPDFDocumentDelegate()

        private var overlayByPageIndex: [Int: StudyOSPageOverlayView] = [:]
        private var cachedPageTextByIndex: [Int: String] = [:]
        private var pendingPageTextWorkItem: DispatchWorkItem?
        private var loadingPages: Set<Int> = []
        private var dirtyPages: Set<Int> = []
        private var pendingSaveWorkItems: [Int: DispatchWorkItem] = [:]
        private var pendingSyncPages: Set<Int> = []
        private var pendingSyncWorkItem: DispatchWorkItem?
        private var pendingScaleUpdateWorkItem: DispatchWorkItem?
        private var lastAppliedBackingScale: CGFloat = 0
        private var lastSelectionText: String = ""
        private var lastImmediateSaveAt: TimeInterval = 0

        init(parent: PDFInkRepresentable) {
            self.parent = parent
            self.lastIsFocusedPane = parent.isFocusedPane
        }

        func notifyUserInteraction() {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self.parent.onUserInteraction?()
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onUserInteraction?()
                }
            }
        }

        deinit {
            teardownObservers()
        }

        // MARK: - Observers & Tool Store

        func bindToolStore(_ store: StudyInkToolStore) {
            guard boundToolStore !== store else { return }
            toolStoreCancellable?.cancel()
            eInkCancellable?.cancel()
            boundToolStore = store
            MainActor.assumeIsolated {
                self.applyToolState(store.activeTool, tuning: store.fountainPenTuning)
                self.toolStoreCancellable = Publishers.CombineLatest(store.$activeTool, store.$fountainPenTuning)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] tool, tuning in
                        MainActor.assumeIsolated {
                            self?.applyToolState(tool, tuning: tuning)
                        }
                    }

                self.eInkCancellable = StudyEInkReadingStore.shared.$config
                    .dropFirst()
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.refreshEInkPDFDisplay()
                        }
                    }
            }
        }

        private func applyToolState(_ tool: StudyActiveTool, tuning: StudyFountainPenTuning) {
            for overlay in overlayByPageIndex.values {
                overlay.activeTool = tool
                overlay.fountainPenTuning = tuning
            }
        }

        private func refreshEInkPDFDisplay() {
            guard let pdfView else { return }
            Self.invalidatePDFContentLayers(in: pdfView)
            // Public PDFKit re-layout nudge ensures cached page tiles repaint with updated e-ink state
            // while preserving current page and zoom factor.
            let savedPage = pdfView.currentPage
            let savedScale = pdfView.scaleFactor
            let savedAutoScales = pdfView.autoScales
            pdfView.displayBox = .cropBox
            if !savedAutoScales && savedScale > 0 {
                pdfView.scaleFactor = savedScale
            }
            if let savedPage {
                pdfView.go(to: savedPage)
            }
            Self.invalidatePDFContentLayers(in: pdfView)
        }

        private static func invalidatePDFContentLayers(in view: UIView) {
            // Skip ink overlays so handwriting strokes stay completely untouched and zero-flicker.
            if view is StudyOSPageOverlayView || view is StudyOSInkTiledView || view is StudyInkCanvasView {
                return
            }
            view.setNeedsDisplay()
            invalidateSublayers(view.layer)
            for subview in view.subviews {
                invalidatePDFContentLayers(in: subview)
            }
        }

        private static func invalidateSublayers(_ layer: CALayer) {
            if layer is StudyOSZeroFadeTiledLayer { return }
            layer.setNeedsDisplay()
            if let sublayers = layer.sublayers {
                for child in sublayers {
                    invalidateSublayers(child)
                }
            }
        }

        func setupObservers(pdfView: PDFView) {
            let center = NotificationCenter.default
            observers.append(
                center.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handlePageChanged()
                    }
                }
            )
            observers.append(
                center.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                    guard let self else { return }
                    let selected = pdfView?.currentSelection?.string ?? ""
                    guard selected != self.lastSelectionText else { return }
                    self.lastSelectionText = selected
                    self.parent.onSelectionChanged(selected)
                }
            )
            observers.append(
                center.addObserver(forName: .PDFViewVisiblePagesChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                    guard let self, let pdfView else { return }
                    if self.needsScaleLimitsUpdate(for: pdfView) {
                        self.updateScaleLimits(for: pdfView, preserveManualZoom: true)
                    }
                    self.scheduleBackingScaleUpdate(for: pdfView)
                }
            )
            observers.append(
                center.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                    guard let self, let pdfView else { return }
                    self.scheduleBackingScaleUpdate(for: pdfView)
                }
            )
            observers.append(
                center.addObserver(forName: .studyOSPageInkDidChange, object: nil, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        self?.handleRemotePageInkDidChange(note)
                    }
                }
            )
            observers.append(
                center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleMemoryWarning()
                    }
                }
            )
        }

        private func handleMemoryWarning() {
            let keysToEvict = overlayByPageIndex.keys.filter { idx in
                idx != currentPageIndex && !dirtyPages.contains(idx)
            }
            for idx in keysToEvict {
                if let overlay = overlayByPageIndex.removeValue(forKey: idx) {
                    let canvas = overlay.liveCanvas
                    MainActor.assumeIsolated {
                        if self.parent.controller.activeCanvasView === canvas {
                            self.parent.controller.activeCanvasView = nil
                        }
                    }
                }
            }
        }

        private func handleRemotePageInkDidChange(_ note: Notification) {
            guard !currentDocumentKey.isEmpty,
                  let info = note.userInfo,
                  let changedKey = info[StudyOSPageInkNotificationKey.documentKey] as? String,
                  changedKey == currentDocumentKey,
                  let pageIndex = info[StudyOSPageInkNotificationKey.pageIndex] as? Int else {
                return
            }
            if let senderID = info[StudyOSPageInkNotificationKey.editorID] as? UUID,
               senderID == editorID {
                return
            }

            let isExplicitClear = (info[StudyOSPageInkNotificationKey.isExplicitClear] as? Bool) ?? false
            if isExplicitClear {
                pendingSaveWorkItems[pageIndex]?.cancel()
                pendingSaveWorkItems.removeValue(forKey: pageIndex)
                dirtyPages.remove(pageIndex)
                if let overlay = overlayByPageIndex[pageIndex] {
                    loadingPages.insert(pageIndex)
                    overlay.applyRemoteClear()
                    loadingPages.remove(pageIndex)
                    if pageIndex == currentPageIndex {
                        syncUndoState(from: overlay)
                    }
                }
                return
            }

            guard let mergedDoc = info[StudyOSPageInkNotificationKey.mergedDocument] as? StudyInkDocument,
                  let overlay = overlayByPageIndex[pageIndex] else {
                return
            }

            loadingPages.insert(pageIndex)
            _ = overlay.applyRemoteMergedDocument(mergedDoc)
            loadingPages.remove(pageIndex)
        }

        func teardownObservers() {
            cancelPencilScrollLock()
            loadTask?.cancel()
            loadTask = nil
            ocrIndexTask?.cancel()
            ocrIndexTask = nil
            searchHighlightDismissWorkItem?.cancel()
            searchHighlightDismissWorkItem = nil
            searchHighlightLayer?.removeFromSuperlayer()
            searchHighlightLayer = nil
            toolStoreCancellable?.cancel()
            toolStoreCancellable = nil
            eInkCancellable?.cancel()
            eInkCancellable = nil
            boundToolStore = nil
            pendingScaleUpdateWorkItem?.cancel()
            pendingScaleUpdateWorkItem = nil
            pendingPageTextWorkItem?.cancel()
            pendingPageTextWorkItem = nil
            pendingSyncWorkItem?.cancel()
            pendingSyncWorkItem = nil
            pendingSyncPages.removeAll()
            pendingSaveWorkItems.values.forEach { $0.cancel() }
            pendingSaveWorkItems.removeAll()
            let center = NotificationCenter.default
            observers.forEach { center.removeObserver($0) }
            observers.removeAll()
        }

        func cancelPencilScrollLock() {
            scrollReEnableWorkItem?.cancel()
            scrollReEnableWorkItem = nil
            isPencilScrollLocked = false
            if let pdfView,
               let scrollView = PDFInkRepresentable.findPDFScrollView(in: pdfView) {
                scrollView.isScrollEnabled = true
            }
        }

        func applyZoomLock(_ locked: Bool) {
            guard let pdfView,
                  let scrollView = PDFInkRepresentable.findPDFScrollView(in: pdfView) else {
                return
            }
            if locked {
                if !wasZoomLocked || lockedScaleFactor == nil {
                    if pdfView.scaleFactor > 0 {
                        lockedScaleFactor = pdfView.scaleFactor
                    }
                    wasZoomLocked = true
                }
                if pdfView.autoScales {
                    pdfView.autoScales = false
                }
                scrollView.pinchGestureRecognizer?.isEnabled = false
                if let keep = lockedScaleFactor, keep > 0, abs(pdfView.scaleFactor - keep) > 0.002 {
                    pdfView.scaleFactor = min(6.0, max(0.5, keep))
                }
            } else {
                let didUnlock = wasZoomLocked
                if wasZoomLocked {
                    lockedScaleFactor = nil
                    wasZoomLocked = false
                }
                scrollView.pinchGestureRecognizer?.isEnabled = true
                if didUnlock,
                   pdfView.scaleFactorForSizeToFit > 0,
                   abs(pdfView.scaleFactor - pdfView.scaleFactorForSizeToFit) <= 0.02 {
                    pdfView.autoScales = true
                }
            }
        }

        func highlightSearchHit(pageIndex: Int, wordBox: StudyOCRWordBox?) {
            goToPage(pageIndex)
            searchHighlightDismissWorkItem?.cancel()
            searchHighlightDismissWorkItem = nil
            searchHighlightLayer?.removeFromSuperlayer()
            searchHighlightLayer = nil

            guard let wordBox else { return }
            let box = wordBox
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self,
                      let pdfView = self.pdfView,
                      let page = pdfView.document?.page(at: pageIndex) else {
                    return
                }
                let crop = page.bounds(for: .cropBox)
                let pdfRect = CGRect(
                    x: crop.minX + CGFloat(box.x) * crop.width,
                    y: crop.maxY - CGFloat(box.y + box.height) * crop.height,
                    width: max(8, CGFloat(box.width) * crop.width),
                    height: max(8, CGFloat(box.height) * crop.height)
                )
                let viewRect = pdfView.convert(pdfRect, from: page).insetBy(dx: -4, dy: -3)
                guard viewRect.width > 1, viewRect.height > 1 else { return }

                let accent = CGColor(srgbRed: 0.145, green: 0.329, blue: 0.502, alpha: 0.85)
                let fill = CGColor(srgbRed: 0.145, green: 0.329, blue: 0.502, alpha: 0.14)
                let highlight = CALayer()
                highlight.frame = viewRect
                highlight.cornerRadius = 5
                highlight.borderWidth = 1.5
                highlight.borderColor = accent
                highlight.backgroundColor = fill
                highlight.opacity = 1.0
                pdfView.layer.addSublayer(highlight)
                self.searchHighlightLayer = highlight

                let dismiss = DispatchWorkItem { [weak self, weak highlight] in
                    guard let self, let highlight else { return }
                    CATransaction.begin()
                    CATransaction.setCompletionBlock { [weak self, weak highlight] in
                        highlight?.removeFromSuperlayer()
                        if self?.searchHighlightLayer === highlight {
                            self?.searchHighlightLayer = nil
                        }
                    }
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = 1.0
                    fade.toValue = 0.0
                    fade.duration = 0.35
                    highlight.opacity = 0.0
                    highlight.add(fade, forKey: "fadeOut")
                    CATransaction.commit()
                }
                self.searchHighlightDismissWorkItem = dismiss
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: dismiss)
            }
        }

        // MARK: - Document Lifecycle

        func loadDocument(node: DocumentNode, initialPage: Int) {
            flushAllPendingSaves()
            loadTask?.cancel()
            loadGeneration &+= 1
            let generation = loadGeneration

            pendingSyncWorkItem?.cancel()
            pendingSyncWorkItem = nil
            pendingSyncPages.removeAll()

            overlayByPageIndex.removeAll()
            cachedPageTextByIndex.removeAll()
            loadingPages.removeAll()
            dirtyPages.removeAll()
            MainActor.assumeIsolated {
                self.parent.controller.activeCanvasView = nil
                if self.parent.isFocusedPane {
                    self.parent.toolStore.canUndo = false
                    self.parent.toolStore.canRedo = false
                }
            }

            currentDocumentKey = node.logicalKey
            currentFingerprint = node.contentFingerprint
            currentURL = node.url

            let docURL = node.url
            let docKey = node.logicalKey
            let fingerprint = node.contentFingerprint
            let eInkDelegate = self.eInkDocumentDelegate

            loadTask = Task { @MainActor [weak self] in
                let loaded = await Task.detached(priority: .userInitiated) { () -> (PDFDocument?, [PDFOutlineNode]) in
                    guard !Task.isCancelled else { return (nil, []) }
                    let doc: PDFDocument?
                    if let data = LibraryWatcher.coordinatedReadData(from: docURL) {
                        doc = PDFDocument(data: data)
                    } else {
                        doc = PDFDocument(url: docURL)
                    }
                    // Assign E-Ink delegate BEFORE any pages are materialized so PDFKit creates StudyEInkPDFPage instances.
                    doc?.delegate = eInkDelegate
                    let outline = doc.map { PDFOutlineNode.buildTree(from: $0) } ?? []
                    return (doc, outline)
                }.value

                guard let self, !Task.isCancelled, self.loadGeneration == generation, let pdfView = self.pdfView else {
                    return
                }
                let doc = loaded.0
                if let doc {
                    let outcome = DrawingStore.shared.realignAnnotationsIfNeeded(
                        documentKey: docKey,
                        pdfDocument: doc,
                        newFingerprint: fingerprint
                    )
                    if outcome.didUpdatePDF {
                        self.parent.onPDFUpdated(outcome.realignedCount)
                    }
                }

                // Guarantee overlay provider is set BEFORE assigning pdfView.document
                pdfView.pageOverlayViewProvider = self
                pdfView.document = doc

                if let scrollView = PDFInkRepresentable.findPDFScrollView(in: pdfView) {
                    PDFInkRepresentable.configureScrollView(scrollView, pencilOnly: self.parent.pencilOnly)
                }

                let count = doc?.pageCount ?? 0
                let safeIndex = min(max(0, initialPage), max(0, count - 1))
                self.currentPageIndex = safeIndex
                self.lastRequestedPageIndex = initialPage

                self.parent.controller.outlineNodes = loaded.1
                self.parent.controller.totalPages = count
                self.parent.controller.currentPageIndex = safeIndex
                self.parent.controller.documentToken = UUID()

                let locked = self.parent.controller.isZoomLocked
                self.lockedScaleFactor = nil
                pdfView.autoScales = !locked

                self.updateScaleLimits(for: pdfView)
                if let page = doc?.page(at: safeIndex) {
                    pdfView.go(to: page)
                }
                if locked {
                    self.applyZoomLock(true)
                }
                self.notifyPageChanged()
            }
        }

        func reloadCurrentDocumentFromDisk() {
            guard let url = currentURL else { return }
            let node = DocumentNode(
                id: parent.documentNode.id,
                name: parent.documentNode.name,
                url: url,
                relativePath: parent.documentNode.relativePath,
                logicalKey: currentDocumentKey,
                kind: .pdf,
                subject: parent.documentNode.subject,
                fileSize: parent.documentNode.fileSize,
                modifiedAt: parent.documentNode.modifiedAt,
                pairedTeXURL: parent.documentNode.pairedTeXURL
            )
            loadDocument(node: node, initialPage: currentPageIndex)
        }

        // MARK: - Navigation & Zoom

        func goToPage(_ index: Int) {
            guard let pdfView,
                  let doc = pdfView.document,
                  index >= 0,
                  index < doc.pageCount,
                  let page = doc.page(at: index) else {
                return
            }
            flushAllPendingSaves()
            pdfView.go(to: page)
            handlePageChanged()
        }

        func goToDestination(_ destination: PDFDestination) {
            guard let pdfView else { return }
            flushAllPendingSaves()
            pdfView.go(to: destination)
            handlePageChanged()
        }

        func goToPreviousPage() {
            guard let pdfView, pdfView.canGoToPreviousPage else { return }
            flushAllPendingSaves()
            pdfView.goToPreviousPage(nil)
        }

        func goToNextPage() {
            guard let pdfView, pdfView.canGoToNextPage else { return }
            flushAllPendingSaves()
            pdfView.goToNextPage(nil)
        }

        func zoomToFit() {
            guard let pdfView else { return }
            updateScaleLimits(for: pdfView)
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }
            autoFitScale = fitScale
            UIView.animate(withDuration: 0.25) {
                pdfView.scaleFactor = fitScale
            }
        }

        func handleBoundsSizeChanged(for pdfView: PDFView) {
            if needsScaleLimitsUpdate(for: pdfView) {
                updateScaleLimits(for: pdfView, preserveManualZoom: true)
                scheduleBackingScaleUpdate(for: pdfView)
            }
            let locked = MainActor.assumeIsolated { self.parent.controller.isZoomLocked }
            if locked {
                if pdfView.autoScales {
                    pdfView.autoScales = false
                }
                if let keep = lockedScaleFactor, keep > 0 {
                    let clamped = min(6.0, max(0.5, keep))
                    if abs(pdfView.scaleFactor - clamped) > 0.002 {
                        pdfView.scaleFactor = clamped
                    }
                }
            }
        }

        func needsScaleLimitsUpdate(for pdfView: PDFView) -> Bool {
            let size = pdfView.bounds.size
            guard size.width > 10, size.height > 10 else { return false }
            let sizeChanged = abs(size.width - lastScaleBoundsSize.width) > 1.0
                || abs(size.height - lastScaleBoundsSize.height) > 1.0
            return sizeChanged || lastScaleDisplayMode != pdfView.displayMode
        }

        func updateScaleLimits(for pdfView: PDFView, preserveManualZoom: Bool = false) {
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }
            let previousFit = autoFitScale
            let previousScale = pdfView.scaleFactor
            let locked = MainActor.assumeIsolated { self.parent.controller.isZoomLocked }
            autoFitScale = fitScale
            lastScaleBoundsSize = pdfView.bounds.size
            lastScaleDisplayMode = pdfView.displayMode
            var targetMin = min(6.0, max(0.5, fitScale * 0.75))
            if locked {
                let keep = lockedScaleFactor ?? previousScale
                if keep > 0 {
                    targetMin = min(targetMin, min(6.0, max(0.5, keep)))
                }
            }
            if abs(pdfView.minScaleFactor - targetMin) > 0.001 {
                pdfView.minScaleFactor = targetMin
            }
            if abs(pdfView.maxScaleFactor - 6.0) > 0.001 {
                pdfView.maxScaleFactor = 6.0
            }
            if let scrollView = PDFInkRepresentable.findPDFScrollView(in: pdfView) {
                scrollView.pinchGestureRecognizer?.isEnabled = !locked
            }
            if locked && pdfView.autoScales {
                pdfView.autoScales = false
            }
            if preserveManualZoom {
                if locked {
                    let keep = lockedScaleFactor ?? previousScale
                    if keep > 0 {
                        let clamped = min(6.0, max(0.5, keep))
                        if abs(pdfView.scaleFactor - clamped) > 0.001 {
                            pdfView.scaleFactor = clamped
                        }
                    }
                } else if previousFit == 0 || previousScale <= previousFit * 1.08 {
                    if abs(pdfView.scaleFactor - fitScale) > 0.005 {
                        pdfView.scaleFactor = fitScale
                    }
                } else if previousScale > 0 {
                    let clamped = min(6.0, max(targetMin, previousScale))
                    if abs(pdfView.scaleFactor - clamped) > 0.001 {
                        pdfView.scaleFactor = clamped
                    }
                }
            }
        }

        private func desiredBackingScale(for pdfView: PDFView) -> CGFloat {
            let screenScale = pdfView.window?.screen.scale ?? max(2.0, pdfView.traitCollection.displayScale)
            return min(3.0, max(2.0, screenScale))
        }

        func scheduleBackingScaleUpdate(for pdfView: PDFView, immediate: Bool = false) {
            pendingScaleUpdateWorkItem?.cancel()
            let targetScale = desiredBackingScale(for: pdfView)
            if immediate {
                updateVisibleOverlayBackingScale(targetScale, in: pdfView)
                return
            }
            if abs(targetScale - lastAppliedBackingScale) < 0.15 {
                return
            }
            let workItem = DispatchWorkItem { [weak self, weak pdfView] in
                guard let self, let pdfView else { return }
                self.updateVisibleOverlayBackingScale(self.desiredBackingScale(for: pdfView), in: pdfView)
            }
            pendingScaleUpdateWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: workItem)
        }

        private func updateVisibleOverlayBackingScale(_ scale: CGFloat, in pdfView: PDFView) {
            lastAppliedBackingScale = scale
            guard let doc = pdfView.document else { return }
            let visibleIndices = Set(pdfView.visiblePages.compactMap { page -> Int? in
                let idx = doc.index(for: page)
                return idx == NSNotFound ? nil : idx
            })
            for idx in visibleIndices {
                if let overlay = overlayByPageIndex[idx] {
                    Self.applyCrispRendering(to: overlay.tiledView, scale: scale)
                    Self.applyCrispRendering(to: overlay.liveCanvas, scale: scale)
                }
            }
        }

        private static func applyCrispRendering(to view: UIView, scale: CGFloat) {
            view.layer.shouldRasterize = false
            if abs(view.contentScaleFactor - scale) > 0.05 {
                view.contentScaleFactor = scale
            }
        }

        // MARK: - Touch & Apple Pencil Gestures

        @objc func handleTwoFingerUndo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            performUndoOnCurrentPage()
        }

        @objc func handleThreeFingerRedo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            performRedoOnCurrentPage()
        }

        func performUndoOnCurrentPage() {
            guard let overlay = overlayByPageIndex[currentPageIndex] else { return }
            if overlay.performUndo() {
                dirtyPages.insert(currentPageIndex)
                scheduleDebouncedSave(forPageIndex: currentPageIndex)
            }
            syncUndoState(from: overlay)
        }

        func performRedoOnCurrentPage() {
            guard let overlay = overlayByPageIndex[currentPageIndex] else { return }
            if overlay.performRedo() {
                dirtyPages.insert(currentPageIndex)
                scheduleDebouncedSave(forPageIndex: currentPageIndex)
            }
            syncUndoState(from: overlay)
        }

        func syncUndoStateForCurrentPage() {
            syncUndoState(from: overlayByPageIndex[currentPageIndex])
        }

        private func syncUndoState(from overlay: StudyOSPageOverlayView?) {
            guard parent.isFocusedPane else { return }
            let canUndo = overlay?.canUndo ?? false
            let canRedo = overlay?.canRedo ?? false
            MainActor.assumeIsolated {
                self.parent.toolStore.canUndo = canUndo
                self.parent.toolStore.canRedo = canRedo
            }
        }

        private func togglePenEraserForPencilAction() {
            MainActor.assumeIsolated {
                self.parent.toolStore.togglePenEraserForPencilAction()
            }
        }

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            guard UIPencilInteraction.preferredTapAction != .ignore else { return }
            togglePenEraserForPencilAction()
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            pencilInteractionDidTap(interaction)
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            guard squeeze.phase == .ended else { return }
            switch UIPencilInteraction.preferredSqueezeAction {
            case .ignore:
                break
            default:
                togglePenEraserForPencilAction()
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let pdfView else { return }
            let isLocked = MainActor.assumeIsolated { self.parent.controller.isZoomLocked }
            guard !isLocked else { return }
            updateScaleLimits(for: pdfView)
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }

            let tapPoint = recognizer.location(in: pdfView)
            let isZoomedOut = pdfView.scaleFactor <= fitScale * 1.15
            let targetScale = isZoomedOut ? min(pdfView.maxScaleFactor, fitScale * 2.2) : fitScale

            let tappedPage = pdfView.page(for: tapPoint, nearest: true)
            let pagePoint = tappedPage.map { pdfView.convert(tapPoint, to: $0) }
            let scrollView = PDFInkRepresentable.findPDFScrollView(in: pdfView)

            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                pdfView.scaleFactor = targetScale
                pdfView.layoutIfNeeded()

                if isZoomedOut,
                   let page = tappedPage,
                   let pagePoint,
                   let scrollView {
                    let newPoint = pdfView.convert(pagePoint, from: page)
                    let dx = newPoint.x - pdfView.bounds.midX
                    let dy = newPoint.y - pdfView.bounds.midY
                    let inset = scrollView.adjustedContentInset
                    let minX = -inset.left
                    let minY = -inset.top
                    let maxX = max(minX, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
                    let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
                    let clampedX = min(max(minX, scrollView.contentOffset.x + dx), maxX)
                    let clampedY = min(max(minY, scrollView.contentOffset.y + dy), maxY)
                    scrollView.setContentOffset(CGPoint(x: clampedX, y: clampedY), animated: false)
                }
            } completion: { [weak self, weak pdfView] _ in
                guard let self, let pdfView else { return }
                self.scheduleBackingScaleUpdate(for: pdfView, immediate: true)
            }
        }

        // MARK: - PDFPageOverlayViewProvider

        private func wireOverlay(_ overlay: StudyOSPageOverlayView, pageIndex: Int) {
            overlay.applyDrawingPolicy(pencilOnly: parent.pencilOnly)
            MainActor.assumeIsolated {
                overlay.activeTool = self.parent.toolStore.activeTool
                overlay.fountainPenTuning = self.parent.toolStore.fountainPenTuning
            }
            overlay.onInteractionBegan = { [weak self] in
                self?.notifyUserInteraction()
            }
            overlay.onPencilStrokeBegan = { [weak self] in
                guard let self, self.parent.pencilOnly,
                      let pdfView = self.pdfView,
                      let scrollView = PDFInkRepresentable.findPDFScrollView(in: pdfView) else {
                    return
                }
                self.scrollReEnableWorkItem?.cancel()
                self.scrollReEnableWorkItem = nil
                if !self.isPencilScrollLocked {
                    self.isPencilScrollLocked = true
                    scrollView.isScrollEnabled = false
                }
            }
            overlay.onPencilStrokeEnded = { [weak self] in
                guard let self, self.isPencilScrollLocked else { return }
                self.scrollReEnableWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.scrollReEnableWorkItem = nil
                    self.isPencilScrollLocked = false
                    if let pdfView = self.pdfView,
                       let scrollView = PDFInkRepresentable.findPDFScrollView(in: pdfView) {
                        scrollView.isScrollEnabled = true
                    }
                }
                self.scrollReEnableWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
            }
            overlay.onDocumentChanged = { [weak self] updatedDoc, _ in
                guard let self,
                      !self.loadingPages.contains(pageIndex),
                      !self.currentDocumentKey.isEmpty else {
                    return
                }
                self.notifyUserInteraction()
                let key = self.currentDocumentKey
                let senderID = self.editorID
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        _ = DrawingStore.shared.publishLiveInkUpdate(
                            updatedDoc,
                            documentKey: key,
                            pageIndex: pageIndex,
                            editorID: senderID
                        )
                    }
                }
                self.dirtyPages.insert(pageIndex)
                self.scheduleDebouncedSave(forPageIndex: pageIndex)
            }
            overlay.onUndoStateChanged = { [weak self] canUndo, canRedo in
                guard let self, pageIndex == self.currentPageIndex, self.parent.isFocusedPane else { return }
                MainActor.assumeIsolated {
                    self.parent.toolStore.canUndo = canUndo
                    self.parent.toolStore.canRedo = canRedo
                }
            }
            overlay.onExtractSelectionSnapshot = { [weak self] image in
                self?.notifyUserInteraction()
                self?.parent.onExtractSelectionToScratchpad?(image)
            }
            overlay.onAskSelectionSnapshot = { [weak self, weak overlay] fallbackImage, normalizedRect in
                guard let self else { return }
                self.notifyUserInteraction()
                let finalImage: UIImage
                if let overlay,
                   let page = self.pdfView?.document?.page(at: pageIndex),
                   let composite = SelectionCropGeometry.renderCroppedPDFSelection(
                       page: page,
                       inkDocument: overlay.currentDocument,
                       canvasSize: overlay.bounds.size,
                       normalizedRect: normalizedRect
                   ) {
                    finalImage = composite
                } else {
                    finalImage = fallbackImage
                }
                self.parent.onAskSelectionSnapshot?(finalImage, normalizedRect, pageIndex)
            }
        }

        func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            guard let doc = view.document else { return nil }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return nil }

            if let existing = overlayByPageIndex[pageIndex] {
                wireOverlay(existing, pageIndex: pageIndex)
                return existing
            }

            let overlay = StudyOSPageOverlayView(frame: page.bounds(for: .cropBox))
            wireOverlay(overlay, pageIndex: pageIndex)
            overlayByPageIndex[pageIndex] = overlay
            return overlay
        }

        func pdfView(_ view: PDFView, willDisplayOverlayView overlayView: UIView, for page: PDFPage) {
            guard let overlay = overlayView as? StudyOSPageOverlayView,
                  let doc = view.document else {
                return
            }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return }

            overlayByPageIndex[pageIndex] = overlay
            wireOverlay(overlay, pageIndex: pageIndex)

            if !dirtyPages.contains(pageIndex) {
                loadingPages.insert(pageIndex)
                let loaded = loadInkDocumentSync(documentKey: currentDocumentKey, pageIndex: pageIndex)
                overlay.loadDocument(loaded)
                loadingPages.remove(pageIndex)
            }

            let scale = desiredBackingScale(for: view)
            Self.applyCrispRendering(to: overlay.tiledView, scale: scale)
            Self.applyCrispRendering(to: overlay.liveCanvas, scale: scale)

            if pageIndex == currentPageIndex {
                MainActor.assumeIsolated {
                    self.parent.controller.activeCanvasView = overlay.liveCanvas
                }
                syncUndoState(from: overlay)
            }
        }

        func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
            guard let doc = view.document else { return }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return }

            flushSave(forPageIndex: pageIndex)

            // Evict overlays strictly outside a tight ±1 page buffer (3-page hot window); never evict current or dirty pages.
            let visibleIndices = view.visiblePages.compactMap { p -> Int? in
                let idx = doc.index(for: p)
                return idx == NSNotFound ? nil : idx
            }
            let minVisible = (visibleIndices.min() ?? currentPageIndex) - 1
            let maxVisible = (visibleIndices.max() ?? currentPageIndex) + 1
            let keysToEvict = overlayByPageIndex.keys.filter { idx in
                idx != currentPageIndex && (idx < minVisible || idx > maxVisible) && !dirtyPages.contains(idx)
            }
            for idx in keysToEvict {
                if let overlay = overlayByPageIndex.removeValue(forKey: idx) {
                    let canvas = overlay.liveCanvas
                    MainActor.assumeIsolated {
                        if self.parent.controller.activeCanvasView === canvas {
                            self.parent.controller.activeCanvasView = nil
                        }
                    }
                }
            }
        }

        // MARK: - Snapshot & Clear

        func renderCurrentAnnotatedPage() -> UIImage? {
            guard let pdfView,
                  let page = pdfView.currentPage else {
                return nil
            }
            let idx = pdfView.document?.index(for: page) ?? currentPageIndex
            let resolvedIndex = idx == NSNotFound ? currentPageIndex : idx
            let overlay = overlayByPageIndex[resolvedIndex]
            let inkDoc: StudyInkDocument
            if let overlay {
                inkDoc = overlay.currentDocument
            } else if !currentDocumentKey.isEmpty {
                inkDoc = loadInkDocumentSync(documentKey: currentDocumentKey, pageIndex: resolvedIndex)
            } else {
                inkDoc = StudyInkDocument()
            }

            let cropBounds = page.bounds(for: .cropBox)
            guard cropBounds.width > 1, cropBounds.height > 1 else { return nil }

            let maxDimension: CGFloat = 2200
            let longestEdge = max(cropBounds.width, cropBounds.height)
            let targetScale = min(2.0, maxDimension / longestEdge)
            let targetSize = CGSize(
                width: max(1, (cropBounds.width * targetScale).rounded()),
                height: max(1, (cropBounds.height * targetScale).rounded())
            )
            let inkBounds: CGRect
            if let overlay, overlay.bounds.width > 1, overlay.bounds.height > 1 {
                inkBounds = CGRect(origin: .zero, size: overlay.bounds.size)
            } else {
                inkBounds = CGRect(origin: .zero, size: cropBounds.size)
            }

            return autoreleasepool {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1.0
                format.opaque = true
                let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
                return renderer.image { rendererContext in
                    let cg = rendererContext.cgContext
                    cg.setFillColor(UIColor.white.cgColor)
                    cg.fill(CGRect(origin: .zero, size: targetSize))

                    cg.saveGState()
                    cg.translateBy(x: 0, y: targetSize.height)
                    cg.scaleBy(x: targetScale, y: -targetScale)
                    cg.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
                    StudyEInkRenderState.withExportBypass {
                        page.draw(with: .cropBox, to: cg)
                    }
                    cg.restoreGState()

                    if !inkDoc.isEmpty, inkBounds.width > 0.5, inkBounds.height > 0.5 {
                        var indexedInk = inkDoc
                        if indexedInk.spatialGrid.query(rect: inkBounds.insetBy(dx: -24.0, dy: -24.0)).isEmpty {
                            indexedInk.rebuildIndex()
                        }
                        let sx = targetSize.width / inkBounds.width
                        let sy = targetSize.height / inkBounds.height
                        cg.saveGState()
                        cg.scaleBy(x: sx, y: sy)
                        StudyInkRenderer.draw(
                            indexedInk,
                            in: cg,
                            clipRect: inkBounds,
                            scale: max(1.0, min(3.0, sx)),
                            markerBlendMode: .multiply
                        )
                        cg.restoreGState()
                    }
                }
            }
        }

        func clearCurrentPageDrawing() {
            let pageIdx = currentPageIndex
            pendingSaveWorkItems[pageIdx]?.cancel()
            pendingSaveWorkItems.removeValue(forKey: pageIdx)
            dirtyPages.remove(pageIdx)

            if let overlay = overlayByPageIndex[pageIdx] {
                loadingPages.insert(pageIdx)
                overlay.clearAll()
                loadingPages.remove(pageIdx)
                syncUndoState(from: overlay)
            }

            let key = currentDocumentKey
            let senderID = editorID
            guard !key.isEmpty else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    DrawingStore.shared.clearPage(documentKey: key, pageIndex: pageIdx, editorID: senderID)
                }
            } else {
                Task { @MainActor in
                    DrawingStore.shared.clearPage(documentKey: key, pageIndex: pageIdx, editorID: senderID)
                }
            }
        }

        // MARK: - Ink Persistence (Debounced Per-Page)

        private func loadInkDocumentSync(documentKey: String, pageIndex: Int) -> StudyInkDocument {
            guard !documentKey.isEmpty, Thread.isMainThread else { return StudyInkDocument() }
            return MainActor.assumeIsolated {
                DrawingStore.shared.loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
            }
        }

        private func scheduleDebouncedSave(forPageIndex pageIndex: Int) {
            pendingSaveWorkItems[pageIndex]?.cancel()
            let now = Date().timeIntervalSince1970
            let delay: TimeInterval = (now - lastImmediateSaveAt >= 1.2) ? 0.12 : 0.35
            let workItem = DispatchWorkItem { [weak self] in
                self?.lastImmediateSaveAt = Date().timeIntervalSince1970
                self?.flushSave(forPageIndex: pageIndex)
            }
            pendingSaveWorkItems[pageIndex] = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        func flushSave(forPageIndex pageIndex: Int) {
            pendingSaveWorkItems[pageIndex]?.cancel()
            pendingSaveWorkItems.removeValue(forKey: pageIndex)

            guard dirtyPages.contains(pageIndex),
                  !loadingPages.contains(pageIndex),
                  !currentDocumentKey.isEmpty,
                  let overlay = overlayByPageIndex[pageIndex] else {
                return
            }

            dirtyPages.remove(pageIndex)
            let doc = overlay.currentDocument
            let key = currentDocumentKey
            let fp = currentFingerprint
            let anchorText = cachedPageTextByIndex[pageIndex] ?? ""
            let pdfURL = currentURL
            let senderID = editorID

            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    DrawingStore.shared.saveInkDocument(
                        doc,
                        documentKey: key,
                        pageIndex: pageIndex,
                        anchorText: anchorText,
                        contentFingerprint: fp,
                        pdfURL: pdfURL,
                        editorID: senderID,
                        mergeWithExisting: true
                    )
                }
            } else {
                Task { @MainActor in
                    DrawingStore.shared.saveInkDocument(
                        doc,
                        documentKey: key,
                        pageIndex: pageIndex,
                        anchorText: anchorText,
                        contentFingerprint: fp,
                        pdfURL: pdfURL,
                        editorID: senderID,
                        mergeWithExisting: true
                    )
                }
            }
            scheduleDebouncedSync(forPageIndex: pageIndex)
            if !doc.strokes.isEmpty {
                StudyOCRIndexService.shared.scheduleHandwritingIndex(
                    documentKey: key,
                    pageIndex: pageIndex,
                    inkDocument: doc,
                    contentFingerprint: fp
                )
            }
        }

        private func scheduleDebouncedSync(forPageIndex pageIndex: Int) {
            pendingSyncPages.insert(pageIndex)
            pendingSyncWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.flushDirtySyncQueue()
            }
            pendingSyncWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: workItem)
        }

        private func flushDirtySyncQueue() {
            pendingSyncWorkItem?.cancel()
            pendingSyncWorkItem = nil
            guard !pendingSyncPages.isEmpty else { return }
            let pages = pendingSyncPages
            pendingSyncPages.removeAll()
            MainActor.assumeIsolated {
                self.parent.controller.onInkDirtyForSync?(pages)
            }
        }

        func flushAllPendingSaves() {
            for overlay in overlayByPageIndex.values {
                _ = overlay.liveCanvas.commitDraftShapeIfNeeded()
            }
            let pagesToFlush = dirtyPages.union(pendingSaveWorkItems.keys)
            for pageIndex in pagesToFlush {
                flushSave(forPageIndex: pageIndex)
            }
            pendingSaveWorkItems.values.forEach { $0.cancel() }
            pendingSaveWorkItems.removeAll()
        }

        // MARK: - Page Change & Policy

        private func handlePageChanged() {
            guard let pdfView,
                  let doc = pdfView.document,
                  let page = pdfView.currentPage else {
                return
            }
            let newIndex = doc.index(for: page)
            guard newIndex != NSNotFound else { return }

            if newIndex != currentPageIndex {
                flushDirtySyncQueue()
                currentPageIndex = newIndex
                MainActor.assumeIsolated {
                    self.parent.controller.currentPageIndex = newIndex
                    self.parent.controller.activeCanvasView = self.overlayByPageIndex[newIndex]?.liveCanvas
                }
                syncUndoState(from: overlayByPageIndex[newIndex])
            }
            notifyPageChanged()
        }

        private func notifyPageChanged() {
            guard let pdfView,
                  let doc = pdfView.document else {
                MainActor.assumeIsolated {
                    self.parent.controller.currentPageIndex = 0
                    self.parent.controller.totalPages = 0
                }
                parent.onPageChanged(0, 0, "")
                return
            }
            let pageIdx = currentPageIndex
            let total = doc.pageCount
            MainActor.assumeIsolated {
                self.parent.controller.currentPageIndex = pageIdx
                self.parent.controller.totalPages = total
            }
            let cached = cachedPageTextByIndex[pageIdx] ?? ""
            parent.onPageChanged(pageIdx, total, cached)

            guard cached.isEmpty, let page = doc.page(at: pageIdx) else { return }
            pendingPageTextWorkItem?.cancel()
            ocrIndexTask?.cancel()
            let docKey = currentDocumentKey
            let docURL = currentURL
            let fingerprint = currentFingerprint
            let docTitle = parent.documentNode.name
            let docSubject = parent.documentNode.subject.shortName
            let work = DispatchWorkItem { [weak self] in
                let extracted = page.string ?? ""
                DispatchQueue.main.async {
                    guard let self, self.currentDocumentKey == docKey else { return }
                    let trimmedLen = extracted.trimmingCharacters(in: .whitespacesAndNewlines).count
                    if trimmedLen >= 8 {
                        self.cachedPageTextByIndex[pageIdx] = extracted
                        if self.currentPageIndex == pageIdx {
                            self.parent.onPageChanged(pageIdx, total, extracted)
                        }
                        return
                    }

                    if let cachedOCR = StudyOCRIndexService.shared.cachedPageText(documentKey: docKey, pageIndex: pageIdx),
                       !cachedOCR.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.cachedPageTextByIndex[pageIdx] = cachedOCR
                        if self.currentPageIndex == pageIdx {
                            self.parent.onPageChanged(pageIdx, total, cachedOCR)
                        }
                        return
                    }

                    self.cachedPageTextByIndex[pageIdx] = extracted
                    guard let pdfURL = docURL, !docKey.isEmpty else { return }
                    self.ocrIndexTask = Task { @MainActor [weak self] in
                        let recognized = await StudyOCRIndexService.shared.indexPage(
                            sourcePDFURL: pdfURL,
                            documentKey: docKey,
                            pageIndex: pageIdx,
                            contentFingerprint: fingerprint,
                            documentTitle: docTitle,
                            subject: docSubject
                        )
                        guard let self, !Task.isCancelled, self.currentDocumentKey == docKey else { return }
                        if let recognized, !recognized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.cachedPageTextByIndex[pageIdx] = recognized
                            if self.currentPageIndex == pageIdx {
                                self.parent.onPageChanged(pageIdx, total, recognized)
                            }
                            StudySpotlightIndexer.indexRecognizedPage(
                                documentKey: docKey,
                                documentTitle: docTitle,
                                subject: docSubject,
                                pageIndex: pageIdx,
                                recognizedText: recognized
                            )
                        }
                        // Low-priority prewarm for the next page on scanned PDFs.
                        if !Task.isCancelled, pageIdx + 1 < total {
                            _ = await StudyOCRIndexService.shared.indexPage(
                                sourcePDFURL: pdfURL,
                                documentKey: docKey,
                                pageIndex: pageIdx + 1,
                                contentFingerprint: fingerprint,
                                documentTitle: docTitle,
                                subject: docSubject
                            )
                        }
                    }
                }
            }
            pendingPageTextWorkItem = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15, execute: work)
        }

        func applyDrawingPolicy(pencilOnly: Bool) {
            cancelPencilScrollLock()
            for overlay in overlayByPageIndex.values {
                overlay.applyDrawingPolicy(pencilOnly: pencilOnly)
            }
        }
    }
}

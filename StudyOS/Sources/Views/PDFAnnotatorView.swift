import PDFKit
import PencilKit
import SwiftUI
import UIKit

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
    @Published var eraserMode: PKEraserTool.EraserType = .vector

    private var lastInkingTool: PKInkingTool?

    weak var pdfView: PDFView?
    weak var activeCanvasView: PKCanvasView?
    weak var scratchCanvasView: PKCanvasView?
    let sharedToolPicker = PKToolPicker()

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

    func undo() {
        if let onUndo {
            onUndo()
        } else {
            activeCanvasView?.undoManager?.undo()
        }
    }

    func redo() {
        if let onRedo {
            onRedo()
        } else {
            activeCanvasView?.undoManager?.redo()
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
        if let currentInk = sharedToolPicker.selectedTool as? PKInkingTool, currentInk.inkType != .marker {
            let updated = PKInkingTool(currentInk.inkType, color: currentInk.color, width: penWidth(for: clamped))
            sharedToolPicker.selectedTool = updated
            lastInkingTool = updated
            activeCanvasView?.tool = updated
            scratchCanvasView?.tool = updated
            isEraserActive = false
        }
    }

    func toggleEraser() {
        if sharedToolPicker.selectedTool is PKEraserTool {
            let restore = lastInkingTool ?? PKInkingTool(.pen, color: .label, width: penWidth(for: selectedWidthTier))
            sharedToolPicker.selectedTool = restore
            activeCanvasView?.tool = restore
            scratchCanvasView?.tool = restore
            isEraserActive = false
            isLassoActive = false
        } else {
            if let currentInk = sharedToolPicker.selectedTool as? PKInkingTool {
                lastInkingTool = currentInk
            }
            let eraser = PKEraserTool(eraserMode)
            sharedToolPicker.selectedTool = eraser
            activeCanvasView?.tool = eraser
            scratchCanvasView?.tool = eraser
            isEraserActive = true
            isLassoActive = false
        }
    }

    func setEraserMode(_ mode: PKEraserTool.EraserType) {
        eraserMode = mode
        if isEraserActive || (sharedToolPicker.selectedTool is PKEraserTool) {
            let eraser = PKEraserTool(mode)
            sharedToolPicker.selectedTool = eraser
            activeCanvasView?.tool = eraser
            scratchCanvasView?.tool = eraser
            isEraserActive = true
            isLassoActive = false
        }
    }

    func toggleLasso() {
        if sharedToolPicker.selectedTool is PKLassoTool {
            let restore = lastInkingTool ?? PKInkingTool(.pen, color: .label, width: penWidth(for: selectedWidthTier))
            sharedToolPicker.selectedTool = restore
            activeCanvasView?.tool = restore
            scratchCanvasView?.tool = restore
            isLassoActive = false
            isEraserActive = false
        } else {
            if let currentInk = sharedToolPicker.selectedTool as? PKInkingTool {
                lastInkingTool = currentInk
            }
            let lasso = PKLassoTool()
            sharedToolPicker.selectedTool = lasso
            activeCanvasView?.tool = lasso
            scratchCanvasView?.tool = lasso
            isLassoActive = true
            isEraserActive = false
        }
    }

    func selectPresetTool(color: UIColor, isHighlighter: Bool = false) {
        let width: CGFloat
        let inkType: PKInkingTool.InkType
        if isHighlighter {
            inkType = .marker
            width = 16.0
        } else if let currentInk = sharedToolPicker.selectedTool as? PKInkingTool, currentInk.inkType != .marker {
            inkType = currentInk.inkType
            width = penWidth(for: selectedWidthTier)
        } else {
            inkType = .pen
            width = penWidth(for: selectedWidthTier)
        }
        let tool = PKInkingTool(inkType, color: color, width: width)
        sharedToolPicker.selectedTool = tool
        if !isHighlighter {
            lastInkingTool = tool
        }
        activeCanvasView?.tool = tool
        scratchCanvasView?.tool = tool
        isEraserActive = false
        isLassoActive = false
    }
}

struct PDFAnnotatorView: View {
    let documentNode: DocumentNode
    @ObservedObject var controller: PDFReaderController
    @Binding var pencilOnly: Bool
    @Binding var twoColumnDraft: Bool
    @Binding var showToolPicker: Bool
    let onPDFUpdated: (Int) -> Void

    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @State private var currentPageIndex: Int = 0
    @State private var totalPages: Int = 0
    @State private var activeScratchPage: ScratchPageMeta?

    var body: some View {
        GeometryReader { geo in
            let canShowTwoColumn = geo.size.width >= 640
            let effectiveTwoColumn = twoColumnDraft && canShowTwoColumn

            HStack(spacing: 0) {
                // Left (or full width): native PDFView with PDFPageOverlayViewProvider PencilKit overlays
                PDFPencilRepresentable(
                    documentNode: documentNode,
                    pencilOnly: pencilOnly,
                    showToolPicker: showToolPicker,
                    requestedPageIndex: workspaceStore.activeContext.pageIndex,
                    controller: controller,
                    onPageChanged: { index, total, pageText in
                        currentPageIndex = index
                        totalPages = total
                        workspaceStore.updateContext(
                            pageIndex: index,
                            totalPages: total,
                            pageTextSnippet: pageText
                        )
                    },
                    onSelectionChanged: { selectedText in
                        workspaceStore.updateContext(
                            pageIndex: currentPageIndex,
                            totalPages: totalPages,
                            selectedText: selectedText
                        )
                    },
                    onPDFUpdated: { realignedCount in
                        onPDFUpdated(realignedCount)
                    }
                )
                .frame(
                    maxWidth: effectiveTwoColumn ? geo.size.width * 0.56 : .infinity,
                    maxHeight: .infinity
                )

                // Right: independent dual-pane dot-grid scratchpad sharing the PDF's single PKToolPicker
                if effectiveTwoColumn {
                    Divider()
                    DualPaneScratchpadView(
                        documentKey: documentNode.logicalKey,
                        pencilOnly: pencilOnly,
                        showToolPicker: showToolPicker,
                        toolPicker: controller.sharedToolPicker,
                        controller: controller
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .ignoresSafeArea(edges: [.bottom])
        }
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
                onClose: { activeScratchPage = nil },
                onDelete: {
                    DrawingStore.shared.deleteScratchPage(id: meta.id, documentKey: documentNode.logicalKey)
                    activeScratchPage = nil
                }
            )
        }
    }
}

private struct PDFPencilRepresentable: UIViewRepresentable {
    let documentNode: DocumentNode
    let pencilOnly: Bool
    let showToolPicker: Bool
    let requestedPageIndex: Int
    let controller: PDFReaderController
    let onPageChanged: (Int, Int, String) -> Void
    let onSelectionChanged: (String) -> Void
    let onPDFUpdated: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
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
        context.coordinator.lastShowToolPicker = showToolPicker
        context.coordinator.lastPencilOnly = pencilOnly
        context.coordinator.toolPicker.addObserver(context.coordinator)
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

        context.coordinator.setupObservers(pdfView: pdfView)
        context.coordinator.loadDocument(node: documentNode, initialPage: requestedPageIndex)

        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        let desiredContinuous = controller.isContinuousScroll
        if coordinator.lastIsContinuousScroll != desiredContinuous {
            let preservePage = coordinator.currentPageIndex
            coordinator.flushAllPendingSaves()
            coordinator.lastIsContinuousScroll = desiredContinuous
            pdfView.displayMode = desiredContinuous ? .singlePageContinuous : .singlePage
            pdfView.displayDirection = desiredContinuous ? .vertical : .horizontal
            pdfView.autoScales = true
            if coordinator.needsScaleLimitsUpdate(for: pdfView) {
            coordinator.updateScaleLimits(for: pdfView)
        }
            if let page = pdfView.document?.page(at: preservePage) {
                pdfView.go(to: page)
            }
        }

        if coordinator.lastPencilOnly != pencilOnly {
            coordinator.lastPencilOnly = pencilOnly
            let policy: PKCanvasViewDrawingPolicy = pencilOnly ? .pencilOnly : .anyInput
            coordinator.applyDrawingPolicy(policy)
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

        coordinator.updateScaleLimits(for: pdfView)

        if coordinator.lastShowToolPicker != showToolPicker {
            coordinator.lastShowToolPicker = showToolPicker
            if let activeCanvas = controller.activeCanvasView {
                coordinator.updateToolPickerVisibility(showToolPicker, for: activeCanvas)
            }
            if let scratchCanvas = controller.scratchCanvasView {
                controller.sharedToolPicker.setVisible(showToolPicker, forFirstResponder: scratchCanvas)
            }
        }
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
        coordinator.flushAllPendingSaves()
        coordinator.teardownObservers()
        coordinator.detachAllToolPickers()
        pdfView.pageOverlayViewProvider = nil
    }

    final class Coordinator: NSObject, PDFPageOverlayViewProvider, PKCanvasViewDelegate, PKToolPickerObserver, UIPencilInteractionDelegate {
        var parent: PDFPencilRepresentable
        weak var pdfView: PDFView?
        var toolPicker: PKToolPicker { parent.controller.sharedToolPicker }
        private var lastInkingTool: PKInkingTool?

        private(set) var currentDocumentKey: String = ""
        private(set) var currentFingerprint: String = ""
        private(set) var currentPageIndex: Int = 0
        var lastRequestedPageIndex: Int = 0
        var lastIsContinuousScroll: Bool = true
        var lastShowToolPicker: Bool = true
        var lastPencilOnly: Bool?
        private var lastScaleBoundsSize: CGSize = .zero
        private var lastScaleDisplayMode: PDFDisplayMode?

        private var currentURL: URL?
        private var observers: [NSObjectProtocol] = []

        private var overlayByPageIndex: [Int: StudyOSPageOverlayView] = [:]
        private var canvasByPageIndex: [Int: PKCanvasView] = [:]
        private var pageIndexByCanvas: [ObjectIdentifier: Int] = [:]
        private var cachedPageTextByIndex: [Int: String] = [:]
        private var pendingCommitWorkItems: [Int: DispatchWorkItem] = [:]
        private var pendingPageTextWorkItem: DispatchWorkItem?
        private var toolPickerAttachedCanvases: Set<ObjectIdentifier> = []
        private var loadingPages: Set<Int> = []
        private var dirtyPages: Set<Int> = []
        private var pendingSaveWorkItems: [Int: DispatchWorkItem] = [:]
        private var pendingSyncPages: Set<Int> = []
        private var pendingSyncWorkItem: DispatchWorkItem?
        private var pendingScaleUpdateWorkItem: DispatchWorkItem?
        private var lastAppliedBackingScale: CGFloat = 0
        private var lastSelectionText: String = ""

        init(parent: PDFPencilRepresentable) {
            self.parent = parent
        }

        deinit {
            teardownObservers()
        }

        // MARK: - Observers

        func setupObservers(pdfView: PDFView) {
            let center = NotificationCenter.default
            observers.append(
                center.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
                    self?.handlePageChanged()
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
                        self.updateScaleLimits(for: pdfView)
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
        }

        func teardownObservers() {
            pendingScaleUpdateWorkItem?.cancel()
            pendingScaleUpdateWorkItem = nil
            pendingPageTextWorkItem?.cancel()
            pendingPageTextWorkItem = nil
            pendingCommitWorkItems.values.forEach { $0.cancel() }
            pendingCommitWorkItems.removeAll()
            pendingSyncWorkItem?.cancel()
            pendingSyncWorkItem = nil
            pendingSyncPages.removeAll()
            let center = NotificationCenter.default
            observers.forEach { center.removeObserver($0) }
            observers.removeAll()
        }

        // MARK: - Document Lifecycle

        func loadDocument(node: DocumentNode, initialPage: Int) {
            flushAllPendingSaves()
            pendingSyncWorkItem?.cancel()
            pendingSyncWorkItem = nil
            pendingSyncPages.removeAll()
            detachAllToolPickers()

            overlayByPageIndex.removeAll()
            canvasByPageIndex.removeAll()
            pageIndexByCanvas.removeAll()
            cachedPageTextByIndex.removeAll()
            loadingPages.removeAll()
            dirtyPages.removeAll()
            parent.controller.activeCanvasView = nil

            currentDocumentKey = node.logicalKey
            currentFingerprint = node.contentFingerprint
            currentURL = node.url

            guard let pdfView else { return }
            let doc: PDFDocument?
            if let data = LibraryWatcher.coordinatedReadData(from: node.url) {
                doc = PDFDocument(data: data)
            } else {
                doc = PDFDocument(url: node.url)
            }

            if let doc, Thread.isMainThread {
                let outcome = MainActor.assumeIsolated {
                    DrawingStore.shared.realignAnnotationsIfNeeded(
                        documentKey: node.logicalKey,
                        pdfDocument: doc,
                        newFingerprint: node.contentFingerprint
                    )
                }
                if outcome.didUpdatePDF {
                    let count = outcome.realignedCount
                    DispatchQueue.main.async { [weak self] in
                        self?.parent.onPDFUpdated(count)
                    }
                }
            }

            // Guarantee overlay provider is set BEFORE assigning pdfView.document
            pdfView.pageOverlayViewProvider = self
            pdfView.document = doc

            if let scrollView = PDFPencilRepresentable.findPDFScrollView(in: pdfView) {
                PDFPencilRepresentable.configureScrollView(scrollView, pencilOnly: parent.pencilOnly)
            }

            let count = doc?.pageCount ?? 0
            let safeIndex = min(max(0, initialPage), max(0, count - 1))
            currentPageIndex = safeIndex
            lastRequestedPageIndex = initialPage

            let outline = doc.map { PDFOutlineNode.buildTree(from: $0) } ?? []
            parent.controller.outlineNodes = outline
            parent.controller.totalPages = count
            parent.controller.currentPageIndex = safeIndex
            parent.controller.documentToken = UUID()

            updateScaleLimits(for: pdfView)
            if let page = doc?.page(at: safeIndex) {
                pdfView.go(to: page)
            }

            notifyPageChanged()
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
            UIView.animate(withDuration: 0.25) {
                pdfView.scaleFactor = fitScale
            }
        }

        func needsScaleLimitsUpdate(for pdfView: PDFView) -> Bool {
            let size = pdfView.bounds.size
            guard size.width > 10, size.height > 10 else { return false }
            let sizeChanged = abs(size.width - lastScaleBoundsSize.width) > 1.0
                || abs(size.height - lastScaleBoundsSize.height) > 1.0
            return sizeChanged || lastScaleDisplayMode != pdfView.displayMode
        }

        func updateScaleLimits(for pdfView: PDFView) {
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }
            lastScaleBoundsSize = pdfView.bounds.size
            lastScaleDisplayMode = pdfView.displayMode
            let targetMin = min(6.0, max(0.5, fitScale * 0.75))
            if abs(pdfView.minScaleFactor - targetMin) > 0.001 {
                pdfView.minScaleFactor = targetMin
            }
            if abs(pdfView.maxScaleFactor - 6.0) > 0.001 {
                pdfView.maxScaleFactor = 6.0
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
                updateVisibleCanvasBackingScale(targetScale, in: pdfView)
                return
            }
            if abs(targetScale - lastAppliedBackingScale) < 0.15 {
                return
            }
            let workItem = DispatchWorkItem { [weak self, weak pdfView] in
                guard let self, let pdfView else { return }
                self.updateVisibleCanvasBackingScale(self.desiredBackingScale(for: pdfView), in: pdfView)
            }
            pendingScaleUpdateWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: workItem)
        }

        private func updateVisibleCanvasBackingScale(_ scale: CGFloat, in pdfView: PDFView) {
            lastAppliedBackingScale = scale
            guard let doc = pdfView.document else { return }
            let visibleIndices = Set(pdfView.visiblePages.compactMap { page -> Int? in
                let idx = doc.index(for: page)
                return idx == NSNotFound ? nil : idx
            })
            for idx in visibleIndices {
                if let canvas = canvasByPageIndex[idx] {
                    Self.applyCrispRendering(to: canvas, scale: scale)
                }
            }
        }

        private static func applyCrispRendering(to view: UIView, scale: CGFloat) {
            view.layer.shouldRasterize = false
            if abs(view.contentScaleFactor - scale) > 0.05 {
                view.contentScaleFactor = scale
            }
        }

        @objc func handleTwoFingerUndo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            performUndoOnCurrentPage()
        }

        @objc func handleThreeFingerRedo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            performRedoOnCurrentPage()
        }

        func performUndoOnCurrentPage() {
            if let overlay = overlayByPageIndex[currentPageIndex], overlay.performUndo() {
                dirtyPages.insert(currentPageIndex)
                scheduleDebouncedSave(forPageIndex: currentPageIndex)
                return
            }
            parent.controller.activeCanvasView?.undoManager?.undo()
        }

        func performRedoOnCurrentPage() {
            if let overlay = overlayByPageIndex[currentPageIndex], overlay.performRedo() {
                dirtyPages.insert(currentPageIndex)
                scheduleDebouncedSave(forPageIndex: currentPageIndex)
                return
            }
            parent.controller.activeCanvasView?.undoManager?.redo()
        }

        private func togglePenEraser() {
            if toolPicker.selectedTool is PKEraserTool {
                let restore = lastInkingTool ?? PKInkingTool(.pen, color: .label, width: 2.2)
                toolPicker.selectedTool = restore
                parent.controller.activeCanvasView?.tool = restore
                parent.controller.scratchCanvasView?.tool = restore
            } else {
                if let currentInk = toolPicker.selectedTool as? PKInkingTool {
                    lastInkingTool = currentInk
                }
                let eraser = PKEraserTool(.vector)
                toolPicker.selectedTool = eraser
                parent.controller.activeCanvasView?.tool = eraser
                parent.controller.scratchCanvasView?.tool = eraser
            }
        }

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            switch UIPencilInteraction.preferredTapAction {
            case .switchEraser, .switchPrevious, .ignore:
                if UIPencilInteraction.preferredTapAction != .ignore {
                    togglePenEraser()
                }
            case .showColorPalette:
                if let activeCanvas = parent.controller.activeCanvasView {
                    updateToolPickerVisibility(true, for: activeCanvas)
                }
            default:
                togglePenEraser()
            }
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            pencilInteractionDidTap(interaction)
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            guard squeeze.phase == .ended else { return }
            switch UIPencilInteraction.preferredSqueezeAction {
            case .switchEraser, .switchPrevious:
                togglePenEraser()
            case .showContextualPalette, .showInkAttributes:
                if let activeCanvas = parent.controller.activeCanvasView {
                    updateToolPickerVisibility(true, for: activeCanvas)
                }
            default:
                break
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let pdfView else { return }
            updateScaleLimits(for: pdfView)
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }

            let tapPoint = recognizer.location(in: pdfView)
            let isZoomedOut = pdfView.scaleFactor <= fitScale * 1.15
            let targetScale = isZoomedOut ? min(pdfView.maxScaleFactor, fitScale * 2.2) : fitScale

            let tappedPage = pdfView.page(for: tapPoint, nearest: true)
            let pagePoint = tappedPage.map { pdfView.convert(tapPoint, to: $0) }
            let scrollView = PDFPencilRepresentable.findPDFScrollView(in: pdfView)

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

        func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            guard let doc = view.document else { return nil }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return nil }

            let policy: PKCanvasViewDrawingPolicy = parent.pencilOnly ? .pencilOnly : .anyInput
            if let existing = overlayByPageIndex[pageIndex] {
                existing.applyDrawingPolicy(policy)
                return existing
            }

            let overlay = StudyOSPageOverlayView(frame: page.bounds(for: .cropBox))
            let canvasView = overlay.liveCanvas
            canvasView.delegate = self
            canvasView.tool = toolPicker.selectedTool
            canvasView.isRulerActive = toolPicker.isRulerActive
            overlay.applyDrawingPolicy(policy)

            overlayByPageIndex[pageIndex] = overlay
            canvasByPageIndex[pageIndex] = canvasView
            pageIndexByCanvas[ObjectIdentifier(canvasView)] = pageIndex
            return overlay
        }

        func pdfView(_ view: PDFView, willDisplayOverlayView overlayView: UIView, for page: PDFPage) {
            guard let overlay = overlayView as? StudyOSPageOverlayView,
                  let doc = view.document else {
                return
            }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return }

            let canvasView = overlay.liveCanvas
            overlayByPageIndex[pageIndex] = overlay
            canvasByPageIndex[pageIndex] = canvasView
            pageIndexByCanvas[ObjectIdentifier(canvasView)] = pageIndex
            overlay.applyDrawingPolicy(parent.pencilOnly ? .pencilOnly : .anyInput)

            let canvasID = ObjectIdentifier(canvasView)
            if !toolPickerAttachedCanvases.contains(canvasID) {
                toolPicker.addObserver(canvasView)
                toolPickerAttachedCanvases.insert(canvasID)
            }

            if !dirtyPages.contains(pageIndex) {
                loadingPages.insert(pageIndex)
                let loaded = loadDrawingSync(documentKey: currentDocumentKey, pageIndex: pageIndex)
                overlay.loadCommittedDrawing(loaded)
                loadingPages.remove(pageIndex)
            }
            let isEditTool = (toolPicker.selectedTool is PKEraserTool) || (toolPicker.selectedTool is PKLassoTool)
            overlay.setInteractiveEditMode(isEditTool)

            if pageIndex == currentPageIndex {
                parent.controller.activeCanvasView = canvasView
                if parent.showToolPicker {
                    updateToolPickerVisibility(true, for: canvasView)
                }
            }
        }

        func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
            guard let doc = view.document else { return }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return }
            if let overlay = overlayByPageIndex[pageIndex] {
                if overlay.commitPendingEdits() != nil {
                    dirtyPages.insert(pageIndex)
                }
            }
            flushSave(forPageIndex: pageIndex)

            // Evict overlays strictly outside a generous ±2 page buffer; never evict current or dirty pages.
            let visibleIndices = view.visiblePages.compactMap { p -> Int? in
                let idx = doc.index(for: p)
                return idx == NSNotFound ? nil : idx
            }
            let minVisible = (visibleIndices.min() ?? currentPageIndex) - 2
            let maxVisible = (visibleIndices.max() ?? currentPageIndex) + 2
            let keysToEvict = overlayByPageIndex.keys.filter { idx in
                idx != currentPageIndex && (idx < minVisible || idx > maxVisible) && !dirtyPages.contains(idx)
            }
            for idx in keysToEvict {
                pendingCommitWorkItems[idx]?.cancel()
                pendingCommitWorkItems.removeValue(forKey: idx)
                if let overlay = overlayByPageIndex.removeValue(forKey: idx) {
                    let canvas = overlay.liveCanvas
                    let canvasID = ObjectIdentifier(canvas)
                    canvasByPageIndex.removeValue(forKey: idx)
                    pageIndexByCanvas.removeValue(forKey: canvasID)
                    if toolPickerAttachedCanvases.contains(canvasID) {
                        toolPicker.removeObserver(canvas)
                        toolPickerAttachedCanvases.remove(canvasID)
                    }
                    if parent.controller.activeCanvasView === canvas {
                        parent.controller.activeCanvasView = nil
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
            let canvas = canvasByPageIndex[resolvedIndex]
            let drawing: PKDrawing
            if let overlay {
                drawing = overlay.combinedDrawing
            } else if let canvas {
                drawing = canvas.drawing
            } else if !currentDocumentKey.isEmpty {
                drawing = loadDrawingSync(documentKey: currentDocumentKey, pageIndex: resolvedIndex)
            } else {
                drawing = PKDrawing()
            }
            let canvasSize: CGSize
            if let canvas, canvas.bounds.width > 1, canvas.bounds.height > 1 {
                canvasSize = canvas.bounds.size
            } else {
                canvasSize = page.bounds(for: .cropBox).size
            }
            return GeminiBridge.renderAnnotatedPDFPage(
                page: page,
                drawing: drawing,
                canvasSize: canvasSize
            )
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
            } else if let canvas = canvasByPageIndex[pageIdx] {
                loadingPages.insert(pageIdx)
                canvas.drawing = PKDrawing()
                loadingPages.remove(pageIdx)
            }

            let key = currentDocumentKey
            guard !key.isEmpty else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    DrawingStore.shared.clearPage(documentKey: key, pageIndex: pageIdx)
                }
            } else {
                Task { @MainActor in
                    DrawingStore.shared.clearPage(documentKey: key, pageIndex: pageIdx)
                }
            }
        }

        // MARK: - Drawing Persistence (Debounced Per-Page)

        private func loadDrawingSync(documentKey: String, pageIndex: Int) -> PKDrawing {
            guard !documentKey.isEmpty, Thread.isMainThread else { return PKDrawing() }
            return MainActor.assumeIsolated {
                DrawingStore.shared.loadDrawing(documentKey: documentKey, pageIndex: pageIndex)
            }
        }

        private var lastImmediateSaveAt: TimeInterval = 0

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
                  let canvas = canvasByPageIndex[pageIndex] else {
                return
            }

            dirtyPages.remove(pageIndex)
            let drawing = overlayByPageIndex[pageIndex]?.combinedDrawing ?? canvas.drawing
            let key = currentDocumentKey
            let fp = currentFingerprint
            let anchorText = cachedPageTextByIndex[pageIndex] ?? ""
            let pdfURL = currentURL

            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    DrawingStore.shared.saveDrawing(
                        drawing,
                        documentKey: key,
                        pageIndex: pageIndex,
                        anchorText: anchorText,
                        contentFingerprint: fp,
                        pdfURL: pdfURL
                    )
                }
            } else {
                Task { @MainActor in
                    DrawingStore.shared.saveDrawing(
                        drawing,
                        documentKey: key,
                        pageIndex: pageIndex,
                        anchorText: anchorText,
                        contentFingerprint: fp,
                        pdfURL: pdfURL
                    )
                }
            }
            scheduleDebouncedSync(forPageIndex: pageIndex)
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
            parent.controller.onInkDirtyForSync?(pages)
        }

        func flushAllPendingSaves() {
            let pagesToFlush = dirtyPages.union(pendingSaveWorkItems.keys)
            for pageIndex in pagesToFlush {
                flushSave(forPageIndex: pageIndex)
            }
            pendingSaveWorkItems.values.forEach { $0.cancel() }
            pendingSaveWorkItems.removeAll()
        }

        // MARK: - Page Change & ToolPicker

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
                parent.controller.currentPageIndex = newIndex
                if let activeCanvas = canvasByPageIndex[newIndex] {
                    parent.controller.activeCanvasView = activeCanvas
                    if parent.showToolPicker {
                        updateToolPickerVisibility(true, for: activeCanvas)
                    }
                }
            }
            notifyPageChanged()
        }

        private func notifyPageChanged() {
            guard let pdfView,
                  let doc = pdfView.document else {
                parent.controller.currentPageIndex = 0
                parent.controller.totalPages = 0
                parent.onPageChanged(0, 0, "")
                return
            }
            let pageIdx = currentPageIndex
            let total = doc.pageCount
            parent.controller.currentPageIndex = pageIdx
            parent.controller.totalPages = total
            let cached = cachedPageTextByIndex[pageIdx] ?? ""
            parent.onPageChanged(pageIdx, total, cached)

            guard cached.isEmpty, let page = doc.page(at: pageIdx) else { return }
            pendingPageTextWorkItem?.cancel()
            let docKey = currentDocumentKey
            let work = DispatchWorkItem { [weak self] in
                let extracted = page.string ?? ""
                DispatchQueue.main.async {
                    guard let self, self.currentDocumentKey == docKey else { return }
                    self.cachedPageTextByIndex[pageIdx] = extracted
                    if self.currentPageIndex == pageIdx {
                        self.parent.onPageChanged(pageIdx, total, extracted)
                    }
                }
            }
            pendingPageTextWorkItem = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15, execute: work)
        }

        func applyDrawingPolicy(_ policy: PKCanvasViewDrawingPolicy) {
            for overlay in overlayByPageIndex.values {
                overlay.applyDrawingPolicy(policy)
            }
        }

        func updateToolPickerVisibility(_ visible: Bool, for canvasView: PKCanvasView) {
            let canvasID = ObjectIdentifier(canvasView)
            if !toolPickerAttachedCanvases.contains(canvasID) {
                toolPicker.addObserver(canvasView)
                toolPickerAttachedCanvases.insert(canvasID)
            }
            if visible {
                toolPicker.setVisible(true, forFirstResponder: canvasView)
                let scratchIsFocused = parent.controller.scratchCanvasView?.isFirstResponder == true
                if !scratchIsFocused && canvasView.window != nil && !canvasView.isFirstResponder {
                    canvasView.becomeFirstResponder()
                }
            } else {
                toolPicker.setVisible(false, forFirstResponder: canvasView)
            }
        }

        func detachAllToolPickers() {
            toolPicker.removeObserver(self)
            for canvas in canvasByPageIndex.values {
                toolPicker.setVisible(false, forFirstResponder: canvas)
                toolPicker.removeObserver(canvas)
            }
            toolPickerAttachedCanvases.removeAll()
        }

        // MARK: - PKToolPickerObserver

        func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
            let selected = toolPicker.selectedTool
            if let ink = selected as? PKInkingTool {
                lastInkingTool = ink
            }
            let isEditTool = (selected is PKEraserTool) || (selected is PKLassoTool)
            for (pageIndex, overlay) in overlayByPageIndex {
                let prevDirty = dirtyPages.contains(pageIndex)
                let beforeCount = overlay.combinedDrawing.strokes.count
                overlay.setInteractiveEditMode(isEditTool)
                if !isEditTool && (prevDirty || overlay.combinedDrawing.strokes.count != beforeCount) {
                    dirtyPages.insert(pageIndex)
                    scheduleDebouncedSave(forPageIndex: pageIndex)
                }
            }
            if let scratchCanvas = parent.controller.scratchCanvasView {
                scratchCanvas.tool = selected
            }
        }

        // MARK: - PKCanvasViewDelegate

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            guard let pageIndex = pageIndexByCanvas[ObjectIdentifier(canvasView)],
                  let overlay = overlayByPageIndex[pageIndex] else {
                return
            }
            parent.controller.activeCanvasView = canvasView
            pendingCommitWorkItems[pageIndex]?.cancel()
            pendingCommitWorkItems.removeValue(forKey: pageIndex)
            if canvasView.tool is PKEraserTool || canvasView.tool is PKLassoTool {
                overlay.setInteractiveEditMode(true)
            }
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            guard let pageIndex = pageIndexByCanvas[ObjectIdentifier(canvasView)],
                  !loadingPages.contains(pageIndex),
                  !currentDocumentKey.isEmpty else {
                return
            }
            let isEditTool = (canvasView.tool is PKEraserTool) || (canvasView.tool is PKLassoTool)
            scheduleCommit(forPageIndex: pageIndex, delay: isEditTool ? 0.28 : 0.08)
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard let pageIndex = pageIndexByCanvas[ObjectIdentifier(canvasView)],
                  !loadingPages.contains(pageIndex),
                  !currentDocumentKey.isEmpty else {
                return
            }
            if let overlay = overlayByPageIndex[pageIndex], overlay.isMutatingCanvasProgrammatically {
                return
            }
            dirtyPages.insert(pageIndex)
            scheduleCommit(forPageIndex: pageIndex, delay: 0.22)
            scheduleDebouncedSave(forPageIndex: pageIndex)
        }

        private func scheduleCommit(forPageIndex pageIndex: Int, delay: TimeInterval) {
            pendingCommitWorkItems[pageIndex]?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let overlay = self.overlayByPageIndex[pageIndex] else { return }
                self.pendingCommitWorkItems.removeValue(forKey: pageIndex)
                if overlay.commitPendingEdits() != nil {
                    self.dirtyPages.insert(pageIndex)
                    self.scheduleDebouncedSave(forPageIndex: pageIndex)
                }
            }
            pendingCommitWorkItems[pageIndex] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}

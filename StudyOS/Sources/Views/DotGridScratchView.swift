import PencilKit
import SwiftUI
import UIKit

/// Faint vector dot-grid background for handwriting-friendly study margins and scratch pages.
struct DotGridBackground: View {
    var spacing: CGFloat = 22
    var dotSize: CGFloat = 1.6

    var body: some View {
        Canvas { context, size in
            let color = Color.primary.opacity(0.16)
            var y = spacing * 0.5
            while y < size.height {
                var x = spacing * 0.5
                while x < size.width {
                    let rect = CGRect(x: x - dotSize * 0.5, y: y - dotSize * 0.5, width: dotSize, height: dotSize)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                    x += spacing
                }
                y += spacing
            }
        }
        .background(Color(.systemBackground))
        .allowsHitTesting(false)
    }
}

/// Reusable dot-grid PencilKit canvas backed by DrawingStore sidecar keys,
/// optionally synced to a shared PKToolPicker so left PDF and right scratchpad share one floating palette.
struct SidecarDotGridCanvas: UIViewRepresentable {
    let pencilOnly: Bool
    let loadKey: String
    var sharedToolPicker: PKToolPicker? = nil
    var showToolPicker: Bool = true
    let loadDrawing: () -> PKDrawing
    let saveDrawing: (PKDrawing) -> Void
    let onCanvasReady: ((PKCanvasView) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(saveDrawing: saveDrawing)
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isUserInteractionEnabled = true
        canvas.delaysContentTouches = false
        canvas.canCancelContentTouches = false
        canvas.delegate = context.coordinator
        canvas.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        Self.applyCrispRendering(to: canvas)

        if let picker = sharedToolPicker {
            context.coordinator.attach(to: picker, canvas: canvas, showToolPicker: showToolPicker)
        }

        let twoFingerUndo = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTwoFingerUndo(_:))
        )
        twoFingerUndo.numberOfTouchesRequired = 2
        twoFingerUndo.numberOfTapsRequired = 1
        twoFingerUndo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerUndo.cancelsTouchesInView = false
        if let pinch = canvas.pinchGestureRecognizer {
            twoFingerUndo.require(toFail: pinch)
        }
        canvas.addGestureRecognizer(twoFingerUndo)

        context.coordinator.currentKey = loadKey
        context.coordinator.isLoading = true
        canvas.drawing = loadDrawing()
        context.coordinator.isLoading = false
        DispatchQueue.main.async {
            onCanvasReady?(canvas)
        }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        let desiredPolicy: PKCanvasViewDrawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        if canvas.drawingPolicy != desiredPolicy {
            canvas.drawingPolicy = desiredPolicy
        }
        Self.applyCrispRendering(to: canvas)
        if context.coordinator.currentKey != loadKey {
            context.coordinator.flushPendingSave(canvas: canvas)
            context.coordinator.saveDrawing = saveDrawing
            context.coordinator.currentKey = loadKey
            context.coordinator.isLoading = true
            canvas.drawing = loadDrawing()
            canvas.undoManager?.removeAllActions()
            context.coordinator.isLoading = false
        } else {
            context.coordinator.saveDrawing = saveDrawing
        }
        context.coordinator.showToolPicker = showToolPicker

        if let picker = sharedToolPicker {
            if context.coordinator.attachedToolPicker !== picker {
                context.coordinator.detach(canvas: canvas)
                context.coordinator.attach(to: picker, canvas: canvas, showToolPicker: showToolPicker)
            } else {
                picker.setVisible(showToolPicker, forFirstResponder: canvas)
            }
        }
    }

    private static func applyCrispRendering(to canvas: PKCanvasView) {
        let scale = canvas.window?.screen.scale ?? max(2.0, canvas.traitCollection.displayScale)
        func applyLayer(_ layer: CALayer) {
            layer.shouldRasterize = false
            layer.drawsAsynchronously = false
            if abs(layer.contentsScale - scale) > 0.02 {
                layer.contentsScale = scale
                layer.setNeedsDisplay()
            }
            if let sublayers = layer.sublayers {
                for sublayer in sublayers {
                    applyLayer(sublayer)
                }
            }
        }
        func apply(_ view: UIView) {
            if abs(view.contentScaleFactor - scale) > 0.02 {
                view.contentScaleFactor = scale
                view.setNeedsDisplay()
            }
            applyLayer(view.layer)
            for subview in view.subviews {
                apply(subview)
            }
        }
        apply(canvas)
    }

    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        coordinator.flushPendingSave(canvas: canvas)
        coordinator.detach(canvas: canvas)
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate, PKToolPickerObserver {
        var currentKey: String = ""
        var isLoading = false
        var showToolPicker: Bool = true
        var saveDrawing: (PKDrawing) -> Void
        weak var attachedToolPicker: PKToolPicker?
        weak var attachedCanvas: PKCanvasView?
        private var pendingSaveWorkItem: DispatchWorkItem?
        private var hasPendingSave = false

        init(saveDrawing: @escaping (PKDrawing) -> Void) {
            self.saveDrawing = saveDrawing
        }

        func flushPendingSave(canvas: PKCanvasView) {
            pendingSaveWorkItem?.cancel()
            pendingSaveWorkItem = nil
            guard hasPendingSave, !isLoading else { return }
            hasPendingSave = false
            saveDrawing(canvas.drawing)
        }

        func attach(to picker: PKToolPicker, canvas: PKCanvasView, showToolPicker: Bool) {
            self.attachedToolPicker = picker
            self.attachedCanvas = canvas
            self.showToolPicker = showToolPicker
            picker.addObserver(canvas)
            picker.addObserver(self)
            canvas.tool = picker.selectedTool
            canvas.isRulerActive = picker.isRulerActive
            picker.setVisible(showToolPicker, forFirstResponder: canvas)
        }

        func detach(canvas: PKCanvasView) {
            if let picker = attachedToolPicker {
                picker.setVisible(false, forFirstResponder: canvas)
                picker.removeObserver(canvas)
                picker.removeObserver(self)
            }
            attachedToolPicker = nil
            attachedCanvas = nil
        }

        // Keep canvas tool & ruler in sync whenever the shared floating PKToolPicker changes
        func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
            guard let canvas = attachedCanvas else { return }
            canvas.tool = toolPicker.selectedTool
        }

        func toolPickerIsRulerActiveDidChange(_ toolPicker: PKToolPicker) {
            guard let canvas = attachedCanvas else { return }
            canvas.isRulerActive = toolPicker.isRulerActive
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            guard let picker = attachedToolPicker else { return }
            canvasView.tool = picker.selectedTool
            canvasView.isRulerActive = picker.isRulerActive
            picker.setVisible(showToolPicker, forFirstResponder: canvasView)
            if showToolPicker && canvasView.window != nil && !canvasView.isFirstResponder {
                canvasView.becomeFirstResponder()
            }
        }

        @objc func handleTwoFingerUndo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            attachedCanvas?.undoManager?.undo()
        }

        private var lastImmediateSaveAt: TimeInterval = 0

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isLoading else { return }
            hasPendingSave = true
            pendingSaveWorkItem?.cancel()
            let now = Date().timeIntervalSince1970
            let delay: TimeInterval = (now - lastImmediateSaveAt >= 1.2) ? 0.12 : 0.35
            let workItem = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView, self.hasPendingSave, !self.isLoading else { return }
                self.hasPendingSave = false
                self.pendingSaveWorkItem = nil
                self.lastImmediateSaveAt = Date().timeIntervalSince1970
                self.saveDrawing(canvasView.drawing)
            }
            pendingSaveWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }
    }
}

/// Right-side dual-pane dot-grid scratchpad notebook, completely decoupled from the left PDF's pageIndex
/// so users can browse other PDF pages while keeping their current draft page open.
/// Shares the left PDF's single floating PKToolPicker.
struct DualPaneScratchpadView: View {
    let documentKey: String
    let pencilOnly: Bool
    let showToolPicker: Bool
    let toolPicker: PKToolPicker
    let controller: PDFReaderController

    @State private var scratchPageIndex: Int = 0
    @State private var scratchPageTotal: Int = 1
    @State private var canvasRef: PKCanvasView?
    @State private var showClearConfirm: Bool = false

    private var currentLoadKey: String {
        "\(documentKey)_notebook_\(scratchPageIndex)"
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Full-bleed clean dot-grid writing surface (no harsh divider chrome)
            ZStack(alignment: .topLeading) {
                DotGridBackground(spacing: 22, dotSize: 1.6)
                SidecarDotGridCanvas(
                    pencilOnly: pencilOnly,
                    loadKey: currentLoadKey,
                    sharedToolPicker: toolPicker,
                    showToolPicker: showToolPicker,
                    loadDrawing: {
                        DrawingStore.shared.loadNotebookDrawing(
                            documentKey: documentKey,
                            pageIndex: scratchPageIndex
                        )
                    },
                    saveDrawing: { drawing in
                        DrawingStore.shared.saveNotebookDrawing(
                            drawing,
                            documentKey: documentKey,
                            pageIndex: scratchPageIndex
                        )
                    },
                    onCanvasReady: { canvas in
                        canvasRef = canvas
                        controller.scratchCanvasView = canvas
                    }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Ultra-minimal floating Liquid Glass capsule: < 1/N > + plus a compact overflow menu
            HStack(spacing: 4) {
                Button {
                    goToPage(scratchPageIndex - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 26)
                }
                .disabled(scratchPageIndex <= 0)
                .accessibilityLabel("上一页草稿")

                Text("\(scratchPageIndex + 1) / \(max(1, scratchPageTotal))")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .frame(minWidth: 38)

                Button {
                    goToPage(scratchPageIndex + 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 26)
                }
                .disabled(scratchPageIndex >= max(0, scratchPageTotal - 1))
                .accessibilityLabel("下一页草稿")

                Button {
                    addNewPage()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 26)
                }
                .accessibilityLabel("新增草稿页")

                Menu {
                    Button {
                        canvasRef?.undoManager?.undo()
                    } label: {
                        Label("撤销", systemImage: "arrow.uturn.backward")
                    }

                    Button {
                        canvasRef?.undoManager?.redo()
                    } label: {
                        Label("重做", systemImage: "arrow.uturn.forward")
                    }

                    Divider()

                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清空当前草稿页", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                        .frame(width: 24, height: 26)
                }
                .accessibilityLabel("更多草稿操作")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .studyOSGlassCapsule()
            .padding(.top, 10)
            .padding(.horizontal, 12)
        }
        .onAppear {
            controller.isScratchpadOpen = true
            refreshPageCount(resetToFirst: true)
        }
        .onDisappear {
            controller.isScratchpadOpen = false
            if let canvas = canvasRef {
                DrawingStore.shared.saveNotebookDrawing(
                    canvas.drawing,
                    documentKey: documentKey,
                    pageIndex: scratchPageIndex
                )
                toolPicker.setVisible(false, forFirstResponder: canvas)
                toolPicker.removeObserver(canvas)
                if controller.scratchCanvasView === canvas {
                    controller.scratchCanvasView = nil
                }
            }
        }
        .onChange(of: documentKey) { _, _ in
            refreshPageCount(resetToFirst: true)
        }
        .confirmationDialog("清空当前草稿页？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                canvasRef?.drawing = PKDrawing()
                canvasRef?.undoManager?.removeAllActions()
                DrawingStore.shared.saveNotebookDrawing(
                    PKDrawing(),
                    documentKey: documentKey,
                    pageIndex: scratchPageIndex
                )
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func refreshPageCount(resetToFirst: Bool) {
        let count = DrawingStore.shared.notebookPageCount(documentKey: documentKey)
        scratchPageTotal = max(1, count)
        if resetToFirst {
            scratchPageIndex = 0
        } else {
            scratchPageIndex = min(max(0, scratchPageIndex), scratchPageTotal - 1)
        }
        controller.scratchPageIndex = scratchPageIndex
        controller.scratchPageTotal = scratchPageTotal
    }

    private func goToPage(_ index: Int) {
        let clamped = min(max(0, index), max(0, scratchPageTotal - 1))
        guard clamped != scratchPageIndex else { return }
        if let canvas = canvasRef {
            DrawingStore.shared.saveNotebookDrawing(
                canvas.drawing,
                documentKey: documentKey,
                pageIndex: scratchPageIndex
            )
        }
        scratchPageIndex = clamped
        controller.scratchPageIndex = scratchPageIndex
    }

    private func addNewPage() {
        if let canvas = canvasRef {
            DrawingStore.shared.saveNotebookDrawing(
                canvas.drawing,
                documentKey: documentKey,
                pageIndex: scratchPageIndex
            )
        }
        let newIndex = DrawingStore.shared.addNotebookPage(documentKey: documentKey)
        scratchPageTotal = max(scratchPageTotal, newIndex + 1)
        scratchPageIndex = newIndex
        controller.scratchPageIndex = scratchPageIndex
        controller.scratchPageTotal = scratchPageTotal
    }
}

/// Standalone dot-grid scratch page using native NavigationStack + toolbar + PKToolPicker,
/// with multi-page navigation (prev/next/add) for the current anchor page.
struct ScratchPageSheetView: View {
    let scratchMeta: ScratchPageMeta
    let pencilOnly: Bool
    let onClose: () -> Void
    let onDelete: () -> Void

    @State private var currentMeta: ScratchPageMeta
    @State private var siblingPages: [ScratchPageMeta] = []
    @State private var canvasRef: PKCanvasView?
    @State private var toolPicker = PKToolPicker()
    @State private var showDeleteConfirm = false

    init(
        scratchMeta: ScratchPageMeta,
        pencilOnly: Bool,
        onClose: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.scratchMeta = scratchMeta
        self.pencilOnly = pencilOnly
        self.onClose = onClose
        self.onDelete = onDelete
        _currentMeta = State(initialValue: scratchMeta)
    }

    private var currentIndex: Int {
        siblingPages.firstIndex(where: { $0.id == currentMeta.id }) ?? 0
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DotGridBackground()
                    .ignoresSafeArea()

                SidecarDotGridCanvas(
                    pencilOnly: pencilOnly,
                    loadKey: "\(currentMeta.documentKey)_\(currentMeta.id)",
                    sharedToolPicker: toolPicker,
                    showToolPicker: true,
                    loadDrawing: {
                        DrawingStore.shared.loadScratchDrawing(documentKey: currentMeta.documentKey, scratchID: currentMeta.id)
                    },
                    saveDrawing: { drawing in
                        DrawingStore.shared.saveScratchDrawing(drawing, documentKey: currentMeta.documentKey, scratchID: currentMeta.id)
                    },
                    onCanvasReady: { canvas in
                        canvasRef = canvas
                        DispatchQueue.main.async {
                            if canvas.window != nil {
                                canvas.becomeFirstResponder()
                            }
                        }
                    }
                )
                .ignoresSafeArea()
            }
            .navigationTitle(currentMeta.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成", action: onClose)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        switchSibling(to: currentIndex - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(currentIndex <= 0)

                    Button {
                        switchSibling(to: currentIndex + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(currentIndex >= max(0, siblingPages.count - 1))

                    Button {
                        let added = DrawingStore.shared.addScratchPage(
                            documentKey: currentMeta.documentKey,
                            anchorPageIndex: currentMeta.anchorPageIndex
                        )
                        siblingPages = DrawingStore.shared.scratchPages(
                            for: currentMeta.documentKey,
                            anchorPageIndex: currentMeta.anchorPageIndex
                        )
                        currentMeta = added
                    } label: {
                        Image(systemName: "plus.rectangle.on.rectangle")
                    }

                    Button {
                        canvasRef?.undoManager?.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    Button {
                        canvasRef?.undoManager?.redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
        .onAppear {
            siblingPages = DrawingStore.shared.scratchPages(
                for: scratchMeta.documentKey,
                anchorPageIndex: scratchMeta.anchorPageIndex
            )
            if siblingPages.isEmpty {
                siblingPages = [scratchMeta]
            }
        }
        .confirmationDialog("删除此点阵草稿页？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                DrawingStore.shared.deleteScratchPage(id: currentMeta.id, documentKey: currentMeta.documentKey)
                let remaining = DrawingStore.shared.scratchPages(
                    for: currentMeta.documentKey,
                    anchorPageIndex: currentMeta.anchorPageIndex
                )
                if let next = remaining.first {
                    siblingPages = remaining
                    currentMeta = next
                } else {
                    onDelete()
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func switchSibling(to index: Int) {
        guard index >= 0, index < siblingPages.count else { return }
        currentMeta = siblingPages[index]
    }
}

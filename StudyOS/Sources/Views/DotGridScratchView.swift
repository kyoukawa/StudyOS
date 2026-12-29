@preconcurrency import PencilKit
import SwiftUI
import UIKit

/// Single-path batched vector dot-grid background for handwriting margins, scratch sheets, and StudyUI notes.
struct DotGridBackground: View {
    var spacing: CGFloat = 22
    var dotSize: CGFloat = 1.6
    var dotOpacity: Double = 0.14
    var backgroundColor: Color? = Color(.systemBackground)

    var body: some View {
        Canvas { context, size in
            guard spacing > 4, size.width > 0, size.height > 0 else { return }
            var path = Path()
            let half = dotSize * 0.5
            var y = spacing * 0.5
            while y < size.height {
                var x = spacing * 0.5
                while x < size.width {
                    path.addEllipse(in: CGRect(x: x - half, y: y - half, width: dotSize, height: dotSize))
                    x += spacing
                }
                y += spacing
            }
            context.fill(path, with: .color(Color.primary.opacity(dotOpacity)))
        }
        .background(backgroundColor ?? Color.clear)
        .allowsHitTesting(false)
    }
}

/// Unified reusable dot-grid PencilKit canvas backed by DrawingStore sidecar keys,
/// optionally synced to a shared PKToolPicker so left PDF and right inspector share one palette.
struct SidecarDotGridCanvas: UIViewRepresentable {
    let pencilOnly: Bool
    let loadKey: String
    var sharedToolPicker: PKToolPicker? = nil
    var showToolPicker: Bool = true
    var isScrollEnabled: Bool = false
    let loadDrawing: () -> PKDrawing
    let saveDrawing: (PKDrawing) -> Void
    var onCanvasReady: ((PKCanvasView) -> Void)? = nil
    var onDrawingChanged: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(saveDrawing: saveDrawing, onDrawingChanged: onDrawingChanged)
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isUserInteractionEnabled = true
        canvas.isScrollEnabled = isScrollEnabled
        canvas.bounces = isScrollEnabled
        canvas.bouncesZoom = false
        canvas.delaysContentTouches = false
        canvas.canCancelContentTouches = true
        canvas.delegate = context.coordinator
        canvas.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        Self.applyCrispRendering(to: canvas)

        if let picker = sharedToolPicker {
            context.coordinator.attach(to: picker, canvas: canvas, showToolPicker: showToolPicker)
        } else {
            canvas.tool = PKInkingTool(.pen, color: .label, width: 2.0)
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
        let initial = loadDrawing()
        canvas.drawing = initial
        context.coordinator.isLoading = false
        DispatchQueue.main.async {
            onCanvasReady?(canvas)
            onDrawingChanged?(!initial.strokes.isEmpty)
        }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        let desiredPolicy: PKCanvasViewDrawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        if canvas.drawingPolicy != desiredPolicy {
            canvas.drawingPolicy = desiredPolicy
        }
        Self.applyCrispRendering(to: canvas)
        context.coordinator.onDrawingChanged = onDrawingChanged

        if context.coordinator.currentKey != loadKey {
            context.coordinator.flushPendingSave(canvas: canvas)
            context.coordinator.saveDrawing = saveDrawing
            context.coordinator.currentKey = loadKey
            context.coordinator.isLoading = true
            let loaded = loadDrawing()
            canvas.drawing = loaded
            canvas.undoManager?.removeAllActions()
            context.coordinator.isLoading = false
            onDrawingChanged?(!loaded.strokes.isEmpty)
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
        } else if context.coordinator.attachedToolPicker != nil {
            context.coordinator.detach(canvas: canvas)
        }
    }

    private static func applyCrispRendering(to canvas: PKCanvasView) {
        let scale = min(3.0, max(2.0, canvas.window?.screen.scale ?? canvas.traitCollection.displayScale))
        canvas.layer.shouldRasterize = false
        if abs(canvas.contentScaleFactor - scale) > 0.05 {
            canvas.contentScaleFactor = scale
        }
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
        var onDrawingChanged: ((Bool) -> Void)?
        weak var attachedToolPicker: PKToolPicker?
        weak var attachedCanvas: PKCanvasView?
        private var pendingSaveWorkItem: DispatchWorkItem?
        private var hasPendingSave = false
        private var lastImmediateSaveAt: TimeInterval = 0

        init(saveDrawing: @escaping (PKDrawing) -> Void, onDrawingChanged: ((Bool) -> Void)?) {
            self.saveDrawing = saveDrawing
            self.onDrawingChanged = onDrawingChanged
        }

        func flushPendingSave(canvas: PKCanvasView) {
            pendingSaveWorkItem?.cancel()
            pendingSaveWorkItem = nil
            guard hasPendingSave, !isLoading else { return }
            hasPendingSave = false
            saveDrawing(canvas.drawing)
        }

        func attach(to picker: PKToolPicker, canvas: PKCanvasView, showToolPicker: Bool) {
            attachedToolPicker = picker
            attachedCanvas = canvas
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

        func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
            attachedCanvas?.tool = toolPicker.selectedTool
        }

        func toolPickerIsRulerActiveDidChange(_ toolPicker: PKToolPicker) {
            attachedCanvas?.isRulerActive = toolPicker.isRulerActive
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

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isLoading else { return }
            onDrawingChanged?(!canvasView.drawing.strokes.isEmpty)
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

/// Right-side independent dot-grid scratchpad notebook decoupled from the PDF page index.
struct DualPaneScratchpadView: View {
    let documentKey: String
    let pencilOnly: Bool
    let showToolPicker: Bool
    let toolPicker: PKToolPicker
    let controller: PDFReaderController
    var onClose: (() -> Void)? = nil

    @State private var scratchPageIndex: Int = 0
    @State private var scratchPageTotal: Int = 1
    @State private var canvasRef: PKCanvasView?
    @State private var showClearConfirm: Bool = false

    private var currentLoadKey: String {
        "\(documentKey)_notebook_\(scratchPageIndex)"
    }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack(alignment: .topLeading) {
                DotGridBackground(spacing: 22, dotSize: 1.5, dotOpacity: 0.14)
                SidecarDotGridCanvas(
                    pencilOnly: pencilOnly,
                    loadKey: currentLoadKey,
                    sharedToolPicker: toolPicker,
                    showToolPicker: showToolPicker,
                    loadDrawing: {
                        DrawingStore.shared.loadNotebookDrawing(documentKey: documentKey, pageIndex: scratchPageIndex)
                    },
                    saveDrawing: { drawing in
                        DrawingStore.shared.saveNotebookDrawing(drawing, documentKey: documentKey, pageIndex: scratchPageIndex)
                    },
                    onCanvasReady: { canvas in
                        canvasRef = canvas
                        controller.scratchCanvasView = canvas
                    }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 4) {
                Button { goToPage(scratchPageIndex - 1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .disabled(scratchPageIndex <= 0)
                .accessibilityLabel("上一页草稿")

                Text("\(scratchPageIndex + 1) / \(max(1, scratchPageTotal))")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.86))
                    .frame(minWidth: 40)

                Button { goToPage(scratchPageIndex + 1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .disabled(scratchPageIndex >= max(0, scratchPageTotal - 1))
                .accessibilityLabel("下一页草稿")

                Divider().frame(height: 14)

                Button { addNewPage() } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("新增草稿页")

                Menu {
                    Button { canvasRef?.undoManager?.undo() } label: {
                        Label("撤销", systemImage: "arrow.uturn.backward")
                    }
                    Button { canvasRef?.undoManager?.redo() } label: {
                        Label("重做", systemImage: "arrow.uturn.forward")
                    }
                    Divider()
                    Button(role: .destructive) { showClearConfirm = true } label: {
                        Label("清空当前草稿页", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                        .frame(width: 28, height: 30)
                }
                .accessibilityLabel("更多草稿操作")

                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 30)
                    }
                    .accessibilityLabel("收起草稿本")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .studyOSGlassCapsule(prominent: true)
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
                DrawingStore.shared.saveNotebookDrawing(canvas.drawing, documentKey: documentKey, pageIndex: scratchPageIndex)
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
                DrawingStore.shared.saveNotebookDrawing(PKDrawing(), documentKey: documentKey, pageIndex: scratchPageIndex)
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func refreshPageCount(resetToFirst: Bool) {
        let count = DrawingStore.shared.notebookPageCount(documentKey: documentKey)
        scratchPageTotal = max(1, count)
        scratchPageIndex = resetToFirst ? 0 : min(max(0, scratchPageIndex), scratchPageTotal - 1)
        controller.scratchPageIndex = scratchPageIndex
        controller.scratchPageTotal = scratchPageTotal
    }

    private func goToPage(_ index: Int) {
        let clamped = min(max(0, index), max(0, scratchPageTotal - 1))
        guard clamped != scratchPageIndex else { return }
        if let canvas = canvasRef {
            DrawingStore.shared.saveNotebookDrawing(canvas.drawing, documentKey: documentKey, pageIndex: scratchPageIndex)
        }
        scratchPageIndex = clamped
        controller.scratchPageIndex = scratchPageIndex
    }

    private func addNewPage() {
        if let canvas = canvasRef {
            DrawingStore.shared.saveNotebookDrawing(canvas.drawing, documentKey: documentKey, pageIndex: scratchPageIndex)
        }
        let newIndex = DrawingStore.shared.addNotebookPage(documentKey: documentKey)
        scratchPageTotal = max(scratchPageTotal, newIndex + 1)
        scratchPageIndex = newIndex
        controller.scratchPageIndex = scratchPageIndex
        controller.scratchPageTotal = scratchPageTotal
    }
}

/// Standalone dot-grid scratch page sheet with sibling navigation and unified Liquid Glass chrome.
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
                            if canvas.window != nil { canvas.becomeFirstResponder() }
                        }
                    }
                )
                .ignoresSafeArea()
            }
            .studyOSGlassSheetStyle()
            .navigationTitle(currentMeta.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成", action: onClose)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { switchSibling(to: currentIndex - 1) } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(currentIndex <= 0)

                    Button { switchSibling(to: currentIndex + 1) } label: {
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

                    Button { canvasRef?.undoManager?.undo() } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    Button { canvasRef?.undoManager?.redo() } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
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
            if siblingPages.isEmpty { siblingPages = [scratchMeta] }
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

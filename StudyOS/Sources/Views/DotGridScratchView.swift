import Combine
import SwiftUI
import UIKit

/// Single-path batched vector dot-grid background for handwriting margins and scratch sheets.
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

/// Four-template academic paper background rendered in a single batched vector pass.
struct PaperTemplateBackground: View {
    let template: ScratchPaperTemplate
    var spacing: CGFloat = 22
    var backgroundColor: Color? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var resolvedBackground: Color {
        backgroundColor ?? StudyDesign.paperSurface(colorScheme)
    }

    var body: some View {
        Group {
            switch template {
            case .dot:
                DotGridBackground(
                    spacing: spacing,
                    dotSize: 1.5,
                    dotOpacity: colorScheme == .dark ? 0.18 : 0.14,
                    backgroundColor: resolvedBackground
                )
            case .grid:
                Canvas { context, size in
                    guard spacing > 4, size.width > 0, size.height > 0 else { return }
                    var minorPath = Path()
                    var majorPath = Path()

                    var x: CGFloat = spacing
                    var col = 1
                    while x < size.width {
                        if col % 4 == 0 {
                            majorPath.move(to: CGPoint(x: x, y: 0))
                            majorPath.addLine(to: CGPoint(x: x, y: size.height))
                        } else {
                            minorPath.move(to: CGPoint(x: x, y: 0))
                            minorPath.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        x += spacing
                        col += 1
                    }

                    var y: CGFloat = spacing
                    var row = 1
                    while y < size.height {
                        if row % 4 == 0 {
                            majorPath.move(to: CGPoint(x: 0, y: y))
                            majorPath.addLine(to: CGPoint(x: size.width, y: y))
                        } else {
                            minorPath.move(to: CGPoint(x: 0, y: y))
                            minorPath.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        y += spacing
                        row += 1
                    }

                    let lineBase = StudyDesign.accent(colorScheme)
                    context.stroke(
                        minorPath,
                        with: .color(lineBase.opacity(colorScheme == .dark ? 0.14 : 0.10)),
                        lineWidth: 0.6
                    )
                    context.stroke(
                        majorPath,
                        with: .color(lineBase.opacity(colorScheme == .dark ? 0.26 : 0.20)),
                        lineWidth: 0.9
                    )
                }
                .background(resolvedBackground)
                .allowsHitTesting(false)
            case .ruled:
                Canvas { context, size in
                    guard size.width > 0, size.height > 0 else { return }
                    let lineStep: CGFloat = 28
                    let topMargin: CGFloat = 44
                    let cueColumnX: CGFloat = min(56, size.width * 0.16)

                    var ruledPath = Path()
                    var y = topMargin
                    while y < size.height {
                        ruledPath.move(to: CGPoint(x: 0, y: y))
                        ruledPath.addLine(to: CGPoint(x: size.width, y: y))
                        y += lineStep
                    }

                    var headerPath = Path()
                    headerPath.move(to: CGPoint(x: 0, y: topMargin))
                    headerPath.addLine(to: CGPoint(x: size.width, y: topMargin))

                    var cuePath = Path()
                    cuePath.move(to: CGPoint(x: cueColumnX, y: 0))
                    cuePath.addLine(to: CGPoint(x: cueColumnX, y: size.height))

                    context.stroke(
                        ruledPath,
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)),
                        lineWidth: 0.7
                    )
                    context.stroke(
                        headerPath,
                        with: .color(StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.30 : 0.22)),
                        lineWidth: 1.0
                    )
                    context.stroke(
                        cuePath,
                        with: .color(StudyDesign.danger.opacity(colorScheme == .dark ? 0.28 : 0.20)),
                        lineWidth: 0.85
                    )
                }
                .background(resolvedBackground)
                .allowsHitTesting(false)
            case .blank:
                resolvedBackground
                    .allowsHitTesting(false)
            }
        }
    }
}

private extension ScratchPaperTemplate {
    var storageKey: String {
        switch self {
        case .dot: return "dot"
        case .grid: return "grid"
        case .ruled: return "ruled"
        case .blank: return "blank"
        }
    }

    var systemImage: String {
        switch self {
        case .dot: return "circle.grid.3x3"
        case .grid: return "grid"
        case .ruled: return "line.3.horizontal"
        case .blank: return "rectangle"
        }
    }

    static func fromStored(_ raw: String) -> ScratchPaperTemplate {
        if let direct = ScratchPaperTemplate(rawValue: raw) {
            return direct
        }
        switch raw.lowercased() {
        case "dot": return .dot
        case "grid": return .grid
        case "ruled": return .ruled
        case "blank": return .blank
        default: return .dot
        }
    }
}

/// Hosts a zero-fade CATiledLayer committed ink layer with grouped marker underlay directly beneath
/// a 240Hz wet-ink StudyInkCanvasView.
final class SidecarInkHostView: UIView {
    let markerUnderlayView = UIView(frame: .zero)
    let tiledView = StudyOSInkTiledView(frame: .zero)
    let liveCanvas = StudyInkCanvasView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = true

        markerUnderlayView.backgroundColor = .clear
        markerUnderlayView.isOpaque = false
        markerUnderlayView.isUserInteractionEnabled = false
        markerUnderlayView.clipsToBounds = false
        markerUnderlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        markerUnderlayView.frame = bounds
        addSubview(markerUnderlayView)

        tiledView.backgroundColor = .clear
        tiledView.isOpaque = false
        tiledView.isUserInteractionEnabled = false
        tiledView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tiledView.frame = bounds
        tiledView.markerUnderlayLayer = markerUnderlayView.layer
        addSubview(tiledView)

        liveCanvas.backgroundColor = .clear
        liveCanvas.isOpaque = false
        liveCanvas.usesExternalCommittedLayer = true
        liveCanvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        liveCanvas.frame = bounds
        addSubview(liveCanvas)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        markerUnderlayView.frame = bounds
        tiledView.frame = bounds
        liveCanvas.frame = bounds
    }

    func loadDocument(_ doc: StudyInkDocument) {
        tiledView.updateDocument(doc, invalidateRect: nil)
        liveCanvas.loadDocument(doc, clearUndoStack: true)
    }

    func clearAll() {
        liveCanvas.clearAll()
        tiledView.updateDocument(StudyInkDocument(), invalidateRect: nil)
    }
}

/// Unified reusable custom vector ink canvas backed by DrawingStore sidecar keys,
/// driven directly by StudyInkToolStore using the native ink engine.
struct SidecarDotGridCanvas: UIViewRepresentable {
    let pencilOnly: Bool
    let loadKey: String
    var toolStore: StudyInkToolStore = .shared
    var reloadToken: Int = 0
    let loadDocument: () -> StudyInkDocument
    let saveDocument: (StudyInkDocument) -> Void
    var onCanvasReady: ((StudyInkCanvasView) -> Void)? = nil
    var onDocumentChanged: ((Bool) -> Void)? = nil
    var onUndoStateChanged: ((Bool, Bool) -> Void)? = nil
    var onExtractSelectionSnapshot: ((UIImage) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(saveDocument: saveDocument, onDocumentChanged: onDocumentChanged, onUndoStateChanged: onUndoStateChanged)
    }

    func makeUIView(context: Context) -> SidecarInkHostView {
        let hostView = SidecarInkHostView(frame: .zero)
        let canvas = hostView.liveCanvas
        canvas.applyDrawingPolicy(pencilOnly: pencilOnly)
        canvas.activeTool = toolStore.activeTool
        canvas.fountainPenTuning = toolStore.fountainPenTuning
        Self.applyCrispRendering(to: hostView)

        let twoFingerUndo = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTwoFingerUndo(_:))
        )
        twoFingerUndo.numberOfTouchesRequired = 2
        twoFingerUndo.numberOfTapsRequired = 1
        twoFingerUndo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerUndo.cancelsTouchesInView = false
        hostView.addGestureRecognizer(twoFingerUndo)

        let threeFingerRedo = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleThreeFingerRedo(_:))
        )
        threeFingerRedo.numberOfTouchesRequired = 3
        threeFingerRedo.numberOfTapsRequired = 1
        threeFingerRedo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        threeFingerRedo.cancelsTouchesInView = false
        hostView.addGestureRecognizer(threeFingerRedo)

        context.coordinator.hostView = hostView
        context.coordinator.currentKey = loadKey
        context.coordinator.lastReloadToken = reloadToken
        context.coordinator.bindToolStore(toolStore)

        canvas.onDocumentChanged = { [weak coordinator = context.coordinator, weak hostView] doc, dirtyRect in
            guard let coordinator, let hostView else { return }
            hostView.tiledView.updateDocument(doc, invalidateRect: dirtyRect)
            coordinator.handleDocumentChanged(doc)
        }
        canvas.onUndoStateChanged = { [weak coordinator = context.coordinator] canUndo, canRedo in
            coordinator?.onUndoStateChanged?(canUndo, canRedo)
        }
        canvas.onExtractSelectionSnapshot = { [weak coordinator = context.coordinator] image in
            coordinator?.onExtractSelectionSnapshot?(image)
        }
        context.coordinator.onExtractSelectionSnapshot = onExtractSelectionSnapshot

        context.coordinator.isLoading = true
        let initial = loadDocument()
        hostView.loadDocument(initial)
        context.coordinator.isLoading = false

        DispatchQueue.main.async {
            onCanvasReady?(canvas)
            onDocumentChanged?(!initial.isEmpty)
            onUndoStateChanged?(canvas.canUndo, canvas.canRedo)
        }
        return hostView
    }

    func updateUIView(_ hostView: SidecarInkHostView, context: Context) {
        let canvas = hostView.liveCanvas
        canvas.applyDrawingPolicy(pencilOnly: pencilOnly)
        Self.applyCrispRendering(to: hostView)

        context.coordinator.onDocumentChanged = onDocumentChanged
        context.coordinator.onUndoStateChanged = onUndoStateChanged
        context.coordinator.onExtractSelectionSnapshot = onExtractSelectionSnapshot
        context.coordinator.bindToolStore(toolStore)

        if context.coordinator.currentKey != loadKey || context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.flushPendingSave()
            context.coordinator.saveDocument = saveDocument
            context.coordinator.currentKey = loadKey
            context.coordinator.lastReloadToken = reloadToken
            context.coordinator.isLoading = true
            let loaded = loadDocument()
            hostView.loadDocument(loaded)
            context.coordinator.isLoading = false
            onDocumentChanged?(!loaded.isEmpty)
            onUndoStateChanged?(canvas.canUndo, canvas.canRedo)
        } else {
            context.coordinator.saveDocument = saveDocument
        }
    }

    private static func applyCrispRendering(to hostView: SidecarInkHostView) {
        let scale = min(3.0, max(2.0, hostView.window?.screen.scale ?? hostView.traitCollection.displayScale))
        hostView.tiledView.layer.shouldRasterize = false
        hostView.liveCanvas.layer.shouldRasterize = false
        if abs(hostView.tiledView.contentScaleFactor - scale) > 0.05 {
            hostView.tiledView.contentScaleFactor = scale
        }
        if abs(hostView.liveCanvas.contentScaleFactor - scale) > 0.05 {
            hostView.liveCanvas.contentScaleFactor = scale
        }
    }

    static func dismantleUIView(_ hostView: SidecarInkHostView, coordinator: Coordinator) {
        coordinator.flushPendingSave()
        coordinator.teardown()
    }

    final class Coordinator: NSObject {
        weak var hostView: SidecarInkHostView?
        var currentKey: String = ""
        var lastReloadToken: Int = 0
        var isLoading = false
        var saveDocument: (StudyInkDocument) -> Void
        var onDocumentChanged: ((Bool) -> Void)?
        var onUndoStateChanged: ((Bool, Bool) -> Void)?
        var onExtractSelectionSnapshot: ((UIImage) -> Void)?

        private var pendingSaveWorkItem: DispatchWorkItem?
        private var hasPendingSave = false
        private var lastImmediateSaveAt: TimeInterval = 0
        private var toolStoreCancellable: AnyCancellable?
        private weak var boundToolStore: StudyInkToolStore?

        init(
            saveDocument: @escaping (StudyInkDocument) -> Void,
            onDocumentChanged: ((Bool) -> Void)?,
            onUndoStateChanged: ((Bool, Bool) -> Void)?
        ) {
            self.saveDocument = saveDocument
            self.onDocumentChanged = onDocumentChanged
            self.onUndoStateChanged = onUndoStateChanged
        }

        deinit {
            teardown()
        }

        func bindToolStore(_ store: StudyInkToolStore) {
            guard boundToolStore !== store else { return }
            toolStoreCancellable?.cancel()
            boundToolStore = store
            MainActor.assumeIsolated {
                self.hostView?.liveCanvas.activeTool = store.activeTool
                self.hostView?.liveCanvas.fountainPenTuning = store.fountainPenTuning
                self.toolStoreCancellable = Publishers.CombineLatest(store.$activeTool, store.$fountainPenTuning)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] tool, tuning in
                        self?.hostView?.liveCanvas.activeTool = tool
                        self?.hostView?.liveCanvas.fountainPenTuning = tuning
                    }
            }
        }

        func teardown() {
            toolStoreCancellable?.cancel()
            toolStoreCancellable = nil
            boundToolStore = nil
            pendingSaveWorkItem?.cancel()
            pendingSaveWorkItem = nil
        }

        func flushPendingSave() {
            pendingSaveWorkItem?.cancel()
            pendingSaveWorkItem = nil
            guard hasPendingSave, !isLoading, let canvas = hostView?.liveCanvas else { return }
            hasPendingSave = false
            saveDocument(canvas.document)
        }

        func handleDocumentChanged(_ doc: StudyInkDocument) {
            guard !isLoading else { return }
            onDocumentChanged?(!doc.isEmpty)
            hasPendingSave = true
            pendingSaveWorkItem?.cancel()
            let now = Date().timeIntervalSince1970
            let delay: TimeInterval = (now - lastImmediateSaveAt >= 1.2) ? 0.12 : 0.35
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, self.hasPendingSave, !self.isLoading, let canvas = self.hostView?.liveCanvas else { return }
                self.hasPendingSave = false
                self.pendingSaveWorkItem = nil
                self.lastImmediateSaveAt = Date().timeIntervalSince1970
                self.saveDocument(canvas.document)
            }
            pendingSaveWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        @objc func handleTwoFingerUndo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let canvas = hostView?.liveCanvas else { return }
            if canvas.performUndo() {
                handleDocumentChanged(canvas.document)
            }
        }

        @objc func handleThreeFingerRedo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let canvas = hostView?.liveCanvas else { return }
            if canvas.performRedo() {
                handleDocumentChanged(canvas.document)
            }
        }
    }
}

private enum ScratchpadScope: String, CaseIterable, Identifiable {
    case notebook = "草稿本"
    case margin = "随页"

    var id: String { rawValue }
}

private struct SnippetPreviewItem: Identifiable {
    let fileName: String
    let image: UIImage
    var id: String { fileName }
}

/// Right-side 4-template vector scratchpad supporting both free notebook pages (`notebook_pN`)
/// and per-PDF-page side margins (`margin_p{currentPDFPageIndex}`), plus extracted lasso snippets.
struct DualPaneScratchpadView: View {
    let documentKey: String
    var currentPDFPageIndex: Int = 0
    let pencilOnly: Bool
    @ObservedObject var toolStore: StudyInkToolStore
    let controller: PDFReaderController
    var onClose: (() -> Void)? = nil
    var showsHeader: Bool = true
    var onReturnToDocument: (() -> Void)? = nil
    var onSwapPanes: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var scope: ScratchpadScope = .notebook
    @State private var paperTemplate: ScratchPaperTemplate = .dot
    @State private var scratchPageIndex: Int = 0
    @State private var scratchPageTotal: Int = 1
    @State private var canvasRef: StudyInkCanvasView?
    @State private var reloadToken: Int = 0
    @State private var showClearConfirm: Bool = false
    @State private var snippets: [SnippetPreviewItem] = []
    @State private var enlargedSnippet: SnippetPreviewItem?

    init(
        documentKey: String,
        currentPDFPageIndex: Int = 0,
        pencilOnly: Bool,
        toolStore: StudyInkToolStore = .shared,
        controller: PDFReaderController,
        onClose: (() -> Void)? = nil,
        showsHeader: Bool = true,
        onReturnToDocument: (() -> Void)? = nil,
        onSwapPanes: (() -> Void)? = nil
    ) {
        self.documentKey = documentKey
        self.currentPDFPageIndex = currentPDFPageIndex
        self.pencilOnly = pencilOnly
        self._toolStore = ObservedObject(wrappedValue: toolStore)
        self.controller = controller
        self.onClose = onClose
        self.showsHeader = showsHeader
        self.onReturnToDocument = onReturnToDocument
        self.onSwapPanes = onSwapPanes
    }

    private var currentLoadKey: String {
        switch scope {
        case .notebook:
            return "\(documentKey)_notebook_\(scratchPageIndex)"
        case .margin:
            return "\(documentKey)_margin_\(currentPDFPageIndex)"
        }
    }

    private var hasSnippets: Bool { !snippets.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader {
                headerBar
            }

            if hasSnippets {
                snippetReferenceStrip
            }

            ZStack(alignment: .bottom) {
                ZStack {
                    PaperTemplateBackground(template: paperTemplate)
                    SidecarDotGridCanvas(
                        pencilOnly: pencilOnly,
                        loadKey: currentLoadKey,
                        toolStore: toolStore,
                        reloadToken: reloadToken,
                        loadDocument: { loadCurrentDocument() },
                        saveDocument: { doc in saveCurrentDocument(doc) },
                        onCanvasReady: { canvas in
                            canvasRef = canvas
                            controller.scratchCanvasView = canvas
                        },
                        onUndoStateChanged: { canUndo, canRedo in
                            toolStore.canUndo = canUndo
                            toolStore.canRedo = canRedo
                        }
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if scope == .notebook {
                    notebookPaginationBar
                        .padding(.bottom, StudyDesign.spacingM)
                }
            }
        }
        .background(StudyDesign.paperSurface(colorScheme))
        .onAppear {
            controller.isScratchpadOpen = true
            loadTemplate()
            refreshPageCount(resetToFirst: true)
            refreshSnippets()
        }
        .onDisappear {
            controller.isScratchpadOpen = false
            if let canvas = canvasRef, controller.scratchCanvasView === canvas {
                controller.scratchCanvasView = nil
            }
        }
        .onChange(of: documentKey) { _, _ in
            loadTemplate()
            refreshPageCount(resetToFirst: true)
            refreshSnippets()
        }
        .onChange(of: currentPDFPageIndex) { _, _ in
            refreshSnippets()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("studyos.scratchSnippetsDidUpdate"))) { _ in
            refreshSnippets()
        }
        .confirmationDialog(
            scope == .notebook ? "清空当前草稿页？" : "清空 P.\(currentPDFPageIndex + 1) 随页批注？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                let empty = StudyInkDocument()
                canvasRef?.clearAll()
                saveCurrentDocument(empty)
                reloadToken &+= 1
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $enlargedSnippet) { item in
            NavigationStack {
                ZStack {
                    StudyDesign.paperSurface(colorScheme)
                        .ignoresSafeArea()
                    Image(uiImage: item.image)
                        .resizable()
                        .scaledToFit()
                        .padding(StudyDesign.spacingL)
                }
                .navigationTitle("提取切片")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { enlargedSnippet = nil }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            deleteSnippet(item.fileName)
                            enlargedSnippet = nil
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
            }
            .studyOSGlassSheetStyle()
        }
    }

    private var headerBar: some View {
        GeometryReader { geo in
            let isNarrow = geo.size.width < 430
            let isUltraNarrow = geo.size.width < 340

            HStack(spacing: isNarrow ? 2 : StudyDesign.spacingXS) {
                StudySegmentedPill(
                    items: ScratchpadScope.allCases,
                    selection: $scope,
                    title: { item in
                        if item == .margin {
                            return isNarrow ? "P.\(currentPDFPageIndex + 1)" : "随页 P.\(currentPDFPageIndex + 1)"
                        }
                        return isUltraNarrow ? "草稿" : item.rawValue
                    },
                    compact: true
                )
                .frame(maxWidth: isNarrow ? 150 : 210)
                .layoutPriority(1)

                Spacer(minLength: StudyDesign.spacingXS)

                if let onReturnToDocument {
                    Button(action: onReturnToDocument) {
                        if isNarrow {
                            Image(systemName: "doc.richtext")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.84))
                                .frame(width: 28, height: 28)
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.richtext")
                                    .font(.caption.weight(.semibold))
                                Text("回文稿")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.primary.opacity(0.86))
                            .padding(.horizontal, StudyDesign.spacingS)
                            .frame(height: 26)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(StudyDesign.mutedFill(colorScheme).opacity(0.72))
                            )
                            .fixedSize()
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("回文稿")
                }

                if !isUltraNarrow, let onSwapPanes {
                    if isNarrow {
                        Button(action: onSwapPanes) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.84))
                                .frame(width: 28, height: 28)
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("交换左右窗口")
                    } else {
                        StudyIconButton(
                            systemImage: "arrow.left.arrow.right",
                            accessibilityLabel: "交换左右窗口",
                            size: 28,
                            action: onSwapPanes
                        )
                    }
                }

                Menu {
                    ForEach(ScratchPaperTemplate.allCases) { tpl in
                        Button {
                            selectTemplate(tpl)
                        } label: {
                            Label(
                                tpl.rawValue,
                                systemImage: paperTemplate == tpl ? "checkmark" : tpl.systemImage
                            )
                        }
                    }
                } label: {
                    if isNarrow {
                        Image(systemName: paperTemplate.systemImage)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.86))
                            .frame(width: 30, height: 26)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(StudyDesign.mutedFill(colorScheme).opacity(0.72))
                            )
                            .frame(width: 30)
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .contentShape(Rectangle())
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: paperTemplate.systemImage)
                                .font(.caption.weight(.semibold))
                            Text(paperTemplate.rawValue)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.primary.opacity(0.86))
                        .padding(.horizontal, StudyDesign.spacingS)
                        .frame(height: 26)
                        .background(
                            Capsule(style: .continuous)
                                .fill(StudyDesign.mutedFill(colorScheme).opacity(0.72))
                        )
                        .fixedSize()
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                }
                .accessibilityLabel("切换纸张模板")

                Menu {
                    if isUltraNarrow, let onSwapPanes {
                        Button(action: onSwapPanes) {
                            Label("交换左右窗口", systemImage: "arrow.left.arrow.right")
                        }
                        Divider()
                    }
                    Button {
                        if let canvas = canvasRef, canvas.performUndo() {
                            saveCurrentDocument(canvas.document)
                        }
                    } label: {
                        Label("撤销", systemImage: "arrow.uturn.backward")
                    }
                    Button {
                        if let canvas = canvasRef, canvas.performRedo() {
                            saveCurrentDocument(canvas.document)
                        }
                    } label: {
                        Label("重做", systemImage: "arrow.uturn.forward")
                    }
                    Button {
                        refreshSnippets()
                    } label: {
                        Label("刷新参考切片", systemImage: "arrow.clockwise")
                    }
                    Divider()
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label(scope == .notebook ? "清空当前草稿页" : "清空随页批注", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.86))
                        .frame(minWidth: isNarrow ? 28 : StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多草稿操作")

                if let onClose {
                    if isNarrow {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.84))
                                .frame(width: 28, height: 28)
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("收起演算栏")
                    } else {
                        StudyIconButton(
                            systemImage: "xmark",
                            accessibilityLabel: "收起演算栏",
                            size: 28,
                            action: onClose
                        )
                    }
                }
            }
            .padding(.horizontal, StudyDesign.spacingS)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
        .frame(height: 36)
        .background(StudyDesign.elevatedSurface(colorScheme))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
        .zIndex(1)
    }

    private var snippetReferenceStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: StudyDesign.spacingS) {
                ForEach(snippets) { item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            enlargedSnippet = item
                        } label: {
                            Image(uiImage: item.image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 84, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                        .stroke(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看参考切片")

                        Button {
                            deleteSnippet(item.fileName)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.black.opacity(0.68))
                                .frame(minWidth: 28, minHeight: 28)
                                .contentShape(Rectangle())
                        }
                        .offset(x: 4, y: -4)
                        .accessibilityLabel("删除参考切片")
                    }
                }
            }
            .padding(.horizontal, StudyDesign.spacingM)
            .padding(.vertical, StudyDesign.spacingS)
        }
        .background(StudyDesign.elevatedSurface(colorScheme).opacity(0.82))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
    }

    private var notebookPaginationBar: some View {
        HStack(spacing: 2) {
            if scratchPageTotal > 1 {
                StudyIconButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: "上一页草稿",
                    size: 32,
                    action: { goToPage(scratchPageIndex - 1) }
                )
                .disabled(scratchPageIndex <= 0)
                .opacity(scratchPageIndex <= 0 ? 0.42 : 1.0)
            }

            Text("\(scratchPageIndex + 1) / \(max(1, scratchPageTotal))")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary.opacity(0.90))
                .frame(minWidth: scratchPageTotal > 1 ? 44 : 34)
                .padding(.leading, scratchPageTotal > 1 ? 0 : 8)

            if scratchPageTotal > 1 {
                StudyIconButton(
                    systemImage: "chevron.right",
                    accessibilityLabel: "下一页草稿",
                    size: 32,
                    action: { goToPage(scratchPageIndex + 1) }
                )
                .disabled(scratchPageIndex >= max(0, scratchPageTotal - 1))
                .opacity(scratchPageIndex >= max(0, scratchPageTotal - 1) ? 0.42 : 1.0)
            }

            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(width: StudyDesign.hairlineWidth, height: 18)
                .padding(.horizontal, 2)

            StudyIconButton(
                systemImage: "plus",
                accessibilityLabel: "新增草稿页",
                size: 32,
                action: { addNewPage() }
            )
        }
        .padding(.horizontal, 6)
        .frame(height: 38)
        .background(StudyDesign.elevatedSurface(colorScheme), in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.07), radius: 4, x: 0, y: 1)
    }

    private func loadCurrentDocument() -> StudyInkDocument {
        switch scope {
        case .notebook:
            return DrawingStore.shared.loadNotebookInkDocument(documentKey: documentKey, pageIndex: scratchPageIndex)
        case .margin:
            return DrawingStore.shared.loadMarginInkDocument(documentKey: documentKey, pageIndex: currentPDFPageIndex)
        }
    }

    private func saveCurrentDocument(_ doc: StudyInkDocument) {
        switch scope {
        case .notebook:
            DrawingStore.shared.saveNotebookInkDocument(doc, documentKey: documentKey, pageIndex: scratchPageIndex)
        case .margin:
            DrawingStore.shared.saveMarginInkDocument(doc, documentKey: documentKey, pageIndex: currentPDFPageIndex)
        }
    }

    private func flushCurrentCanvas() {
        guard let canvas = canvasRef else { return }
        saveCurrentDocument(canvas.document)
    }

    private func loadTemplate() {
        let raw = DrawingStore.shared.scratchTemplateRaw(for: documentKey)
        paperTemplate = ScratchPaperTemplate.fromStored(raw)
    }

    private func selectTemplate(_ template: ScratchPaperTemplate) {
        paperTemplate = template
        DrawingStore.shared.setScratchTemplateRaw(template.storageKey, for: documentKey)
    }

    private func refreshSnippets() {
        let loaded = DrawingStore.shared.loadSnippetImages(for: documentKey)
        snippets = loaded.map { SnippetPreviewItem(fileName: $0.fileName, image: $0.image) }
    }

    private func deleteSnippet(_ fileName: String) {
        DrawingStore.shared.deleteSnippetImage(documentKey: documentKey, fileName: fileName)
        snippets.removeAll { $0.fileName == fileName }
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
        flushCurrentCanvas()
        scratchPageIndex = clamped
        controller.scratchPageIndex = scratchPageIndex
    }

    private func addNewPage() {
        flushCurrentCanvas()
        let newIndex = DrawingStore.shared.addNotebookPage(documentKey: documentKey)
        scratchPageTotal = max(scratchPageTotal, newIndex + 1)
        scratchPageIndex = newIndex
        controller.scratchPageIndex = scratchPageIndex
        controller.scratchPageTotal = scratchPageTotal
    }
}

/// Standalone 4-template vector scratch page sheet using StudyInkCanvasView and StudyFloatingInkBar.
struct ScratchPageSheetView: View {
    let scratchMeta: ScratchPageMeta
    let pencilOnly: Bool
    @ObservedObject var toolStore: StudyInkToolStore
    let onClose: () -> Void
    let onDelete: () -> Void

    @State private var currentMeta: ScratchPageMeta
    @State private var siblingPages: [ScratchPageMeta] = []
    @State private var paperTemplate: ScratchPaperTemplate = .dot
    @State private var canvasRef: StudyInkCanvasView?
    @State private var showDeleteConfirm = false

    init(
        scratchMeta: ScratchPageMeta,
        pencilOnly: Bool,
        toolStore: StudyInkToolStore = .shared,
        onClose: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.scratchMeta = scratchMeta
        self.pencilOnly = pencilOnly
        self._toolStore = ObservedObject(wrappedValue: toolStore)
        self.onClose = onClose
        self.onDelete = onDelete
        _currentMeta = State(initialValue: scratchMeta)
    }

    private var currentIndex: Int {
        siblingPages.firstIndex(where: { $0.id == currentMeta.id }) ?? 0
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                PaperTemplateBackground(template: paperTemplate)
                    .ignoresSafeArea()

                SidecarDotGridCanvas(
                    pencilOnly: pencilOnly,
                    loadKey: "\(currentMeta.documentKey)_\(currentMeta.id)",
                    toolStore: toolStore,
                    loadDocument: {
                        DrawingStore.shared.loadScratchInkDocument(
                            documentKey: currentMeta.documentKey,
                            scratchID: currentMeta.id
                        )
                    },
                    saveDocument: { doc in
                        DrawingStore.shared.saveScratchInkDocument(
                            doc,
                            documentKey: currentMeta.documentKey,
                            scratchID: currentMeta.id
                        )
                    },
                    onCanvasReady: { canvas in
                        canvasRef = canvas
                    },
                    onUndoStateChanged: { canUndo, canRedo in
                        toolStore.canUndo = canUndo
                        toolStore.canRedo = canRedo
                    }
                )
                .ignoresSafeArea()

                StudyFloatingInkBar(
                    toolStore: toolStore,
                    compact: false,
                    onUndo: { performUndo() },
                    onRedo: { performRedo() }
                )
                .padding(.bottom, StudyDesign.spacingL)
            }
            .studyOSGlassSheetStyle()
            .navigationTitle(currentMeta.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成", action: onClose)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        ForEach(ScratchPaperTemplate.allCases) { tpl in
                            Button {
                                paperTemplate = tpl
                                DrawingStore.shared.setScratchTemplateRaw(
                                    tpl.storageKey,
                                    for: currentMeta.documentKey
                                )
                            } label: {
                                Label(
                                    tpl.rawValue,
                                    systemImage: paperTemplate == tpl ? "checkmark" : tpl.systemImage
                                )
                            }
                        }
                    } label: {
                        Image(systemName: paperTemplate.systemImage)
                    }
                    .accessibilityLabel("切换纸张模板")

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

                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
        .onAppear {
            let raw = DrawingStore.shared.scratchTemplateRaw(for: scratchMeta.documentKey)
            paperTemplate = ScratchPaperTemplate.fromStored(raw)
            siblingPages = DrawingStore.shared.scratchPages(
                for: scratchMeta.documentKey,
                anchorPageIndex: scratchMeta.anchorPageIndex
            )
            if siblingPages.isEmpty { siblingPages = [scratchMeta] }
        }
        .confirmationDialog("删除此草稿页？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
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

    private func performUndo() {
        guard let canvas = canvasRef, canvas.performUndo() else { return }
        DrawingStore.shared.saveScratchInkDocument(
            canvas.document,
            documentKey: currentMeta.documentKey,
            scratchID: currentMeta.id
        )
    }

    private func performRedo() {
        guard let canvas = canvasRef, canvas.performRedo() else { return }
        DrawingStore.shared.saveScratchInkDocument(
            canvas.document,
            documentKey: currentMeta.documentKey,
            scratchID: currentMeta.id
        )
    }

    private func switchSibling(to index: Int) {
        guard index >= 0, index < siblingPages.count else { return }
        currentMeta = siblingPages[index]
    }
}

import SwiftUI
import UIKit

/// Unified minimalist single-bar workspace with Zen Focus Mode and magnetic
/// 4-mode dual-column workbench (StudyUI Companion / Dual-PDF Compare / Pro Scratchpad / AI Copilot).
struct MainSplitView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject private var toolStore = StudyInkToolStore.shared

    @AppStorage("studyos.syncBackend") private var syncBackendRaw: String = StudySyncBackend.googleDrive.rawValue
    @AppStorage("studyos.backgroundAutoSync") private var backgroundAutoSync: Bool = true
    @AppStorage("studyos.inspectorSplitRatio") private var inspectorSplitRatio: Double = 0.50

    @StateObject private var pdfController = PDFReaderController()
    @StateObject private var htmlSnapshotController = HTMLSnapshotController()

    @State private var isSidebarPresented: Bool = false
    @State private var inspectorMode: WorkspaceInspectorMode = .none
    @State private var isSplitSwapped: Bool = false
    @State private var dragStartRatio: Double?
    @State private var lastSnappedDetent: Double?

    @State private var pencilOnly: Bool
    @State private var isChromeHidden: Bool = false
    @State private var showThumbnailBar: Bool = false

    @State private var showSettings: Bool = false
    @State private var showNavigatorSheet: Bool = false
    @State private var navigatorInitialTab: PDFNavigationTab = .outline
    @State private var showShiftPopover: Bool = false
    @State private var showFolderImporter: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var showClearConfirm: Bool = false
    @State private var showPairedTeXSource: Bool = false
    @State private var showInteractiveCardSheet: Bool = false
    @State private var pairedTeXContent: String = ""
    @State private var pairedTeXOutline: [TeXOutlineItem] = []

    @State private var sidebarTab: SidebarTab = .library
    @State private var editingBookmark: BookmarkItem?
    @State private var bookmarkNoteDraft: String = ""
    @State private var toastMessage: String?

#if DEBUG
    @State private var didApplyDebugScenario: Bool = false
#endif

    private static let snapDetents: [Double] = [0.38, 0.50, 0.62]
    private static let snapThreshold: Double = 0.025
    private static let inspectorModes: [WorkspaceInspectorMode] = [
        .companion, .comparePDF, .scratchpad, .copilot
    ]

    init(pencilOnlyDefault: Bool) {
        _pencilOnly = State(initialValue: pencilOnlyDefault)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationStack {
                VStack(spacing: 0) {
                    if !isChromeHidden {
                        UnifiedReaderTopBar(
                            pdfController: pdfController,
                            toolStore: toolStore,
                            isSidebarPresented: $isSidebarPresented,
                            inspectorMode: $inspectorMode,
                            showPairedTeXSource: showPairedTeXSource,
                            hasTeXOutline: !pairedTeXOutline.isEmpty,
                            pencilOnly: pencilOnly,
                            onShowNavigator: {
                                navigatorInitialTab = .outline
                                showNavigatorSheet = true
                            },
                            onToggleTeX: { showPairedTeXSource.toggle() },
                            onOpenScratchPage: { pdfController.openOrCreateScratchPage() },
                            onTogglePencilOnly: {
                                pencilOnly.toggle()
                                showToast(pencilOnly ? "已切换仅 Pencil 书写" : "已切换手指 + Pencil 书写")
                            },
                            onShowShiftPopover: { showShiftPopover = true },
                            onClearPage: { showClearConfirm = true },
                            onHideChrome: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                                    isChromeHidden = true
                                }
                            },
                            onManualSync: { Task { await triggerOneClickSync() } },
                            onShowSettings: { showSettings = true },
                            onCopyReference: { doc, intent, prev in
                                copyCurrentPageReference(for: doc, intent: intent, includePreviousPage: prev)
                            },
                            onCopyImage: copyCurrentPageImage,
                            onCopyTeXSection: copyCurrentTeXSection,
                            onShare: shareCurrentPage,
                            onCopyPromptTemplate: copyPromptTemplate,
                            onCopyText: copyCurrentPageText,
                            onCopyIUIPrompt: copyIUIPrompt,
                            onShowInteractiveCard: { showInteractiveCardSheet = true },
                            onShowToast: showToast
                        )
                    }

                    ZStack(alignment: .bottom) {
                        detailReader
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        ReaderChromeOverlay(
                            pdfController: pdfController,
                            toolStore: toolStore,
                            isChromeHidden: $isChromeHidden,
                            showThumbnailBar: showThumbnailBar,
                            showPairedTeXSource: showPairedTeXSource,
                            toastMessage: toastMessage
                        )
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
            }
            .statusBarHidden(isChromeHidden)

            if isSidebarPresented {
                Color.black.opacity(0.14)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            isSidebarPresented = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(40)

                FloatingSidebarView(
                    sidebarTab: $sidebarTab,
                    isPresented: $isSidebarPresented,
                    onShowSettings: { showSettings = true },
                    onShowFileImporter: { showFileImporter = true },
                    onShowFolderImporter: { showFolderImporter = true },
                    onEditBookmark: { item in
                        bookmarkNoteDraft = item.note
                        editingBookmark = item
                    },
                    onTriggerSync: { Task { await triggerOneClickSync() } }
                )
                .transition(.move(edge: .leading).combined(with: .opacity))
                .zIndex(41)
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showInteractiveCardSheet) {
            InteractiveCardSheet(documentTitle: workspaceStore.selectedDocument?.name ?? "StudyOS")
        }
        .sheet(isPresented: $showNavigatorSheet) {
            PDFUnifiedNavigationSheet(
                initialTab: navigatorInitialTab,
                document: pdfController.currentDocument,
                documentKey: workspaceStore.selectedDocument?.logicalKey ?? "",
                outlineNodes: pdfController.outlineNodes,
                texOutline: pairedTeXOutline,
                totalPages: workspaceStore.activeContext.totalPages,
                currentPageIndex: workspaceStore.activeContext.pageIndex,
                pdfController: pdfController,
                onSelectDestination: { pdfController.goToDestination($0) },
                onSelectPage: { pdfController.goToPage($0) },
                onDismiss: { showNavigatorSheet = false }
            )
        }
        .popover(isPresented: $showShiftPopover) {
            ShiftPagesPopover(onShift: shiftAnnotations)
        }
        .sheet(item: $editingBookmark) { item in
            BookmarkNoteSheet(
                item: item,
                noteText: $bookmarkNoteDraft,
                onSave: {
                    workspaceStore.updateBookmarkNote(id: item.id, note: bookmarkNoteDraft)
                    editingBookmark = nil
                },
                onCancel: { editingBookmark = nil }
            )
        }
        .confirmationDialog("清空当前页手写批注？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空本页", role: .destructive) { pdfController.clearPage() }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showFolderImporter) {
            FolderDocumentPicker(
                onPick: { url in showFolderImporter = false; workspaceStore.mountFolder(url: url) },
                onCancel: { showFolderImporter = false }
            )
        }
        .sheet(isPresented: $showFileImporter) {
            FileDocumentPicker(
                onPick: { url in
                    showFileImporter = false
                    Task { @MainActor in
                        do {
                            if let node = try await workspaceStore.importDocument(from: url) {
                                workspaceStore.openDocument(node)
                                showToast("已导入：\(node.name)")
                            }
                        } catch {
                            workspaceStore.errorBanner = "导入文件失败：\(error.localizedDescription)"
                        }
                    }
                },
                onCancel: { showFileImporter = false }
            )
        }
        .onAppear(perform: handleOnAppear)
        .onChange(of: scenePhase) { _, newPhase in handleScenePhase(newPhase) }
        .onChange(of: backgroundAutoSync) { _, enabled in
            if enabled {
                googleDriveSync.startNetworkMonitor(authService: googleDriveAuth, workspaceStore: workspaceStore)
            } else {
                googleDriveSync.stopNetworkMonitor()
            }
        }
        .onChange(of: googleDriveSync.isSyncing) { wasSyncing, isNow in
            if wasSyncing && !isNow && googleDriveSync.isManualSyncActive && googleDriveSync.errorMessage == nil {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    guard !googleDriveSync.isSyncing, googleDriveSync.errorMessage == nil else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        googleDriveSync.statusMessage = nil
                        googleDriveSync.isManualSyncActive = false
                    }
                }
            }
        }
        .onChange(of: workspaceStore.selectedDocument?.id) { _, _ in
            showPairedTeXSource = false
            loadPairedTeXIfNeeded()
            withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                isSidebarPresented = false
            }
        }
    }

    // MARK: - Detail Reader & Magnetic 4-Mode Dual-Column Workbench

    @ViewBuilder
    private var detailReader: some View {
        if let doc = workspaceStore.selectedDocument {
            if showPairedTeXSource, let texURL = doc.pairedTeXURL {
                PlainTextPreviewView(fileURL: texURL, kind: .latex) { content in
                    workspaceStore.updateContext(
                        pageIndex: workspaceStore.activeContext.pageIndex,
                        totalPages: workspaceStore.activeContext.totalPages,
                        activeTeXSnippet: String(content.prefix(2800))
                    )
                }
            } else {
                switch doc.kind {
                case .pdf:
                    pdfSplitWorkspace(for: doc)
                case .html:
                    HTMLReaderView(fileURL: doc.url, snapshotController: htmlSnapshotController) { extractedText in
                        workspaceStore.updateContext(pageIndex: 0, totalPages: 1, pageTextSnippet: extractedText)
                    }
                case .markdown, .latex:
                    PlainTextPreviewView(fileURL: doc.url, kind: doc.kind) { extractedText in
                        workspaceStore.updateContext(
                            pageIndex: 0,
                            totalPages: 1,
                            pageTextSnippet: extractedText,
                            activeTeXSnippet: doc.kind == .latex ? String(extractedText.prefix(2800)) : ""
                        )
                    }
                default:
                    ContentUnavailableView("暂不支持预览", systemImage: "doc.questionmark", description: Text(doc.name))
                }
            }
        } else {
            emptyLaunchWorkspace
        }
    }

    private func pdfSplitWorkspace(for doc: DocumentNode) -> some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let canSplit = totalWidth >= 680
            let showInspector = inspectorMode != .none && canSplit
            let clampedRatio = min(0.68, max(0.32, inspectorSplitRatio))
            let dividerWidth: CGFloat = 14
            let availableWidth = max(1, totalWidth - (showInspector ? dividerWidth : 0))
            let primaryWidth = showInspector ? availableWidth * clampedRatio : totalWidth
            let secondaryWidth = max(1, availableWidth - primaryWidth)

            HStack(spacing: 0) {
                if showInspector && isSplitSwapped {
                    inspectorPane(for: doc)
                        .frame(width: secondaryWidth)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .leading).combined(with: .opacity))

                    magneticDivider(totalWidth: availableWidth)
                        .frame(width: dividerWidth)
                        .frame(maxHeight: .infinity)
                }

                PDFAnnotatorView(
                    documentNode: doc,
                    controller: pdfController,
                    pencilOnly: $pencilOnly,
                    twoColumnDraft: .constant(false),
                    showToolPicker: .constant(false),
                    onPDFUpdated: { realignedCount in
                        showToast(realignedCount > 0 ? "已更新至新版 PDF · 批注已自动对齐" : "已加载新版 PDF")
                    },
                    toolStore: toolStore,
                    onExtractSelectionToScratchpad: { image in
                        handleExtractedSnippet(image, for: doc)
                    }
                )
                .frame(width: primaryWidth)
                .frame(maxHeight: .infinity)

                if showInspector && !isSplitSwapped {
                    magneticDivider(totalWidth: availableWidth)
                        .frame(width: dividerWidth)
                        .frame(maxHeight: .infinity)

                    inspectorPane(for: doc)
                        .frame(width: secondaryWidth)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .coordinateSpace(name: "splitWorkspace")
        }
    }

    private func magneticDivider(totalWidth: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(StudyDesign.paperSurface(colorScheme))
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(width: StudyDesign.hairlineWidth)
            Capsule(style: .continuous)
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 4, height: 42)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("splitWorkspace"))
                .onChanged { value in
                    if dragStartRatio == nil {
                        dragStartRatio = min(0.68, max(0.32, inspectorSplitRatio))
                    }
                    let base = dragStartRatio ?? 0.50
                    let signedTranslation = isSplitSwapped ? -value.translation.width : value.translation.width
                    let rawRatio = min(0.68, max(0.32, base + Double(signedTranslation / max(1, totalWidth))))

                    if let detent = Self.snapDetents.first(where: { abs(rawRatio - $0) <= Self.snapThreshold }) {
                        if lastSnappedDetent != detent {
                            lastSnappedDetent = detent
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                        inspectorSplitRatio = detent
                    } else {
                        lastSnappedDetent = nil
                        inspectorSplitRatio = rawRatio
                    }
                }
                .onEnded { _ in
                    dragStartRatio = nil
                    lastSnappedDetent = nil
                }
        )
        .onTapGesture(count: 2) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                inspectorSplitRatio = 0.50
            }
            showToast("已重置 50:50 分栏")
        }
        .accessibilityLabel("拖动调整分栏比例，双击恢复 50 比 50")
    }

    private func inspectorPane(for doc: DocumentNode) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: StudyDesign.spacingXS) {
                StudySegmentedPill(
                    items: Self.inspectorModes,
                    selection: $inspectorMode,
                    title: { $0.title }
                )

                Spacer(minLength: StudyDesign.spacingXS)

                StudyIconButton(
                    systemImage: "arrow.left.arrow.right",
                    isActive: isSplitSwapped,
                    accessibilityLabel: "交换左右分栏",
                    size: 32
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        isSplitSwapped.toggle()
                    }
                }

                StudyIconButton(
                    systemImage: "xmark",
                    accessibilityLabel: "收起分栏",
                    size: 32
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                        inspectorMode = .none
                    }
                }
            }
            .padding(.horizontal, StudyDesign.spacingS)
            .padding(.vertical, StudyDesign.spacingXS)
            .background(StudyDesign.elevatedSurface(colorScheme))

            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)

            switch inspectorMode {
            case .companion:
                StudyUIInlineCompanionView(
                    documentNode: doc,
                    pageIndex: workspaceStore.activeContext.pageIndex,
                    pageTextSnippet: workspaceStore.activeContext.pageTextSnippet,
                    pairedTeXSnippet: workspaceStore.activeContext.activeTeXSnippet,
                    pencilOnly: pencilOnly,
                    mountedRootURL: workspaceStore.mountedFolderURL,
                    onJumpToPage: { targetPage in
                        pdfController.goToPage(targetPage)
                    },
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            inspectorMode = .none
                        }
                    }
                )
            case .comparePDF:
                DualReferencePDFView(
                    primaryDocument: doc,
                    primaryPageIndex: workspaceStore.activeContext.pageIndex,
                    openTabs: workspaceStore.openTabs,
                    recents: workspaceStore.recents,
                    rootNodes: workspaceStore.rootNodes,
                    pencilOnly: $pencilOnly,
                    toolStore: toolStore,
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            inspectorMode = .none
                        }
                    }
                )
            case .scratchpad:
                DualPaneScratchpadView(
                    documentKey: doc.logicalKey,
                    currentPDFPageIndex: workspaceStore.activeContext.pageIndex,
                    pencilOnly: pencilOnly,
                    toolStore: toolStore,
                    controller: pdfController,
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            inspectorMode = .none
                        }
                    }
                )
            case .copilot:
                AICopilotDrawer(
                    showsHeader: false,
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            inspectorMode = .none
                        }
                    },
                    onOpenSettings: { showSettings = true },
                    onCopyCurrentPageImage: copyCurrentPageImage,
                    onCopyCurrentPageText: copyCurrentPageText,
                    onCopyPromptTemplate: copyPromptTemplate,
                    onShareCurrentPage: shareCurrentPage,
                    onJumpToBookmarks: {
                        sidebarTab = .bookmarks
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                            isSidebarPresented = true
                        }
                    }
                )
            case .none:
                EmptyView()
            }
        }
        .background(StudyDesign.elevatedSurface(colorScheme))
    }

    // MARK: - Welcome Workspace

    private var emptyLaunchWorkspace: some View {
        ZStack {
            StudyOSGlassCanvasBackground()
            VStack(spacing: StudyDesign.spacingXL) {
                VStack(spacing: StudyDesign.spacingM) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(StudyDesign.accent(colorScheme))
                        .frame(width: 76, height: 76)
                        .background(
                            StudyDesign.accent(colorScheme).opacity(0.10),
                            in: RoundedRectangle(cornerRadius: StudyDesign.panelRadius, style: .continuous)
                        )
                    Text("StudyOS 工作台")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("240Hz 自研矢量笔迹、双 PDF 跨页对照、4 模板演算草稿与交互学案一体化。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                HStack(spacing: StudyDesign.spacingM) {
                    Button { showFolderImporter = true } label: {
                        Label("挂载资料库", systemImage: "folder.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, StudyDesign.spacingL)
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(StudyDesign.accent(colorScheme))

                    Button { showFileImporter = true } label: {
                        Label("导入文件", systemImage: "plus")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, StudyDesign.spacingL)
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)

                    Button { showSettings = true } label: {
                        Label("设置", systemImage: "gearshape")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, StudyDesign.spacingM)
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }

                if !workspaceStore.recents.isEmpty {
                    VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
                        Text("最近打开")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: StudyDesign.spacingS)], spacing: StudyDesign.spacingS) {
                            ForEach(workspaceStore.recents.prefix(4)) { entry in
                                Button { workspaceStore.openRecent(entry) } label: {
                                    HStack(spacing: StudyDesign.spacingS) {
                                        Image(systemName: (DocumentKind(rawValue: entry.kindRaw) ?? .other).iconName)
                                            .foregroundStyle(StudyDesign.accent(colorScheme))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("第 \(entry.lastPageIndex + 1) 页")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(StudyDesign.spacingM)
                                    .frame(minHeight: StudyDesign.minTapTarget)
                                    .background(StudyOSGlassListRowSurface())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxWidth: 520)
                }
            }
            .padding(36)
            .studyOSGlassCard(cornerRadius: StudyDesign.panelRadius, prominent: true)
            .padding(StudyDesign.spacingXL)
        }
    }

    // MARK: - Actions & Lifecycle

    private func handleExtractedSnippet(_ image: UIImage, for doc: DocumentNode) {
        let savedFileName = DrawingStore.shared.saveSnippetImage(
            image,
            documentKey: doc.logicalKey,
            sourcePageIndex: max(0, workspaceStore.activeContext.pageIndex)
        )
        if savedFileName != nil {
            NotificationCenter.default.post(name: Notification.Name("studyos.scratchSnippetsDidUpdate"), object: nil)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                inspectorMode = .scratchpad
            }
            showToast("已摘录至演算草稿本")
        } else {
            showToast("摘录保存失败，请重试")
        }
    }

    private func handleOnAppear() {
        if workspaceStore.selectedDocument == nil, let recent = workspaceStore.recents.first {
            workspaceStore.openRecent(recent)
        }
        pdfController.onInkDirtyForSync = { dirtyPages in
            guard backgroundAutoSync,
                  googleDriveAuth.isSignedIn,
                  !googleDriveSync.isSyncing,
                  let doc = workspaceStore.selectedDocument,
                  doc.kind == .pdf,
                  !dirtyPages.isEmpty else { return }
            Task { @MainActor in
                await googleDriveSync.uploadSingleDocumentInk(
                    for: doc,
                    authService: googleDriveAuth,
                    targetPageIndices: dirtyPages
                )
            }
        }
        if backgroundAutoSync {
            googleDriveSync.startNetworkMonitor(authService: googleDriveAuth, workspaceStore: workspaceStore)
            if googleDriveAuth.isSignedIn && !googleDriveSync.isSyncing {
                Task { @MainActor in
                    await googleDriveSync.performSilentDeltaSync(authService: googleDriveAuth, workspaceStore: workspaceStore)
                }
            }
        }
#if DEBUG
        applyDebugLaunchScenarioIfNeeded()
#endif
    }

    private func handleScenePhase(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            workspaceStore.rescanWorkspace()
            if backgroundAutoSync && googleDriveAuth.isSignedIn && !googleDriveSync.isSyncing {
                Task { @MainActor in
                    await googleDriveSync.performSilentDeltaSync(authService: googleDriveAuth, workspaceStore: workspaceStore)
                }
            } else if googleDriveAuth.isSignedIn && !OfflineUploadQueue.shared.isEmpty && !googleDriveSync.isSyncing {
                Task { @MainActor in
                    await googleDriveSync.drainOfflineQueue(authService: googleDriveAuth, workspaceStore: workspaceStore)
                }
            }
        case .inactive, .background:
            pdfController.flushPendingSaves()
            DrawingStore.shared.flushMetadataImmediately()
            if backgroundAutoSync,
               googleDriveAuth.isSignedIn,
               let doc = workspaceStore.selectedDocument,
               doc.kind == .pdf {
                let currentPage = max(0, workspaceStore.activeContext.pageIndex)
                OfflineUploadQueue.shared.enqueue(relativePath: doc.relativePath, pageIndices: [currentPage], notebookIndices: nil)
                Task { @MainActor in
                    await googleDriveSync.uploadSingleDocumentInk(for: doc, authService: googleDriveAuth, targetPageIndices: [currentPage])
                }
            }
        @unknown default:
            break
        }
    }

    private func shiftAnnotations(delta: Int) {
        guard let doc = workspaceStore.selectedDocument else { return }
        let total = max(1, workspaceStore.activeContext.totalPages)
        DrawingStore.shared.shiftAllPages(documentKey: doc.logicalKey, delta: delta, pageCount: total)
        pdfController.reloadDocument()
        showShiftPopover = false
        showToast(delta > 0 ? "批注已后移 1 页" : "批注已前移 1 页")
    }

    private func loadPairedTeXIfNeeded() {
        pairedTeXContent = ""
        pairedTeXOutline = []
        guard let doc = workspaceStore.selectedDocument,
              let texURL = doc.pairedTeXURL ?? (doc.kind == .latex ? doc.url : nil),
              let data = LibraryWatcher.coordinatedReadData(from: texURL),
              let source = String(data: data, encoding: .utf8) else { return }
        pairedTeXContent = source
        pairedTeXOutline = TeXParser.parseOutline(from: source)
    }

    private func copyCurrentTeXSection() {
        if pairedTeXContent.isEmpty { loadPairedTeXIfNeeded() }
        guard !pairedTeXContent.isEmpty else { showToast("未找到配对 .tex 源码"); return }
        let ctx = workspaceStore.activeContext
        let frac = ctx.totalPages > 0 ? Double(ctx.pageIndex) / Double(max(1, ctx.totalPages)) : 0.0
        let snippet = TeXParser.extractSectionSnippet(from: pairedTeXContent, matchingPageText: ctx.effectiveSnippet, fallbackFraction: frac)
        GeminiBridge.copyTextToPasteboard("【\(ctx.documentTitle) · \(ctx.pageLabel) · LaTeX 源码】\n请结合以下源码讲解核心思路或生成变式：\n\n```latex\n\(snippet)\n```")
        showToast("已复制章节 .tex 源码")
    }

    private func copyCurrentPageReference(for doc: DocumentNode, intent: String? = nil, includePreviousPage: Bool = false) {
        let ctx = workspaceStore.activeContext
        let ref: String
        if doc.kind == .pdf {
            let page = max(1, ctx.pageIndex + 1)
            let total = max(1, ctx.totalPages)
            var refBody = includePreviousPage && page > 1
                ? "\(doc.relativePath) 第 \(page - 1)–\(page)/\(total) 页"
                : "\(doc.relativePath) 第 \(page)/\(total) 页"
            if pdfController.isScratchpadOpen {
                refBody += " | 草稿 \(max(1, pdfController.scratchPageIndex + 1))/\(max(1, pdfController.scratchPageTotal))"
            }
            if let intent, !intent.isEmpty { refBody += " \(intent)" }
            ref = refBody
        } else {
            ref = doc.relativePath
        }
        GeminiBridge.copyTextToPasteboard(ref)
        if doc.kind == .pdf {
            pdfController.flushPendingSaves()
            if googleDriveAuth.isSignedIn {
                showToast("已复制位置，正在快速同步笔迹…")
                Task { @MainActor in
                    let targetPages: Set<Int> = (includePreviousPage && ctx.pageIndex > 0) ? [ctx.pageIndex - 1, ctx.pageIndex] : [max(0, ctx.pageIndex)]
                    let targetNotebook: Set<Int>? = pdfController.isScratchpadOpen ? [max(0, pdfController.scratchPageIndex)] : nil
                    let outcome = await googleDriveSync.uploadSingleDocumentInkWithTimeout(
                        for: doc,
                        authService: googleDriveAuth,
                        targetPageIndices: targetPages,
                        targetNotebookIndices: targetNotebook,
                        timeoutSeconds: 5.0
                    )
                    switch outcome {
                    case .uploaded: showToast("已复制位置并同步笔迹：\(ref)")
                    case .skipped: showToast("已复制（笔迹已是最新）：\(ref)")
                    case .timedOut: showToast("已复制位置，同步超时转为后台继续")
                    case .failed: showToast("已复制位置，笔迹同步失败，稍后重试")
                    }
                }
                return
            }
        }
        showToast("已复制：\(ref)")
    }

    private func copyCurrentPageImage() {
        guard let doc = workspaceStore.selectedDocument else { return }
        switch doc.kind {
        case .pdf:
            if let image = pdfController.renderCurrentPageSnapshot() {
                GeminiBridge.copyImageToPasteboard(image)
                showToast("已复制当前页，粘贴到 Gemini 即可")
            } else {
                showToast("生成页图失败")
            }
        case .html:
            htmlSnapshotController.captureSnapshot { image in
                if let image { GeminiBridge.copyImageToPasteboard(image); showToast("已复制当前页截图") }
                else { copyCurrentPageText() }
            }
        default:
            copyCurrentPageText()
        }
    }

    private func copyCurrentPageText() {
        let text = workspaceStore.activeContext.effectiveSnippet
        guard !text.isEmpty else { showToast("当前页暂无可复制文本"); return }
        GeminiBridge.copyTextToPasteboard(text)
        showToast("已复制当前页文字")
    }

    private func copyPromptTemplate() {
        let ctx = workspaceStore.activeContext
        GeminiBridge.copyTextToPasteboard(
            GeminiBridge.buildPromptTemplate(
                documentTitle: ctx.documentTitle,
                pageLabel: ctx.pageLabel,
                snippet: ctx.effectiveSnippet
            )
        )
        showToast("已复制提问模板")
    }

    private func copyIUIPrompt() {
        let ctx = workspaceStore.activeContext
        GeminiBridge.copyTextToPasteboard(
            GeminiBridge.buildIUIPrompt(
                documentTitle: ctx.documentTitle,
                pageLabel: ctx.pageLabel,
                snippet: ctx.effectiveSnippet
            )
        )
        showToast("已复制 IUI 讲解 Prompt")
    }

    private func shareCurrentPage() {
        guard let doc = workspaceStore.selectedDocument else { return }
        let ctx = workspaceStore.activeContext
        let prompt = GeminiBridge.buildPromptTemplate(
            documentTitle: ctx.documentTitle,
            pageLabel: ctx.pageLabel,
            snippet: ctx.effectiveSnippet
        )
        switch doc.kind {
        case .pdf:
            var items: [Any] = []
            if let image = pdfController.renderCurrentPageSnapshot() { items.append(image) }
            items.append(prompt)
            GeminiBridge.presentShareSheet(items: items)
        case .html:
            htmlSnapshotController.captureSnapshot { image in
                var items: [Any] = []
                if let image { items.append(image) }
                items.append(prompt)
                GeminiBridge.presentShareSheet(items: items)
            }
        default:
            GeminiBridge.presentShareSheet(items: [prompt])
        }
    }

    private func showToast(_ message: String) {
        withAnimation(.easeOut(duration: 0.18)) { toastMessage = message }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastMessage == message {
                withAnimation(.easeIn(duration: 0.18)) { toastMessage = nil }
            }
        }
    }

    private func triggerOneClickSync() async {
        let backend = StudySyncBackend(rawValue: syncBackendRaw) ?? .googleDrive
        switch backend {
        case .googleDrive:
            if googleDriveAuth.isSignedIn {
                await googleDriveSync.sync(authService: googleDriveAuth, workspaceStore: workspaceStore, isManual: true)
            } else if !kbSyncService.serverURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await kbSyncService.sync(workspaceStore: workspaceStore)
            } else {
                workspaceStore.errorBanner = "尚未登录 Google Drive，请先在设置中授权登录 Google Drive，或切换至「局域网电脑同步」并配置服务器地址。"
            }
        case .pcServer:
            await kbSyncService.sync(workspaceStore: workspaceStore)
        }
    }

#if DEBUG
    private func applyDebugLaunchScenarioIfNeeded() {
        guard !didApplyDebugScenario else { return }
        didApplyDebugScenario = true
        guard let scenario = DebugLaunchScenario.active else { return }

        if DebugLaunchScenario.showTopToolbar {
            isChromeHidden = false
        }

        switch scenario {
        case .openSidebar:
            withAnimation(.none) { isSidebarPresented = true }
        case .openClassroom:
            openDebugSamplePDF(withInspector: .companion)
        case .openSamplePDF:
            openDebugSamplePDF(withInspector: .none)
        }
    }

    private func openDebugSamplePDF(withInspector mode: WorkspaceInspectorMode) {
        Task { @MainActor in
            let pdfURL = StudyOSDebugFixtures.ensureSamplePDF()
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: pdfURL.path)[.size] as? Int64) ?? 0
            let node = DocumentNode(
                id: "debug-sample-\(StudyOSDebugFixtures.sampleFileName)",
                name: StudyOSDebugFixtures.sampleFileName,
                url: pdfURL,
                relativePath: StudyOSDebugFixtures.sampleFileName,
                logicalKey: StableKeyBuilder.logicalKey(for: StudyOSDebugFixtures.sampleFileName),
                kind: .pdf,
                subject: .math,
                fileSize: fileSize,
                modifiedAt: Date(),
                pairedTeXURL: nil,
                isRecentlyUpdated: false,
                children: nil
            )
            DrawingStore.shared.saveDrawing(
                StudyOSDebugFixtures.makeSampleOverlayDrawing(),
                documentKey: node.logicalKey,
                pageIndex: 0,
                pdfURL: pdfURL
            )
            workspaceStore.openDocument(node, atPage: 0)
            if mode != .none {
                withAnimation(.none) { inspectorMode = mode }
            }
        }
    }
#endif
}

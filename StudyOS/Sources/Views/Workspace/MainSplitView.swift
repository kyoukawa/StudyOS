import SwiftUI
import UIKit

/// ReadOS-inspired desktop-class multi-tab workspace with unified right-side inspector
/// (Companion StudyUI / Independent Dot-Grid Scratchpad / AI Copilot) and Liquid Glass chrome.
struct MainSplitView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject private var offlineQueue = OfflineUploadQueue.shared
    @AppStorage("studyos.syncBackend") private var syncBackendRaw: String = StudySyncBackend.googleDrive.rawValue

    @StateObject private var pdfController = PDFReaderController()
    @StateObject private var htmlSnapshotController = HTMLSnapshotController()

    @State private var isSidebarPresented: Bool = false
    @State private var inspectorMode: WorkspaceInspectorMode = .none
    @State private var inspectorSplitRatio: CGFloat = 0.58
    @State private var pencilOnly: Bool
    @State private var showToolPicker: Bool = true
    @State private var isChromeHidden: Bool = true

    @State private var showSettings: Bool = false
    @State private var showOutlineSheet: Bool = false
    @State private var showThumbnailGridSheet: Bool = false
    @State private var showThumbnailBar: Bool = false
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

    init(pencilOnlyDefault: Bool) {
        _pencilOnly = State(initialValue: pencilOnlyDefault)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationStack {
                VStack(spacing: 0) {
                    if !isChromeHidden && !workspaceStore.openTabs.isEmpty {
                        workspaceTabBar
                    }
                    ZStack(alignment: .bottom) {
                        detailReader.frame(maxWidth: .infinity, maxHeight: .infinity)
                        ReaderChromeOverlay(
                            pdfController: pdfController,
                            isSidebarPresented: $isSidebarPresented,
                            isChromeHidden: $isChromeHidden,
                            inspectorMode: $inspectorMode,
                            showThumbnailBar: showThumbnailBar,
                            showPairedTeXSource: showPairedTeXSource,
                            toastMessage: toastMessage,
                            onShowOutline: { showOutlineSheet = true },
                            onCopyReference: { doc, intent, prev in copyCurrentPageReference(for: doc, intent: intent, includePreviousPage: prev) },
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
                }
                .navigationTitle(workspaceStore.selectedDocument?.name ?? "StudyOS")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(isChromeHidden ? .hidden : .visible, for: .navigationBar)
                .toolbar { navigationToolbarContent }
            }
            .statusBarHidden(isChromeHidden)

            if isSidebarPresented {
                Color.black.opacity(0.14)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) { isSidebarPresented = false }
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
        .sheet(isPresented: $showOutlineSheet) {
            PDFOutlineSheetView(
                outlineNodes: pdfController.outlineNodes,
                texOutline: pairedTeXOutline,
                totalPages: workspaceStore.activeContext.totalPages,
                currentPageIndex: workspaceStore.activeContext.pageIndex,
                onSelectDestination: { pdfController.goToDestination($0) },
                onSelectPage: { pdfController.goToPage($0) },
                onDismiss: { showOutlineSheet = false }
            )
        }
        .sheet(isPresented: $showThumbnailGridSheet) {
            PDFThumbnailGridSheet(
                document: pdfController.currentDocument,
                currentPageIndex: workspaceStore.activeContext.pageIndex,
                onSelectPage: { pdfController.goToPage($0) },
                onDismiss: { showThumbnailGridSheet = false }
            )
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
            withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) { isSidebarPresented = false }
        }
    }

    // MARK: - ReadOS Desktop-Class Multi-Tab Bar

    private var workspaceTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(workspaceStore.openTabs) { tab in
                    let isActive = workspaceStore.selectedDocument?.logicalKey == tab.logicalKey
                    HStack(spacing: 6) {
                        Image(systemName: tab.kind.iconName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                        Text(tab.name)
                            .font(.caption.weight(isActive ? .semibold : .regular))
                            .foregroundStyle(isActive ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: 160, alignment: .leading)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { workspaceStore.closeTab(tab) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭标签 \(tab.name)")
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 4)
                    .frame(height: 30)
                    .studyOSTabPill(isActive: isActive)
                    .contentShape(RoundedRectangle(cornerRadius: StudyOSGlassMetrics.tabRadius, style: .continuous))
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.2)) { workspaceStore.selectTab(tab) }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
        }
    }

    // MARK: - Navigation Toolbar

    @ToolbarContentBuilder
    private var navigationToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                    isSidebarPresented.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
            }
            .accessibilityLabel("展开或收起侧边栏")
        }

        if let doc = workspaceStore.selectedDocument {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if doc.kind == .pdf {
                    Button { showOutlineSheet = true } label: { Image(systemName: "list.bullet.indent") }
                        .help("目录")
                    Button { showThumbnailGridSheet = true } label: { Image(systemName: "square.grid.2x2") }
                        .help("小图网格")
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showThumbnailBar.toggle() }
                    } label: {
                        Image(systemName: showThumbnailBar ? "rectangle.split.3x1.fill" : "rectangle.split.3x1")
                    }
                    .help("底部缩略图条")
                    Button {
                        pdfController.toggleScrollMode()
                        showToast(pdfController.isContinuousScroll ? "连续垂直滚动" : "单页横向翻页")
                    } label: {
                        Image(systemName: pdfController.isContinuousScroll ? "arrow.up.and.down.text.horizontal" : "book.pages")
                    }
                    .help("切换滚动模式")
                    Button { pdfController.zoomToFit() } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("适应屏幕")

                    inspectorToggleButton(.companion, helpText: "伴学卡片")
                    inspectorToggleButton(.scratchpad, helpText: "独立草稿本")
                    inspectorToggleButton(.copilot, helpText: "AI 助教")
                }

                Button {
                    let shortAnchor = String(workspaceStore.activeContext.effectiveSnippet.prefix(40))
                    let saved = workspaceStore.toggleBookmark(for: doc, pageIndex: workspaceStore.activeContext.pageIndex, anchorLabel: shortAnchor)
                    showToast(saved ? "已收藏到书签" : "已取消收藏")
                } label: {
                    let saved = workspaceStore.isBookmarked(documentKey: doc.logicalKey, pageIndex: workspaceStore.activeContext.pageIndex)
                    Image(systemName: saved ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(saved ? Color.orange : Color.primary)
                }
                .help("收藏当前页")

                let normPath = doc.relativePath.precomposedStringWithCanonicalMapping
                GeminiMenuButton(
                    doc: doc,
                    isUploading: googleDriveSync.uploadingDocumentPaths.contains(normPath),
                    isPending: offlineQueue.entriesByPath[normPath] != nil,
                    onCopyReference: { intent, prev in copyCurrentPageReference(for: doc, intent: intent, includePreviousPage: prev) },
                    onCopyImage: copyCurrentPageImage,
                    onCopyTeXSection: copyCurrentTeXSection,
                    onShare: shareCurrentPage,
                    onCopyPromptTemplate: copyPromptTemplate,
                    onCopyText: copyCurrentPageText,
                    onCopyIUIPrompt: copyIUIPrompt,
                    onShowInteractiveCard: { showInteractiveCardSheet = true }
                )

                MoreMenuButton(
                    doc: doc,
                    showPairedTeXSource: showPairedTeXSource,
                    hasTeXOutline: !pairedTeXOutline.isEmpty,
                    showToolPicker: showToolPicker,
                    pencilOnly: pencilOnly,
                    lastSyncTimestamp: workspaceStore.lastSyncTimestamp,
                    onToggleTeX: { showPairedTeXSource.toggle() },
                    onShowOutline: { showOutlineSheet = true },
                    onOpenScratchPage: { pdfController.openOrCreateScratchPage() },
                    onToggleToolPicker: { showToolPicker.toggle() },
                    onTogglePencilOnly: { pencilOnly.toggle() },
                    onShowShiftPopover: { showShiftPopover = true },
                    onUndo: { pdfController.undo() },
                    onRedo: { pdfController.redo() },
                    onClearPage: { showClearConfirm = true },
                    onHideChrome: { withAnimation(.easeInOut(duration: 0.2)) { isChromeHidden = true } },
                    onRescan: { workspaceStore.rescanWorkspace(); showToast("已刷新资料库") }
                )
                .popover(isPresented: $showShiftPopover) {
                    ShiftPagesPopover(onShift: shiftAnnotations)
                }
            }
        }
    }

    private func inspectorToggleButton(_ mode: WorkspaceInspectorMode, helpText: String) -> some View {
        let isActive = inspectorMode == mode
        return Button {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                inspectorMode = isActive ? .none : mode
            }
        } label: {
            Image(systemName: mode.systemImage)
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
        }
        .help(helpText)
    }

    // MARK: - Detail Reader & Unified Right Inspector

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
                            pageIndex: 0, totalPages: 1,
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
            let canSplit = geo.size.width >= 680
            let showInspector = inspectorMode != .none && canSplit
            HStack(spacing: 0) {
                PDFAnnotatorView(
                    documentNode: doc,
                    controller: pdfController,
                    pencilOnly: $pencilOnly,
                    twoColumnDraft: .constant(false),
                    showToolPicker: $showToolPicker,
                    onPDFUpdated: { realignedCount in
                        showToast(realignedCount > 0 ? "已更新至新版 PDF · 批注已自动对齐" : "已加载新版 PDF")
                    }
                )
                .frame(maxWidth: showInspector ? geo.size.width * inspectorSplitRatio : .infinity, maxHeight: .infinity)

                if showInspector {
                    Rectangle()
                        .fill(Color.primary.opacity(0.09))
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                        .padding(.horizontal, 5)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    let proposed = (geo.size.width * inspectorSplitRatio + value.translation.width) / max(1, geo.size.width)
                                    inspectorSplitRatio = min(0.74, max(0.38, proposed))
                                }
                        )

                    inspectorPane(for: doc)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }

    private func inspectorPane(for doc: DocumentNode) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([WorkspaceInspectorMode.companion, .scratchpad, .copilot]) { mode in
                    let isSelected = inspectorMode == mode
                    Button {
                        withAnimation(.snappy(duration: 0.22)) { inspectorMode = mode }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.systemImage).font(.caption.weight(.semibold))
                            Text(mode.title).font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(isSelected ? Color.accentColor : Color.clear, in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(Color.primary.opacity(0.05), in: Capsule(style: .continuous))
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            Divider().opacity(0.55)

            switch inspectorMode {
            case .companion:
                StudyUIInlineCompanionView(
                    documentNode: doc,
                    pageIndex: workspaceStore.activeContext.pageIndex,
                    pencilOnly: pencilOnly,
                    showToolPicker: showToolPicker,
                    sharedToolPicker: pdfController.sharedToolPicker,
                    mountedRootURL: workspaceStore.mountedFolderURL,
                    onClose: { withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) { inspectorMode = .none } }
                )
            case .scratchpad:
                DualPaneScratchpadView(
                    documentKey: doc.logicalKey,
                    pencilOnly: pencilOnly,
                    showToolPicker: showToolPicker,
                    toolPicker: pdfController.sharedToolPicker,
                    controller: pdfController,
                    onClose: { withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) { inspectorMode = .none } }
                )
            case .copilot:
                AICopilotDrawer(
                    showsHeader: false,
                    onClose: { withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) { inspectorMode = .none } },
                    onOpenSettings: { showSettings = true },
                    onCopyCurrentPageImage: copyCurrentPageImage,
                    onCopyCurrentPageText: copyCurrentPageText,
                    onCopyPromptTemplate: copyPromptTemplate,
                    onShareCurrentPage: shareCurrentPage,
                    onJumpToBookmarks: {
                        sidebarTab = .bookmarks
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) { isSidebarPresented = true }
                    }
                )
            case .none:
                EmptyView()
            }
        }
        .background(.regularMaterial)
    }

    // MARK: - ReadOS × Liquid Glass Welcome Workspace

    private var emptyLaunchWorkspace: some View {
        ZStack {
            StudyOSGlassCanvasBackground()
            VStack(spacing: 24) {
                VStack(spacing: 12) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 76, height: 76)
                        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    Text("StudyOS 工作台")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("多标签阅读、240Hz 双层矢量笔迹、独立草稿本与 SDUI 伴学卡片一体化。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                HStack(spacing: 12) {
                    Button { showFolderImporter = true } label: {
                        Label("挂载资料库", systemImage: "folder.badge.plus").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)

                    Button { showFileImporter = true } label: {
                        Label("导入文件", systemImage: "plus").font(.subheadline.weight(.medium)).padding(.horizontal, 16).frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)

                    Button { showSettings = true } label: {
                        Label("设置", systemImage: "gearshape").font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }

                if !workspaceStore.recents.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("最近打开").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                            ForEach(workspaceStore.recents.prefix(4)) { entry in
                                Button { workspaceStore.openRecent(entry) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: (DocumentKind(rawValue: entry.kindRaw) ?? .other).iconName)
                                            .foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                            Text("第 \(entry.lastPageIndex + 1) 页").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(12)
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
            .studyOSGlassCard(cornerRadius: StudyOSGlassMetrics.panelRadius, prominent: true)
            .padding(24)
        }
    }

    // MARK: - Actions & Lifecycle

    private func handleOnAppear() {
        if workspaceStore.selectedDocument == nil, let recent = workspaceStore.recents.first {
            workspaceStore.openRecent(recent)
        }
        pdfController.onInkDirtyForSync = { dirtyPages in
            guard googleDriveAuth.isSignedIn, !googleDriveSync.isSyncing,
                  let doc = workspaceStore.selectedDocument, doc.kind == .pdf, !dirtyPages.isEmpty else { return }
            Task { @MainActor in
                await googleDriveSync.uploadSingleDocumentInk(for: doc, authService: googleDriveAuth, targetPageIndices: dirtyPages)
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
            if googleDriveAuth.isSignedIn && !OfflineUploadQueue.shared.isEmpty && !googleDriveSync.isSyncing {
                Task { @MainActor in
                    await googleDriveSync.drainOfflineQueue(authService: googleDriveAuth, workspaceStore: workspaceStore)
                }
            }
        case .inactive, .background:
            pdfController.flushPendingSaves()
            DrawingStore.shared.flushMetadataImmediately()
            if googleDriveAuth.isSignedIn, let doc = workspaceStore.selectedDocument, doc.kind == .pdf {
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
                    let outcome = await googleDriveSync.uploadSingleDocumentInkWithTimeout(for: doc, authService: googleDriveAuth, targetPageIndices: targetPages, targetNotebookIndices: targetNotebook, timeoutSeconds: 5.0)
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
        GeminiBridge.copyTextToPasteboard(GeminiBridge.buildPromptTemplate(documentTitle: ctx.documentTitle, pageLabel: ctx.pageLabel, snippet: ctx.effectiveSnippet))
        showToast("已复制提问模板")
    }

    private func copyIUIPrompt() {
        let ctx = workspaceStore.activeContext
        GeminiBridge.copyTextToPasteboard(GeminiBridge.buildIUIPrompt(documentTitle: ctx.documentTitle, pageLabel: ctx.pageLabel, snippet: ctx.effectiveSnippet))
        showToast("已复制 IUI 讲解 Prompt")
    }

    private func shareCurrentPage() {
        guard let doc = workspaceStore.selectedDocument else { return }
        let ctx = workspaceStore.activeContext
        let prompt = GeminiBridge.buildPromptTemplate(documentTitle: ctx.documentTitle, pageLabel: ctx.pageLabel, snippet: ctx.effectiveSnippet)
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
            if toastMessage == message { withAnimation(.easeIn(duration: 0.18)) { toastMessage = nil } }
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

        if DebugLaunchScenario.showTopToolbar { isChromeHidden = false }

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
            DrawingStore.shared.saveDrawing(StudyOSDebugFixtures.makeSampleOverlayDrawing(), documentKey: node.logicalKey, pageIndex: 0, pdfURL: pdfURL)
            workspaceStore.openDocument(node, atPage: 0)
            if mode != .none {
                withAnimation(.none) { inspectorMode = mode }
            }
        }
    }
#endif
}

import SwiftUI
import UIKit

struct MainSplitView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @EnvironmentObject private var queueService: StudyQueueService
    @ObservedObject private var toolStore = StudyInkToolStore.shared
    @ObservedObject private var liveActivity = StudyLiveActivityController.shared
    @ObservedObject private var eInkStore = StudyEInkReadingStore.shared

    @AppStorage("studyos.syncBackend") private var syncBackendRaw: String = StudySyncBackend.googleDrive.rawValue
    @AppStorage("studyos.backgroundAutoSync") private var backgroundAutoSync: Bool = true
    @AppStorage("studyos.inspectorSplitRatio") private var inspectorSplitRatio: Double = 0.40
    @SceneStorage("studyos.scene.workbenchSnapshot") private var sceneSnapshotJSON: String = ""

    @StateObject private var workbench = MultiDocWorkbenchController()

    @State private var sceneSplitRatio: Double = 0.40
    @State private var liveSplitPreviewRatio: Double? = nil
    @State private var didRestoreSceneSnapshot: Bool = false

    @State private var isSidebarPresented: Bool = false
    @State private var pencilOnly: Bool
    @State private var isChromeHidden: Bool = false
    @State private var showThumbnailBar: Bool = false

    @State private var showSettings: Bool = false
    @State private var showNavigatorSheet: Bool = false
    @State private var navigatorInitialTab: PDFNavigationTab = .outline
    @State private var navigatorPaneID: WorkspacePaneID = .left
    @State private var showEInkPopover: Bool = false
    @State private var showShiftPopover: Bool = false
    @State private var showFolderImporter: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var fileImportTargetPaneID: WorkspacePaneID? = nil
    @State private var showClearConfirm: Bool = false
    @State private var showInteractiveCardSheet: Bool = false
    @State private var prefilledCardMarkup: String? = nil
    @State private var activeAskPayload: SelectionAskPayload? = nil
    @State private var isFeynmanRecallActive: Bool = false
    @State private var isFeynmanKeepSnippetsOnly: Bool = false
    @State private var pairedTeXContent: String = ""
    @State private var pairedTeXOutline: [TeXOutlineItem] = []

    @State private var sidebarTab: SidebarTab = .documents
    @State private var editingBookmark: BookmarkItem?
    @State private var bookmarkNoteDraft: String = ""
    @State private var toastMessage: String?

#if DEBUG
    @State private var didApplyDebugScenario: Bool = false
#endif

    init(pencilOnlyDefault: Bool) {
        _pencilOnly = State(initialValue: pencilOnlyDefault)
    }

    private var focusedPane: DocumentPaneState {
        workbench.focusedPane
    }

    private var activeDocument: DocumentNode? {
        focusedPane.selectedDocument ?? workspaceStore.selectedDocument
    }

    private var isPhoneAuxiliaryActive: Bool {
        horizontalSizeClass == .compact && workbench.isSplitActive && workbench.auxiliaryMode != .none
    }

    var body: some View {
        workbenchObserversLayer
    }

    private var workbenchObserversLayer: some View {
        syncObserversLayer
            .onChange(of: sceneSplitRatio) { _, newRatio in
                inspectorSplitRatio = SplitRatioAllocator.clamp(newRatio)
                persistSceneSnapshot()
            }
            .onChange(of: workbench.isSplitActive) { _, _ in
                persistSceneSnapshot()
            }
            .onChange(of: workbench.auxiliaryHostPaneID) { _, _ in
                persistSceneSnapshot()
            }
            .onChange(of: workbench.auxiliaryMode) { _, _ in
                persistSceneSnapshot()
            }
            .onReceive(NotificationCenter.default.publisher(for: .studyOSHandleDeepLink)) { note in
                if let url = note.object as? URL {
                    handleDeepLinkURL(url)
                }
            }
    }

    private var syncObserversLayer: some View {
        sceneLifecycleLayer
            .onChange(of: workspaceStore.selectedDocument?.id) { _, _ in
                workbench.reconcileWithWorkspaceSelection(workspaceStore: workspaceStore)
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
            }
            .onChange(of: workbench.focusedPaneID) { _, _ in
                workbench.syncActiveContext(to: workspaceStore)
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
                persistSceneSnapshot()
            }
            .onChange(of: workspaceStore.bookmarks) { _, _ in
                syncPlatformSnapshots(includeSpotlight: true)
            }
            .onChange(of: workspaceStore.rootNodes) { _, _ in
                restoreSceneSnapshotIfNeeded()
                refreshOpenTabsFromLibrary()
                syncPlatformSnapshots(includeSpotlight: true)
            }
    }

    private var sceneLifecycleLayer: some View {
        popoverPresentationsLayer
            .onAppear(perform: handleOnAppear)
            .onChange(of: colorScheme) { _, newScheme in
                eInkStore.updateDarkMode(newScheme == .dark)
            }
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
    }

    private var popoverPresentationsLayer: some View {
        sheetPresentationsLayer
            .popover(isPresented: $showEInkPopover) {
                EInkReadingPopover(store: eInkStore)
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
            }
            .popover(isPresented: $showShiftPopover) {
                ShiftPagesPopover(onShift: shiftAnnotations)
                    .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
            }
            .confirmationDialog("清空当前窗口本页手写批注？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空本页", role: .destructive) { focusedPane.pdfController.clearPage() }
                Button("取消", role: .cancel) {}
            }
    }

    private var sheetPresentationsLayer: some View {
        askSheetLayer
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showInteractiveCardSheet, onDismiss: { prefilledCardMarkup = nil }) {
                if let markup = prefilledCardMarkup {
                    InteractiveCardSheet(
                        initialMarkup: markup,
                        defaultTitle: activeDocument?.name ?? "StudyOS",
                        sourceDocument: activeDocument?.name,
                        documentKey: activeDocument?.logicalKey,
                        pageIndex: activeDocument?.kind == .pdf ? focusedPane.currentPageIndex : nil
                    )
                } else {
                    InteractiveCardSheet(
                        documentTitle: activeDocument?.name ?? "StudyOS",
                        documentKey: activeDocument?.logicalKey,
                        pageIndex: activeDocument?.kind == .pdf ? focusedPane.currentPageIndex : nil
                    )
                }
            }
            .sheet(isPresented: $showNavigatorSheet) {
                let navPane = workbench.pane(for: navigatorPaneID)
                PDFUnifiedNavigationSheet(
                    initialTab: navigatorInitialTab,
                    document: navPane.pdfController.currentDocument,
                    documentKey: navPane.selectedDocument?.logicalKey ?? "",
                    documentNode: navPane.selectedDocument,
                    outlineNodes: navPane.pdfController.outlineNodes,
                    texOutline: pairedTeXOutline,
                    totalPages: max(navPane.currentTotalPages, workspaceStore.activeContext.totalPages),
                    currentPageIndex: navPane.currentPageIndex,
                    pdfController: navPane.pdfController,
                    onSelectDestination: { navPane.pdfController.goToDestination($0) },
                    onSelectPage: { navPane.jumpToPage($0) },
                    onDismiss: { showNavigatorSheet = false }
                )
            }
            .sheet(item: $editingBookmark) { item in
                BookmarkNoteSheet(
                    item: item,
                    noteText: $bookmarkNoteDraft,
                    onSave: {
                        workspaceStore.updateBookmarkNote(id: item.id, note: bookmarkNoteDraft)
                        editingBookmark = nil
                        syncPlatformSnapshots()
                    },
                    onCancel: { editingBookmark = nil }
                )
            }
    }

    private var askSheetLayer: some View {
        importerPresentationsLayer
            .sheet(item: $activeAskPayload) { payload in
                SelectionAskSheet(
                    payload: payload,
                    onOpenInteractiveCard: { markup in
                        prefilledCardMarkup = markup
                        activeAskPayload = nil
                        showInteractiveCardSheet = true
                    },
                    onShowToast: showToast
                )
            }
    }

    private var importerPresentationsLayer: some View {
        rootContent
            .sheet(isPresented: $showFolderImporter) {
                FolderDocumentPicker(
                    onPick: { url in
                        showFolderImporter = false
                        workbench.resetAllPanes()
                        workspaceStore.mountFolder(url: url)
                    },
                    onCancel: { showFolderImporter = false }
                )
            }
            .sheet(isPresented: $showFileImporter) {
                FileDocumentPicker(
                    onPick: { url in
                        let targetPane = fileImportTargetPaneID
                        fileImportTargetPaneID = nil
                        showFileImporter = false
                        Task { @MainActor in
                            do {
                                if let node = try await workspaceStore.importDocument(from: url) {
                                    openDocumentInPane(node, paneID: targetPane ?? focusedPane.paneID, atPage: 0)
                                    showToast("已导入：\(node.name)")
                                }
                            } catch {
                                workspaceStore.errorBanner = "导入文件失败：\(error.localizedDescription)"
                            }
                        }
                    },
                    onCancel: {
                        fileImportTargetPaneID = nil
                        showFileImporter = false
                    }
                )
            }
    }

    private var rootContent: some View {
        ZStack(alignment: .leading) {
            primaryNavigationStack
            if isSidebarPresented {
                sidebarOverlay
            }
        }
    }

    private var primaryNavigationStack: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !isChromeHidden {
                    topBarView
                }

                ZStack(alignment: .bottom) {
                    detailReader
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    ReaderChromeOverlay(
                        pdfController: focusedPane.pdfController,
                        toolStore: toolStore,
                        isChromeHidden: $isChromeHidden,
                        showThumbnailBar: showThumbnailBar,
                        showPairedTeXSource: focusedPane.showPairedTeXSource,
                        isPhoneAuxiliaryCoveringReader: isPhoneAuxiliaryActive,
                        toastMessage: toastMessage,
                        onShowToast: showToast
                    )
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .statusBarHidden(isChromeHidden)
    }

    private var topBarView: some View {
        UnifiedReaderTopBar(
            workbench: workbench,
            pdfController: focusedPane.pdfController,
            toolStore: toolStore,
            isSidebarPresented: $isSidebarPresented,
            splitRatio: $sceneSplitRatio,
            showPairedTeXSource: focusedPane.showPairedTeXSource,
            pencilOnly: pencilOnly,
            onSplitSameDocument: { preferredRatio in
                triggerSameDocumentDualSplit(preferredRatio: preferredRatio)
            },
            onOpenDocumentInFocusedPane: { node, page in
                openDocumentInPane(node, paneID: focusedPane.paneID, atPage: page)
            },
            onShowFileImporter: {
                fileImportTargetPaneID = focusedPane.paneID
                showFileImporter = true
            },
            onAlignOtherPaneNextPage: {
                if let res = workbench.alignOtherPaneToNextPage(from: focusedPane.paneID) {
                    showToast("已在\(res.targetPaneID.label)对齐第 \(res.pageNumber) 页")
                    persistSceneSnapshot()
                }
            },
            onSwapSplitPanes: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                    workbench.swapPanes()
                    sceneSplitRatio = SplitRatioAllocator.invert(sceneSplitRatio)
                }
                persistSceneSnapshot()
            },
            onCloseSplit: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                    workbench.closePane(
                        workbench.focusedPaneID.opposite,
                        mergeTabsIntoRemaining: true,
                        workspaceStore: workspaceStore
                    )
                }
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
                persistSceneSnapshot()
            },
            onShowNavigator: {
                navigatorPaneID = focusedPane.paneID
                navigatorInitialTab = .outline
                showNavigatorSheet = true
            },
            onToggleTeX: {
                focusedPane.showPairedTeXSource.toggle()
            },
            onTogglePencilOnly: {
                pencilOnly.toggle()
                showToast(pencilOnly ? "已切换仅 Pencil 书写" : "已切换手指 + Pencil 书写")
            },
            onShowEInkPopover: { showEInkPopover = true },
            onReturnToHome: returnToLibraryHome,
            onShowShiftPopover: { showShiftPopover = true },
            onClearPage: { showClearConfirm = true },
            onHideChrome: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                    isChromeHidden = true
                }
            },
            onManualSync: { Task { await triggerOneClickSync() } },
            onShowSettings: { showSettings = true },
            onStartFocusSession: { minutes in
                startLiveFocusSession(durationMinutes: minutes)
            },
            onStopFocusSession: {
                liveActivity.stopFocusSession()
                showToast("已结束专注计时")
            },
            onCopyReference: { doc in
                copyCurrentPageReference(for: doc)
            },
            onCopyImage: copyCurrentPageImage,
            onShare: shareCurrentPage,
            onExportVectorPDF: exportFullVectorAnnotatedPDF,
            onShowInteractiveCard: { showInteractiveCardSheet = true },
            canRestoreClearedPage: activeDocument.map {
                $0.kind == .pdf && DrawingStore.shared.canRestoreClearedPage(
                    documentKey: $0.logicalKey,
                    pageIndex: focusedPane.currentPageIndex
                )
            } ?? false,
            onRestoreClearedPage: restoreClearedPageIfAvailable,
            activeQueueItem: queueService.activeQueueItem,
            onCompleteQueueItem: {
                Task { await completeActiveQueueItemAndAdvance() }
            },
            onShowToast: showToast
        )
    }

    @ViewBuilder
    private var sidebarOverlay: some View {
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
            onShowFileImporter: {
                fileImportTargetPaneID = nil
                showFileImporter = true
            },
            onShowFolderImporter: { showFolderImporter = true },
            onEditBookmark: { item in
                bookmarkNoteDraft = item.note
                editingBookmark = item
            },
            onTriggerSync: { Task { await triggerOneClickSync() } },
            isSplitActive: workbench.isShowingDualDocuments,
            leftDocumentKey: workbench.leftPane.selectedDocument?.logicalKey,
            rightDocumentKey: workbench.rightPane.selectedDocument?.logicalKey,
            focusedDocumentKey: focusedPane.selectedDocument?.logicalKey,
            onOpenInFocusedPane: { node, page in
                openDocumentInPane(node, paneID: focusedPane.paneID, atPage: page)
                withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                    isSidebarPresented = false
                }
            },
            onOpenInSplitPane: { node, page in
                var targetID: WorkspacePaneID = .right
                withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                    targetID = workbench.openInOppositePane(node, atPage: page, workspaceStore: workspaceStore)
                }
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
                persistSceneSnapshot()
                withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                    isSidebarPresented = false
                }
                showToast("已在\(targetID.label)并排打开：\(node.name)")
            },
            onOpenInPane: { node, paneID, page in
                openDocumentInPane(node, paneID: paneID, atPage: page)
                withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                    isSidebarPresented = false
                }
                showToast("已在\(paneID.label)打开：\(node.name)")
            },
            onReturnToHome: returnToLibraryHome
        )
        .transition(.move(edge: .leading).combined(with: .opacity))
        .zIndex(41)
    }

    @ViewBuilder
    private var detailReader: some View {
        if workbench.leftPane.selectedDocument == nil
            && workbench.rightPane.selectedDocument == nil
            && workspaceStore.selectedDocument == nil {
            emptyLaunchWorkspace
        } else {
            multiDocumentSplitWorkbench
        }
    }

    private var multiDocumentSplitWorkbench: some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let canSplitSideBySide = totalWidth >= 560
            let hasAuxHostDoc = workbench.pane(for: workbench.auxiliaryHostPaneID).selectedDocument != nil
            let showSideBySideSplit = workbench.isSplitActive && canSplitSideBySide
                && (workbench.auxiliaryMode != .none ? hasAuxHostDoc : workbench.rightPane.selectedDocument != nil)
            let showPhoneFullWidthAux = workbench.isSplitActive && !canSplitSideBySide && workbench.auxiliaryMode != .none
            let clampedRatio = SplitRatioAllocator.clamp(sceneSplitRatio)
            let dividerWidth: CGFloat = 8
            let availableWidth = max(1, totalWidth - (showSideBySideSplit ? dividerWidth : 0))
            let leftWidth = showSideBySideSplit ? availableWidth * clampedRatio : totalWidth
            let rightWidth = max(1, availableWidth - leftWidth)

            if showPhoneFullWidthAux {
                let hostPane = workbench.pane(for: workbench.auxiliaryHostPaneID)
                auxiliaryPane(for: hostPane, isPhoneFullWidth: true)
                    .frame(width: totalWidth)
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    if showSideBySideSplit && workbench.auxiliaryMode != .none && workbench.auxiliaryHostPaneID == .right {
                        auxiliaryPane(for: workbench.rightPane, isPhoneFullWidth: false)
                            .frame(width: leftWidth)
                            .frame(maxHeight: .infinity)
                            .transition(.move(edge: .leading).combined(with: .opacity))

                        splitDivider(availableWidth: availableWidth)
                            .frame(width: dividerWidth)
                            .frame(maxHeight: .infinity)
                            .zIndex(5)

                        documentPaneView(for: workbench.rightPane, showSplit: true)
                            .frame(width: rightWidth)
                            .frame(maxHeight: .infinity)
                    } else if showSideBySideSplit && workbench.auxiliaryMode != .none && workbench.auxiliaryHostPaneID == .left {
                        documentPaneView(for: workbench.leftPane, showSplit: true)
                            .frame(width: leftWidth)
                            .frame(maxHeight: .infinity)

                        splitDivider(availableWidth: availableWidth)
                            .frame(width: dividerWidth)
                            .frame(maxHeight: .infinity)
                            .zIndex(5)

                        auxiliaryPane(for: workbench.leftPane, isPhoneFullWidth: false)
                            .frame(width: rightWidth)
                            .frame(maxHeight: .infinity)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if showSideBySideSplit {
                        documentPaneView(for: workbench.leftPane, showSplit: true)
                            .frame(width: leftWidth)
                            .frame(maxHeight: .infinity)

                        splitDivider(availableWidth: availableWidth)
                            .frame(width: dividerWidth)
                            .frame(maxHeight: .infinity)
                            .zIndex(5)

                        documentPaneView(for: workbench.rightPane, showSplit: true)
                            .frame(width: rightWidth)
                            .frame(maxHeight: .infinity)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else {
                        documentPaneView(for: workbench.leftPane, showSplit: false)
                            .frame(width: totalWidth)
                            .frame(maxHeight: .infinity)
                    }
                }
                .overlay(alignment: .leading) {
                    if showSideBySideSplit, let previewRatio = liveSplitPreviewRatio {
                        let clampedPreview = SplitRatioAllocator.clamp(previewRatio)
                        let guideX = availableWidth * clampedPreview + dividerWidth * 0.5
                        Rectangle()
                            .fill(StudyDesign.accent(colorScheme).opacity(0.65))
                            .frame(width: 2)
                            .frame(maxHeight: .infinity)
                            .offset(x: guideX - 1)
                            .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(name: "splitWorkspace")
            }
        }
    }

    private func splitDivider(availableWidth: CGFloat) -> some View {
        SplitRatioDividerView(
            splitRatio: $sceneSplitRatio,
            totalAvailableWidth: availableWidth,
            onResetToHalf: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    sceneSplitRatio = 0.50
                }
                showToast("已恢复 50:50 对称比例")
            },
            livePreviewRatio: $liveSplitPreviewRatio
        )
    }

    private func documentPaneView(for pane: DocumentPaneState, showSplit: Bool) -> some View {
        let paneID = pane.paneID
        let isDualDocumentSplit = showSplit && workbench.auxiliaryMode == .none
        let isPaneFocused = !showSplit
            || (workbench.auxiliaryMode != .none && workbench.auxiliaryHostPaneID == paneID)
            || (workbench.auxiliaryMode == .none && workbench.focusedPaneID == paneID)

        return WorkspaceDocumentPaneView(
            pane: pane,
            isSplitActive: showSplit,
            isDualDocumentSplit: isDualDocumentSplit,
            isFocused: isPaneFocused,
            isChromeHidden: isChromeHidden,
            pencilOnly: $pencilOnly,
            toolStore: toolStore,
            onFocus: {
                workbench.focusPane(paneID, workspaceStore: workspaceStore)
            },
            onSelectTab: { tab in
                pane.selectTab(tab)
                workbench.focusPane(paneID, workspaceStore: workspaceStore)
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
                persistSceneSnapshot()
            },
            onCloseTab: { tab in
                workbench.closeTab(tab, in: paneID, workspaceStore: workspaceStore)
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
                persistSceneSnapshot()
            },
            onSplitSameDocument: {
                if showSplit {
                    if let res = workbench.alignOtherPaneToNextPage(from: paneID) {
                        showToast("已在\(res.targetPaneID.label)对齐第 \(res.pageNumber) 页")
                        persistSceneSnapshot()
                    }
                } else {
                    triggerSameDocumentDualSplit(preferredRatio: nil, from: paneID)
                }
            },
            onOpenDocumentInThisPane: { node, page in
                openDocumentInPane(node, paneID: paneID, atPage: page)
            },
            onOpenDocumentInOtherPane: { node, page in
                openDocumentInPane(node, paneID: paneID.opposite, atPage: page)
            },
            onMoveTabToOtherPane: { tab in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                    workbench.moveTab(tab, from: paneID, workspaceStore: workspaceStore)
                }
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
                persistSceneSnapshot()
            },
            onShowFileImporter: {
                fileImportTargetPaneID = paneID
                showFileImporter = true
            },
            onShowPageNavigator: {
                navigatorPaneID = paneID
                navigatorInitialTab = .thumbnails
                showNavigatorSheet = true
            },
            onClosePane: isDualDocumentSplit ? {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                    workbench.closePane(paneID, mergeTabsIntoRemaining: true, workspaceStore: workspaceStore)
                }
                loadPairedTeXIfNeeded()
                syncPlatformSnapshots()
                persistSceneSnapshot()
            } : nil,
            onPDFUpdated: { realignedCount in
                showToast(realignedCount > 0 ? "已更新至新版 PDF · 批注已自动对齐" : "已加载新版 PDF")
            },
            onExtractSnippet: { image, doc, pageIdx in
                handleExtractedSnippet(image, for: doc, pageIndex: pageIdx, sourcePaneID: paneID)
            },
            onAskSelection: { image, normalizedRect, doc, pageIdx in
                handleSelectionAsk(image, normalizedRect: normalizedRect, for: doc, pageIndex: pageIdx, includeOCR: true)
            },
            onPageScrolled: {
                syncPlatformSnapshots()
                persistSceneSnapshot()
            }
        )
        .overlay {
            if isFeynmanRecallActive,
               workbench.auxiliaryMode == .scratchpad,
               workbench.auxiliaryHostPaneID == paneID,
               let hostDoc = pane.selectedDocument {
                FeynmanRecallMaskOverlay(
                    documentKey: hostDoc.logicalKey,
                    documentTitle: hostDoc.name,
                    pageIndex: pane.currentPageIndex,
                    keepSnippetsOnly: $isFeynmanKeepSnippetsOnly,
                    onRevealOriginal: {
                        withAnimation(.snappy(duration: 0.2)) {
                            isFeynmanRecallActive = false
                        }
                    },
                    onJumpToPage: { targetPage in
                        withAnimation(.snappy(duration: 0.2)) {
                            isFeynmanRecallActive = false
                        }
                        pane.jumpToPage(targetPage)
                    }
                )
                .transition(.opacity)
            }
        }
        .id(pane.instanceID)
    }

    @ViewBuilder
    private func auxiliaryPane(for hostPane: DocumentPaneState, isPhoneFullWidth: Bool) -> some View {
        if let hostDoc = hostPane.selectedDocument ?? workspaceStore.selectedDocument {
            let canReturnToOtherDoc = isPhoneFullWidth || workbench.pane(for: hostPane.paneID.opposite).selectedDocument != nil
            let cachedRefSnippet = StudyOCRIndexService.shared.cachedPageText(
                documentKey: hostDoc.logicalKey,
                pageIndex: hostPane.currentPageIndex
            ) ?? workspaceStore.activeContext.effectiveSnippet
            DualPaneScratchpadView(
                documentKey: hostDoc.logicalKey,
                currentPDFPageIndex: hostPane.currentPageIndex,
                pencilOnly: pencilOnly,
                toolStore: toolStore,
                controller: hostPane.pdfController,
                onClose: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                        isFeynmanRecallActive = false
                        workbench.toggleAuxiliaryMode(.none)
                    }
                },
                showsHeader: !isChromeHidden,
                onReturnToDocument: canReturnToOtherDoc ? {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        isFeynmanRecallActive = false
                        workbench.toggleAuxiliaryMode(.none)
                    }
                } : nil,
                onSwapPanes: !isPhoneFullWidth ? {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        workbench.swapPanes()
                        sceneSplitRatio = SplitRatioAllocator.invert(sceneSplitRatio)
                    }
                    persistSceneSnapshot()
                } : nil,
                documentTitle: hostDoc.name,
                referenceSnippetText: cachedRefSnippet,
                isFeynmanRecallActive: $isFeynmanRecallActive,
                isFeynmanKeepSnippetsOnly: $isFeynmanKeepSnippetsOnly,
                onJumpToOriginalPage: { targetPage in
                    withAnimation(.snappy(duration: 0.2)) {
                        isFeynmanRecallActive = false
                    }
                    hostPane.jumpToPage(targetPage)
                },
                onAskSelectionSnapshot: { image, normalizedRect in
                    handleSelectionAsk(image, normalizedRect: normalizedRect, for: hostDoc, pageIndex: hostPane.currentPageIndex, includeOCR: false)
                },
                onOpenInteractiveCard: { markup in
                    prefilledCardMarkup = markup
                    showInteractiveCardSheet = true
                },
                onShowToast: showToast
            )
            .background(StudyDesign.elevatedSurface(colorScheme))
        } else {
            EmptyView()
        }
    }

    private var queueHomeHeader: some View {
        QueueHomeCardView(
            queueService: queueService,
            onStartBlankPage: { item in
                openQueueItemInBlankPageWorkbench(item)
            },
            onMarkDone: { item in
                Task {
                    let next = await queueService.markDone(itemID: item.id)
                    if let next {
                        showToast("已完成，下一项：\(next.title)")
                    } else {
                        showToast("已完成，队列已清空")
                    }
                    syncPlatformSnapshots()
                }
            },
            onDefer: { item in
                Task {
                    let next = await queueService.deferItem(itemID: item.id)
                    if let next {
                        showToast("已移至队尾，当前 #1：\(next.title)")
                    } else {
                        showToast("已移至队尾")
                    }
                    syncPlatformSnapshots()
                }
            }
        )
        .padding(.horizontal, StudyDesign.spacingL)
        .padding(.top, StudyDesign.spacingM)
    }

    private var emptyLaunchWorkspace: some View {
        VStack(spacing: 0) {
            queueHomeHeader
            StudyLibraryBrowserView(
                onOpenDocument: { node, page in
                    openDocumentInPane(node, paneID: focusedPane.paneID, atPage: page)
                },
                onOpenInSplit: { node, page in
                    var targetID: WorkspacePaneID = .right
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        targetID = workbench.openInOppositePane(node, atPage: page, workspaceStore: workspaceStore)
                    }
                    loadPairedTeXIfNeeded()
                    syncPlatformSnapshots()
                    persistSceneSnapshot()
                    showToast("已在\(targetID.label)并排打开：\(node.name)")
                },
                onShowFileImporter: {
                    fileImportTargetPaneID = focusedPane.paneID
                    showFileImporter = true
                },
                onShowFolderImporter: { showFolderImporter = true },
                onShowSettings: { showSettings = true },
                onTriggerSync: { Task { await triggerOneClickSync() } }
            )
        }
        .background(StudyDesign.paperSurface(colorScheme).ignoresSafeArea())
    }

    private func startLiveFocusSession(durationMinutes: Int?) {
        let doc = activeDocument
        let msg = liveActivity.startFocusSession(
            documentTitle: doc?.name ?? "StudyOS 自习",
            documentKey: doc?.logicalKey ?? "",
            subjectShortName: doc?.subject.shortName ?? "自习",
            currentPage: max(1, focusedPane.currentPageIndex + 1),
            totalPages: max(1, focusedPane.currentTotalPages, workspaceStore.activeContext.totalPages),
            durationMinutes: durationMinutes
        )
        showToast(msg)
    }

    private func syncPlatformSnapshots(includeSpotlight: Bool = false) {
        let doc = activeDocument
        let currentPage = max(1, focusedPane.currentPageIndex + 1)
        let totalPages = max(1, focusedPane.currentTotalPages, workspaceStore.activeContext.totalPages)

        let bookmarkEntries = workspaceStore.bookmarks.prefix(8).map { bm in
            StudyWidgetBookmarkEntry(
                id: bm.id.uuidString,
                documentKey: bm.stableKey,
                documentTitle: bm.documentTitle,
                subjectShortName: bm.subject.shortName,
                pageIndex: bm.pageIndex,
                note: bm.note.isEmpty ? bm.anchorLabel : bm.note
            )
        }

        let allDocs = workspaceStore.allLibraryDocuments()
        let snapshot = StudyWidgetSnapshot(
            activeDocumentKey: doc?.logicalKey ?? (workspaceStore.recents.first?.documentKey ?? ""),
            activeDocumentTitle: doc?.name ?? (workspaceStore.recents.first?.name ?? "暂无最近文稿"),
            activeSubjectShortName: doc?.subject.shortName ?? "学习",
            currentPage: currentPage,
            totalPages: totalPages,
            totalLibraryCount: allDocs.count,
            bookmarks: Array(bookmarkEntries),
            isFocusActive: liveActivity.isFocusActive,
            focusStartedAt: liveActivity.startedAt,
            focusTargetEndAt: liveActivity.targetEndAt,
            queueHeadTitle: queueService.headItem?.title,
            queueHeadSubject: queueService.headItem?.subject,
            queueHeadKind: queueService.headItem?.kind,
            queuePendingCount: queueService.pendingCount,
            updatedAt: Date()
        )
        StudyWidgetStore.shared.saveSnapshot(snapshot, reloadWidgets: true)
        StudyQuickActionManager.refreshShortcutItems(
            recents: workspaceStore.recents,
            bookmarkCount: workspaceStore.bookmarks.count
        )

        if let doc, liveActivity.isFocusActive {
            liveActivity.updateLiveDocumentProgress(
                documentTitle: doc.name,
                documentKey: doc.logicalKey,
                subjectShortName: doc.subject.shortName,
                currentPage: currentPage,
                totalPages: totalPages
            )
        }

        if includeSpotlight {
            StudySpotlightIndexer.indexLibraryAndBookmarks(
                documents: allDocs,
                bookmarks: workspaceStore.bookmarks,
                recents: workspaceStore.recents
            )
        }
    }

    private func handleDeepLinkURL(_ url: URL) {
        guard let action = StudyDeepLink.parse(url) else { return }
        switch action {
        case .continueLastReading:
            if let recent = workspaceStore.recents.first {
                workspaceStore.openRecent(recent)
                workbench.reconcileWithWorkspaceSelection(workspaceStore: workspaceStore)
            }
        case .openBookmarks:
            sidebarTab = .bookmarks
            withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                isSidebarPresented = true
            }
        case .openQueueHead:
            Task { @MainActor in
                let item = await queueService.refreshHead() ?? queueService.headItem
                if let item {
                    openQueueItemInBlankPageWorkbench(item)
                } else {
                    showToast("学习队列已清空")
                }
            }
        case .openDocument(let logicalKey, let pageIndex):
            if let node = workspaceStore.findDocumentNode(logicalKey: logicalKey) {
                openDocumentInPane(node, paneID: focusedPane.paneID, atPage: pageIndex)
            }
        case .focusSession(let command, let minutes):
            switch command {
            case "stop":
                liveActivity.stopFocusSession()
                showToast("已结束专注计时")
            case "toggle":
                if liveActivity.isFocusActive {
                    liveActivity.stopFocusSession()
                    showToast("已结束专注计时")
                } else {
                    startLiveFocusSession(durationMinutes: minutes)
                }
            default:
                startLiveFocusSession(durationMinutes: minutes)
            }
        }
    }

    private func returnToLibraryHome() {
        workbench.flushAllPendingSaves()
        DrawingStore.shared.flushMetadataImmediately()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
            isSidebarPresented = false
            isFeynmanRecallActive = false
            workbench.resetAllPanes()
            workspaceStore.selectedDocument = nil
        }
        sceneSnapshotJSON = ""
        syncPlatformSnapshots()
    }

    private func openDocumentInPane(_ node: DocumentNode, paneID: WorkspacePaneID, atPage initialPage: Int?) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            workbench.openDocument(node, in: paneID, atPage: initialPage, workspaceStore: workspaceStore)
        }
        loadPairedTeXIfNeeded()
        syncPlatformSnapshots()
        persistSceneSnapshot()
    }

    private func triggerSameDocumentDualSplit(preferredRatio: Double?, from sourcePaneID: WorkspacePaneID? = nil) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var pages: (leftPage: Int, rightPage: Int)?
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            let resolved = SplitRatioAllocator.clamp(preferredRatio ?? sceneSplitRatio)
            sceneSplitRatio = resolved
            inspectorSplitRatio = resolved
            pages = workbench.splitCurrentDocumentForReadingAndAnswering(from: sourcePaneID, workspaceStore: workspaceStore)
        }
        persistSceneSnapshot()
        if let pages {
            showToast("已双开：左 P.\(pages.leftPage) · 右 P.\(pages.rightPage)")
        }
    }

    private func persistSceneSnapshot() {
        #if DEBUG
        if DebugLaunchScenario.active != nil { return }
        #endif
        let snapshot = workbench.makeSceneSnapshot(splitRatio: sceneSplitRatio)
        let encoded = snapshot.encodeToJSON()
        if !encoded.isEmpty && encoded != sceneSnapshotJSON {
            sceneSnapshotJSON = encoded
        }
    }

    private func restoreSceneSnapshotIfNeeded() {
        guard !didRestoreSceneSnapshot else { return }
        #if DEBUG
        if DebugLaunchScenario.active != nil {
            didRestoreSceneSnapshot = true
            return
        }
        #endif
        guard let snapshot = WorkbenchSceneSnapshot.decode(from: sceneSnapshotJSON) else {
            return
        }
        let allDocs = workspaceStore.allLibraryDocuments()
        guard !allDocs.isEmpty else { return }
        var byKey: [String: DocumentNode] = [:]
        for doc in allDocs {
            byKey[doc.logicalKey] = doc
        }
        let restored = workbench.restore(
            from: snapshot,
            availableDocumentsByKey: byKey,
            workspaceStore: workspaceStore
        )
        if restored {
            sceneSplitRatio = SplitRatioAllocator.clamp(snapshot.splitRatio)
            didRestoreSceneSnapshot = true
            loadPairedTeXIfNeeded()
            syncPlatformSnapshots()
        }
    }

    private func refreshOpenTabsFromLibrary() {
        let allDocs = workspaceStore.allLibraryDocuments()
        var byKey: [String: DocumentNode] = [:]
        for doc in allDocs {
            byKey[doc.logicalKey] = doc
        }
        for pane in workbench.allPanes {
            pane.refreshMetadata(from: byKey)
        }
    }

    private func completeActiveQueueItemAndAdvance() async {
        guard let current = queueService.activeQueueItem else { return }
        workbench.flushAllPendingSaves()
        let next = await queueService.markDone(itemID: current.id)
        if let next {
            openQueueItemInBlankPageWorkbench(next)
            showToast("已完成，已切到下一项：\(next.title)")
        } else {
            queueService.activeQueueItem = nil
            showToast("已完成！学习队列已清空")
        }
        syncPlatformSnapshots()
    }

    private func openQueueItemInBlankPageWorkbench(_ item: StudyQueueItem) {
        let resolvedNode = resolveQueueDocumentNode(for: item)
        let studyMode = item.studyMode.trimmingCharacters(in: .whitespacesAndNewlines)
        if studyMode == "blank_page" || studyMode.isEmpty {
            DrawingStore.shared.setScratchTemplateRaw("blank", for: resolvedNode.logicalKey)
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            workbench.openDocument(resolvedNode, in: .left, atPage: nil, workspaceStore: workspaceStore)
            workbench.auxiliaryHostPaneID = .left
            if studyMode == "read_only" {
                workbench.auxiliaryMode = .none
                workbench.isSplitActive = false
            } else {
                workbench.auxiliaryMode = .scratchpad
                workbench.isSplitActive = true
                sceneSplitRatio = 0.50
                inspectorSplitRatio = 0.50
            }
        }
        queueService.activeQueueItem = item
        loadPairedTeXIfNeeded()
        syncPlatformSnapshots()
        persistSceneSnapshot()
    }

    private func resolveQueueDocumentNode(for item: StudyQueueItem) -> DocumentNode {
        let allDocs = workspaceStore.allLibraryDocuments()
        let rawDrivePath = item.drivePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if !rawDrivePath.isEmpty {
            let targetLower = rawDrivePath.lowercased()
            let targetKey = StableKeyBuilder.logicalKey(for: rawDrivePath)
            let targetFileName = (rawDrivePath as NSString).lastPathComponent.lowercased()

            if let exact = allDocs.first(where: {
                $0.relativePath.replacingOccurrences(of: "\\", with: "/").lowercased() == targetLower
            }) {
                return exact
            }
            if let suffixMatch = allDocs.first(where: {
                $0.relativePath.replacingOccurrences(of: "\\", with: "/").lowercased().hasSuffix("/" + targetLower)
            }) {
                return suffixMatch
            }
            if let keyMatch = allDocs.first(where: { $0.logicalKey == targetKey }) {
                return keyMatch
            }
            if !targetFileName.isEmpty,
               let nameMatch = allDocs.first(where: { $0.name.lowercased() == targetFileName }) {
                return nameMatch
            }
        }

        let previewURL = writeQueuePreviewHTML(for: item)
        let subject = SubjectTag.infer(from: item.subject)
        return DocumentNode(
            id: "queue/item_\(item.id)",
            name: "\(item.title).html",
            url: previewURL,
            relativePath: "queue/item_\(item.id).html",
            logicalKey: "queue/item_\(item.id)",
            kind: .html,
            subject: subject,
            fileSize: 0,
            modifiedAt: Date(),
            pairedTeXURL: nil,
            isRecentlyUpdated: false,
            children: nil
        )
    }

    private func writeQueuePreviewHTML(for item: StudyQueueItem) -> URL {
        let fm = FileManager.default
        let baseDir = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory)
            .appendingPathComponent("StudyOS/QueuePreview", isDirectory: true)
        try? fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let fileURL = baseDir.appendingPathComponent("queue_item_\(item.id).html")

        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&#39;")
        }

        let noteHTML = item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "<p class=\"note\">\(esc(item.note))</p>"
        let pathHTML = item.drivePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "<div class=\"meta-line\">Drive 路径：<code>\(esc(item.drivePath))</code>（本地尚未同步该实体文件）</div>"
        let linkHTML: String = {
            guard let url = item.resolvedExternalURL else { return "" }
            let href = esc(url.absoluteString)
            return "<a class=\"btn\" href=\"\(href)\" target=\"_blank\" rel=\"noopener noreferrer\">打开原件 / 外部链接 ↗</a>"
        }()

        let html = """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta name="color-scheme" content="light dark">
          <style>
            :root { --bg:#FAF9F5; --card:#FFFFFF; --line:rgba(0,0,0,0.09); --ink:#1E2024; --muted:#5C626E; --accent:#255480; }
            @media (prefers-color-scheme: dark) {
              :root { --bg:#15171B; --card:#1D2026; --line:rgba(255,255,255,0.12); --ink:#E6E8EC; --muted:#9AA1AD; --accent:#64A2DC; }
            }
            * { box-sizing:border-box; margin:0; padding:0; }
            body { font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif; background:var(--bg); color:var(--ink); padding:24px 20px; line-height:1.6; }
            .card { background:var(--card); border:0.75px solid var(--line); border-radius:14px; padding:20px; max-width:680px; margin:0 auto; }
            .tags { display:flex; flex-wrap:wrap; gap:8px; margin-bottom:14px; }
            .tag { font-size:12px; padding:3px 10px; border-radius:999px; border:0.75px solid var(--line); color:var(--muted); }
            .tag-accent { color:var(--accent); border-color:var(--accent); }
            h1 { font-size:21px; font-weight:650; line-height:1.4; margin-bottom:12px; }
            .note { font-size:15px; color:var(--muted); border-left:2px solid var(--line); padding-left:12px; margin-bottom:16px; }
            .meta-line { font-size:12px; color:var(--muted); margin-bottom:16px; word-break:break-all; }
            code { font-family:ui-monospace,Menlo,monospace; }
            .btn { display:inline-block; padding:11px 18px; border-radius:999px; background:var(--accent); color:#fff; text-decoration:none; font-size:14px; font-weight:600; }
          </style>
        </head>
        <body>
          <article class="card">
            <div class="tags">
              <span class="tag tag-accent">#1 学习队列</span>
              <span class="tag">\(esc(item.subject))</span>
              <span class="tag">\(esc(item.kind))</span>
            </div>
            <h1>\(esc(item.title))</h1>
            \(noteHTML)
            \(pathHTML)
            \(linkHTML)
          </article>
        </body>
        </html>
        """
        try? html.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    private func handleExtractedSnippet(
        _ image: UIImage,
        for doc: DocumentNode,
        pageIndex: Int,
        sourcePaneID: WorkspacePaneID
    ) {
        let savedFileName = DrawingStore.shared.saveSnippetImage(
            image,
            documentKey: doc.logicalKey,
            sourcePageIndex: max(0, pageIndex)
        )
        if savedFileName != nil {
            NotificationCenter.default.post(name: Notification.Name("studyos.scratchSnippetsDidUpdate"), object: nil)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                workbench.openAuxiliaryMode(.scratchpad, for: sourcePaneID)
            }
            showToast("已摘录至演算草稿")
        } else {
            showToast("摘录保存失败，请重试")
        }
    }

    private func handleSelectionAsk(
        _ image: UIImage,
        normalizedRect: CGRect,
        for doc: DocumentNode,
        pageIndex: Int,
        includeOCR: Bool
    ) {
        let safePage = max(0, pageIndex)
        let ocrSnippet = includeOCR
            ? StudyOCRIndexService.shared.textSnippet(
                documentKey: doc.logicalKey,
                pageIndex: safePage,
                intersecting: normalizedRect
            )
            : nil
        let context = SelectionAskContext(
            documentKey: doc.logicalKey,
            pageIndex: safePage,
            normalizedRect: normalizedRect,
            ocrSnippet: ocrSnippet,
            question: ""
        )
        activeAskPayload = SelectionAskPayload(
            image: image,
            context: context,
            documentTitle: doc.name
        )
    }

    private func handleOnAppear() {
        eInkStore.updateDarkMode(colorScheme == .dark)
        let initialRatio = WorkbenchSceneSnapshot.decode(from: sceneSnapshotJSON)?.splitRatio ?? inspectorSplitRatio
        sceneSplitRatio = SplitRatioAllocator.clamp(initialRatio)
        inspectorSplitRatio = SplitRatioAllocator.clamp(inspectorSplitRatio)

        workbench.onInkDirtyForSync = { doc, dirtyPages in
            guard backgroundAutoSync,
                  googleDriveAuth.isSignedIn,
                  !googleDriveSync.isSyncing,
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

        restoreSceneSnapshotIfNeeded()
        if !didRestoreSceneSnapshot {
            if workspaceStore.selectedDocument == nil, let recent = workspaceStore.recents.first {
                workspaceStore.openRecent(recent)
            }
            workbench.reconcileWithWorkspaceSelection(workspaceStore: workspaceStore)
        }
        loadPairedTeXIfNeeded()
        liveActivity.reconcileExistingActivities()
        syncPlatformSnapshots(includeSpotlight: true)

        Task { @MainActor in
            await queueService.refreshHead()
        }

        if let pendingURL = StudyWidgetStore.shared.consumePendingURLCommand() {
            handleDeepLinkURL(pendingURL)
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
            liveActivity.reconcileExistingActivities()
            Task { @MainActor in
                await queueService.refreshHead()
            }
            if let pendingURL = StudyWidgetStore.shared.consumePendingURLCommand() {
                handleDeepLinkURL(pendingURL)
            }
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
            workbench.flushAllPendingSaves()
            DrawingStore.shared.flushMetadataImmediately()
            persistSceneSnapshot()
            syncPlatformSnapshots()
            if backgroundAutoSync, googleDriveAuth.isSignedIn {
                var pagesByDocKey: [String: (doc: DocumentNode, pages: Set<Int>)] = [:]
                for pane in workbench.allPanes {
                    if let doc = pane.selectedDocument, doc.kind == .pdf {
                        var entry = pagesByDocKey[doc.logicalKey] ?? (doc, Set<Int>())
                        entry.pages.insert(max(0, pane.currentPageIndex))
                        pagesByDocKey[doc.logicalKey] = entry
                    }
                }
                for item in pagesByDocKey.values {
                    OfflineUploadQueue.shared.enqueue(
                        relativePath: item.doc.relativePath,
                        pageIndices: item.pages,
                        notebookIndices: nil
                    )
                    Task { @MainActor in
                        await googleDriveSync.uploadSingleDocumentInk(
                            for: item.doc,
                            authService: googleDriveAuth,
                            targetPageIndices: item.pages
                        )
                    }
                }
            }
        @unknown default:
            break
        }
    }

    private func shiftAnnotations(delta: Int) {
        guard let doc = activeDocument else { return }
        let total = max(1, focusedPane.currentTotalPages, workspaceStore.activeContext.totalPages)
        workbench.flushAllPendingSaves()
        DrawingStore.shared.shiftAllPages(documentKey: doc.logicalKey, delta: delta, pageCount: total)
        workbench.reloadAllPDFDocuments()
        showShiftPopover = false
        showToast(delta > 0 ? "批注已后移 1 页" : "批注已前移 1 页")
    }

    private func loadPairedTeXIfNeeded() {
        pairedTeXContent = ""
        pairedTeXOutline = []
        guard let doc = activeDocument,
              let texURL = doc.pairedTeXURL ?? (doc.kind == .latex ? doc.url : nil),
              let data = LibraryWatcher.coordinatedReadData(from: texURL),
              let source = String(data: data, encoding: .utf8) else { return }
        pairedTeXContent = source
        pairedTeXOutline = TeXParser.parseOutline(from: source)
    }

    private func copyCurrentPageReference(for doc: DocumentNode, intent: String? = nil, includePreviousPage: Bool = false) {
        let activePane = focusedPane
        let pageIdx = activePane.currentPageIndex
        let totalCount = max(1, activePane.currentTotalPages, workspaceStore.activeContext.totalPages)
        let ref: String
        if doc.kind == .pdf {
            let page = max(1, pageIdx + 1)
            var refBody = includePreviousPage && page > 1
                ? "\(doc.relativePath) 第 \(page - 1)–\(page)/\(totalCount) 页"
                : "\(doc.relativePath) 第 \(page)/\(totalCount) 页"
            if workbench.isSamePDFDualEditing {
                let otherPane = workbench.pane(for: activePane.paneID.opposite)
                let otherPage = max(1, otherPane.currentPageIndex + 1)
                if otherPage != page {
                    refBody += "（双窗对照第 \(otherPage) 页）"
                }
            }
            if activePane.pdfController.isScratchpadOpen {
                refBody += " | 草稿 \(max(1, activePane.pdfController.scratchPageIndex + 1))/\(max(1, activePane.pdfController.scratchPageTotal))"
            }
            if let intent, !intent.isEmpty { refBody += " \(intent)" }
            ref = refBody
        } else {
            ref = doc.relativePath
        }
        GeminiBridge.copyTextToPasteboard(ref)
        if doc.kind == .pdf {
            workbench.flushAllPendingSaves()
            if googleDriveAuth.isSignedIn {
                showToast("已复制定位，正在同步笔迹…")
                Task { @MainActor in
                    var targetPages: Set<Int> = (includePreviousPage && pageIdx > 0) ? [pageIdx - 1, pageIdx] : [max(0, pageIdx)]
                    if workbench.isSamePDFDualEditing {
                        for pane in workbench.allPanes {
                            targetPages.insert(max(0, pane.currentPageIndex))
                        }
                    }
                    let targetNotebook: Set<Int>? = activePane.pdfController.isScratchpadOpen
                        ? [max(0, activePane.pdfController.scratchPageIndex)]
                        : nil
                    let outcome = await googleDriveSync.uploadSingleDocumentInkWithTimeout(
                        for: doc,
                        authService: googleDriveAuth,
                        targetPageIndices: targetPages,
                        targetNotebookIndices: targetNotebook,
                        timeoutSeconds: 5.0
                    )
                    switch outcome {
                    case .uploaded: showToast("已复制并同步：\(ref)")
                    case .skipped: showToast("已复制：\(ref)")
                    case .timedOut: showToast("已复制定位，后台继续同步")
                    case .failed: showToast("已复制定位，笔迹待联网补传")
                    }
                }
                return
            }
        }
        showToast("已复制：\(ref)")
    }

    private func copyCurrentPageImage() {
        guard let doc = activeDocument else { return }
        switch doc.kind {
        case .pdf:
            if let image = focusedPane.pdfController.renderCurrentPageSnapshot() {
                GeminiBridge.copyImageToPasteboard(image)
                showToast("已复制当前页图")
            } else {
                showToast("生成页图失败")
            }
        case .html:
            focusedPane.htmlSnapshotController.captureSnapshot { image in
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

    private func shareCurrentPage() {
        guard let doc = activeDocument else { return }
        let ctx = workspaceStore.activeContext
        let prompt = GeminiBridge.buildPromptTemplate(
            documentTitle: ctx.documentTitle,
            pageLabel: ctx.pageLabel,
            snippet: ctx.effectiveSnippet
        )
        switch doc.kind {
        case .pdf:
            var items: [Any] = []
            workbench.flushAllPendingSaves()
            let pageIdx = focusedPane.currentPageIndex
            let liveInk = focusedPane.pdfController.activeCanvasView?.document
            if let vectorURL = DrawingStore.shared.exportSingleAnnotatedPageVectorPDF(
                documentKey: doc.logicalKey,
                sourcePDFURL: doc.url,
                pageIndex: pageIdx,
                liveInk: liveInk,
                suggestedTitle: doc.name
            ) {
                items.append(vectorURL)
            } else if let image = focusedPane.pdfController.renderCurrentPageSnapshot() {
                items.append(image)
            }
            items.append(prompt)
            GeminiBridge.presentShareSheet(items: items)
        case .html:
            focusedPane.htmlSnapshotController.captureSnapshot { image in
                var items: [Any] = []
                if let image { items.append(image) }
                items.append(prompt)
                GeminiBridge.presentShareSheet(items: items)
            }
        default:
            GeminiBridge.presentShareSheet(items: [prompt])
        }
    }

    private func exportFullVectorAnnotatedPDF() {
        guard let doc = activeDocument, doc.kind == .pdf else { return }
        workbench.flushAllPendingSaves()
        showToast("正在导出矢量批注 PDF…")
        Task { @MainActor in
            if let exportedURL = await DrawingStore.shared.flattenAnnotatedPDFAsync(
                documentKey: doc.logicalKey,
                sourcePDFURL: doc.url
            ) {
                GeminiBridge.presentShareSheet(items: [exportedURL])
            } else {
                showToast("当前文档暂无批注或导出失败")
            }
        }
    }

    private func restoreClearedPageIfAvailable() {
        guard let doc = activeDocument, doc.kind == .pdf else { return }
        let pageIdx = focusedPane.currentPageIndex
        if DrawingStore.shared.restoreLastClearedPage(documentKey: doc.logicalKey, pageIndex: pageIdx, editorID: nil) != nil {
            showToast("已恢复刚清空的批注")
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
            openDebugSamplePDF(withAuxiliary: .scratchpad, splitSamePDF: false)
        case .openSamplePDF:
            openDebugSamplePDF(withAuxiliary: .none, splitSamePDF: false)
        case .openDualSamePDF:
            openDebugSamplePDF(withAuxiliary: .none, splitSamePDF: true)
        }
    }

    private func openDebugSamplePDF(withAuxiliary mode: WorkspaceInspectorMode, splitSamePDF: Bool) {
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
            let page2Ink = StudyInkDocument(strokes: [
                StudyOSDebugFixtures.makeSampleStroke(
                    points: [CGPoint(x: 64, y: 210), CGPoint(x: 280, y: 210)],
                    color: .blue,
                    brush: .fountain,
                    width: 2.6
                ),
                StudyOSDebugFixtures.makeSampleStroke(
                    points: [CGPoint(x: 64, y: 248), CGPoint(x: 340, y: 248)],
                    color: .black,
                    brush: .fountain,
                    width: 2.4
                )
            ])
            DrawingStore.shared.saveInkDocument(
                page2Ink,
                documentKey: node.logicalKey,
                pageIndex: 1,
                pdfURL: pdfURL
            )
            workbench.openDocument(node, in: .left, atPage: 0, workspaceStore: workspaceStore)
            if splitSamePDF {
                withAnimation(.none) {
                    inspectorSplitRatio = SplitRatioPreset.twoToThree.ratio
                    _ = workbench.splitCurrentDocumentForReadingAndAnswering(workspaceStore: workspaceStore)
                }
            } else if mode != .none {
                withAnimation(.none) {
                    inspectorSplitRatio = 0.50
                    workbench.toggleAuxiliaryMode(mode)
                }
            }
        }
    }
#endif
}

private struct WorkspaceDocumentPaneView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @ObservedObject var pane: DocumentPaneState

    let isSplitActive: Bool
    let isDualDocumentSplit: Bool
    let isFocused: Bool
    let isChromeHidden: Bool
    @Binding var pencilOnly: Bool
    var toolStore: StudyInkToolStore

    let onFocus: () -> Void
    let onSelectTab: (DocumentNode) -> Void
    let onCloseTab: (DocumentNode) -> Void
    let onSplitSameDocument: () -> Void
    let onOpenDocumentInThisPane: (DocumentNode, Int?) -> Void
    let onOpenDocumentInOtherPane: (DocumentNode, Int?) -> Void
    let onMoveTabToOtherPane: (DocumentNode) -> Void
    let onShowFileImporter: () -> Void
    let onShowPageNavigator: () -> Void
    let onClosePane: (() -> Void)?
    let onPDFUpdated: (Int) -> Void
    let onExtractSnippet: (UIImage, DocumentNode, Int) -> Void
    var onAskSelection: ((UIImage, CGRect, DocumentNode, Int) -> Void)? = nil
    let onPageScrolled: () -> Void

    private var shouldShowTabStrip: Bool {
        !isChromeHidden && (isDualDocumentSplit || pane.tabs.count > 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            if shouldShowTabStrip {
                MultiDocPaneTabHeader(
                    pane: pane,
                    isSplitActive: isDualDocumentSplit,
                    isFocused: isFocused,
                    onFocus: onFocus,
                    onSelectTab: onSelectTab,
                    onCloseTab: onCloseTab,
                    onSplitSameDocument: onSplitSameDocument,
                    onOpenDocumentInThisPane: onOpenDocumentInThisPane,
                    onOpenDocumentInOtherPane: onOpenDocumentInOtherPane,
                    onMoveTabToOtherPane: onMoveTabToOtherPane,
                    onShowFileImporter: onShowFileImporter,
                    onShowPageNavigator: onShowPageNavigator,
                    onClosePane: onClosePane
                )
            }

            if let doc = pane.selectedDocument {
                documentCanvas(for: doc)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyPanePlaceholder
            }
        }
        .background(StudyDesign.paperSurface(colorScheme))
    }

    @ViewBuilder
    private func documentCanvas(for doc: DocumentNode) -> some View {
        if pane.showPairedTeXSource, let texURL = doc.pairedTeXURL {
            PlainTextPreviewView(fileURL: texURL, kind: .latex) { content in
                if isFocused {
                    workspaceStore.updateContext(
                        pageIndex: pane.currentPageIndex,
                        totalPages: pane.currentTotalPages,
                        activeTeXSnippet: String(content.prefix(2800))
                    )
                }
            }
            .simultaneousGesture(TapGesture().onEnded { onFocus() })
        } else {
            switch doc.kind {
            case .pdf:
                PDFAnnotatorView(
                    documentNode: doc,
                    controller: pane.pdfController,
                    pencilOnly: $pencilOnly,
                    twoColumnDraft: .constant(false),
                    showToolPicker: .constant(false),
                    onPDFUpdated: onPDFUpdated,
                    toolStore: toolStore,
                    onExtractSelectionToScratchpad: { image in
                        onExtractSnippet(image, doc, pane.currentPageIndex)
                    },
                    onAskSelectionSnapshot: { image, normalizedRect, pageIdx in
                        onAskSelection?(image, normalizedRect, doc, pageIdx)
                    },
                    requestedPageIndex: pane.requestedPageIndex,
                    isFocusedPane: isFocused,
                    onPageLocationChanged: { pageIdx, total, pageText in
                        let didChangePage = pane.currentPageIndex != pageIdx
                        pane.recordScrollPageChange(
                            pageIndex: pageIdx,
                            totalPages: total,
                            pageText: pageText,
                            for: doc.logicalKey
                        )
                        workspaceStore.recordRecentPage(for: doc, pageIndex: pageIdx)
                        if didChangePage {
                            onPageScrolled()
                        }
                    },
                    onSelectionTextChanged: { selectedText in
                        pane.recordSelectionChange(selectedText, for: doc.logicalKey)
                    },
                    onUserInteraction: {
                        onFocus()
                    }
                )
            case .html:
                HTMLReaderView(fileURL: doc.url, snapshotController: pane.htmlSnapshotController) { extractedText in
                    pane.recordScrollPageChange(pageIndex: 0, totalPages: 1, pageText: extractedText, for: doc.logicalKey)
                    if isFocused {
                        workspaceStore.updateContext(pageIndex: 0, totalPages: 1, pageTextSnippet: extractedText)
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { onFocus() })
            case .markdown, .latex:
                PlainTextPreviewView(fileURL: doc.url, kind: doc.kind) { extractedText in
                    pane.recordScrollPageChange(pageIndex: 0, totalPages: 1, pageText: extractedText, for: doc.logicalKey)
                    if isFocused {
                        workspaceStore.updateContext(
                            pageIndex: 0,
                            totalPages: 1,
                            pageTextSnippet: extractedText,
                            activeTeXSnippet: doc.kind == .latex ? String(extractedText.prefix(2800)) : ""
                        )
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { onFocus() })
            default:
                ContentUnavailableView("暂不支持预览", systemImage: "doc.questionmark", description: Text(doc.name))
            }
        }
    }

    private var emptyPanePlaceholder: some View {
        VStack(spacing: StudyDesign.spacingM) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
            Text("选择或导入一份文稿")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Button(action: onShowFileImporter) {
                Label("导入文件", systemImage: "plus")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, StudyDesign.spacingM)
                    .frame(minHeight: StudyDesign.minTapTarget)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { onFocus() }
    }
}

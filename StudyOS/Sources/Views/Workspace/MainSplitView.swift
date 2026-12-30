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
    @ObservedObject private var toolStore = StudyInkToolStore.shared
    @ObservedObject private var liveActivity = StudyLiveActivityController.shared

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
    @State private var navigatorPaneID: WorkspacePaneID = .primary
    @State private var showShiftPopover: Bool = false
    @State private var showFolderImporter: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var fileImportTargetPaneID: WorkspacePaneID? = nil
    @State private var showClearConfirm: Bool = false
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
        ZStack(alignment: .leading) {
            NavigationStack {
                VStack(spacing: 0) {
                    if !isChromeHidden {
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
                            onOpenDocumentInPrimaryPane: { node, page in
                                openDocumentInPane(node, paneID: .primary, atPage: page)
                            },
                            onShowFileImporter: {
                                fileImportTargetPaneID = .primary
                                showFileImporter = true
                            },
                            onAlignSecondaryNextPage: {
                                workbench.alignSecondaryToNextPage()
                                let rightPage = workbench.secondaryPane.currentPageIndex + 1
                                showToast("右窗已对齐第 \(rightPage) 页")
                            },
                            onSwapSplitPanes: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                    workbench.swapPanes()
                                }
                                persistSceneSnapshot()
                            },
                            onCloseSplit: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                                    workbench.closeSecondarySplit(mergeTabsIntoPrimary: true, workspaceStore: workspaceStore)
                                }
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
                            onShowToast: showToast
                        )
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
                            isPhoneCompanionCoveringReader: isPhoneAuxiliaryActive,
                            toastMessage: toastMessage,
                            onShowToast: showToast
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
                    onOpenInPrimaryPane: { node, page in
                        openDocumentInPane(node, paneID: focusedPane.paneID, atPage: page)
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                            isSidebarPresented = false
                        }
                    },
                    onOpenInSecondaryPane: { node, page in
                        openDocumentInPane(node, paneID: .secondary, atPage: page)
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                            isSidebarPresented = false
                        }
                        showToast("已在副窗并排打开：\(node.name)")
                    }
                )
                .transition(.move(edge: .leading).combined(with: .opacity))
                .zIndex(41)
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showInteractiveCardSheet) {
            InteractiveCardSheet(documentTitle: activeDocument?.name ?? "StudyOS")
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
                    syncPlatformSnapshots()
                },
                onCancel: { editingBookmark = nil }
            )
        }
        .confirmationDialog("清空当前窗口本页手写批注？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空本页", role: .destructive) { focusedPane.pdfController.clearPage() }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showFolderImporter) {
            FolderDocumentPicker(
                onPick: { url in
                    showFolderImporter = false
                    workbench.primaryPane.tabs.removeAll()
                    workbench.primaryPane.selectedDocument = nil
                    workbench.secondaryPane.tabs.removeAll()
                    workbench.secondaryPane.selectedDocument = nil
                    workbench.isSplitActive = false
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
        .onChange(of: sceneSplitRatio) { _, newRatio in
            inspectorSplitRatio = SplitRatioAllocator.clamp(newRatio)
            persistSceneSnapshot()
        }
        .onChange(of: workbench.isSplitActive) { _, _ in
            persistSceneSnapshot()
        }
        .onChange(of: workbench.isSplitSwapped) { _, _ in
            persistSceneSnapshot()
        }
        .onChange(of: workbench.auxiliaryMode) { _, _ in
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
        .onReceive(NotificationCenter.default.publisher(for: .studyOSHandleDeepLink)) { note in
            if let url = note.object as? URL {
                handleDeepLinkURL(url)
            }
        }
    }

    @ViewBuilder
    private var detailReader: some View {
        if workbench.primaryPane.selectedDocument == nil
            && workbench.secondaryPane.selectedDocument == nil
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
            let showSideBySideSplit = workbench.isSplitActive && canSplitSideBySide
            let showPhoneFullWidthAux = workbench.isSplitActive && !canSplitSideBySide && workbench.auxiliaryMode != .none
            let clampedRatio = SplitRatioAllocator.clamp(sceneSplitRatio)
            let dividerWidth: CGFloat = 16
            let availableWidth = max(1, totalWidth - (showSideBySideSplit ? dividerWidth : 0))
            let primaryWidth = showSideBySideSplit ? availableWidth * clampedRatio : totalWidth
            let secondaryWidth = max(1, availableWidth - primaryWidth)

            if showPhoneFullWidthAux, let primaryDoc = workbench.primaryPane.selectedDocument ?? workspaceStore.selectedDocument {
                auxiliaryPane(for: primaryDoc, isPhoneFullWidth: true)
                    .frame(width: totalWidth)
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    if showSideBySideSplit && workbench.isSplitSwapped {
                        secondarySplitSlot(showSplit: showSideBySideSplit)
                            .frame(width: secondaryWidth)
                            .frame(maxHeight: .infinity)
                            .transition(.move(edge: .leading).combined(with: .opacity))

                        SplitRatioDividerView(
                            splitRatio: $sceneSplitRatio,
                            isSwapped: workbench.isSplitSwapped,
                            totalAvailableWidth: availableWidth,
                            onResetToHalf: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    sceneSplitRatio = 0.50
                                }
                                showToast("已恢复 50:50 对称比例")
                            },
                            livePreviewRatio: $liveSplitPreviewRatio
                        )
                        .frame(width: dividerWidth)
                        .frame(maxHeight: .infinity)
                    }

                    WorkspaceDocumentPaneView(
                        pane: workbench.primaryPane,
                        isSplitActive: showSideBySideSplit,
                        isFocused: !showSideBySideSplit || workbench.auxiliaryMode != .none || workbench.focusedPaneID == .primary,
                        isChromeHidden: isChromeHidden,
                        pencilOnly: $pencilOnly,
                        toolStore: toolStore,
                        onFocus: {
                            workbench.focusPane(.primary, workspaceStore: workspaceStore)
                        },
                        onSelectTab: { tab in
                            workbench.primaryPane.selectTab(tab)
                            workbench.focusPane(.primary, workspaceStore: workspaceStore)
                            loadPairedTeXIfNeeded()
                            syncPlatformSnapshots()
                            persistSceneSnapshot()
                        },
                        onCloseTab: { tab in
                            workbench.closeTab(tab, in: .primary, workspaceStore: workspaceStore)
                            loadPairedTeXIfNeeded()
                            syncPlatformSnapshots()
                            persistSceneSnapshot()
                        },
                        onSplitSameDocument: {
                            triggerSameDocumentDualSplit(preferredRatio: nil)
                        },
                        onOpenDocumentInThisPane: { node, page in
                            openDocumentInPane(node, paneID: .primary, atPage: page)
                        },
                        onOpenDocumentInOtherPane: { node, page in
                            openDocumentInPane(node, paneID: .secondary, atPage: page)
                        },
                        onShowFileImporter: {
                            fileImportTargetPaneID = .primary
                            showFileImporter = true
                        },
                        onShowPageNavigator: {
                            navigatorPaneID = .primary
                            navigatorInitialTab = .thumbnails
                            showNavigatorSheet = true
                        },
                        onCloseSecondaryPane: nil,
                        onPDFUpdated: { realignedCount in
                            showToast(realignedCount > 0 ? "已更新至新版 PDF · 批注已自动对齐" : "已加载新版 PDF")
                        },
                        onExtractSnippet: { image, doc, pageIdx in
                            handleExtractedSnippet(image, for: doc, pageIndex: pageIdx)
                        },
                        onPageScrolled: {
                            syncPlatformSnapshots()
                            persistSceneSnapshot()
                        }
                    )
                    .frame(width: primaryWidth)
                    .frame(maxHeight: .infinity)

                    if showSideBySideSplit && !workbench.isSplitSwapped {
                        SplitRatioDividerView(
                            splitRatio: $sceneSplitRatio,
                            isSwapped: workbench.isSplitSwapped,
                            totalAvailableWidth: availableWidth,
                            onResetToHalf: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    sceneSplitRatio = 0.50
                                }
                                showToast("已恢复 50:50 对称比例")
                            },
                            livePreviewRatio: $liveSplitPreviewRatio
                        )
                        .frame(width: dividerWidth)
                        .frame(maxHeight: .infinity)

                        secondarySplitSlot(showSplit: showSideBySideSplit)
                            .frame(width: secondaryWidth)
                            .frame(maxHeight: .infinity)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .overlay(alignment: .leading) {
                    if showSideBySideSplit, let previewRatio = liveSplitPreviewRatio {
                        let clampedPreview = SplitRatioAllocator.clamp(previewRatio)
                        let leftFraction = workbench.isSplitSwapped ? (1.0 - clampedPreview) : clampedPreview
                        let guideX = availableWidth * leftFraction + dividerWidth * 0.5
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

    @ViewBuilder
    private func secondarySplitSlot(showSplit: Bool) -> some View {
        if workbench.auxiliaryMode == .none {
            WorkspaceDocumentPaneView(
                pane: workbench.secondaryPane,
                isSplitActive: showSplit,
                isFocused: workbench.focusedPaneID == .secondary,
                isChromeHidden: isChromeHidden,
                pencilOnly: $pencilOnly,
                toolStore: toolStore,
                onFocus: {
                    workbench.focusPane(.secondary, workspaceStore: workspaceStore)
                },
                onSelectTab: { tab in
                    workbench.secondaryPane.selectTab(tab)
                    workbench.focusPane(.secondary, workspaceStore: workspaceStore)
                    loadPairedTeXIfNeeded()
                    syncPlatformSnapshots()
                    persistSceneSnapshot()
                },
                onCloseTab: { tab in
                    workbench.closeTab(tab, in: .secondary, workspaceStore: workspaceStore)
                    loadPairedTeXIfNeeded()
                    syncPlatformSnapshots()
                    persistSceneSnapshot()
                },
                onSplitSameDocument: {
                    workbench.alignSecondaryToNextPage()
                },
                onOpenDocumentInThisPane: { node, page in
                    openDocumentInPane(node, paneID: .secondary, atPage: page)
                },
                onOpenDocumentInOtherPane: { node, page in
                    openDocumentInPane(node, paneID: .primary, atPage: page)
                },
                onShowFileImporter: {
                    fileImportTargetPaneID = .secondary
                    showFileImporter = true
                },
                onShowPageNavigator: {
                    navigatorPaneID = .secondary
                    navigatorInitialTab = .thumbnails
                    showNavigatorSheet = true
                },
                onCloseSecondaryPane: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                        workbench.closeSecondarySplit(mergeTabsIntoPrimary: true, workspaceStore: workspaceStore)
                    }
                    persistSceneSnapshot()
                },
                onPDFUpdated: { realignedCount in
                    showToast(realignedCount > 0 ? "已更新至新版 PDF · 批注已自动对齐" : "已加载新版 PDF")
                },
                onExtractSnippet: { image, doc, pageIdx in
                    handleExtractedSnippet(image, for: doc, pageIndex: pageIdx)
                },
                onPageScrolled: {
                    syncPlatformSnapshots()
                    persistSceneSnapshot()
                }
            )
        } else if let primaryDoc = workbench.primaryPane.selectedDocument ?? workspaceStore.selectedDocument {
            auxiliaryPane(for: primaryDoc, isPhoneFullWidth: false)
        }
    }

    private func auxiliaryPane(for doc: DocumentNode, isPhoneFullWidth: Bool) -> some View {
        let auxModes: [WorkspaceInspectorMode] = [.companion, .scratchpad, .copilot]
        return VStack(spacing: 0) {
            if !isChromeHidden {
                HStack(spacing: StudyDesign.spacingXS) {
                    StudySegmentedPill(
                        items: auxModes,
                        selection: Binding(
                            get: { workbench.auxiliaryMode },
                            set: { workbench.auxiliaryMode = $0 }
                        ),
                        title: { $0.title }
                    )

                    Spacer(minLength: StudyDesign.spacingXS)

                    if isPhoneFullWidth || workbench.secondaryPane.selectedDocument != nil {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                if isPhoneFullWidth {
                                    workbench.toggleAuxiliaryMode(.none)
                                } else {
                                    workbench.auxiliaryMode = .none
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.richtext")
                                    .font(.caption2.weight(.semibold))
                                Text("回文稿")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(StudyDesign.accent(colorScheme))
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(
                                StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.20 : 0.10),
                                in: Capsule(style: .continuous)
                            )
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if !isPhoneFullWidth {
                        StudyIconButton(
                            systemImage: "arrow.left.arrow.right",
                            isActive: workbench.isSplitSwapped,
                            accessibilityLabel: "交换左右窗口",
                            size: 28
                        ) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                workbench.swapPanes()
                            }
                        }
                    }

                    StudyIconButton(
                        systemImage: "xmark",
                        accessibilityLabel: "关闭辅助面板",
                        size: 28
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            workbench.toggleAuxiliaryMode(.none)
                        }
                    }
                }
                .padding(.horizontal, StudyDesign.spacingS)
                .frame(height: 34)
                .background(StudyDesign.elevatedSurface(colorScheme))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(StudyDesign.hairline(colorScheme))
                        .frame(height: StudyDesign.hairlineWidth)
                }
            }

            switch workbench.auxiliaryMode {
            case .companion:
                StudyUIInlineCompanionView(
                    documentNode: doc,
                    pageIndex: workbench.primaryPane.currentPageIndex,
                    pageTextSnippet: workbench.primaryPane.currentSnippet,
                    pairedTeXSnippet: workspaceStore.activeContext.activeTeXSnippet,
                    pencilOnly: pencilOnly,
                    mountedRootURL: workspaceStore.mountedFolderURL,
                    onJumpToPage: { targetPage in
                        workbench.primaryPane.jumpToPage(targetPage)
                        if isPhoneFullWidth {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                                workbench.toggleAuxiliaryMode(.none)
                            }
                        }
                    },
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            workbench.toggleAuxiliaryMode(.none)
                        }
                    }
                )
            case .scratchpad:
                DualPaneScratchpadView(
                    documentKey: doc.logicalKey,
                    currentPDFPageIndex: workbench.primaryPane.currentPageIndex,
                    pencilOnly: pencilOnly,
                    toolStore: toolStore,
                    controller: workbench.primaryPane.pdfController,
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            workbench.toggleAuxiliaryMode(.none)
                        }
                    }
                )
            case .copilot:
                AICopilotDrawer(
                    showsHeader: false,
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            workbench.toggleAuxiliaryMode(.none)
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
                    },
                    onCopyIUIPrompt: {
                        let ctx = workspaceStore.activeContext
                        GeminiBridge.copyTextToPasteboard(
                            GeminiBridge.buildIUIPromptTemplate(
                                documentTitle: ctx.documentTitle,
                                pageLabel: ctx.pageLabel,
                                snippet: ctx.effectiveSnippet
                            )
                        )
                        showToast("已复制 IUI 讲解 Prompt")
                    }
                )
            case .comparePDF, .none:
                EmptyView()
            }
        }
        .background(StudyDesign.elevatedSurface(colorScheme))
    }

    private var emptyLaunchWorkspace: some View {
        ZStack {
            StudyOSGlassCanvasBackground()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: StudyDesign.spacingXL) {
                    VStack(spacing: StudyDesign.spacingM) {
                        Image(systemName: "books.vertical.fill")
                            .font(.system(size: 38, weight: .medium))
                            .foregroundStyle(StudyDesign.accent(colorScheme))
                            .frame(width: 72, height: 72)
                            .background(
                                StudyDesign.accent(colorScheme).opacity(0.10),
                                in: RoundedRectangle(cornerRadius: StudyDesign.panelRadius, style: .continuous)
                            )
                        Text("StudyOS")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("iPadOS 与 iOS 通用学习工作台 · 多开双窗、桌面小组件与灵动岛实时专注。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 400)
                    }

                    ViewThatFits(in: .horizontal) {
                        launchActionButtonsHorizontal
                        launchActionButtonsVertical
                    }

                    if !workspaceStore.recents.isEmpty {
                        VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
                            Text("最近打开")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: StudyDesign.spacingS)], spacing: StudyDesign.spacingS) {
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
                .padding(horizontalSizeClass == .compact ? 22 : 36)
                .studyOSGlassCard(cornerRadius: StudyDesign.panelRadius, prominent: true)
                .padding(horizontalSizeClass == .compact ? StudyDesign.spacingM : StudyDesign.spacingXL)
            }
        }
    }

    private var launchActionButtonsHorizontal: some View {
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

            Button {
                fileImportTargetPaneID = .primary
                showFileImporter = true
            } label: {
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
    }

    private var launchActionButtonsVertical: some View {
        VStack(spacing: StudyDesign.spacingS) {
            Button { showFolderImporter = true } label: {
                Label("挂载资料库", systemImage: "folder.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(StudyDesign.accent(colorScheme))

            HStack(spacing: StudyDesign.spacingS) {
                Button {
                    fileImportTargetPaneID = .primary
                    showFileImporter = true
                } label: {
                    Label("导入文件", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)

                Button { showSettings = true } label: {
                    Label("设置", systemImage: "gearshape")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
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
        case .openDocument(let logicalKey, let pageIndex):
            if let node = workspaceStore.findDocumentNode(logicalKey: logicalKey) {
                openDocumentInPane(node, paneID: .primary, atPage: pageIndex)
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

    private func openDocumentInPane(_ node: DocumentNode, paneID: WorkspacePaneID, atPage initialPage: Int?) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            workbench.openDocument(node, in: paneID, atPage: initialPage, workspaceStore: workspaceStore)
        }
        loadPairedTeXIfNeeded()
        syncPlatformSnapshots()
        persistSceneSnapshot()
    }

    private func triggerSameDocumentDualSplit(preferredRatio: Double?) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var pages: (leftPage: Int, rightPage: Int)?
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            let resolved = SplitRatioAllocator.clamp(preferredRatio ?? sceneSplitRatio)
            sceneSplitRatio = resolved
            inspectorSplitRatio = resolved
            pages = workbench.splitCurrentDocumentForReadingAndAnswering(workspaceStore: workspaceStore)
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
        workbench.primaryPane.refreshMetadata(from: byKey)
        workbench.secondaryPane.refreshMetadata(from: byKey)
    }

    private func wireInkAutoSync(for pane: DocumentPaneState) {
        pane.pdfController.onInkDirtyForSync = { [weak pane] dirtyPages in
            guard backgroundAutoSync,
                  googleDriveAuth.isSignedIn,
                  !googleDriveSync.isSyncing,
                  let doc = pane?.selectedDocument,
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
    }

    private func handleExtractedSnippet(_ image: UIImage, for doc: DocumentNode, pageIndex: Int) {
        let savedFileName = DrawingStore.shared.saveSnippetImage(
            image,
            documentKey: doc.logicalKey,
            sourcePageIndex: max(0, pageIndex)
        )
        if savedFileName != nil {
            NotificationCenter.default.post(name: Notification.Name("studyos.scratchSnippetsDidUpdate"), object: nil)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                workbench.auxiliaryMode = .scratchpad
                workbench.isSplitActive = true
            }
            showToast("已摘录至演算草稿")
        } else {
            showToast("摘录保存失败，请重试")
        }
    }

    private func handleOnAppear() {
        let initialRatio = WorkbenchSceneSnapshot.decode(from: sceneSnapshotJSON)?.splitRatio ?? inspectorSplitRatio
        sceneSplitRatio = SplitRatioAllocator.clamp(initialRatio)
        inspectorSplitRatio = SplitRatioAllocator.clamp(inspectorSplitRatio)
        wireInkAutoSync(for: workbench.primaryPane)
        wireInkAutoSync(for: workbench.secondaryPane)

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
                for pane in [workbench.primaryPane, workbench.secondaryPane] {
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
                let otherPane = (activePane.paneID == .primary) ? workbench.secondaryPane : workbench.primaryPane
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
                        targetPages.insert(max(0, workbench.primaryPane.currentPageIndex))
                        targetPages.insert(max(0, workbench.secondaryPane.currentPageIndex))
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
            openDebugSamplePDF(withAuxiliary: .companion, splitSamePDF: false)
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
            workbench.openDocument(node, in: .primary, atPage: 0, workspaceStore: workspaceStore)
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
    let onShowFileImporter: () -> Void
    let onShowPageNavigator: () -> Void
    let onCloseSecondaryPane: (() -> Void)?
    let onPDFUpdated: (Int) -> Void
    let onExtractSnippet: (UIImage, DocumentNode, Int) -> Void
    let onPageScrolled: () -> Void

    private var shouldShowTabStrip: Bool {
        !isChromeHidden && (isSplitActive || pane.tabs.count > 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            if shouldShowTabStrip {
                MultiDocPaneTabHeader(
                    pane: pane,
                    isSplitActive: isSplitActive,
                    isFocused: isFocused,
                    onFocus: onFocus,
                    onSelectTab: onSelectTab,
                    onCloseTab: onCloseTab,
                    onSplitSameDocument: onSplitSameDocument,
                    onOpenDocumentInThisPane: onOpenDocumentInThisPane,
                    onOpenDocumentInOtherPane: onOpenDocumentInOtherPane,
                    onShowFileImporter: onShowFileImporter,
                    onShowPageNavigator: onShowPageNavigator,
                    onCloseSecondaryPane: onCloseSecondaryPane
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

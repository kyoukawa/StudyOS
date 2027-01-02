import SwiftUI
import UIKit

enum TopBarSyncStatusPolicy {
    static let slotWidth: CGFloat = 28

    static func dotState(
        isDriveSyncing: Bool,
        isKBSyncing: Bool,
        driveError: String?,
        kbError: String?,
        activeDocumentRelativePath: String?,
        uploadingDocumentPaths: Set<String>,
        pendingPaths: Set<String>,
        hasPendingUploads: Bool,
        hasLastSyncTimestamp: Bool
    ) -> StudyStatusDot.State {
        if isDriveSyncing || isKBSyncing { return .syncing }
        if driveError != nil || kbError != nil { return .error }
        if let relativePath = activeDocumentRelativePath {
            let normPath = relativePath.precomposedStringWithCanonicalMapping
            let normUploading = uploadingDocumentPaths.map { $0.precomposedStringWithCanonicalMapping }
            if normUploading.contains(normPath) { return .syncing }
            if pendingPaths.contains(where: { $0.precomposedStringWithCanonicalMapping == normPath }) { return .pending }
        }
        if hasPendingUploads { return .pending }
        if hasLastSyncTimestamp { return .updated }
        return .idle
    }

    static func isVisible(for state: StudyStatusDot.State) -> Bool {
        switch state {
        case .syncing, .pending, .error:
            return true
        case .idle, .updated:
            return false
        }
    }

    static func description(
        for state: StudyStatusDot.State,
        driveError: String?,
        kbError: String?
    ) -> String {
        switch state {
        case .syncing: return "正在后台同步…"
        case .pending: return "有笔迹待补传，点此立即同步"
        case .error: return driveError ?? kbError ?? "同步出错，点此重试"
        case .updated: return "已与云端保持最新"
        case .idle: return "本地资料库已就绪"
        }
    }
}

private struct TopBarSyncStatusButton: View {
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject private var offlineQueue = OfflineUploadQueue.shared

    let activeDocumentRelativePath: String?
    let hasWorkspaceSyncTimestamp: Bool
    let onManualSync: () -> Void
    let onShowToast: (String) -> Void

    private var syncDotState: StudyStatusDot.State {
        TopBarSyncStatusPolicy.dotState(
            isDriveSyncing: googleDriveSync.isSyncing,
            isKBSyncing: kbSyncService.isSyncing,
            driveError: googleDriveSync.errorMessage,
            kbError: kbSyncService.errorMessage,
            activeDocumentRelativePath: activeDocumentRelativePath,
            uploadingDocumentPaths: googleDriveSync.uploadingDocumentPaths,
            pendingPaths: Set(offlineQueue.entriesByPath.keys),
            hasPendingUploads: !offlineQueue.isEmpty,
            hasLastSyncTimestamp: googleDriveSync.lastSyncAt != nil || hasWorkspaceSyncTimestamp
        )
    }

    private var isVisible: Bool {
        TopBarSyncStatusPolicy.isVisible(for: syncDotState)
    }

    private var syncStatusDescription: String {
        TopBarSyncStatusPolicy.description(
            for: syncDotState,
            driveError: googleDriveSync.errorMessage,
            kbError: kbSyncService.errorMessage
        )
    }

    var body: some View {
        Button {
            guard isVisible else { return }
            if syncDotState == .error || syncDotState == .pending {
                onManualSync()
            } else {
                onShowToast(syncStatusDescription)
            }
        } label: {
            StudyStatusDot(state: syncDotState, size: 7)
                .frame(width: TopBarSyncStatusPolicy.slotWidth, height: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: TopBarSyncStatusPolicy.slotWidth, height: StudyDesign.minTapTarget)
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        .accessibilityLabel("同步状态：\(syncStatusDescription)")
        .help(isVisible ? syncStatusDescription : "")
    }
}

private struct ReaderSyncHUDOverlay: View {
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    let isChromeHidden: Bool

    private var shouldShowSyncHUD: Bool {
        googleDriveSync.isManualSyncActive
            && (googleDriveSync.isSyncing
                || googleDriveSync.statusMessage != nil
                || googleDriveSync.errorMessage != nil)
    }

    var body: some View {
        ZStack(alignment: .top) {
            if shouldShowSyncHUD {
                VStack {
                    StudyOSSyncHUD(
                        isSyncing: googleDriveSync.isSyncing,
                        message: googleDriveSync.errorMessage ?? googleDriveSync.statusMessage ?? "正在同步…",
                        isError: googleDriveSync.errorMessage != nil,
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                googleDriveSync.statusMessage = nil
                                googleDriveSync.errorMessage = nil
                                googleDriveSync.isManualSyncActive = false
                            }
                        }
                    )
                    .padding(.top, isChromeHidden ? 62 : 10)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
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
}

struct UnifiedReaderTopBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @ObservedObject private var liveActivity = StudyLiveActivityController.shared
    @ObservedObject private var eInkStore = StudyEInkReadingStore.shared

    @ObservedObject var workbench: MultiDocWorkbenchController
    @ObservedObject var pdfController: PDFReaderController
    @ObservedObject var toolStore: StudyInkToolStore
    @Binding var isSidebarPresented: Bool
    @Binding var splitRatio: Double
    let showPairedTeXSource: Bool
    let pencilOnly: Bool

    let onSplitSameDocument: (Double?) -> Void
    let onOpenDocumentInFocusedPane: (DocumentNode, Int?) -> Void
    let onShowFileImporter: () -> Void
    let onAlignOtherPaneNextPage: () -> Void
    let onSwapSplitPanes: () -> Void
    let onCloseSplit: () -> Void
    let onShowNavigator: () -> Void
    let onToggleTeX: () -> Void
    let onTogglePencilOnly: () -> Void
    var onShowEInkPopover: (() -> Void)? = nil
    var onReturnToHome: (() -> Void)? = nil
    let onShowShiftPopover: () -> Void
    let onClearPage: () -> Void
    let onHideChrome: () -> Void
    let onManualSync: () -> Void
    let onShowSettings: () -> Void
    let onStartFocusSession: (Int?) -> Void
    let onStopFocusSession: () -> Void
    let onCopyReference: (DocumentNode) -> Void
    let onCopyImage: () -> Void
    let onShare: () -> Void
    let onExportVectorPDF: (() -> Void)?
    let onShowInteractiveCard: () -> Void
    let canRestoreClearedPage: Bool
    let onRestoreClearedPage: (() -> Void)?
    var activeQueueItem: StudyQueueItem? = nil
    var onCompleteQueueItem: (() -> Void)? = nil
    let onShowToast: (String) -> Void

    @State private var hasInteractiveCardForCurrentPage: Bool = false

    private var activeDocument: DocumentNode? {
        workbench.focusedPane.selectedDocument ?? workspaceStore.selectedDocument
    }

    private var activePageIndex: Int {
        workbench.focusedPane.currentPageIndex
    }

    private var activeTotalPages: Int {
        max(workbench.focusedPane.currentTotalPages, workspaceStore.activeContext.totalPages)
    }

    private var focusedSideShortTag: String? {
        workbench.isShowingDualDocuments ? workbench.focusedPaneID.shortTag : nil
    }

    private var isSingleTabUnsplit: Bool {
        !workbench.isSplitActive && workbench.leftPane.tabs.count <= 1
    }

    private func refreshInteractiveCardBadge() {
        guard let doc = activeDocument else {
            hasInteractiveCardForCurrentPage = false
            return
        }
        hasInteractiveCardForCurrentPage = InteractiveCardStore.hasCard(
            documentKey: doc.logicalKey,
            documentName: doc.name,
            relativePath: doc.relativePath,
            pageIndex: doc.kind == .pdf ? activePageIndex : nil
        )
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let isPhoneWidth = width < 580
            let isCompact = width < 1040
            let isVeryCompact = width < 780

            HStack(spacing: StudyDesign.spacingXS) {
                leftCluster(isCompact: isCompact, isPhoneWidth: isPhoneWidth)

                Spacer(minLength: StudyDesign.spacingXS)

                if !isPhoneWidth, let doc = activeDocument, doc.kind == .pdf, !showPairedTeXSource {
                    StudyFloatingInkBar(
                        toolStore: toolStore,
                        compact: isCompact,
                        embeddedInBar: true,
                        onUndo: { pdfController.undo() },
                        onRedo: { pdfController.redo() },
                        onShowToast: onShowToast
                    )
                    .layoutPriority(1)

                    Spacer(minLength: StudyDesign.spacingXS)
                }

                rightCluster(isVeryCompact: isVeryCompact, isPhoneWidth: isPhoneWidth)
            }
            .padding(.horizontal, StudyDesign.spacingS)
            .frame(maxWidth: .infinity)
            .frame(minHeight: StudyDesign.topBarHeight, maxHeight: StudyDesign.topBarHeight)
        }
        .frame(height: StudyDesign.topBarHeight)
        .background(StudyDesign.elevatedSurface(colorScheme))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
        .onAppear {
            refreshInteractiveCardBadge()
        }
        .onChange(of: activeDocument?.logicalKey) { _, _ in
            refreshInteractiveCardBadge()
        }
        .onChange(of: activePageIndex) { _, _ in
            refreshInteractiveCardBadge()
        }
        .onReceive(NotificationCenter.default.publisher(for: .studyOSInteractiveCardsDidChange)) { _ in
            refreshInteractiveCardBadge()
        }
    }

    @ViewBuilder
    private func leftCluster(isCompact: Bool, isPhoneWidth: Bool) -> some View {
        HStack(spacing: 4) {
            StudyIconButton(
                systemImage: "sidebar.left",
                isActive: isSidebarPresented,
                accessibilityLabel: "展开或收起侧边栏",
                size: 34
            ) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                    isSidebarPresented.toggle()
                }
            }

            if let doc = activeDocument {
                if let onReturnToHome {
                    Button(action: onReturnToHome) {
                        HStack(spacing: 4) {
                            Image(systemName: "house")
                                .font(.system(size: 13, weight: .semibold))
                            if !isPhoneWidth && !isCompact {
                                Text("回主页")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .foregroundStyle(StudyDesign.accent(colorScheme))
                        .padding(.horizontal, (!isPhoneWidth && !isCompact) ? 9 : 0)
                        .frame(minWidth: (!isPhoneWidth && !isCompact) ? nil : 34, minHeight: 34)
                        .background(
                            StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.10),
                            in: Capsule(style: .continuous)
                        )
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("回主页")
                    .help("返回图标网格资料库主页")
                }

                if doc.kind == .pdf && !showPairedTeXSource {
                    if !workbench.isShowingDualDocuments {
                        navigatorPill
                    }
                } else if !isCompact && !workbench.isShowingDualDocuments {
                    Text(doc.name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: 150, alignment: .leading)
                        .padding(.horizontal, StudyDesign.spacingXS)
                }

                if isSingleTabUnsplit && !isPhoneWidth {
                    singleModeNewTabMenu(currentDoc: doc)
                }

                if liveActivity.isFocusActive, let started = liveActivity.startedAt {
                    focusLivePill(startedAt: started, targetEndAt: liveActivity.targetEndAt)
                }

                TopBarSyncStatusButton(
                    activeDocumentRelativePath: doc.relativePath,
                    hasWorkspaceSyncTimestamp: workspaceStore.lastSyncTimestamp != nil,
                    onManualSync: onManualSync,
                    onShowToast: onShowToast
                )
            } else {
                Text("StudyOS")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.leading, StudyDesign.spacingXS)
            }
        }
    }

    private func focusLivePill(startedAt: Date, targetEndAt: Date?) -> some View {
        Menu {
            Button {
                onStartFocusSession(25)
            } label: {
                Label("重置 25 分钟番茄专注", systemImage: "arrow.clockwise")
            }
            Button {
                onStartFocusSession(45)
            } label: {
                Label("切换 45 分钟套卷限时", systemImage: "clock")
            }
            Divider()
            Button(role: .destructive, action: onStopFocusSession) {
                Label("结束灵动岛专注", systemImage: "xmark.circle")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "timer")
                    .font(.system(size: 11, weight: .semibold))
                if let end = targetEndAt, end > startedAt {
                    Text(timerInterval: startedAt...end, countsDown: true)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .frame(maxWidth: 44)
                } else {
                    Text(timerInterval: startedAt...startedAt.addingTimeInterval(12 * 3600), countsDown: false)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .frame(maxWidth: 44)
                }
            }
            .foregroundStyle(StudyDesign.accent(colorScheme))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.20 : 0.10),
                in: Capsule(style: .continuous)
            )
            .frame(minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("灵动岛专注计时运行中")
    }

    private var navigatorPill: some View {
        let currentPage = max(1, activePageIndex + 1)
        let totalPages = max(1, activeTotalPages)

        return Button(action: onShowNavigator) {
            HStack(spacing: 4) {
                if let sideTag = focusedSideShortTag {
                    Text(sideTag)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(StudyDesign.accent(colorScheme))
                }
                if pdfController.isZoomLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(StudyDesign.accent(colorScheme))
                }
                Text("\(currentPage)/\(totalPages)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(StudyDesign.paperSurface(colorScheme), in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
            }
            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开目录与缩略图，当前第 \(currentPage) 页，共 \(totalPages) 页")
        .help("目录与页面跳转")
    }

    private func singleModeNewTabMenu(currentDoc: DocumentNode) -> some View {
        let recentEntries = workspaceStore.recents.filter {
            let key = $0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath)
            return key != currentDoc.logicalKey
        }

        return Menu {
            if !recentEntries.isEmpty {
                Section("新开标签 · 最近打开") {
                    ForEach(recentEntries.prefix(6)) { entry in
                        let key = entry.documentKey ?? StableKeyBuilder.logicalKey(for: entry.relativePath)
                        if let node = workspaceStore.findDocumentNode(logicalKey: key) {
                            Button {
                                onOpenDocumentInFocusedPane(node, entry.lastPageIndex)
                            } label: {
                                Label(entry.name, systemImage: node.kind.iconName)
                            }
                        }
                    }
                }
            }

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                    isSidebarPresented = true
                }
            } label: {
                Label("从资料库选择…", systemImage: "books.vertical")
            }

            Button(action: onShowFileImporter) {
                Label("导入外部文件…", systemImage: "folder.badge.plus")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.secondary)
                .frame(width: 30, height: 30)
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("新开文稿标签")
        .help("新开文稿标签")
    }

    @ViewBuilder
    private func rightCluster(isVeryCompact: Bool, isPhoneWidth: Bool) -> some View {
        if let doc = activeDocument {
            let isBookmarked = workspaceStore.isBookmarked(
                documentKey: doc.logicalKey,
                pageIndex: activePageIndex
            )

            HStack(spacing: 4) {
                if activeQueueItem != nil, let onCompleteQueueItem {
                    Button(action: onCompleteQueueItem) {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text(isPhoneWidth ? "完成" : "完成并下一项")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, isPhoneWidth ? 9 : 11)
                        .frame(height: 32)
                        .background(StudyDesign.accent(colorScheme), in: Capsule(style: .continuous))
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("完成当前队列项并推进到下一项")
                }

                StudyIconButton(
                    systemImage: isBookmarked ? "bookmark.fill" : "bookmark",
                    isActive: isBookmarked,
                    activeColor: StudyDesign.accent(colorScheme),
                    accessibilityLabel: isBookmarked ? "取消收藏本页" : "收藏本页",
                    size: 34
                ) {
                    let shortAnchor = String(workspaceStore.activeContext.effectiveSnippet.prefix(40))
                    let saved = workspaceStore.toggleBookmark(
                        for: doc,
                        pageIndex: activePageIndex,
                        anchorLabel: shortAnchor
                    )
                    onShowToast(saved ? "已收藏本页" : "已取消收藏")
                }
                .help(isBookmarked ? "取消收藏本页" : "收藏本页")

                if isPhoneWidth {
                    phoneAuxiliaryToggle(for: doc)
                } else {
                    let isScratchpadActive = workbench.isSplitActive && workbench.auxiliaryMode == .scratchpad
                    StudyIconButton(
                        systemImage: "square.and.pencil",
                        isActive: isScratchpadActive,
                        accessibilityLabel: isScratchpadActive ? "收起演算草稿" : "打开演算草稿",
                        size: 34
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            workbench.toggleAuxiliaryMode(.scratchpad)
                        }
                    }

                    splitAndRatioControl(for: doc, showTextLabel: !isVeryCompact)
                }

                AILocatorMenuButton(
                    onCopyReference: { onCopyReference(doc) },
                    onCopyImage: onCopyImage,
                    onShowInteractiveCard: onShowInteractiveCard,
                    onShare: onShare,
                    onExportVectorPDF: doc.kind == .pdf ? onExportVectorPDF : nil,
                    hasInteractiveCardBadge: hasInteractiveCardForCurrentPage
                )

                MoreMenuButton(
                    doc: doc,
                    isFocusActive: liveActivity.isFocusActive,
                    showPairedTeXSource: showPairedTeXSource,
                    pencilOnly: pencilOnly,
                    isZoomLocked: pdfController.isZoomLocked,
                    isContinuousScroll: pdfController.isContinuousScroll,
                    isEInkModeEnabled: eInkStore.config.isEnabled,
                    onStartFocus25: { onStartFocusSession(25) },
                    onStopFocus: { onStopFocusSession() },
                    onHideChrome: onHideChrome,
                    onToggleTeX: onToggleTeX,
                    onToggleScrollMode: {
                        pdfController.toggleScrollMode()
                        onShowToast(pdfController.isContinuousScroll ? "已切换连续滚动" : "已切换单页翻页")
                    },
                    onTogglePencilOnly: onTogglePencilOnly,
                    onToggleZoomLock: {
                        pdfController.isZoomLocked.toggle()
                        onShowToast(pdfController.isZoomLocked ? "已锁定当前缩放" : "已解除缩放锁定")
                    },
                    onShowEInkPopover: onShowEInkPopover,
                    onShowShiftPopover: onShowShiftPopover,
                    onClearPage: onClearPage,
                    onManualSync: onManualSync,
                    onShowSettings: onShowSettings,
                    canRestoreClearedPage: doc.kind == .pdf && canRestoreClearedPage,
                    onRestoreClearedPage: doc.kind == .pdf ? onRestoreClearedPage : nil
                )
            }
        }
    }

    private func phoneAuxiliaryToggle(for doc: DocumentNode) -> some View {
        let isAuxActive = workbench.isSplitActive && workbench.auxiliaryMode != .none
        return StudyIconButton(
            systemImage: isAuxActive ? "doc.richtext" : "square.and.pencil",
            isActive: isAuxActive,
            accessibilityLabel: isAuxActive ? "返回文稿阅读" : "打开演算草稿",
            size: 34
        ) {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                if isAuxActive {
                    workbench.toggleAuxiliaryMode(.none)
                } else {
                    workbench.toggleAuxiliaryMode(.scratchpad)
                }
            }
        }
    }

    @ViewBuilder
    private func splitAndRatioControl(for doc: DocumentNode, showTextLabel: Bool) -> some View {
        let accent = StudyDesign.accent(colorScheme)

        if workbench.isSplitActive {
            let ratioText = SplitRatioAllocator.percentageLabel(for: splitRatio)
            let isDualDocs = workbench.isShowingDualDocuments
            Menu {
                ForEach(SplitRatioPreset.allCases) { preset in
                    let isCurrent = abs(splitRatio - preset.ratio) <= 0.025
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            splitRatio = preset.ratio
                        }
                    } label: {
                        if isCurrent {
                            Label(preset.menuTitle, systemImage: "checkmark")
                        } else {
                            Text(preset.menuTitle)
                        }
                    }
                }

                Divider()

                if workbench.auxiliaryMode != .none,
                   workbench.pane(for: workbench.auxiliaryHostPaneID.opposite).selectedDocument != nil {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            workbench.toggleAuxiliaryMode(.none)
                        }
                    } label: {
                        Label("返回双文稿并排", systemImage: "doc.on.doc")
                    }
                }

                if doc.kind == .pdf {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            onAlignOtherPaneNextPage()
                        }
                    } label: {
                        Label("另一窗对齐下一页 (P+1)", systemImage: "doc.on.doc")
                    }
                }

                Button(action: onSwapSplitPanes) {
                    Label("交换左右窗口", systemImage: "arrow.left.arrow.right")
                }

                Divider()

                Button(role: .destructive, action: onCloseSplit) {
                    Label("仅保留当前窗（合并标签）", systemImage: "rectangle.portrait")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isDualDocs ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .semibold))
                    if showTextLabel {
                        Text(ratioText)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(isDualDocs ? Color.white : accent)
                .padding(.horizontal, showTextLabel ? 10 : 8)
                .frame(height: 32)
                .background(
                    isDualDocs ? accent : accent.opacity(colorScheme == .dark ? 0.20 : 0.10),
                    in: Capsule(style: .continuous)
                )
                .overlay {
                    if !isDualDocs {
                        Capsule(style: .continuous)
                            .strokeBorder(accent.opacity(0.30), lineWidth: StudyDesign.hairlineWidth)
                    }
                }
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("分屏比例与布局，当前 \(ratioText)")
            .help("调整左右窗口比例或收起分屏")
        } else {
            Menu {
                Button {
                    onSplitSameDocument(SplitRatioPreset.twoToThree.ratio)
                } label: {
                    Label("2:3 阅读做题双开", systemImage: "doc.on.doc")
                }

                Button {
                    onSplitSameDocument(SplitRatioPreset.oneToOne.ratio)
                } label: {
                    Label("1:1 对称双开", systemImage: "rectangle.split.2x1")
                }

                if UIApplication.shared.supportsMultipleScenes {
                    Divider()
                    Button {
                        StudyOSSceneActivity.requestNewWindow(for: doc, pageIndex: activePageIndex)
                    } label: {
                        Label("在新系统窗口打开", systemImage: "macwindow.badge.plus")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .semibold))
                    if showTextLabel {
                        Text("双开")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(Color.primary.opacity(0.88))
                .padding(.horizontal, showTextLabel ? 10 : 8)
                .frame(height: 32)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                }
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            } primaryAction: {
                onSplitSameDocument(SplitRatioPreset.twoToThree.ratio)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("双开当前文稿：左读原文，右写阅读题")
            .help("单击立即 2:3 同卷双开，长按选择比例或新系统窗口")
        }
    }
}

struct ReaderChromeOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @ObservedObject var pdfController: PDFReaderController
    @ObservedObject var toolStore: StudyInkToolStore

    @Binding var isChromeHidden: Bool
    let showThumbnailBar: Bool
    let showPairedTeXSource: Bool
    let isPhoneAuxiliaryCoveringReader: Bool
    let toastMessage: String?
    var onShowToast: ((String) -> Void)? = nil

    private var activePenColor: Color {
        switch toolStore.activeTool {
        case .pen(_, let colorRGBA, _), .shape(_, let colorRGBA, _):
            return Color(uiColor: colorRGBA.uiColor)
        case .eraser, .lasso:
            if let slot = toolStore.activeSlotIndex,
               slot >= 0,
               slot < toolStore.penPresets.count {
                return Color(uiColor: toolStore.penPresets[slot].color.uiColor)
            }
            if let first = toolStore.penPresets.first {
                return Color(uiColor: first.color.uiColor)
            }
            return Color(uiColor: StudyColorRGBA.black.uiColor)
        }
    }

    private var isEraserSelected: Bool {
        if case .eraser = toolStore.activeTool { return true }
        return false
    }

    private var shouldShowPhoneBottomInkBar: Bool {
        horizontalSizeClass == .compact
            && !isChromeHidden
            && !isPhoneAuxiliaryCoveringReader
            && workspaceStore.selectedDocument?.kind == .pdf
            && !showPairedTeXSource
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isChromeHidden {
                zenFocusCapsule
            }

            if showThumbnailBar
                && !isChromeHidden
                && workspaceStore.selectedDocument?.kind == .pdf
                && !showPairedTeXSource
                && workspaceStore.activeContext.totalPages > 0 {
                thumbnailStrip
            } else if shouldShowPhoneBottomInkBar {
                StudyFloatingInkBar(
                    toolStore: toolStore,
                    compact: true,
                    embeddedInBar: false,
                    onUndo: { pdfController.undo() },
                    onRedo: { pdfController.redo() },
                    onShowToast: onShowToast
                )
                .padding(.horizontal, StudyDesign.spacingM)
                .padding(.bottom, StudyDesign.spacingS)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            ReaderSyncHUDOverlay(isChromeHidden: isChromeHidden)

            if let toastMessage {
                Text(toastMessage)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, StudyDesign.spacingL)
                    .padding(.vertical, StudyDesign.spacingS)
                    .studyOSGlassCapsule(prominent: true)
                    .padding(.bottom, (showThumbnailBar || shouldShowPhoneBottomInkBar) ? 72 : 20)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .allowsHitTesting(false)
            }
        }
    }

    private var zenFocusCapsule: some View {
        VStack {
            HStack {
                HStack(spacing: 2) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            isChromeHidden = false
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("退出专注模式并展开工具栏")

                    if workspaceStore.selectedDocument?.kind == .pdf && !showPairedTeXSource {
                        Rectangle()
                            .fill(StudyDesign.hairline(colorScheme))
                            .frame(width: StudyDesign.hairlineWidth, height: 18)

                        Button {
                            if isEraserSelected {
                                toolStore.selectPenSlot(0)
                            } else if case .lasso = toolStore.activeTool {
                                toolStore.selectPenSlot(0)
                            } else if case .shape = toolStore.activeTool {
                                toolStore.selectPenSlot(0)
                            } else {
                                toolStore.selectPenSlot(toolStore.activeSlotIndex ?? 0)
                            }
                        } label: {
                            Circle()
                                .fill(activePenColor)
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            isEraserSelected ? StudyDesign.hairline(colorScheme) : StudyDesign.accent(colorScheme),
                                            lineWidth: isEraserSelected ? 1 : 2
                                        )
                                        .padding(-2)
                                )
                                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("当前画笔颜色，点此切回画笔")

                        Button {
                            toolStore.toggleEraser()
                        } label: {
                            Image(systemName: isEraserSelected ? "eraser.fill" : "eraser")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(isEraserSelected ? StudyDesign.accent(colorScheme) : Color.secondary)
                                .frame(width: 30, height: 30)
                                .background(
                                    isEraserSelected ? StudyDesign.accent(colorScheme).opacity(0.14) : Color.clear,
                                    in: Circle()
                                )
                                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isEraserSelected ? "切回画笔" : "快速切换橡皮")

                        Button {
                            pdfController.undo()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(toolStore.canUndo ? Color.primary.opacity(0.84) : Color.secondary.opacity(0.42))
                                .frame(width: 30, height: 30)
                                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!toolStore.canUndo)
                        .accessibilityLabel("撤销上一笔")
                    }
                }
                .padding(.horizontal, 4)
                .studyOSGlassCapsule(prominent: true)

                Spacer()
            }
            .padding(.top, 14)
            .padding(.leading, 16)
            Spacer()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var thumbnailStrip: some View {
        let pageIndex = workspaceStore.activeContext.pageIndex
        let totalPages = workspaceStore.activeContext.totalPages

        return HStack(spacing: StudyDesign.spacingS) {
            NativePDFThumbnailBar(pdfView: pdfController.pdfView, documentToken: pdfController.documentToken)
                .frame(height: 68)
            Text("\(pageIndex + 1) / \(totalPages)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, StudyDesign.spacingS)
                .padding(.vertical, StudyDesign.spacingXS)
                .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                .padding(.trailing, StudyDesign.spacingS)
        }
        .padding(.horizontal, StudyDesign.spacingS)
        .studyOSGlassCard(cornerRadius: StudyDesign.cardRadius, prominent: true)
        .padding(.horizontal, StudyDesign.spacingL)
        .padding(.bottom, StudyDesign.spacingM)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

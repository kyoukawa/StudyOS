import SwiftUI
import UIKit

/// Unified adaptive minimalist single top bar replacing the legacy dual-mode 11-icon toolbar.
/// Left: sidebar toggle + compact doc/tab title + unified navigator pill + silent sync dot.
/// Center: embedded StudyFloatingInkBar (when viewing a PDF).
/// Right: 4-mode dual-column toggle pill + bookmark button + MoreMenuButton.
struct UnifiedReaderTopBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject private var offlineQueue = OfflineUploadQueue.shared

    @ObservedObject var pdfController: PDFReaderController
    @ObservedObject var toolStore: StudyInkToolStore
    @Binding var isSidebarPresented: Bool
    @Binding var inspectorMode: WorkspaceInspectorMode
    let showPairedTeXSource: Bool
    let hasTeXOutline: Bool
    let pencilOnly: Bool

    let onShowNavigator: () -> Void
    let onToggleTeX: () -> Void
    let onOpenScratchPage: () -> Void
    let onTogglePencilOnly: () -> Void
    let onShowShiftPopover: () -> Void
    let onClearPage: () -> Void
    let onHideChrome: () -> Void
    let onManualSync: () -> Void
    let onShowSettings: () -> Void
    let onCopyReference: (DocumentNode, String?, Bool) -> Void
    let onCopyImage: () -> Void
    let onCopyTeXSection: () -> Void
    let onShare: () -> Void
    let onCopyPromptTemplate: () -> Void
    let onCopyText: () -> Void
    let onCopyIUIPrompt: () -> Void
    let onShowInteractiveCard: () -> Void
    let onShowToast: (String) -> Void

    private static let inspectorModes: [WorkspaceInspectorMode] = [
        .companion, .comparePDF, .scratchpad, .copilot
    ]

    private var syncDotState: StudyStatusDot.State {
        if googleDriveSync.isSyncing || kbSyncService.isSyncing { return .syncing }
        if googleDriveSync.errorMessage != nil || kbSyncService.errorMessage != nil { return .error }
        if let doc = workspaceStore.selectedDocument {
            let normPath = doc.relativePath.precomposedStringWithCanonicalMapping
            if googleDriveSync.uploadingDocumentPaths.contains(normPath) { return .syncing }
            if offlineQueue.entriesByPath[normPath] != nil { return .pending }
        }
        if !offlineQueue.isEmpty { return .pending }
        if googleDriveSync.lastSyncAt != nil || workspaceStore.lastSyncTimestamp != nil { return .updated }
        return .idle
    }

    private var syncStatusDescription: String {
        switch syncDotState {
        case .syncing: return "正在后台同步…"
        case .pending: return "有笔迹待补传，联网后自动同步"
        case .error: return googleDriveSync.errorMessage ?? kbSyncService.errorMessage ?? "同步出错，点此重试"
        case .updated: return "已与云端保持最新"
        case .idle: return "本地资料库已就绪"
        }
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let isCompact = width < 1100
            let isVeryCompact = width < 820

            HStack(spacing: StudyDesign.spacingXS) {
                leftCluster(isCompact: isCompact, isVeryCompact: isVeryCompact)

                Spacer(minLength: StudyDesign.spacingXS)

                if let doc = workspaceStore.selectedDocument, doc.kind == .pdf, !showPairedTeXSource {
                    StudyFloatingInkBar(
                        toolStore: toolStore,
                        compact: isCompact,
                        onUndo: { pdfController.undo() },
                        onRedo: { pdfController.redo() },
                        onShowToast: onShowToast
                    )
                    .layoutPriority(1)

                    Spacer(minLength: StudyDesign.spacingXS)
                }

                rightCluster(isCompact: isCompact, isVeryCompact: isVeryCompact)
            }
            .padding(.horizontal, StudyDesign.spacingS)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 52, maxHeight: 52)
        }
        .frame(height: 52)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
    }

    // MARK: - Left Cluster

    @ViewBuilder
    private func leftCluster(isCompact: Bool, isVeryCompact: Bool) -> some View {
        HStack(spacing: StudyDesign.spacingXS) {
            StudyIconButton(
                systemImage: "sidebar.left",
                isActive: isSidebarPresented,
                accessibilityLabel: "展开或收起侧边栏",
                size: 36
            ) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                    isSidebarPresented.toggle()
                }
            }

            if let doc = workspaceStore.selectedDocument {
                if !isVeryCompact {
                    documentTabMenu(for: doc, maxTitleWidth: isCompact ? 110 : 168)
                }

                if doc.kind == .pdf && !showPairedTeXSource {
                    navigatorPill
                }

                Button {
                    if syncDotState == .error || syncDotState == .pending {
                        onManualSync()
                    } else {
                        onShowToast(syncStatusDescription)
                    }
                } label: {
                    StudyStatusDot(state: syncDotState, size: 7)
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("同步状态：\(syncStatusDescription)")
                .help(syncStatusDescription)
            } else {
                Text("StudyOS")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.leading, StudyDesign.spacingXS)
            }
        }
    }

    @ViewBuilder
    private func documentTabMenu(for doc: DocumentNode, maxTitleWidth: CGFloat) -> some View {
        if workspaceStore.openTabs.count > 1 {
            Menu {
                ForEach(workspaceStore.openTabs) { tab in
                    let isActive = tab.logicalKey == doc.logicalKey
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { workspaceStore.selectTab(tab) }
                    } label: {
                        if isActive {
                            Label(tab.name, systemImage: "checkmark")
                        } else {
                            Label(tab.name, systemImage: tab.kind.iconName)
                        }
                    }
                }
                Divider()
                Button(role: .destructive) {
                    withAnimation(.snappy(duration: 0.2)) { workspaceStore.closeTab(doc) }
                } label: {
                    Label("关闭当前标签", systemImage: "xmark")
                }
            } label: {
                HStack(spacing: 4) {
                    Text(doc.name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: maxTitleWidth, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, StudyDesign.spacingS)
                .frame(minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("切换已打开文档，当前为 \(doc.name)")
        } else {
            Text(doc.name)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: maxTitleWidth, alignment: .leading)
                .padding(.horizontal, StudyDesign.spacingXS)
        }
    }

    private var navigatorPill: some View {
        let currentPage = max(1, workspaceStore.activeContext.pageIndex + 1)
        let totalPages = max(1, workspaceStore.activeContext.totalPages)

        return Button(action: onShowNavigator) {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StudyDesign.accent(colorScheme))
                Text("\(currentPage)/\(totalPages)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
            }
            .frame(minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开目录、缩略图与视图选项，当前第 \(currentPage) 页，共 \(totalPages) 页")
        .help("目录 / 缩略图 / 视图选项")
    }

    // MARK: - Right Cluster

    @ViewBuilder
    private func rightCluster(isCompact: Bool, isVeryCompact: Bool) -> some View {
        if let doc = workspaceStore.selectedDocument {
            HStack(spacing: StudyDesign.spacingXS) {
                if doc.kind == .pdf {
                    inspectorModePill(showTitles: !isCompact)
                }

                let isSaved = workspaceStore.isBookmarked(
                    documentKey: doc.logicalKey,
                    pageIndex: workspaceStore.activeContext.pageIndex
                )
                StudyIconButton(
                    systemImage: isSaved ? "bookmark.fill" : "bookmark",
                    isActive: isSaved,
                    activeColor: StudyDesign.warning,
                    accessibilityLabel: isSaved ? "取消收藏当前页" : "收藏当前页",
                    size: 36
                ) {
                    let shortAnchor = String(workspaceStore.activeContext.effectiveSnippet.prefix(40))
                    let saved = workspaceStore.toggleBookmark(
                        for: doc,
                        pageIndex: workspaceStore.activeContext.pageIndex,
                        anchorLabel: shortAnchor
                    )
                    onShowToast(saved ? "已收藏到书签" : "已取消收藏")
                }

                MoreMenuButton(
                    doc: doc,
                    showPairedTeXSource: showPairedTeXSource,
                    hasTeXOutline: hasTeXOutline,
                    pencilOnly: pencilOnly,
                    isContinuousScroll: pdfController.isContinuousScroll,
                    lastSyncTimestamp: workspaceStore.lastSyncTimestamp ?? googleDriveSync.lastSyncAt,
                    onToggleTeX: onToggleTeX,
                    onShowNavigator: onShowNavigator,
                    onOpenScratchPage: onOpenScratchPage,
                    onTogglePencilOnly: onTogglePencilOnly,
                    onToggleScrollMode: {
                        pdfController.toggleScrollMode()
                        onShowToast(pdfController.isContinuousScroll ? "已切换连续滚动" : "已切换单页翻页")
                    },
                    onZoomToFit: {
                        pdfController.zoomToFit()
                        onShowToast("已适应屏幕宽度")
                    },
                    onShowShiftPopover: onShowShiftPopover,
                    onClearPage: onClearPage,
                    onHideChrome: onHideChrome,
                    onManualSync: onManualSync,
                    onShowSettings: onShowSettings,
                    onCopyReference: { intent, prev in onCopyReference(doc, intent, prev) },
                    onCopyImage: onCopyImage,
                    onCopyTeXSection: onCopyTeXSection,
                    onShare: onShare,
                    onCopyPromptTemplate: onCopyPromptTemplate,
                    onCopyText: onCopyText,
                    onCopyIUIPrompt: onCopyIUIPrompt,
                    onShowInteractiveCard: onShowInteractiveCard
                )
            }
            .padding(.trailing, isVeryCompact ? 0 : 2)
        }
    }

    private func inspectorModePill(showTitles: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(Self.inspectorModes) { mode in
                let isActive = inspectorMode == mode
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        inspectorMode = isActive ? .none : mode
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 12, weight: .semibold))
                        if showTitles {
                            Text(mode.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(isActive ? Color.white : Color.primary.opacity(0.84))
                    .padding(.horizontal, showTitles ? 9 : 8)
                    .frame(height: 32)
                    .background(
                        isActive ? StudyDesign.accent(colorScheme) : Color.clear,
                        in: Capsule(style: .continuous)
                    )
                    .frame(minWidth: showTitles ? 56 : StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isActive ? "收起\(mode.title)分栏" : "打开\(mode.title)分栏")
                .help(mode.title)
            }
        }
        .padding(.horizontal, 3)
        .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        }
    }
}

/// Overlay chrome hosting the minimal Zen Focus capsule, manual-only sync HUD,
/// optional thumbnail strip, and transient feedback toast.
struct ReaderChromeOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject var pdfController: PDFReaderController
    @ObservedObject var toolStore: StudyInkToolStore

    @Binding var isChromeHidden: Bool
    let showThumbnailBar: Bool
    let showPairedTeXSource: Bool
    let toastMessage: String?

    private var activePenColor: Color {
        switch toolStore.activeTool {
        case .pen(_, let colorRGBA, _):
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

    private var shouldShowSyncHUD: Bool {
        googleDriveSync.isManualSyncActive
            && (googleDriveSync.isSyncing
                || googleDriveSync.statusMessage != nil
                || googleDriveSync.errorMessage != nil)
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
            }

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

            if let toastMessage {
                Text(toastMessage)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, StudyDesign.spacingL)
                    .padding(.vertical, StudyDesign.spacingS)
                    .studyOSGlassCapsule(prominent: true)
                    .padding(.bottom, showThumbnailBar ? 96 : 20)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Zen Focus Mode (98.5% pure paper area)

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
                    }
                }
                .padding(.horizontal, 4)
                .studyOSGlassCapsule(prominent: true)

                Spacer()
            }
            .padding(.leading, StudyDesign.spacingM)
            .padding(.top, StudyDesign.spacingS)
            Spacer()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Optional Bottom Thumbnail Strip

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

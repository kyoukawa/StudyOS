import SwiftUI
import UIKit

/// Unified adaptive minimalist single top bar tuned for multi-document tabs and dual-window editing.
/// Left: sidebar toggle + active window page navigator pill + silent sync dot.
/// Center: embedded StudyFloatingInkBar routed to the currently focused window.
/// Right: one-tap Same-PDF Dual-Split / Flexible Ratio Menu + compact Auxiliary menu + Bookmark + More.
struct UnifiedReaderTopBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject private var offlineQueue = OfflineUploadQueue.shared

    @ObservedObject var workbench: MultiDocWorkbenchController
    @ObservedObject var pdfController: PDFReaderController
    @ObservedObject var toolStore: StudyInkToolStore
    @Binding var isSidebarPresented: Bool
    @Binding var splitRatio: Double
    let showPairedTeXSource: Bool
    let hasTeXOutline: Bool
    let pencilOnly: Bool

    let onSplitSameDocument: (Double?) -> Void
    let onOpenInSecondaryPane: (DocumentNode, Int?) -> Void
    let onAlignSecondaryNextPage: () -> Void
    let onSwapSplitPanes: () -> Void
    let onCloseSplit: () -> Void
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

    private var activeDocument: DocumentNode? {
        workbench.focusedPane.selectedDocument ?? workspaceStore.selectedDocument
    }

    private var activePageIndex: Int {
        workbench.focusedPane.currentPageIndex
    }

    private var activeTotalPages: Int {
        max(workbench.focusedPane.currentTotalPages, workspaceStore.activeContext.totalPages)
    }

    private var syncDotState: StudyStatusDot.State {
        if googleDriveSync.isSyncing || kbSyncService.isSyncing { return .syncing }
        if googleDriveSync.errorMessage != nil || kbSyncService.errorMessage != nil { return .error }
        if let doc = activeDocument {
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

    private var focusedSideShortTag: String? {
        guard workbench.isShowingDualDocuments else { return nil }
        let isPrimaryOnLeft = !workbench.isSplitSwapped
        let isLeftFocused = (workbench.focusedPaneID == .primary && isPrimaryOnLeft)
            || (workbench.focusedPaneID == .secondary && !isPrimaryOnLeft)
        return isLeftFocused ? "左" : "右"
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let isCompact = width < 1060
            let isVeryCompact = width < 800

            HStack(spacing: StudyDesign.spacingXS) {
                leftCluster(isCompact: isCompact)

                Spacer(minLength: StudyDesign.spacingXS)

                if let doc = activeDocument, doc.kind == .pdf, !showPairedTeXSource {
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
    private func leftCluster(isCompact: Bool) -> some View {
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

            if let doc = activeDocument {
                if doc.kind == .pdf && !showPairedTeXSource {
                    navigatorPill
                } else if !isCompact {
                    Text(doc.name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: 160, alignment: .leading)
                        .padding(.horizontal, StudyDesign.spacingXS)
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

    private var navigatorPill: some View {
        let currentPage = max(1, activePageIndex + 1)
        let totalPages = max(1, activeTotalPages)

        return Button(action: onShowNavigator) {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StudyDesign.accent(colorScheme))
                if let sideTag = focusedSideShortTag {
                    Text(sideTag)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(StudyDesign.accent(colorScheme))
                }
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
        if let doc = activeDocument {
            HStack(spacing: StudyDesign.spacingXS) {
                splitAndRatioControl(for: doc, showTextLabel: !isVeryCompact)

                auxiliaryToolsMenu(for: doc)

                let isSaved = workspaceStore.isBookmarked(
                    documentKey: doc.logicalKey,
                    pageIndex: activePageIndex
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
                        pageIndex: activePageIndex,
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
                        onShowToast("已适应窗口宽度")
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

    @ViewBuilder
    private func splitAndRatioControl(for doc: DocumentNode, showTextLabel: Bool) -> some View {
        let accent = StudyDesign.accent(colorScheme)

        if workbench.isSplitActive {
            let ratioText = SplitRatioAllocator.percentageLabel(for: splitRatio, isSwapped: workbench.isSplitSwapped)
            Menu {
                Section("窗口比例分配（也可拖动中线 25%–75%）") {
                    ForEach(SplitRatioPreset.allCases) { preset in
                        let effectiveTarget = workbench.isSplitSwapped ? (1.0 - preset.ratio) : preset.ratio
                        let isCurrent = abs(splitRatio - effectiveTarget) <= 0.025
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                splitRatio = effectiveTarget
                            }
                            onShowToast("窗口比例已调为 \(preset.shortLabel)")
                        } label: {
                            if isCurrent {
                                Label(preset.menuTitle, systemImage: "checkmark")
                            } else {
                                Text(preset.menuTitle)
                            }
                        }
                    }
                }

                Divider()

                if workbench.auxiliaryMode != .none, workbench.secondaryPane.selectedDocument != nil {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            workbench.auxiliaryMode = .none
                        }
                    } label: {
                        Label("切回双文稿并排窗口", systemImage: "doc.on.doc")
                    }
                }

                if doc.kind == .pdf {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            onAlignSecondaryNextPage()
                        }
                    } label: {
                        Label("同卷右窗对齐下一页 (P+1)", systemImage: "doc.on.doc")
                    }
                }

                Button(action: onSwapSplitPanes) {
                    Label("交换左右窗口位置", systemImage: "arrow.left.arrow.right")
                }

                if UIApplication.shared.supportsMultipleScenes {
                    Button {
                        StudyOSSceneActivity.requestNewWindow(for: doc, pageIndex: activePageIndex)
                    } label: {
                        Label("在新系统窗口打开", systemImage: "macwindow.badge.plus")
                    }
                }

                Divider()

                Button(role: .destructive, action: onCloseSplit) {
                    Label("收起分屏（合并标签）", systemImage: "rectangle.portrait")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.split.2x1.fill")
                        .font(.system(size: 12, weight: .semibold))
                    if showTextLabel {
                        Text(ratioText)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, showTextLabel ? 10 : 9)
                .frame(height: 32)
                .background(accent, in: Capsule(style: .continuous))
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("分屏比例与布局菜单，当前比例 \(ratioText)")
            .help("调整左右窗口比例或管理双开布局")
        } else {
            let otherCandidates = workspaceStore.allLibraryDocuments().filter { $0.logicalKey != doc.logicalKey }
            Menu {
                Button {
                    onSplitSameDocument(SplitRatioPreset.twoToThree.ratio)
                } label: {
                    Label("同卷双开 · 2:3 左读原文右写题", systemImage: "doc.on.doc")
                }

                Button {
                    onSplitSameDocument(SplitRatioPreset.oneToOne.ratio)
                } label: {
                    Label("同卷双开 · 1:1 对称双窗", systemImage: "rectangle.split.2x1")
                }

                Button {
                    onSplitSameDocument(SplitRatioPreset.oneToTwo.ratio)
                } label: {
                    Label("同卷双开 · 1:2 左窄右宽", systemImage: "rectangle.lefthalf.inset.filled")
                }

                if !otherCandidates.isEmpty {
                    Section("并排打开另一份文稿") {
                        ForEach(otherCandidates.prefix(15), id: \.logicalKey) { other in
                            Button {
                                onOpenInSecondaryPane(other, nil)
                            } label: {
                                Label(other.name, systemImage: other.kind.iconName)
                            }
                        }
                    }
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
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .semibold))
                    if showTextLabel {
                        Text("双开")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(Color.primary.opacity(0.88))
                .padding(.horizontal, showTextLabel ? 10 : 9)
                .frame(height: 32)
                .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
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
            .accessibilityLabel("双开当前文稿：左侧读原文，右侧写阅读题")
            .help("单击立即同卷双开（左读原文 / 右写题），长按选择比例或其他文稿")
        }
    }

    private func auxiliaryToolsMenu(for doc: DocumentNode) -> some View {
        let activeAux = workbench.auxiliaryMode
        let isActive = workbench.isSplitActive && activeAux != .none
        let iconName: String = {
            switch activeAux {
            case .companion: return "book.pages.fill"
            case .scratchpad: return "square.and.pencil"
            case .copilot: return "sparkles"
            case .comparePDF, .none: return "sparkles.rectangle.stack"
            }
        }()

        return Menu {
            if doc.kind == .pdf {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        workbench.toggleAuxiliaryMode(.companion)
                    }
                } label: {
                    Label(
                        activeAux == .companion ? "收起交互学案" : "交互学案 (StudyUI)",
                        systemImage: "book.pages"
                    )
                }

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        workbench.toggleAuxiliaryMode(.scratchpad)
                    }
                } label: {
                    Label(
                        activeAux == .scratchpad ? "收起演算草稿本" : "演算草稿本",
                        systemImage: "square.and.pencil"
                    )
                }
            }

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                    workbench.toggleAuxiliaryMode(.copilot)
                }
            } label: {
                Label(
                    activeAux == .copilot ? "收起 AI 助教" : "AI 助教面板",
                    systemImage: "sparkles"
                )
            }

            if activeAux != .none && workbench.secondaryPane.selectedDocument != nil {
                Divider()
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        workbench.auxiliaryMode = .none
                    }
                } label: {
                    Label("返回右侧已开文稿", systemImage: "doc.richtext")
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(
                        isActive
                            ? StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.24 : 0.14)
                            : Color.clear
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isActive
                                    ? StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.44 : 0.28)
                                    : Color.clear,
                                lineWidth: StudyDesign.hairlineWidth
                            )
                    )
                    .frame(width: 36, height: 36)

                Image(systemName: iconName)
                    .font(.system(size: 15, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? StudyDesign.accent(colorScheme) : Color.primary.opacity(0.84))
            }
            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("辅助面板（学案、演算草稿、AI 助教）")
        .help("打开交互学案、演算草稿或 AI 助教")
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

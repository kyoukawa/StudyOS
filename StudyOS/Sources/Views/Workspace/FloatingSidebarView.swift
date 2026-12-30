import SwiftUI
import UIKit

enum SidebarTab: String, CaseIterable, Identifiable {
    case library = "资料"
    case bookmarks = "书签"

    var id: String { rawValue }
}

/// ReadOS-inspired floating Liquid Glass sidebar with subject filter chips,
/// isolated from PDF canvas re-renders.
struct FloatingSidebarView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject private var offlineQueue = OfflineUploadQueue.shared

    @Binding var sidebarTab: SidebarTab
    @Binding var isPresented: Bool
    let onShowSettings: () -> Void
    let onShowFileImporter: () -> Void
    let onShowFolderImporter: () -> Void
    let onEditBookmark: (BookmarkItem) -> Void
    let onTriggerSync: () -> Void
    var isSplitActive: Bool = false
    var leftDocumentKey: String? = nil
    var rightDocumentKey: String? = nil
    var focusedDocumentKey: String? = nil
    var onOpenInFocusedPane: ((DocumentNode, Int?) -> Void)? = nil
    var onOpenInSplitPane: ((DocumentNode, Int?) -> Void)? = nil
    var onOpenInPane: ((DocumentNode, WorkspacePaneID, Int?) -> Void)? = nil

    private var isAnySyncing: Bool {
        googleDriveSync.isSyncing || kbSyncService.isSyncing
    }

    private var accentColor: Color {
        StudyDesign.accent(colorScheme)
    }

    private var alertBanner: (icon: String, color: Color, text: String, dismiss: (() -> Void)?)? {
        if let err = workspaceStore.errorBanner {
            return ("exclamationmark.triangle.fill", StudyDesign.warning, err, { workspaceStore.errorBanner = nil })
        }
        if let err = googleDriveAuth.authError {
            return ("person.crop.circle.badge.exclamationmark", StudyDesign.danger, err, { googleDriveAuth.authError = nil })
        }
        if let err = googleDriveSync.errorMessage {
            return ("exclamationmark.triangle.fill", StudyDesign.danger, err, { googleDriveSync.errorMessage = nil })
        }
        if let err = kbSyncService.errorMessage {
            return ("exclamationmark.triangle.fill", StudyDesign.danger, err, { kbSyncService.errorMessage = nil })
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                if let alert = alertBanner {
                    Section {
                        HStack(alignment: .top, spacing: StudyDesign.spacingS) {
                            Image(systemName: alert.icon)
                                .font(.caption)
                                .foregroundStyle(alert.color)
                                .padding(.top, 2)
                            Text(alert.text)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Spacer(minLength: StudyDesign.spacingXS)
                            if let dismiss = alert.dismiss {
                                StudyIconButton(
                                    systemImage: "xmark",
                                    accessibilityLabel: "关闭提示",
                                    size: 28,
                                    action: dismiss
                                )
                            }
                        }
                        .padding(.vertical, StudyDesign.spacingXS)
                    }
                    .listRowBackground(StudyOSGlassListRowSurface())
                }

                Section {
                    HStack(spacing: StudyDesign.spacingXS) {
                        Label(workspaceStore.mountedFolderName, systemImage: "folder")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: StudyDesign.spacingXS)

                        if isAnySyncing {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: StudyDesign.minTapTarget, height: StudyDesign.minTapTarget)
                                .accessibilityLabel("同步中")
                        } else {
                            StudyIconButton(
                                systemImage: "arrow.triangle.2.circlepath",
                                accessibilityLabel: "立即同步",
                                size: 34,
                                action: onTriggerSync
                            )
                        }

                        StudyIconButton(
                            systemImage: "plus",
                            accessibilityLabel: "导入文件",
                            size: 34,
                            action: onShowFileImporter
                        )

                        StudyIconButton(
                            systemImage: "folder.badge.plus",
                            accessibilityLabel: "挂载文件夹",
                            size: 34,
                            action: onShowFolderImporter
                        )
                    }

                    StudySegmentedPill(
                        items: SidebarTab.allCases,
                        selection: $sidebarTab,
                        title: { tab in
                            tab == .bookmarks ? "书签 (\(workspaceStore.bookmarks.count))" : tab.rawValue
                        },
                        systemImage: { tab in
                            tab == .bookmarks ? "bookmark" : "books.vertical"
                        }
                    )

                    subjectFilterStrip
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                if sidebarTab == .bookmarks {
                    bookmarksSection
                } else {
                    librarySections
                }
            }
            .listStyle(.sidebar)
            .listRowSeparatorTint(StudyDesign.hairline(colorScheme))
            .studyOSGlassSheetStyle()
            .refreshable { workspaceStore.rescanWorkspace() }
            .searchable(text: $workspaceStore.searchQuery, prompt: sidebarTab == .bookmarks ? "搜索书签" : "搜索讲义")
            .safeAreaInset(edge: .bottom, spacing: 0) { syncFooter }
            .navigationTitle("StudyOS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    StudyIconButton(
                        systemImage: "sidebar.left",
                        accessibilityLabel: "收起侧边栏"
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            isPresented = false
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    StudyIconButton(
                        systemImage: "gearshape",
                        accessibilityLabel: "设置",
                        action: onShowSettings
                    )
                }
            }
        }
        .frame(width: 328)
        .clipShape(RoundedRectangle(cornerRadius: StudyDesign.panelRadius, style: .continuous))
        .studyOSGlassCard(cornerRadius: StudyDesign.panelRadius, prominent: true)
        .padding(.leading, StudyDesign.spacingM)
        .padding(.vertical, StudyDesign.spacingM)
    }

    private var subjectFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: StudyDesign.spacingS - 2) {
                filterChip(title: "全部", subject: nil)
                ForEach(SubjectTag.allCases.filter { $0 != .other }) { subject in
                    filterChip(title: subject.shortName, subject: subject)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
    }

    private func filterChip(title: String, subject: SubjectTag?) -> some View {
        let isSelected = workspaceStore.selectedSubjectFilter == subject
        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                workspaceStore.selectedSubjectFilter = subject
            }
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.82))
                .padding(.horizontal, StudyDesign.spacingM)
                .padding(.vertical, 6)
                .background(
                    isSelected ? accentColor : StudyDesign.mutedFill(colorScheme),
                    in: Capsule(style: .continuous)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isSelected ? accentColor.opacity(0.25) : StudyDesign.hairline(colorScheme),
                            lineWidth: StudyDesign.hairlineWidth
                        )
                )
                .frame(minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var bookmarksSection: some View {
        Section("已收藏") {
            if workspaceStore.filteredBookmarks.isEmpty {
                ContentUnavailableView(
                    "暂无书签",
                    systemImage: "bookmark",
                    description: Text("阅读时点右上角书签即可收藏错题页。")
                )
            } else {
                ForEach(workspaceStore.filteredBookmarks) { item in
                    Button {
                        if let matchedNode = workspaceStore.findDocumentNode(logicalKey: item.stableKey),
                           let onOpenInFocusedPane {
                            onOpenInFocusedPane(matchedNode, item.pageIndex)
                        } else {
                            workspaceStore.openBookmark(item)
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                                isPresented = false
                            }
                        }
                    } label: {
                        HStack(spacing: StudyDesign.spacingS) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.documentTitle)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                if !item.note.isEmpty {
                                    Text(item.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: StudyDesign.spacingS)
                            Text(item.pageBadge)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, StudyDesign.spacingS)
                                .padding(.vertical, 3)
                                .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                        }
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            workspaceStore.deleteBookmark(id: item.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            onEditBookmark(item)
                        } label: {
                            Label("备注", systemImage: "square.and.pencil")
                        }
                        .tint(accentColor)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
    }

    @ViewBuilder
    private var librarySections: some View {
        if !workspaceStore.recents.isEmpty && workspaceStore.searchQuery.isEmpty && workspaceStore.selectedSubjectFilter == nil {
            Section("最近") {
                ForEach(workspaceStore.recents.prefix(4)) { entry in
                    let resolvedKey = entry.documentKey ?? StableKeyBuilder.logicalKey(for: entry.relativePath)
                    let matchedNode = workspaceStore.findDocumentNode(logicalKey: resolvedKey)
                    HStack(spacing: 4) {
                        Button {
                            if let matchedNode, let onOpenInFocusedPane {
                                onOpenInFocusedPane(matchedNode, entry.lastPageIndex)
                            } else {
                                workspaceStore.openRecent(entry)
                            }
                        } label: {
                            HStack(spacing: StudyDesign.spacingS) {
                                Label(entry.name, systemImage: (DocumentKind(rawValue: entry.kindRaw) ?? .other).iconName)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Spacer(minLength: StudyDesign.spacingXS)
                                Text("P.\(entry.lastPageIndex + 1)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                            }
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if let matchedNode, let onOpenInSplitPane {
                            StudyIconButton(
                                systemImage: "rectangle.split.2x1",
                                accessibilityLabel: "在另一窗并排打开 \(entry.name)",
                                size: 28
                            ) {
                                onOpenInSplitPane(matchedNode, entry.lastPageIndex)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }

        Section("资料库") {
            if workspaceStore.filteredNodes.isEmpty {
                ContentUnavailableView(
                    "暂无资料",
                    systemImage: "doc",
                    description: Text("请挂载包含 PDF / HTML / TeX 的文件夹。")
                )
            } else {
                OutlineGroup(workspaceStore.filteredNodes, children: \.children) { node in
                    if node.isDirectory {
                        Label(node.name, systemImage: "folder")
                            .font(.subheadline)
                            .frame(minHeight: StudyDesign.minTapTarget - 6, alignment: .leading)
                    } else {
                        documentRow(for: node)
                    }
                }
            }
        }
    }

    private func paneBadgeText(for logicalKey: String) -> String? {
        guard isSplitActive else { return nil }
        let inLeft = leftDocumentKey == logicalKey
        let inRight = rightDocumentKey == logicalKey
        if inLeft && inRight { return "左·右" }
        if inLeft { return "左" }
        if inRight { return "右" }
        return nil
    }

    private func documentRow(for node: DocumentNode) -> some View {
        let isFocusedDoc = (focusedDocumentKey ?? workspaceStore.selectedDocument?.logicalKey) == node.logicalKey
        let normPath = node.relativePath.precomposedStringWithCanonicalMapping
        let paneTag = paneBadgeText(for: node.logicalKey)
        let rowStatus: StudyStatusDot.State? = {
            if googleDriveSync.uploadingDocumentPaths.contains(normPath) { return .syncing }
            if offlineQueue.entriesByPath[normPath] != nil { return .pending }
            if node.isRecentlyUpdated { return .updated }
            return nil
        }()

        return HStack(spacing: 2) {
            Button {
                if let onOpenInFocusedPane {
                    onOpenInFocusedPane(node, nil)
                } else {
                    workspaceStore.openDocument(node)
                }
            } label: {
                HStack(spacing: StudyDesign.spacingS - 2) {
                    Label(node.name, systemImage: node.kind.iconName)
                        .font(.subheadline.weight(isFocusedDoc ? .semibold : .regular))
                        .foregroundStyle(isFocusedDoc ? accentColor : Color.primary)
                        .lineLimit(1)

                    Spacer(minLength: StudyDesign.spacingXS)

                    if let paneTag {
                        Text(paneTag)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                            .accessibilityLabel("已在\(paneTag)窗打开")
                    }

                    if let rowStatus {
                        StudyStatusDot(state: rowStatus, size: 6)
                            .accessibilityLabel(statusAccessibilityLabel(rowStatus))
                    }
                }
                .padding(.leading, StudyDesign.spacingS)
                .padding(.trailing, 4)
                .padding(.vertical, StudyDesign.spacingXS)
                .frame(minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onOpenInSplitPane {
                StudyIconButton(
                    systemImage: "rectangle.split.2x1",
                    accessibilityLabel: "在另一窗并排打开 \(node.name)",
                    size: 28
                ) {
                    onOpenInSplitPane(node, nil)
                }
            }
        }
        .studyOSGlassSelection(isSelected: isFocusedDoc, cornerRadius: StudyDesign.controlRadius)
        .contextMenu {
            if isSplitActive, let onOpenInPane {
                Button {
                    onOpenInPane(node, .left, nil)
                } label: {
                    Label("在左窗打开", systemImage: "rectangle.lefthalf.inset.filled")
                }

                Button {
                    onOpenInPane(node, .right, nil)
                } label: {
                    Label("在右窗打开", systemImage: "rectangle.righthalf.inset.filled")
                }
            } else {
                Button {
                    if let onOpenInFocusedPane {
                        onOpenInFocusedPane(node, nil)
                    } else {
                        workspaceStore.openDocument(node)
                    }
                } label: {
                    Label("在当前窗口打开", systemImage: "doc.text")
                }

                if let onOpenInSplitPane {
                    Button {
                        onOpenInSplitPane(node, nil)
                    } label: {
                        Label("并排分屏打开", systemImage: "rectangle.split.2x1")
                    }
                }
            }

            if UIApplication.shared.supportsMultipleScenes {
                Button {
                    StudyOSSceneActivity.requestNewWindow(
                        for: node,
                        pageIndex: workspaceStore.savedPageIndex(for: node.logicalKey)
                    )
                } label: {
                    Label("在新系统窗口打开", systemImage: "macwindow.badge.plus")
                }
            }
        }
        .listRowBackground(Color.clear)
    }

    private func statusAccessibilityLabel(_ state: StudyStatusDot.State) -> String {
        switch state {
        case .syncing: return "上传中"
        case .pending: return "待补传"
        case .updated: return "最近更新"
        case .error: return "同步异常"
        case .idle: return "已同步"
        }
    }

    private var syncFooterState: (dot: StudyStatusDot.State, text: String) {
        if isAnySyncing {
            if googleDriveSync.isSyncing && !googleDriveSync.isManualSyncActive {
                return (.syncing, "后台增量同步中…")
            }
            return (.syncing, "同步中…")
        }
        if googleDriveSync.errorMessage != nil || kbSyncService.errorMessage != nil {
            return (.error, "同步异常")
        }
        let pendingCount = offlineQueue.entriesByPath.count
        if pendingCount > 0 {
            return (.pending, "待补传 \(pendingCount) 项")
        }
        if let duration = googleDriveSync.lastSyncDurationSeconds {
            return (.updated, String(format: "增量已同步 · %.1fs", duration))
        }
        if googleDriveSync.lastSyncAt != nil {
            return (.idle, "增量已同步")
        }
        return (.idle, "未同步")
    }

    private var syncFooter: some View {
        let status = syncFooterState
        return HStack(spacing: StudyDesign.spacingS) {
            StudyStatusDot(state: status.dot, size: 7)
            Text(status.text)
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(status.dot == .error ? StudyDesign.danger : .secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if googleDriveSync.lastSyncAt != nil && !isAnySyncing {
                Text(googleDriveSync.lastSyncAt!, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, StudyDesign.spacingM)
        .padding(.vertical, StudyDesign.spacingS)
        .studyOSGlassCapsule()
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
        .padding(.horizontal, StudyDesign.spacingM)
        .padding(.bottom, StudyDesign.spacingM - 2)
    }
}

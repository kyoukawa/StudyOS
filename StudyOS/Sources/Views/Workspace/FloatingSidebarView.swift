import SwiftUI
import UIKit

enum SidebarTab: String, CaseIterable, Identifiable {
    case documents = "文稿"
    case favorites = "收藏夹"
    case bookmarks = "书签"

    static let library: SidebarTab = .documents

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .documents: return "books.vertical"
        case .favorites: return "star"
        case .bookmarks: return "bookmark"
        }
    }
}

/// Floating Goodnotes-inspired icon-grid & list library sidebar with color-coded folders,
/// async PDF cover thumbnails, quick filters (`文稿` / `收藏夹` / `书签`), and view/sort popover.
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
    var onReturnToHome: (() -> Void)? = nil

    @State private var folderPathIDs: [String] = []
    @State private var showSearchField: Bool = false
    @State private var showViewSortPopover: Bool = false
    @State private var isSelecting: Bool = false
    @State private var selectedKeys: Set<String> = []
    @State private var editingAppearanceNode: DocumentNode? = nil

    private var isAnySyncing: Bool {
        googleDriveSync.isSyncing || kbSyncService.isSyncing
    }

    private var accentColor: Color {
        StudyDesign.accent(colorScheme)
    }

    private var currentFolderStack: [DocumentNode] {
        var stack: [DocumentNode] = []
        var level = workspaceStore.filteredNodes
        for id in folderPathIDs {
            if let match = level.first(where: { $0.id == id && $0.isDirectory }) {
                stack.append(match)
                level = match.children ?? []
            } else {
                break
            }
        }
        return stack
    }

    private var displayedNodes: [DocumentNode] {
        switch sidebarTab {
        case .favorites:
            return workspaceStore.filteredFavoriteNodes
        case .bookmarks:
            return []
        case .documents:
            let base: [DocumentNode]
            if !workspaceStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                base = flattenAllNodes(workspaceStore.filteredNodes)
            } else if let currentFolder = currentFolderStack.last {
                base = currentFolder.children ?? []
            } else {
                base = workspaceStore.filteredNodes
            }
            return workspaceStore.sortedLibraryNodes(base)
        }
    }

    private func flattenAllNodes(_ nodes: [DocumentNode]) -> [DocumentNode] {
        var result: [DocumentNode] = []
        for node in nodes {
            result.append(node)
            if let children = node.children {
                result.append(contentsOf: flattenAllNodes(children))
            }
        }
        return result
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
            VStack(spacing: 0) {
                headerControlCard
                    .padding(.horizontal, StudyDesign.spacingM)
                    .padding(.top, StudyDesign.spacingS)
                    .padding(.bottom, StudyDesign.spacingXS)

                if showSearchField {
                    searchBar
                        .padding(.horizontal, StudyDesign.spacingM)
                        .padding(.bottom, StudyDesign.spacingXS)
                }

                if sidebarTab == .documents && !currentFolderStack.isEmpty && workspaceStore.searchQuery.isEmpty {
                    breadcrumbBar
                        .padding(.horizontal, StudyDesign.spacingM)
                        .padding(.bottom, StudyDesign.spacingXS)
                }

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                        if let alert = alertBanner {
                            alertBannerCard(alert)
                                .padding(.horizontal, StudyDesign.spacingM)
                        }

                        if sidebarTab == .bookmarks {
                            bookmarksContent
                        } else {
                            libraryGridOrListContent
                        }
                    }
                    .padding(.vertical, StudyDesign.spacingS)
                }
                .refreshable { workspaceStore.rescanWorkspace() }

                if isSelecting {
                    multiSelectActionBar
                } else {
                    syncFooter
                }
            }
            .background(StudyOSGlassCanvasBackground())
            .navigationTitle("StudyOS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    StudyIconButton(
                        systemImage: "sidebar.left",
                        accessibilityLabel: "收起侧边栏",
                        size: 32
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            isPresented = false
                        }
                    }

                    StudyIconButton(
                        systemImage: "house",
                        accessibilityLabel: "回主页",
                        size: 32
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            folderPathIDs.removeAll()
                            sidebarTab = .documents
                            workspaceStore.selectedSubjectFilter = nil
                            workspaceStore.searchQuery = ""
                            showSearchField = false
                        }
                        onReturnToHome?()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    StudyIconButton(
                        systemImage: "magnifyingglass",
                        isActive: showSearchField || !workspaceStore.searchQuery.isEmpty,
                        accessibilityLabel: "搜索文稿",
                        size: 32
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            showSearchField.toggle()
                            if !showSearchField {
                                workspaceStore.searchQuery = ""
                            }
                        }
                    }

                    StudyIconButton(
                        systemImage: workspaceStore.libraryLayoutMode == .grid ? "square.grid.2x2" : "list.bullet",
                        isActive: showViewSortPopover || isSelecting,
                        accessibilityLabel: "视图与排序菜单",
                        size: 32
                    ) {
                        showViewSortPopover = true
                    }
                    .popover(isPresented: $showViewSortPopover, arrowEdge: .top) {
                        LibraryViewSortPopover(
                            workspaceStore: workspaceStore,
                            isSelecting: $isSelecting,
                            onDismiss: { showViewSortPopover = false }
                        )
                        .presentationCompactAdaptation(.popover)
                        .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
                    }

                    StudyIconButton(
                        systemImage: "gearshape",
                        accessibilityLabel: "设置",
                        size: 32,
                        action: onShowSettings
                    )
                }
            }
        }
        .frame(width: 344)
        .clipShape(RoundedRectangle(cornerRadius: StudyDesign.panelRadius, style: .continuous))
        .studyOSGlassCard(cornerRadius: StudyDesign.panelRadius, prominent: true)
        .padding(.leading, StudyDesign.spacingM)
        .padding(.vertical, StudyDesign.spacingM)
        .sheet(item: $editingAppearanceNode) { item in
            LibraryItemAppearanceSheet(workspaceStore: workspaceStore, item: item)
        }
    }

    private var headerControlCard: some View {
        VStack(spacing: StudyDesign.spacingS) {
            HStack(spacing: StudyDesign.spacingXS) {
                Label(workspaceStore.mountedFolderName, systemImage: "folder")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: StudyDesign.spacingXS)

                if isAnySyncing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 34, height: 34)
                        .accessibilityLabel("同步中")
                } else {
                    StudyIconButton(
                        systemImage: "arrow.triangle.2.circlepath",
                        accessibilityLabel: "立即同步",
                        size: 30,
                        action: onTriggerSync
                    )
                }

                StudyIconButton(
                    systemImage: "plus",
                    accessibilityLabel: "导入文件",
                    size: 30,
                    action: onShowFileImporter
                )

                StudyIconButton(
                    systemImage: "folder.badge.plus",
                    accessibilityLabel: "挂载文件夹",
                    size: 30,
                    action: onShowFolderImporter
                )
            }

            StudySegmentedPill(
                items: SidebarTab.allCases,
                selection: $sidebarTab,
                title: { tab in
                    switch tab {
                    case .documents: return "文稿"
                    case .favorites: return "收藏夹"
                    case .bookmarks: return "书签(\(workspaceStore.bookmarks.count))"
                    }
                },
                systemImage: { tab in tab.systemImage },
                compact: true
            )

            subjectFilterStrip
        }
        .padding(StudyDesign.spacingS)
        .background(StudyOSGlassListRowSurface())
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(sidebarTab == .bookmarks ? "搜索书签" : "搜索文稿或文件夹", text: $workspaceStore.searchQuery)
                .font(.footnote)
                .textFieldStyle(.plain)
            if !workspaceStore.searchQuery.isEmpty {
                Button {
                    workspaceStore.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(StudyDesign.elevatedSurface(colorScheme), in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        folderPathIDs.removeAll()
                    }
                } label: {
                    Label("回主页", systemImage: "house.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accentColor)
                }
                .buttonStyle(.plain)

                ForEach(Array(currentFolderStack.enumerated()), id: \.element.id) { idx, folder in
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            folderPathIDs = Array(folderPathIDs.prefix(idx + 1))
                        }
                    } label: {
                        Text(folder.name)
                            .font(.caption.weight(idx == currentFolderStack.count - 1 ? .semibold : .medium))
                            .foregroundStyle(idx == currentFolderStack.count - 1 ? Color.primary : accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var subjectFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip(title: "全部", subject: nil)
                ForEach(SubjectTag.allCases.filter { $0 != .other }) { subject in
                    filterChip(title: subject.shortName, subject: subject)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterChip(title: String, subject: SubjectTag?) -> some View {
        let isSelected = workspaceStore.selectedSubjectFilter == subject
        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                workspaceStore.selectedSubjectFilter = subject
                folderPathIDs.removeAll()
            }
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.82))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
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
        }
        .buttonStyle(.plain)
    }

    private func alertBannerCard(_ alert: (icon: String, color: Color, text: String, dismiss: (() -> Void)?)) -> some View {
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
                    size: 26,
                    action: dismiss
                )
            }
        }
        .padding(StudyDesign.spacingS)
        .background(StudyOSGlassListRowSurface())
    }

    @ViewBuilder
    private var libraryGridOrListContent: some View {
        if sidebarTab == .documents
            && folderPathIDs.isEmpty
            && !workspaceStore.recents.isEmpty
            && workspaceStore.searchQuery.isEmpty
            && workspaceStore.selectedSubjectFilter == nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("最近打开")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, StudyDesign.spacingM)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: StudyDesign.spacingS) {
                        ForEach(workspaceStore.recents.prefix(4)) { entry in
                            let resolvedKey = entry.documentKey ?? StableKeyBuilder.logicalKey(for: entry.relativePath)
                            let matchedNode = workspaceStore.findDocumentNode(logicalKey: resolvedKey)
                            Button {
                                if let matchedNode, let onOpenInFocusedPane {
                                    onOpenInFocusedPane(matchedNode, entry.lastPageIndex)
                                } else {
                                    workspaceStore.openRecent(entry)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: (DocumentKind(rawValue: entry.kindRaw) ?? .other).iconName)
                                        .font(.caption)
                                        .foregroundStyle(accentColor)
                                    Text(entry.name)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 120, alignment: .leading)
                                    Text("P.\(entry.lastPageIndex + 1)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(StudyOSGlassListRowSurface())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, StudyDesign.spacingM)
                }
            }
        }

        if displayedNodes.isEmpty {
            ContentUnavailableView(
                sidebarTab == .favorites ? "收藏夹为空" : "暂无资料",
                systemImage: sidebarTab == .favorites ? "star" : "doc",
                description: Text(
                    sidebarTab == .favorites
                        ? "点按文稿或文件夹右上角的星标即可加入收藏夹。"
                        : "请导入讲义或挂载包含 PDF / HTML / TeX 的文件夹。"
                )
            )
            .padding(.top, 24)
        } else if workspaceStore.libraryLayoutMode == .grid {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: StudyDesign.spacingS),
                    GridItem(.flexible(), spacing: StudyDesign.spacingS)
                ],
                spacing: StudyDesign.spacingM
            ) {
                ForEach(displayedNodes) { node in
                    sidebarGridCell(for: node)
                }
            }
            .padding(.horizontal, StudyDesign.spacingM)
        } else {
            LazyVStack(spacing: 4) {
                ForEach(displayedNodes) { node in
                    sidebarListCell(for: node)
                }
            }
            .padding(.horizontal, StudyDesign.spacingS)
        }
    }

    @ViewBuilder
    private func sidebarGridCell(for node: DocumentNode) -> some View {
        let isFav = workspaceStore.isFavorite(node)
        let isFocusedDoc = (focusedDocumentKey ?? workspaceStore.selectedDocument?.logicalKey) == node.logicalKey
        let isSelected = selectedKeys.contains(node.logicalKey)

        if node.isDirectory {
            LibraryFolderTile(
                node: node,
                colorPreset: workspaceStore.itemColorPreset(for: node),
                iconSymbol: workspaceStore.itemIconSymbol(for: node),
                isFavorite: isFav,
                isSelecting: isSelecting,
                isSelected: isSelected,
                compact: true,
                onOpen: {
                    if isSelecting {
                        toggleSelection(for: node)
                    } else {
                        withAnimation(.snappy(duration: 0.18)) {
                            sidebarTab = .documents
                            folderPathIDs.append(node.id)
                        }
                    }
                },
                onToggleFavorite: {
                    withAnimation(.snappy(duration: 0.18)) {
                        _ = workspaceStore.toggleFavorite(node)
                    }
                },
                onChangeColor: { preset in
                    workspaceStore.setItemColor(preset, for: node)
                },
                onChangeIcon: { preset in
                    workspaceStore.setFolderIcon(preset, for: node)
                },
                onEditAppearance: {
                    editingAppearanceNode = node
                }
            )
        } else {
            LibraryDocumentCard(
                node: node,
                isFavorite: isFav,
                isActiveDocument: isFocusedDoc,
                paneBadge: paneBadgeText(for: node.logicalKey),
                statusDot: statusDot(for: node),
                isSelecting: isSelecting,
                isSelected: isSelected,
                compact: true,
                onOpen: {
                    if isSelecting {
                        toggleSelection(for: node)
                    } else if let onOpenInFocusedPane {
                        onOpenInFocusedPane(node, nil)
                    } else {
                        workspaceStore.openDocument(node)
                    }
                },
                onOpenInSplit: onOpenInSplitPane.map { cb in { cb(node, nil) } },
                onToggleFavorite: {
                    withAnimation(.snappy(duration: 0.18)) {
                        _ = workspaceStore.toggleFavorite(node)
                    }
                },
                accentColorPreset: workspaceStore.itemColorPreset(for: node),
                customIconSymbol: workspaceStore.customIconSymbol(for: node),
                onEditAppearance: {
                    editingAppearanceNode = node
                }
            )
        }
    }

    private func sidebarListCell(for node: DocumentNode) -> some View {
        let isFocusedDoc = (focusedDocumentKey ?? workspaceStore.selectedDocument?.logicalKey) == node.logicalKey
        return LibraryListItemRow(
            node: node,
            folderColor: workspaceStore.itemColorPreset(for: node),
            folderIconSymbol: workspaceStore.itemIconSymbol(for: node),
            isFavorite: workspaceStore.isFavorite(node),
            isActiveDocument: isFocusedDoc,
            paneBadge: paneBadgeText(for: node.logicalKey),
            statusDot: statusDot(for: node),
            isSelecting: isSelecting,
            isSelected: selectedKeys.contains(node.logicalKey),
            onOpen: {
                if isSelecting {
                    toggleSelection(for: node)
                } else if node.isDirectory {
                    withAnimation(.snappy(duration: 0.18)) {
                        sidebarTab = .documents
                        folderPathIDs.append(node.id)
                    }
                } else if let onOpenInFocusedPane {
                    onOpenInFocusedPane(node, nil)
                } else {
                    workspaceStore.openDocument(node)
                }
            },
            onOpenInSplit: (!node.isDirectory ? onOpenInSplitPane.map { cb in { cb(node, nil) } } : nil),
            onToggleFavorite: {
                withAnimation(.snappy(duration: 0.18)) {
                    _ = workspaceStore.toggleFavorite(node)
                }
            },
            onEditAppearance: { editingAppearanceNode = node }
        )
    }

    @ViewBuilder
    private var bookmarksContent: some View {
        if workspaceStore.filteredBookmarks.isEmpty {
            ContentUnavailableView(
                "暂无书签",
                systemImage: "bookmark",
                description: Text("阅读时点顶栏书签按钮即可收藏错题页。")
            )
            .padding(.top, 24)
        } else {
            LazyVStack(spacing: 6) {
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
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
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
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, StudyDesign.spacingS)
                                .padding(.vertical, 3)
                                .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                        }
                        .padding(.horizontal, StudyDesign.spacingM)
                        .padding(.vertical, 10)
                        .background(StudyOSGlassListRowSurface())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            onEditBookmark(item)
                        } label: {
                            Label("编辑备注", systemImage: "square.and.pencil")
                        }
                        Button(role: .destructive) {
                            workspaceStore.deleteBookmark(id: item.id)
                        } label: {
                            Label("删除书签", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, StudyDesign.spacingM)
        }
    }

    private var multiSelectActionBar: some View {
        HStack(spacing: StudyDesign.spacingS) {
            Text("已选 \(selectedKeys.count)")
                .font(.caption.weight(.semibold))
            Spacer()
            Button {
                workspaceStore.setFavorite(true, for: selectedKeys)
                selectedKeys.removeAll()
                isSelecting = false
            } label: {
                Label("标星", systemImage: "star.fill")
                    .font(.caption2.weight(.semibold))
            }
            .disabled(selectedKeys.isEmpty)

            Button {
                workspaceStore.setFavorite(false, for: selectedKeys)
                selectedKeys.removeAll()
                isSelecting = false
            } label: {
                Label("取消", systemImage: "star.slash")
                    .font(.caption2)
            }
            .disabled(selectedKeys.isEmpty)

            Button("完成") {
                selectedKeys.removeAll()
                isSelecting = false
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(accentColor)
        }
        .padding(.horizontal, StudyDesign.spacingM)
        .padding(.vertical, 10)
        .background(StudyDesign.elevatedSurface(colorScheme))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
    }

    private func toggleSelection(for node: DocumentNode) {
        if selectedKeys.contains(node.logicalKey) {
            selectedKeys.remove(node.logicalKey)
        } else {
            selectedKeys.insert(node.logicalKey)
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

    private func statusDot(for node: DocumentNode) -> StudyStatusDot.State? {
        guard !node.isDirectory else { return nil }
        let normPath = node.relativePath.precomposedStringWithCanonicalMapping
        if googleDriveSync.uploadingDocumentPaths.contains(normPath) { return .syncing }
        if offlineQueue.entriesByPath[normPath] != nil { return .pending }
        if node.isRecentlyUpdated { return .updated }
        return nil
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

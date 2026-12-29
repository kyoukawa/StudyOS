import SwiftUI

enum SidebarTab: String, CaseIterable, Identifiable {
    case library = "资料"
    case bookmarks = "书签"

    var id: String { rawValue }
}

/// ReadOS-inspired floating Liquid Glass sidebar with subject filter chips,
/// isolated from PDF canvas re-renders.
struct FloatingSidebarView: View {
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

    private var isAnySyncing: Bool {
        googleDriveSync.isSyncing || kbSyncService.isSyncing
    }

    private var alertBanner: (icon: String, color: Color, text: String, dismiss: (() -> Void)?)? {
        if let err = workspaceStore.errorBanner {
            return ("exclamationmark.triangle.fill", .orange, err, { workspaceStore.errorBanner = nil })
        }
        if let err = googleDriveAuth.authError {
            return ("person.crop.circle.badge.exclamationmark", .red, err, { googleDriveAuth.authError = nil })
        }
        if let err = googleDriveSync.errorMessage {
            return ("exclamationmark.triangle.fill", .red, err, { googleDriveSync.errorMessage = nil })
        }
        if let err = kbSyncService.errorMessage {
            return ("exclamationmark.triangle.fill", .red, err, { kbSyncService.errorMessage = nil })
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                if let alert = alertBanner {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: alert.icon).font(.caption).foregroundStyle(alert.color)
                            Text(alert.text).font(.caption).foregroundStyle(.primary).lineLimit(2)
                            Spacer(minLength: 4)
                            if let dismiss = alert.dismiss {
                                Button(action: dismiss) {
                                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("关闭提示")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(StudyOSGlassListRowSurface())
                }

                Section {
                    HStack(spacing: 8) {
                        Label(workspaceStore.mountedFolderName, systemImage: "folder")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Button(action: onTriggerSync) {
                            if isAnySyncing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath").font(.callout.weight(.medium))
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(isAnySyncing)
                        .accessibilityLabel("立即同步")

                        Button(action: onShowFileImporter) {
                            Image(systemName: "plus").font(.callout.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("导入文件")

                        Button(action: onShowFolderImporter) {
                            Image(systemName: "folder.badge.plus").font(.callout.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("挂载文件夹")
                    }

                    Picker("视图", selection: $sidebarTab) {
                        ForEach(SidebarTab.allCases) { tab in
                            Text(tab == .bookmarks ? "书签 (\(workspaceStore.bookmarks.count))" : tab.rawValue)
                                .tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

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
            .studyOSGlassSheetStyle()
            .refreshable { workspaceStore.rescanWorkspace() }
            .searchable(text: $workspaceStore.searchQuery, prompt: sidebarTab == .bookmarks ? "搜索书签" : "搜索讲义")
            .safeAreaInset(edge: .bottom, spacing: 0) { syncFooter }
            .navigationTitle("StudyOS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                            isPresented = false
                        }
                    } label: {
                        Image(systemName: "sidebar.left").frame(minWidth: 36, minHeight: 36)
                    }
                    .accessibilityLabel("收起侧边栏")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onShowSettings) {
                        Image(systemName: "gearshape").frame(minWidth: 36, minHeight: 36)
                    }
                    .accessibilityLabel("设置")
                }
            }
        }
        .frame(width: 328)
        .clipShape(RoundedRectangle(cornerRadius: StudyOSGlassMetrics.panelRadius, style: .continuous))
        .studyOSGlassCard(cornerRadius: StudyOSGlassMetrics.panelRadius, prominent: true)
        .padding(.leading, 12)
        .padding(.vertical, 12)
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
                .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.78))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                    in: Capsule(style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var bookmarksSection: some View {
        Section("已收藏") {
            if workspaceStore.filteredBookmarks.isEmpty {
                ContentUnavailableView("暂无书签", systemImage: "bookmark", description: Text("阅读时点右上角书签即可收藏错题页。"))
            } else {
                ForEach(workspaceStore.filteredBookmarks) { item in
                    Button {
                        workspaceStore.openBookmark(item)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.documentTitle).font(.subheadline).lineLimit(1)
                                if !item.note.isEmpty {
                                    Text(item.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            Text(item.pageBadge).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { workspaceStore.deleteBookmark(id: item.id) } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button { onEditBookmark(item) } label: {
                            Label("备注", systemImage: "square.and.pencil")
                        }
                        .tint(.blue)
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
                    Button {
                        workspaceStore.openRecent(entry)
                    } label: {
                        HStack {
                            Label(entry.name, systemImage: (DocumentKind(rawValue: entry.kindRaw) ?? .other).iconName)
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer()
                            Text("\(entry.lastPageIndex + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                }
            }
        }

        Section("资料库") {
            if workspaceStore.filteredNodes.isEmpty {
                ContentUnavailableView("暂无资料", systemImage: "doc", description: Text("请挂载包含 PDF / HTML / TeX 的文件夹。"))
            } else {
                OutlineGroup(workspaceStore.filteredNodes, children: \.children) { node in
                    if node.isDirectory {
                        Label(node.name, systemImage: "folder").font(.subheadline)
                    } else {
                        documentRow(for: node)
                    }
                }
            }
        }
    }

    private func documentRow(for node: DocumentNode) -> some View {
        let isSelected = workspaceStore.selectedDocument?.logicalKey == node.logicalKey
        let normPath = node.relativePath.precomposedStringWithCanonicalMapping
        return Button {
            workspaceStore.openDocument(node)
        } label: {
            HStack(spacing: 6) {
                Label(node.name, systemImage: node.kind.iconName)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if googleDriveSync.uploadingDocumentPaths.contains(normPath) {
                    Circle().fill(Color(red: 0x4E / 255.0, green: 0x67 / 255.0, blue: 0x7D / 255.0)).frame(width: 6, height: 6)
                        .accessibilityLabel("上传中")
                } else if offlineQueue.entriesByPath[normPath] != nil {
                    Circle().fill(Color.orange.opacity(0.85)).frame(width: 6, height: 6)
                        .accessibilityLabel("待补传")
                } else if node.isRecentlyUpdated {
                    Circle().fill(Color.green.opacity(0.85)).frame(width: 6, height: 6)
                        .accessibilityLabel("最近更新")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .studyOSGlassSelection(isSelected: isSelected, cornerRadius: 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
    }

    private var syncFooter: some View {
        HStack(spacing: 6) {
            if isAnySyncing {
                ProgressView().controlSize(.mini)
                Text("同步中…").font(.caption2).foregroundStyle(.secondary)
            } else if googleDriveSync.errorMessage != nil || kbSyncService.errorMessage != nil {
                Image(systemName: "exclamationmark.circle.fill").font(.caption2).foregroundStyle(.red)
                Text("同步异常").font(.caption2).foregroundStyle(.secondary)
            } else if let duration = googleDriveSync.lastSyncDurationSeconds {
                Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green.opacity(0.8))
                Text(String(format: "已同步 · %.1fs", duration)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            } else if googleDriveSync.lastSyncAt != nil {
                Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green.opacity(0.8))
                Text("已同步").font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("未同步").font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .studyOSGlassCapsule()
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}

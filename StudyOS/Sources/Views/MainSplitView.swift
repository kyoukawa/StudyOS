import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum SidebarTab: String, CaseIterable, Identifiable {
    case library = "资料"
    case bookmarks = "书签"

    var id: String { rawValue }
}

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
    @State private var companionSplitRatio: CGFloat = 0.56
    @State private var pencilOnly: Bool
    @State private var twoColumnDraft: Bool = false
    @State private var showToolPicker: Bool = true
    @State private var isChromeHidden: Bool = true

    @State private var showSettings: Bool = false
    @State private var showOutlineSheet: Bool = false
    @State private var showThumbnailGridSheet: Bool = false
    @State private var showThumbnailBar: Bool = false
    @State private var showSplitStudy: Bool = false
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
                ZStack(alignment: .bottom) {
                    detailReader
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showPageTurnHUD {
                        if showThumbnailBar {
                            HStack(spacing: 10) {
                                NativePDFThumbnailBar(
                                    pdfView: pdfController.pdfView,
                                    documentToken: pdfController.documentToken
                                )
                                .frame(height: 68)

                                Text("\(workspaceStore.activeContext.pageIndex + 1) / \(workspaceStore.activeContext.totalPages)")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                                    .padding(.trailing, 8)
                            }
                            .padding(.horizontal, 6)
                            .studyOSGlassCard(cornerRadius: 16, prominent: true)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else {
                            HStack(spacing: 12) {
                                Button {
                                    pdfController.goToPreviousPage()
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .frame(width: 28, height: 28)
                                }
                                .disabled(workspaceStore.activeContext.pageIndex <= 0)

                                Text("\(workspaceStore.activeContext.pageIndex + 1) / \(workspaceStore.activeContext.totalPages)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.primary)

                                Button {
                                    pdfController.goToNextPage()
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .frame(width: 28, height: 28)
                                }
                                .disabled(workspaceStore.activeContext.pageIndex >= workspaceStore.activeContext.totalPages - 1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .studyOSGlassCapsule()
                            .padding(.bottom, 16)
                            .transition(.opacity)
                        }
                    }

                    if googleDriveSync.errorMessage != nil || (googleDriveSync.isManualSyncActive && (googleDriveSync.isSyncing || googleDriveSync.statusMessage != nil)) {
                        VStack {
                            StudyOSSyncHUD(
                                isSyncing: googleDriveSync.isSyncing,
                                message: googleDriveSync.errorMessage ?? googleDriveSync.statusMessage ?? "正在同步…",
                                isError: googleDriveSync.errorMessage != nil,
                                onDismiss: {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        googleDriveSync.statusMessage = nil
                                        googleDriveSync.errorMessage = nil
                                    }
                                }
                            )
                            .padding(.top, 10)
                            Spacer()
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let toastMessage {
                        Text(toastMessage)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .studyOSGlassCapsule(prominent: true)
                            .padding(.bottom, showPageTurnHUD ? (showThumbnailBar ? 96 : 68) : 20)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }


                    if isChromeHidden {
                        VStack {
                            HStack(spacing: 10) {
                                HStack(spacing: 4) {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                                isSidebarPresented.toggle()
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "sidebar.left")
                                            .font(.callout.weight(.medium))
                                            .frame(width: 32, height: 32)
                                    }
                                    .accessibilityLabel("展开或收起侧边栏")

                                    if let doc = workspaceStore.selectedDocument {
                                        geminiMenuButton(for: doc)
                                            .font(.callout.weight(.medium))
                                            .frame(width: 32, height: 32)
                                    }

                                    if workspaceStore.selectedDocument?.kind == .pdf {
                                        Button {
                                            showOutlineSheet = true
                                        } label: {
                                            Image(systemName: "list.bullet")
                                                .font(.callout.weight(.medium))
                                                .frame(width: 32, height: 32)
                                        }
                                        .accessibilityLabel("打开目录")

                                        Button {
                                            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                                showSplitStudy.toggle()
                                            }
                                        } label: {
                                            Image(systemName: "book.pages")
                                                .font(.callout.weight(.medium))
                                                .frame(width: 32, height: 32)
                                        }
                                        .accessibilityLabel("双栏对照模式")

                                        Divider().frame(height: 16)
                                        fixedInkColorPresetsBar
                                    }
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .studyOSGlassCapsule()

                                Spacer()

                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        isChromeHidden = false
                                    }
                                } label: {
                                    Image(systemName: "chevron.down.circle.fill")
                                        .font(.title3)
                                        .symbolRenderingMode(.hierarchical)
                                        .foregroundStyle(.secondary.opacity(0.85))
                                        .frame(width: 34, height: 34)
                                }
                                .accessibilityLabel("显示工具栏")
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                            Spacer()
                        }
                    }
                }
                .navigationTitle(workspaceStore.selectedDocument?.name ?? "StudyOS")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(isChromeHidden ? .hidden : .visible, for: .navigationBar)
                .toolbar {
                    if let doc = workspaceStore.selectedDocument {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            if doc.kind == .pdf {
                                Button {
                                    showOutlineSheet = true
                                } label: {
                                    Image(systemName: "list.bullet.indent")
                                }
                                .help("目录")

                                Button {
                                    showThumbnailGridSheet = true
                                } label: {
                                    Image(systemName: "square.grid.2x2")
                                }
                                .help("小图网格")

                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showThumbnailBar.toggle()
                                    }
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

                                Button {
                                    pdfController.zoomToFit()
                                } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                }
                                .help("适应屏幕")

                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        twoColumnDraft.toggle()
                                    }
                                } label: {
                                    Image(systemName: twoColumnDraft ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                                }
                                .help("切换单页 / 双栏草稿")

                                Button {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                        showSplitStudy.toggle()
                                    }
                                } label: {
                                    Image(systemName: "book.pages")
                                }
                                .help("双栏上课复盘（左原文 / 右题答+笔记 · 热更）")
                            }

                            Button {
                                let shortAnchor = String(workspaceStore.activeContext.effectiveSnippet.prefix(40))
                                let saved = workspaceStore.toggleBookmark(
                                    for: doc,
                                    pageIndex: workspaceStore.activeContext.pageIndex,
                                    anchorLabel: shortAnchor
                                )
                                showToast(saved ? "已收藏到书签" : "已取消收藏")
                            } label: {
                                let saved = workspaceStore.isBookmarked(
                                    documentKey: doc.logicalKey,
                                    pageIndex: workspaceStore.activeContext.pageIndex
                                )
                                Image(systemName: saved ? "bookmark.fill" : "bookmark")
                                    .foregroundStyle(saved ? Color.orange : Color.primary)
                            }
                            .help("收藏当前页")

                            geminiMenuButton(for: doc)

                            moreMenuButton(for: doc)
                                .popover(isPresented: $showShiftPopover) {
                                    shiftPagesPopover
                                }
                        }
                    }
                }
            }
            .statusBarHidden(isChromeHidden)

            // Floating Liquid Glass Sidebar Overlay (never resizes or reflows the PDF canvas)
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

                NavigationStack {
                    sidebarContent
                        .navigationTitle("StudyOS")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                                        isSidebarPresented = false
                                    }
                                } label: {
                                    Image(systemName: "sidebar.left")
                                        .frame(minWidth: 36, minHeight: 36)
                                }
                                .accessibilityLabel("收起侧边栏")
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    showSettings = true
                                } label: {
                                    Image(systemName: "gearshape")
                                        .frame(minWidth: 36, minHeight: 36)
                                }
                                .accessibilityLabel("设置")
                            }
                        }
                }
                .frame(width: 320)
                .clipShape(RoundedRectangle(cornerRadius: StudyOSGlassMetrics.panelRadius, style: .continuous))
                .studyOSGlassCard(cornerRadius: StudyOSGlassMetrics.panelRadius, prominent: true)
                .padding(.leading, 12)
                .padding(.vertical, 12)
                .transition(.move(edge: .leading).combined(with: .opacity))
                .zIndex(41)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showInteractiveCardSheet) {
            InteractiveCardSheet(documentTitle: workspaceStore.selectedDocument?.name ?? "StudyOS")
        }
        .sheet(isPresented: $showOutlineSheet) {
            PDFOutlineSheetView(
                outlineNodes: pdfController.outlineNodes,
                texOutline: pairedTeXOutline,
                totalPages: workspaceStore.activeContext.totalPages,
                currentPageIndex: workspaceStore.activeContext.pageIndex,
                onSelectDestination: { destination in
                    pdfController.goToDestination(destination)
                },
                onSelectPage: { pageIndex in
                    pdfController.goToPage(pageIndex)
                },
                onDismiss: {
                    showOutlineSheet = false
                }
            )
        }
        .sheet(isPresented: $showThumbnailGridSheet) {
            PDFThumbnailGridSheet(
                document: pdfController.currentDocument,
                currentPageIndex: workspaceStore.activeContext.pageIndex,
                onSelectPage: { pageIndex in
                    pdfController.goToPage(pageIndex)
                },
                onDismiss: {
                    showThumbnailGridSheet = false
                }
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
                onCancel: {
                    editingBookmark = nil
                }
            )
        }
        .confirmationDialog(
            "清空当前页手写批注？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空本页", role: .destructive) {
                pdfController.clearPage()
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showFolderImporter) {
            FolderDocumentPicker(
                onPick: { url in
                    showFolderImporter = false
                    workspaceStore.mountFolder(url: url)
                },
                onCancel: {
                    showFolderImporter = false
                }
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
                onCancel: {
                    showFileImporter = false
                }
            )
        }
        .onAppear {
            if workspaceStore.selectedDocument == nil, let recent = workspaceStore.recents.first {
                workspaceStore.openRecent(recent)
            }
            pdfController.onInkDirtyForSync = { dirtyPages in
                guard googleDriveAuth.isSignedIn,
                      !googleDriveSync.isSyncing,
                      let doc = workspaceStore.selectedDocument,
                      doc.kind == .pdf,
                      !dirtyPages.isEmpty else {
                    return
                }
                Task { @MainActor in
                    await googleDriveSync.uploadSingleDocumentInk(
                        for: doc,
                        authService: googleDriveAuth,
                        targetPageIndices: dirtyPages
                    )
                }
            }
#if DEBUG
            applyDebugLaunchScenarioIfNeeded()
#endif
        }
        .onChange(of: scenePhase) { _, newPhase in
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
                if googleDriveAuth.isSignedIn,
                   let doc = workspaceStore.selectedDocument,
                   doc.kind == .pdf {
                    let currentPage = max(0, workspaceStore.activeContext.pageIndex)
                    OfflineUploadQueue.shared.enqueue(relativePath: doc.relativePath, pageIndices: [currentPage], notebookIndices: nil)
                    Task { @MainActor in
                        await googleDriveSync.uploadSingleDocumentInk(
                            for: doc,
                            authService: googleDriveAuth,
                            targetPageIndices: [currentPage]
                        )
                    }
                }
            @unknown default:
                break
            }
        }
        .onChange(of: googleDriveSync.isSyncing) { wasSyncing, isNowSyncing in
            if wasSyncing && !isNowSyncing && googleDriveSync.isManualSyncActive && googleDriveSync.errorMessage == nil {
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

    // MARK: - Minimal Native Toolbar Menus

    private func geminiMenuButton(for doc: DocumentNode) -> some View {
        Menu {
            Button {
                copyCurrentPageReference()
            } label: {
                Label("复制当前页定位（路径 + 页码）", systemImage: "doc.on.clipboard")
            }

            if doc.kind == .pdf {
                Button {
                    copyCurrentPageReference(intent: "批改这页")
                } label: {
                    Label("批改这页", systemImage: "checkmark.circle")
                }

                Button {
                    copyCurrentPageReference(intent: "讲思路")
                } label: {
                    Label("讲思路", systemImage: "lightbulb")
                }

                Button {
                    copyCurrentPageReference(intent: "出变式")
                } label: {
                    Label("出变式", systemImage: "arrow.triangle.branch")
                }

                Button {
                    copyCurrentPageReference(includePreviousPage: true)
                } label: {
                    Label("引用连续页（上页 + 本页）", systemImage: "doc.on.doc.fill")
                }

                Divider()
            }

            Button {
                copyCurrentPageImage()
            } label: {
                Label("复制当前页图（含批注）", systemImage: "doc.on.doc")
            }

            if doc.hasPairedTeX || doc.kind == .latex {
                Button {
                    copyCurrentTeXSection()
                } label: {
                    Label("复制当前章节 .tex 源码", systemImage: "curlybraces")
                }
            }

            Button {
                shareCurrentPage()
            } label: {
                Label("分享到 Gemini / 其他 App", systemImage: "square.and.arrow.up")
            }

            Divider()

            Button {
                copyPromptTemplate()
            } label: {
                Label("复制提问模板", systemImage: "text.quote")
            }

            Button {
                copyCurrentPageText()
            } label: {
                Label("复制当前页文字", systemImage: "doc.plaintext")
            }

            Divider()

            Button {
                copyIUIPrompt()
            } label: {
                Label("复制 IUI 讲解 Prompt", systemImage: "sparkles.rectangle.stack")
            }

            Button {
                showInteractiveCardSheet = true
            } label: {
                Label("粘贴并渲染交互卡片", systemImage: "rectangle.on.rectangle.angled")
            }
        } label: {
            let normPath = doc.relativePath.precomposedStringWithCanonicalMapping
            let isUploading = googleDriveSync.uploadingDocumentPaths.contains(normPath)
            let isPending = offlineQueue.entriesByPath[normPath] != nil
            let dotColor: Color = isUploading
                ? Color(red: 0x4E / 255.0, green: 0x67 / 255.0, blue: 0x7D / 255.0)
                : (isPending ? Color.orange.opacity(0.85) : Color.green.opacity(0.75))
            ZStack(alignment: .topTrailing) {
                Image(systemName: "sparkles")
                    .padding(4)
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .offset(x: 2, y: 1)
                    .accessibilityLabel(isUploading ? "上传中" : (isPending ? "待补传" : "已同步"))
            }
        } primaryAction: {
            copyCurrentPageReference()
        }
        .help("发给 Gemini（单击复制当前文件相对路径与页码）")
    }

    private func moreMenuButton(for doc: DocumentNode) -> some View {
        Menu {
            if doc.hasPairedTeX {
                Button {
                    showPairedTeXSource.toggle()
                } label: {
                    Label(
                        showPairedTeXSource ? "切回 PDF 阅读" : "查看配对 .tex 源码",
                        systemImage: showPairedTeXSource ? "doc.richtext" : "curlybraces"
                    )
                }
            }

            if doc.kind == .pdf || !pairedTeXOutline.isEmpty {
                Button {
                    showOutlineSheet = true
                } label: {
                    Label("目录", systemImage: "list.bullet.indent")
                }
            }

            if doc.kind == .pdf {
                Divider()

                Button {
                    pdfController.openOrCreateScratchPage()
                } label: {
                    Label("插入点阵草稿页", systemImage: "note.text.badge.plus")
                }

                Button {
                    showToolPicker.toggle()
                } label: {
                    Label(
                        showToolPicker ? "隐藏 Pencil 工具盘" : "显示 Pencil 工具盘",
                        systemImage: "pencil.tip.crop.circle"
                    )
                }

                Button {
                    pencilOnly.toggle()
                } label: {
                    Label(
                        pencilOnly ? "切换手指+Pencil 书写" : "切换仅 Pencil 书写",
                        systemImage: pencilOnly ? "hand.draw" : "pencil.tip"
                    )
                }

                Button {
                    showShiftPopover = true
                } label: {
                    Label("微调批注页码（±1页）", systemImage: "arrow.left.arrow.right")
                }

                Button {
                    pdfController.undo()
                } label: {
                    Label("撤销上一笔", systemImage: "arrow.uturn.backward")
                }

                Button {
                    pdfController.redo()
                } label: {
                    Label("重做上一笔", systemImage: "arrow.uturn.forward")
                }

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清空本页批注", systemImage: "trash")
                }
            }

            Divider()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isChromeHidden = true
                }
            } label: {
                Label("纯纸全屏模式", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            if let syncDate = workspaceStore.lastSyncTimestamp {
                Button {
                    workspaceStore.rescanWorkspace()
                    showToast("已刷新资料库")
                } label: {
                    Label(
                        "刷新同步（\(syncDate.formatted(date: .omitted, time: .shortened))）",
                        systemImage: "arrow.clockwise"
                    )
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .help("更多操作")
    }

    // MARK: - Native Sidebar (List .sidebar + .searchable + .refreshable)

    private var sidebarAlertBanner: (icon: String, color: Color, text: String, dismiss: (() -> Void)?)? {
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

    private var sidebarContent: some View {
        List {
            if let alert = sidebarAlertBanner {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: alert.icon)
                            .font(.caption)
                            .foregroundStyle(alert.color)
                        Text(alert.text)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        if let dismiss = alert.dismiss {
                            Button(action: dismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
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
                    Button {
                        Task { await triggerOneClickSync() }
                    } label: {
                        if isAnySyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.callout.weight(.medium))
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(isAnySyncing)
                    .accessibilityLabel("立即同步")

                    Button {
                        showFileImporter = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("导入文件")

                    Button {
                        showFolderImporter = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.callout.weight(.medium))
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
        .refreshable {
            workspaceStore.rescanWorkspace()
        }
        .searchable(text: $workspaceStore.searchQuery, prompt: sidebarTab == .bookmarks ? "搜索书签" : "搜索讲义")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarSyncFooter
        }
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
                        workspaceStore.openBookmark(item)
                    } label: {
                        HStack {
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
                            Spacer()
                            Text(item.pageBadge)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            workspaceStore.deleteBookmark(id: item.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            bookmarkNoteDraft = item.note
                            editingBookmark = item
                        } label: {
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
        if !workspaceStore.recents.isEmpty && workspaceStore.searchQuery.isEmpty {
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
                            Text("\(entry.lastPageIndex + 1)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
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
                        Label(node.name, systemImage: "folder")
                            .font(.subheadline)
                    } else {
                        let isSelected = workspaceStore.selectedDocument?.id == node.id
                        Button {
                            workspaceStore.openDocument(node)
                        } label: {
                            HStack(spacing: 6) {
                                Label(node.name, systemImage: node.kind.iconName)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                let normPath = node.relativePath.precomposedStringWithCanonicalMapping
                                if googleDriveSync.uploadingDocumentPaths.contains(normPath) {
                                    Circle()
                                        .fill(Color(red: 0x4E / 255.0, green: 0x67 / 255.0, blue: 0x7D / 255.0))
                                        .frame(width: 6, height: 6)
                                        .accessibilityLabel("上传中")
                                } else if offlineQueue.entriesByPath[normPath] != nil {
                                    Circle()
                                        .fill(Color.orange.opacity(0.85))
                                        .frame(width: 6, height: 6)
                                        .accessibilityLabel("待补传")
                                } else if node.isRecentlyUpdated {
                                    Circle()
                                        .fill(Color.green.opacity(0.85))
                                        .frame(width: 6, height: 6)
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
                }
            }
        }
    }

    // MARK: - Detail Reader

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
                    GeometryReader { geo in
                        let canSplit = geo.size.width >= 680
                        let showInlineCompanion = showSplitStudy && canSplit
                        HStack(spacing: 0) {
                            PDFAnnotatorView(
                                documentNode: doc,
                                controller: pdfController,
                                pencilOnly: $pencilOnly,
                                twoColumnDraft: $twoColumnDraft,
                                showToolPicker: $showToolPicker,
                                onPDFUpdated: { realignedCount in
                                    if realignedCount > 0 {
                                        showToast("已更新至新版 PDF · 批注已自动对齐")
                                    } else {
                                        showToast("已加载新版 PDF")
                                    }
                                }
                            )
                            .frame(
                                width: showInlineCompanion ? geo.size.width * companionSplitRatio : nil,
                                maxWidth: showInlineCompanion ? nil : .infinity,
                                maxHeight: .infinity
                            )

                            if showInlineCompanion {
                                // Minimal draggable hairline divider
                                Rectangle()
                                    .fill(Color.primary.opacity(0.09))
                                    .frame(width: 1)
                                    .frame(maxHeight: .infinity)
                                    .padding(.horizontal, 5)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 2)
                                            .onChanged { value in
                                                let proposed = (geo.size.width * companionSplitRatio + value.translation.width) / max(1, geo.size.width)
                                                companionSplitRatio = min(0.74, max(0.38, proposed))
                                            }
                                    )

                                StudyUIInlineCompanionView(
                                    documentNode: doc,
                                    pageIndex: workspaceStore.activeContext.pageIndex,
                                    pencilOnly: pencilOnly,
                                    showToolPicker: showToolPicker,
                                    sharedToolPicker: pdfController.sharedToolPicker,
                                    mountedRootURL: workspaceStore.mountedFolderURL,
                                    onClose: {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                                            showSplitStudy = false
                                        }
                                    }
                                )
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                    }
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
            ContentUnavailableView {
                Label("选择讲义", systemImage: "books.vertical")
            } description: {
                Text("挂载资料库即可开始极简笔纸批注。")
            } actions: {
                Button("挂载资料库") {
                    showFolderImporter = true
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(StudyOSGlassCanvasBackground())
        }
    }

    // MARK: - Popovers

    private var shiftPagesPopover: some View {
        VStack(spacing: 12) {
            Text("微调批注页码")
                .font(.headline)
            HStack(spacing: 12) {
                Button("前移 -1 页") {
                    shiftAnnotations(delta: -1)
                }
                .buttonStyle(.bordered)
                Button("后移 +1 页") {
                    shiftAnnotations(delta: 1)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
    }

    private func shiftAnnotations(delta: Int) {
        guard let doc = workspaceStore.selectedDocument else { return }
        let total = max(1, workspaceStore.activeContext.totalPages)
        DrawingStore.shared.shiftAllPages(documentKey: doc.logicalKey, delta: delta, pageCount: total)
        pdfController.reloadDocument()
        showShiftPopover = false
        showToast(delta > 0 ? "批注已后移 1 页" : "批注已前移 1 页")
    }

    // MARK: - Paired .tex & Gemini Bridge

    private func loadPairedTeXIfNeeded() {
        pairedTeXContent = ""
        pairedTeXOutline = []
        guard let doc = workspaceStore.selectedDocument else { return }
        let url = doc.pairedTeXURL ?? (doc.kind == .latex ? doc.url : nil)
        guard let texURL = url,
              let data = LibraryWatcher.coordinatedReadData(from: texURL),
              let source = String(data: data, encoding: .utf8) else {
            return
        }
        pairedTeXContent = source
        pairedTeXOutline = TeXParser.parseOutline(from: source)
    }

    private func copyCurrentTeXSection() {
        if pairedTeXContent.isEmpty { loadPairedTeXIfNeeded() }
        guard !pairedTeXContent.isEmpty else {
            showToast("未找到配对 .tex 源码")
            return
        }
        let ctx = workspaceStore.activeContext
        let frac = ctx.totalPages > 0 ? Double(ctx.pageIndex) / Double(max(1, ctx.totalPages)) : 0.0
        let snippet = TeXParser.extractSectionSnippet(
            from: pairedTeXContent,
            matchingPageText: ctx.effectiveSnippet,
            fallbackFraction: frac
        )
        let header = "【\(ctx.documentTitle) · \(ctx.pageLabel) · LaTeX 源码】\n请结合以下源码讲解核心思路或生成变式：\n\n```latex\n\(snippet)\n```"
        GeminiBridge.copyTextToPasteboard(header)
        showToast("已复制章节 .tex 源码")
    }

    private func copyCurrentPageReference(intent: String? = nil, includePreviousPage: Bool = false) {
        guard let doc = workspaceStore.selectedDocument else { return }
        let ctx = workspaceStore.activeContext
        let ref: String
        if doc.kind == .pdf {
            let page = max(1, ctx.pageIndex + 1)
            let total = max(1, ctx.totalPages)
            var refBody = includePreviousPage && page > 1
                ? "\(doc.relativePath) 第 \(page - 1)–\(page)/\(total) 页"
                : "\(doc.relativePath) 第 \(page)/\(total) 页"
            if pdfController.isScratchpadOpen {
                let scratchPage = max(1, pdfController.scratchPageIndex + 1)
                let scratchTotal = max(1, pdfController.scratchPageTotal)
                refBody += " | 草稿 \(scratchPage)/\(scratchTotal)"
            }
            if let intent, !intent.isEmpty {
                refBody += " \(intent)"
            }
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
                    let targetPages: Set<Int> = (includePreviousPage && ctx.pageIndex > 0)
                        ? [ctx.pageIndex - 1, ctx.pageIndex]
                        : [max(0, ctx.pageIndex)]
                    let targetNotebook: Set<Int>? = pdfController.isScratchpadOpen
                        ? [max(0, pdfController.scratchPageIndex)]
                        : nil
                    let outcome = await googleDriveSync.uploadSingleDocumentInkWithTimeout(
                        for: doc,
                        authService: googleDriveAuth,
                        targetPageIndices: targetPages,
                        targetNotebookIndices: targetNotebook,
                        timeoutSeconds: 5.0
                    )
                    switch outcome {
                    case .uploaded:
                        showToast("已复制位置并同步笔迹：\(ref)")
                    case .skipped:
                        showToast("已复制（笔迹已是最新）：\(ref)")
                    case .timedOut:
                        showToast("已复制位置，同步超时转为后台继续")
                    case .failed:
                        showToast("已复制位置，笔迹同步失败，稍后重试")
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
                if let image {
                    GeminiBridge.copyImageToPasteboard(image)
                    showToast("已复制当前页截图")
                } else {
                    copyCurrentPageText()
                }
            }
        default:
            copyCurrentPageText()
        }
    }

    private func copyCurrentPageText() {
        let text = workspaceStore.activeContext.effectiveSnippet
        guard !text.isEmpty else {
            showToast("当前页暂无可复制文本")
            return
        }
        GeminiBridge.copyTextToPasteboard(text)
        showToast("已复制当前页文字")
    }

    private func copyPromptTemplate() {
        let ctx = workspaceStore.activeContext
        let prompt = GeminiBridge.buildPromptTemplate(
            documentTitle: ctx.documentTitle,
            pageLabel: ctx.pageLabel,
            snippet: ctx.effectiveSnippet
        )
        GeminiBridge.copyTextToPasteboard(prompt)
        showToast("已复制提问模板")
    }

    private func copyIUIPrompt() {
        let ctx = workspaceStore.activeContext
        let prompt = GeminiBridge.buildIUIPrompt(
            documentTitle: ctx.documentTitle,
            pageLabel: ctx.pageLabel,
            snippet: ctx.effectiveSnippet
        )
        GeminiBridge.copyTextToPasteboard(prompt)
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
        withAnimation(.easeOut(duration: 0.18)) {
            toastMessage = message
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastMessage == message {
                withAnimation(.easeIn(duration: 0.18)) {
                    toastMessage = nil
                }
            }
        }
    }

    private var selectedSyncBackend: StudySyncBackend {
        StudySyncBackend(rawValue: syncBackendRaw) ?? .googleDrive
    }

    private var isAnySyncing: Bool {
        googleDriveSync.isSyncing || kbSyncService.isSyncing
    }

    private func triggerOneClickSync() async {
        switch selectedSyncBackend {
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

    private var showPageTurnHUD: Bool {
        !isChromeHidden
            && workspaceStore.selectedDocument?.kind == .pdf
            && !showPairedTeXSource
            && workspaceStore.activeContext.totalPages > 0
    }

    private var fixedInkColorPresetsBar: some View {
        HStack(spacing: 6) {
            ForEach(Self.fixedInkPresets, id: \.name) { preset in
                Button {
                    pdfController.selectPresetTool(color: preset.uiColor, isHighlighter: preset.isHighlighter)
                    showToast("已切换：\(preset.name)")
                } label: {
                    Circle()
                        .fill(Color(uiColor: preset.uiColor))
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.75)
                        )
                        .frame(width: 24, height: 24)
                }
                .accessibilityLabel(preset.name)
            }

            Divider().frame(height: 14)

            ForEach([(0, "细"), (1, "中")], id: \.0) { tier, label in
                let isSelected = pdfController.selectedWidthTier == tier && !pdfController.isEraserActive
                Button {
                    pdfController.setPenWidthTier(tier)
                } label: {
                    Text(label)
                        .font(.caption2.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(width: 22, height: 22)
                        .background(isSelected ? Color.primary.opacity(0.10) : Color.clear, in: Circle())
                }
                .accessibilityLabel("笔宽\(label)")
            }

            Button {
                pdfController.toggleLasso()
            } label: {
                Image(systemName: "lasso")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pdfController.isLassoActive ? .primary : .secondary)
                    .frame(width: 24, height: 24)
                    .background(pdfController.isLassoActive ? Color.primary.opacity(0.12) : Color.clear, in: Circle())
            }
            .accessibilityLabel(pdfController.isLassoActive ? "切回画笔" : "套索工具")

            Menu {
                Button {
                    pdfController.setEraserMode(.vector)
                    if !pdfController.isEraserActive { pdfController.toggleEraser() }
                } label: {
                    Label("整笔擦", systemImage: pdfController.eraserMode == .vector ? "checkmark" : "eraser")
                }
                Button {
                    pdfController.setEraserMode(.bitmap)
                    if !pdfController.isEraserActive { pdfController.toggleEraser() }
                } label: {
                    Label("局部像素擦", systemImage: pdfController.eraserMode == .bitmap ? "checkmark" : "eraser.line.dashed")
                }
            } label: {
                Image(systemName: pdfController.isEraserActive ? "eraser.fill" : "eraser")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pdfController.isEraserActive ? .primary : .secondary)
                    .frame(width: 24, height: 24)
                    .background(pdfController.isEraserActive ? Color.primary.opacity(0.12) : Color.clear, in: Circle())
            } primaryAction: {
                pdfController.toggleEraser()
            }
            .accessibilityLabel(pdfController.isEraserActive ? "切回画笔（长按切换擦除模式）" : "切换橡皮（长按切换整笔/局部）")
        }
    }

    private static let fixedInkPresets: [(name: String, uiColor: UIColor, isHighlighter: Bool)] = [
        ("黑笔", .label, false),
        ("红笔", .systemRed, false),
        ("蓝笔", .systemBlue, false),
        ("灰笔", .systemGray, false),
        ("荧光黄", UIColor.systemYellow.withAlphaComponent(0.55), true)
    ]

    private var sidebarSyncFooter: some View {
        HStack(spacing: 6) {
            if googleDriveSync.isSyncing || kbSyncService.isSyncing {
                ProgressView()
                    .controlSize(.mini)
                Text("同步中…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if googleDriveSync.errorMessage != nil || kbSyncService.errorMessage != nil {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                Text("同步异常")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let duration = googleDriveSync.lastSyncDurationSeconds {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green.opacity(0.8))
                Text(String(format: "已同步 · %.1fs", duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if googleDriveSync.lastSyncAt != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green.opacity(0.8))
                Text("已同步")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("未同步")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .studyOSGlassCapsule()
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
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
            withAnimation(.none) {
                isSidebarPresented = true
            }
        case .openClassroom:
            withAnimation(.none) {
                showSplitStudy = true
            }
        case .openSamplePDF:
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
                let sampleDrawing = StudyOSDebugFixtures.makeSampleOverlayDrawing()
                DrawingStore.shared.saveDrawing(
                    sampleDrawing,
                    documentKey: node.logicalKey,
                    pageIndex: 0,
                    pdfURL: pdfURL
                )
                workspaceStore.openDocument(node, atPage: 0)
            }
        }
    }
#endif
}

private struct FolderDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            } else {
                onCancel()
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

private struct FileDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    static var supportedContentTypes: [UTType] {
        let candidates: [UTType?] = [
            .pdf,
            .html,
            UTType("net.daringfireball.markdown"),
            UTType(filenameExtension: "md"),
            UTType(filenameExtension: "markdown"),
            UTType("org.tug.tex"),
            UTType(filenameExtension: "tex"),
            .plainText
        ]
        var seen = Set<String>()
        var result: [UTType] = []
        for candidate in candidates.compactMap({ $0 }) {
            if seen.insert(candidate.identifier).inserted {
                result.append(candidate)
            }
        }
        return result
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: Self.supportedContentTypes,
            asCopy: true
        )
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            } else {
                onCancel()
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

private struct BookmarkNoteSheet: View {
    let item: BookmarkItem
    @Binding var noteText: String
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("收藏位置") {
                    LabeledContent("文档", value: item.documentTitle)
                    LabeledContent("页码 / 类型", value: item.pageBadge)
                    LabeledContent("科目", value: item.subject.shortName)
                }
                Section("备注 / 标签") {
                    TextField("例如：二轮必刷 · 受力分析漏画摩擦力", text: $noteText, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .studyOSGlassSheetStyle()
            .navigationTitle("书签备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: onSave)
                }
            }
        }
    }
}

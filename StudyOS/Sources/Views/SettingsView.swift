import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @EnvironmentObject private var queueService: StudyQueueService
    @AppStorage("studyos.pencilOnlyDefault") private var pencilOnlyDefault: Bool = true
    @AppStorage("studyos.syncBackend") private var syncBackendRaw: String = StudySyncBackend.googleDrive.rawValue
    @AppStorage("studyos.backgroundAutoSync") private var backgroundAutoSync: Bool = true
    @AppStorage("studyos.previewPDFOnManualSync") private var previewPDFOnManualSync: Bool = false

    @State private var syncTokenInput: String = ""
    @State private var syncTokenSavedNotice: Bool = false
    @State private var queueTokenInput: String = ""
    @State private var queueTokenSavedNotice: Bool = false
    @State private var cacheSizeText: String = "计算中…"
    @State private var showClearCacheConfirm: Bool = false
    @State private var showResetPresetsConfirm: Bool = false
    @State private var presetResetNotice: Bool = false
    @State private var showExportSheet: Bool = false
    @State private var showFolderPicker: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("同步") {
                    Picker("方式", selection: $syncBackendRaw) {
                        ForEach(StudySyncBackend.allCases) { backend in
                            Text(backend.displayName).tag(backend.rawValue)
                        }
                    }

                    HStack(spacing: StudyDesign.spacingS) {
                        Text("Google Drive")
                        Spacer()
                        if googleDriveAuth.isSignedIn {
                            StudyStatusDot(state: .updated, size: 7)
                            Text(googleDriveAuth.userEmail ?? "已连接")
                                .font(.caption)
                                .foregroundStyle(StudyDesign.success)
                                .lineLimit(1)
                        } else {
                            StudyStatusDot(state: .idle, size: 7)
                            Text("未连接")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if googleDriveAuth.isSignedIn {
                        Button {
                            showFolderPicker = true
                        } label: {
                            HStack(spacing: StudyDesign.spacingS) {
                                Label("资料库根目录", systemImage: "folder")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(googleDriveSync.hasSelectedRootFolder ? googleDriveSync.selectedRootFolderName : "点击选择")
                                    .font(.subheadline)
                                    .foregroundStyle(googleDriveSync.hasSelectedRootFolder ? .secondary : StudyDesign.accent(colorScheme))
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .contentShape(Rectangle())
                        }
                        .disabled(googleDriveSync.isSyncing)

                        HStack {
                            Button {
                                if !googleDriveSync.hasSelectedRootFolder {
                                    showFolderPicker = true
                                    return
                                }
                                Task {
                                    await googleDriveSync.sync(
                                        authService: googleDriveAuth,
                                        workspaceStore: workspaceStore,
                                        isManual: true
                                    )
                                }
                            } label: {
                                if googleDriveSync.isSyncing {
                                    HStack(spacing: StudyDesign.spacingS) {
                                        ProgressView().controlSize(.small)
                                        Text("同步中…")
                                    }
                                    .frame(minHeight: StudyDesign.minTapTarget)
                                } else {
                                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                                        .frame(minHeight: StudyDesign.minTapTarget)
                                }
                            }
                            .disabled(googleDriveSync.isSyncing)

                            Spacer()

                            Button("断开", role: .destructive) {
                                googleDriveAuth.signOut()
                                googleDriveSync.clearRootFolderAndCache()
                            }
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .disabled(googleDriveSync.isSyncing)
                        }
                    } else {
                        Button {
                            Task {
                                await googleDriveAuth.signIn()
                                if googleDriveAuth.isSignedIn && !googleDriveSync.hasSelectedRootFolder {
                                    showFolderPicker = true
                                }
                            }
                        } label: {
                            if googleDriveAuth.isAuthenticating {
                                HStack(spacing: StudyDesign.spacingS) {
                                    ProgressView().controlSize(.small)
                                    Text("正在授权…")
                                }
                                .frame(minHeight: StudyDesign.minTapTarget)
                            } else {
                                Label("登录 Google Drive", systemImage: "person.badge.key")
                                    .frame(minHeight: StudyDesign.minTapTarget)
                            }
                        }
                        .disabled(googleDriveAuth.isAuthenticating)
                    }

                    Toggle("后台无感增量同步", isOn: $backgroundAutoSync)
                    Toggle("手动同步时生成合成预览 PDF", isOn: $previewPDFOnManualSync)

                    if let lastSyncAt = googleDriveSync.lastSyncAt {
                        LabeledContent("上次同步", value: lastSyncAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let authError = googleDriveAuth.authError {
                        HStack(spacing: StudyDesign.spacingS) {
                            StudyStatusDot(state: .error, size: 6)
                            Text(authError).font(.caption).foregroundStyle(StudyDesign.danger)
                        }
                    }
                    if let errorMessage = googleDriveSync.errorMessage {
                        HStack(spacing: StudyDesign.spacingS) {
                            StudyStatusDot(state: .error, size: 6)
                            Text(errorMessage).font(.caption).foregroundStyle(StudyDesign.danger)
                        }
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("书写") {
                    Toggle("打开 PDF 默认仅 Pencil 书写", isOn: $pencilOnlyDefault)

                    Button {
                        showResetPresetsConfirm = true
                    } label: {
                        HStack {
                            Label("重置笔刷预设", systemImage: "arrow.counterclockwise")
                                .foregroundStyle(.primary)
                            Spacer()
                            if presetResetNotice {
                                HStack(spacing: 4) {
                                    StudyStatusDot(state: .updated, size: 6)
                                    Text("已重置")
                                        .font(.caption)
                                        .foregroundStyle(StudyDesign.success)
                                }
                            }
                        }
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("本地缓存") {
                    HStack {
                        Text("批注缓存")
                        Spacer()
                        Text(cacheSizeText)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        showExportSheet = true
                    } label: {
                        Label("导出缓存目录", systemImage: "square.and.arrow.up")
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }

                    Button(role: .destructive) {
                        showClearCacheConfirm = true
                    } label: {
                        Label("清空批注缓存", systemImage: "trash")
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("学习队列（VPS）") {
                    TextField("Base URL", text: $queueService.baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    SecureField("Access Token（可选，存 Keychain）", text: $queueTokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("保存 Token") {
                            let ok = KeychainStore.save(queueTokenInput, for: KeychainStore.Keys.queueAccessToken)
                            queueTokenSavedNotice = ok && !queueTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .disabled(queueTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if queueTokenSavedNotice || queueService.hasAccessToken {
                            Button("删除", role: .destructive) {
                                KeychainStore.delete(key: KeychainStore.Keys.queueAccessToken)
                                queueTokenInput = ""
                                queueTokenSavedNotice = false
                            }
                            .frame(minHeight: StudyDesign.minTapTarget)
                        }
                    }

                    HStack {
                        Text("当前 #1")
                        Spacer()
                        Text(queueService.headItem?.title ?? "队列已空")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    LabeledContent("待处理", value: "\(queueService.pendingCount) 项")

                    if queueService.offlineQueueCount > 0 {
                        LabeledContent("离线待补发", value: "\(queueService.offlineQueueCount) 项")
                    }

                    Button {
                        Task { await queueService.refreshHead() }
                    } label: {
                        if queueService.isLoading {
                            HStack(spacing: StudyDesign.spacingS) {
                                ProgressView().controlSize(.small)
                                Text("刷新中…")
                            }
                            .frame(minHeight: StudyDesign.minTapTarget)
                        } else {
                            Label("立即刷新 #1", systemImage: "arrow.clockwise")
                                .frame(minHeight: StudyDesign.minTapTarget)
                        }
                    }
                    .disabled(queueService.isLoading)

                    if let queueError = queueService.lastError {
                        HStack(spacing: StudyDesign.spacingS) {
                            StudyStatusDot(state: .error, size: 6)
                            Text(queueError).font(.caption).foregroundStyle(StudyDesign.danger)
                        }
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("局域网同步（可选）") {
                    TextField("服务器地址", text: $kbSyncService.serverURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Bearer Token", text: $syncTokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("保存 Token") {
                            let ok = KeychainStore.save(syncTokenInput, for: KeychainStore.Keys.syncBearerToken)
                            syncTokenSavedNotice = ok && !syncTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .disabled(syncTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if syncTokenSavedNotice || kbSyncService.hasBearerToken {
                            Button("删除", role: .destructive) {
                                KeychainStore.delete(key: KeychainStore.Keys.syncBearerToken)
                                syncTokenInput = ""
                                syncTokenSavedNotice = false
                            }
                            .frame(minHeight: StudyDesign.minTapTarget)
                        }
                    }

                    if let errorMessage = kbSyncService.errorMessage {
                        HStack(spacing: StudyDesign.spacingS) {
                            StudyStatusDot(state: .error, size: 6)
                            Text(errorMessage).font(.caption).foregroundStyle(StudyDesign.danger)
                        }
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("关于") {
                    let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.3.2"
                    LabeledContent("StudyOS", value: "v\(appVersion)")
                    LabeledContent("Bundle ID", value: "com.studyos.app")
                }
                .listRowBackground(StudyOSGlassListRowSurface())
            }
            .listStyle(.insetGrouped)
            .listRowSeparatorTint(StudyDesign.hairline(colorScheme))
            .studyOSGlassSheetStyle()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    StudyIconButton(
                        systemImage: "xmark",
                        accessibilityLabel: "完成",
                        action: { dismiss() }
                    )
                }
            }
            .onAppear {
                syncTokenInput = KeychainStore.load(key: KeychainStore.Keys.syncBearerToken) ?? ""
                syncTokenSavedNotice = !syncTokenInput.isEmpty
                queueTokenInput = KeychainStore.load(key: KeychainStore.Keys.queueAccessToken) ?? ""
                queueTokenSavedNotice = !queueTokenInput.isEmpty
                refreshCacheSize()
            }
            .confirmationDialog(
                "确认将 3 个笔刷槽位与荧光笔重置为默认预设？",
                isPresented: $showResetPresetsConfirm,
                titleVisibility: .visible
            ) {
                Button("重置笔刷预设", role: .destructive) {
                    StudyInkToolStore.shared.resetPresetsToDefault()
                    presetResetNotice = true
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog(
                "确认清空所有本地手写批注？此操作不可撤销。",
                isPresented: $showClearCacheConfirm,
                titleVisibility: .visible
            ) {
                Button("全部清空", role: .destructive) {
                    DrawingStore.shared.clearAllCache()
                    refreshCacheSize()
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showExportSheet) {
                ShareSheet(items: [DrawingStore.shared.exportArchiveDirectory()])
            }
            .sheet(isPresented: $showFolderPicker) {
                GoogleDriveFolderPickerView(
                    authService: googleDriveAuth,
                    syncService: googleDriveSync
                )
            }
        }
        .presentationCornerRadius(StudyDesign.panelRadius)
    }

    private func refreshCacheSize() {
        Task { @MainActor in
            let bytes = await DrawingStore.shared.totalCacheSizeBytesAsync()
            cacheSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct GoogleDriveFolderPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var authService: GoogleDriveAuthService
    @ObservedObject var syncService: GoogleDriveSyncService

    private struct Breadcrumb: Identifiable {
        let id: String
        let name: String
    }

    @State private var stack: [Breadcrumb] = [Breadcrumb(id: "root", name: "我的云端硬盘")]
    @State private var folders: [DriveFolderOption] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var showCreateAlert: Bool = false
    @State private var newFolderName: String = GoogleDriveSyncService.suggestedRootFolderName

    private var currentFolder: Breadcrumb {
        stack.last ?? Breadcrumb(id: "root", name: "我的云端硬盘")
    }

    var body: some View {
        NavigationStack {
            List {
                if stack.count > 1 {
                    Button {
                        stack.removeLast()
                        Task { await loadFolders() }
                    } label: {
                        Label("返回上一级", systemImage: "arrow.turn.up.left")
                            .foregroundStyle(.secondary)
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }
                    .listRowBackground(StudyOSGlassListRowSurface())
                }

                if isLoading {
                    HStack(spacing: StudyDesign.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("正在加载文件夹…")
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(StudyOSGlassListRowSurface())
                } else if let errorMessage {
                    HStack(spacing: StudyDesign.spacingS) {
                        StudyStatusDot(state: .error, size: 6)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(StudyDesign.danger)
                    }
                    .listRowBackground(StudyOSGlassListRowSurface())
                } else if folders.isEmpty {
                    Text("当前目录下没有子文件夹，可点击右上角「新建」或直接选择当前位置。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(StudyOSGlassListRowSurface())
                } else {
                    ForEach(folders) { folder in
                        HStack(spacing: StudyDesign.spacingS) {
                            Button {
                                stack.append(Breadcrumb(id: folder.id, name: folder.name))
                                Task { await loadFolders() }
                            } label: {
                                HStack(spacing: StudyDesign.spacingM - 2) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(StudyDesign.accent(colorScheme))
                                    Text(folder.name)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                syncService.setRootFolder(id: folder.id, name: folder.name)
                                dismiss()
                            } label: {
                                Text("选择")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, StudyDesign.spacingM)
                                    .frame(minHeight: 34)
                                    .background(StudyDesign.accent(colorScheme), in: Capsule(style: .continuous))
                                    .frame(minHeight: StudyDesign.minTapTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .listRowBackground(StudyOSGlassListRowSurface())
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSeparatorTint(StudyDesign.hairline(colorScheme))
            .studyOSGlassSheetStyle()
            .navigationTitle(currentFolder.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minHeight: StudyDesign.minTapTarget)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    StudyIconButton(
                        systemImage: "folder.badge.plus",
                        accessibilityLabel: "新建文件夹"
                    ) {
                        newFolderName = GoogleDriveSyncService.suggestedRootFolderName
                        showCreateAlert = true
                    }
                    if currentFolder.id != "root" {
                        Button("使用此目录") {
                            syncService.setRootFolder(id: currentFolder.id, name: currentFolder.name)
                            dismiss()
                        }
                        .frame(minHeight: StudyDesign.minTapTarget)
                    }
                }
            }
            .task {
                await loadFolders()
            }
            .alert("新建资料库文件夹", isPresented: $showCreateAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("创建并选择") {
                    Task { await createAndSelectFolder() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将在「\(currentFolder.name)」下创建一个新文件夹作为 StudyOS 根目录。")
            }
        }
        .presentationCornerRadius(StudyDesign.panelRadius)
    }

    private func loadFolders() async {
        isLoading = true
        errorMessage = nil
        do {
            folders = try await syncService.listFolders(parentID: currentFolder.id, authService: authService)
        } catch {
            errorMessage = error.localizedDescription
            folders = []
        }
        isLoading = false
    }

    private func createAndSelectFolder() async {
        isLoading = true
        errorMessage = nil
        do {
            let created = try await syncService.createSubfolder(
                named: newFolderName,
                parentID: currentFolder.id,
                authService: authService
            )
            syncService.setRootFolder(id: created.id, name: created.name)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

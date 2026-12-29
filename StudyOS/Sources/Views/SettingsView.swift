import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var aiClient: AIClient
    @EnvironmentObject private var kbSyncService: KBSyncService
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @AppStorage("studyos.pencilOnlyDefault") private var pencilOnlyDefault: Bool = true
    @AppStorage("studyos.syncBackend") private var syncBackendRaw: String = StudySyncBackend.googleDrive.rawValue

    @State private var apiKeyInput: String = ""
    @State private var keySavedNotice: Bool = false
    @State private var syncTokenInput: String = ""
    @State private var syncTokenSavedNotice: Bool = false
    @State private var cacheSizeText: String = "计算中…"
    @State private var showClearCacheConfirm: Bool = false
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

                    HStack {
                        Text("Google Drive")
                        Spacer()
                        if googleDriveAuth.isSignedIn {
                            Label(googleDriveAuth.userEmail ?? "已连接", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                                .lineLimit(1)
                        } else {
                            Text("未连接")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if googleDriveAuth.isSignedIn {
                        Button {
                            showFolderPicker = true
                        } label: {
                            HStack {
                                Label("资料库根目录", systemImage: "folder")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(googleDriveSync.hasSelectedRootFolder ? googleDriveSync.selectedRootFolderName : "点击选择")
                                    .font(.subheadline)
                                    .foregroundStyle(googleDriveSync.hasSelectedRootFolder ? .secondary : Color.accentColor)
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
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
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("同步中…")
                                    }
                                } else {
                                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .disabled(googleDriveSync.isSyncing)

                            Spacer()

                            Button("断开", role: .destructive) {
                                googleDriveAuth.signOut()
                                googleDriveSync.clearRootFolderAndCache()
                            }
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
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("正在授权…")
                                }
                            } else {
                                Label("登录 Google Drive", systemImage: "person.badge.key")
                            }
                        }
                        .disabled(googleDriveAuth.isAuthenticating)
                    }

                    if let lastSyncAt = googleDriveSync.lastSyncAt {
                        LabeledContent("上次同步", value: lastSyncAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let authError = googleDriveAuth.authError {
                        Text(authError).font(.caption).foregroundStyle(.red)
                    }
                    if let errorMessage = googleDriveSync.errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("书写") {
                    Toggle("打开 PDF 默认仅 Pencil 书写", isOn: $pencilOnlyDefault)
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
                    }

                    Button(role: .destructive) {
                        showClearCacheConfirm = true
                    } label: {
                        Label("清空批注缓存", systemImage: "trash")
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
                        .disabled(syncTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if syncTokenSavedNotice || kbSyncService.hasBearerToken {
                            Button("删除", role: .destructive) {
                                KeychainStore.delete(key: KeychainStore.Keys.syncBearerToken)
                                syncTokenInput = ""
                                syncTokenSavedNotice = false
                            }
                        }
                    }

                    if let errorMessage = kbSyncService.errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("AI 接口（可选）") {
                    TextField("Base URL", text: $aiClient.baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("模型", text: $aiClient.modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Key", text: $apiKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("保存密钥") {
                            let ok = KeychainStore.save(apiKeyInput, for: KeychainStore.Keys.apiKey)
                            if ok { keySavedNotice = true }
                        }
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if keySavedNotice || aiClient.hasAPIKey {
                            Button("删除", role: .destructive) {
                                KeychainStore.delete(key: KeychainStore.Keys.apiKey)
                                apiKeyInput = ""
                                keySavedNotice = false
                            }
                        }
                    }
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("关于") {
                    LabeledContent("StudyOS", value: "v1.5.6")
                    LabeledContent("Bundle ID", value: "com.studyos.app")
                }
                .listRowBackground(StudyOSGlassListRowSurface())
            }
            .listStyle(.insetGrouped)
            .listRowSeparatorTint(Color.primary.opacity(0.08))
            .studyOSGlassSheetStyle()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                apiKeyInput = KeychainStore.load(key: KeychainStore.Keys.apiKey) ?? ""
                syncTokenInput = KeychainStore.load(key: KeychainStore.Keys.syncBearerToken) ?? ""
                syncTokenSavedNotice = !syncTokenInput.isEmpty
                refreshCacheSize()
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
                    }
                }

                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在加载文件夹…")
                            .foregroundStyle(.secondary)
                    }
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if folders.isEmpty {
                    Text("当前目录下没有子文件夹，可点击右上角「新建」或直接选择当前位置。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(folders) { folder in
                        HStack {
                            Button {
                                stack.append(Breadcrumb(id: folder.id, name: folder.name))
                                Task { await loadFolders() }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(Color.accentColor)
                                    Text(folder.name)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button("选择") {
                                syncService.setRootFolder(id: folder.id, name: folder.name)
                                dismiss()
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }
                        .listRowBackground(StudyOSGlassListRowSurface())
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSeparatorTint(Color.primary.opacity(0.08))
            .studyOSGlassSheetStyle()
            .navigationTitle(currentFolder.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        newFolderName = GoogleDriveSyncService.suggestedRootFolderName
                        showCreateAlert = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    if currentFolder.id != "root" {
                        Button("使用此目录") {
                            syncService.setRootFolder(id: currentFolder.id, name: currentFolder.name)
                            dismiss()
                        }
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

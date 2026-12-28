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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("API Base URL", text: $aiClient.baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("模型名称（如 deepseek-chat）", text: $aiClient.modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("输入 API Key（保存在系统 Keychain）", text: $apiKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("保存密钥到 Keychain") {
                            let ok = KeychainStore.save(apiKeyInput, for: KeychainStore.Keys.apiKey)
                            if ok {
                                keySavedNotice = true
                            }
                        }
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if aiClient.hasAPIKey {
                            Button("删除密钥", role: .destructive) {
                                KeychainStore.delete(key: KeychainStore.Keys.apiKey)
                                apiKeyInput = ""
                                keySavedNotice = false
                            }
                        }
                    }

                    if keySavedNotice || aiClient.hasAPIKey {
                        Label("已检测到本地 Keychain 中的 API Key", systemImage: "checkmark.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                } header: {
                    Text("AI 接口配置（OpenAI 兼容）")
                } footer: {
                    Text("默认占位为 DeepSeek 官方接口 https://api.deepseek.com/v1，你也可以切换为任意兼容端点。源码中不包含任何硬编码密钥。")
                }

                Section {
                    Picker("默认同步方式", selection: $syncBackendRaw) {
                        ForEach(StudySyncBackend.allCases) { backend in
                            Text(backend.displayName).tag(backend.rawValue)
                        }
                    }

                    HStack {
                        Text("连接状态")
                        Spacer()
                        if googleDriveAuth.isSignedIn {
                            Label(googleDriveAuth.userEmail ?? "已连接", systemImage: "checkmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.green)
                                .lineLimit(1)
                        } else {
                            Text("未连接")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if googleDriveAuth.isSignedIn {
                        HStack {
                            Button {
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
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("同步中…")
                                    }
                                } else {
                                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .disabled(googleDriveSync.isSyncing)

                            Spacer()

                            Button("断开连接", role: .destructive) {
                                googleDriveAuth.signOut()
                            }
                            .disabled(googleDriveSync.isSyncing)
                        }
                    } else {
                        Button {
                            Task {
                                await googleDriveAuth.signIn()
                            }
                        } label: {
                            if googleDriveAuth.isAuthenticating {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("正在授权…")
                                }
                            } else {
                                Label("授权登录 Google Drive", systemImage: "person.badge.key")
                            }
                        }
                        .disabled(googleDriveAuth.isAuthenticating)
                    }

                    if let lastSyncAt = googleDriveSync.lastSyncAt {
                        LabeledContent("上次同步", value: lastSyncAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let statusMessage = googleDriveSync.statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let authError = googleDriveAuth.authError {
                        Text(authError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let errorMessage = googleDriveSync.errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Google Drive 直连同步")
                } footer: {
                    Text("通过系统原生 ASWebAuthenticationSession + PKCE (S256) 直连「StudyOS_Library」，增量拉取最新讲义并将已批注 PDF 回传至「00_StudyOS笔迹回传」。")
                }

                Section {
                    TextField("同步服务器地址（如 http://192.168.1.10:8765）", text: $kbSyncService.serverURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Bearer Token（可选，保存在 Keychain）", text: $syncTokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("保存 Token 到 Keychain") {
                            let ok = KeychainStore.save(syncTokenInput, for: KeychainStore.Keys.syncBearerToken)
                            syncTokenSavedNotice = ok && !syncTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                        .disabled(syncTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if syncTokenSavedNotice || kbSyncService.hasBearerToken {
                            Button("删除 Token", role: .destructive) {
                                KeychainStore.delete(key: KeychainStore.Keys.syncBearerToken)
                                syncTokenInput = ""
                                syncTokenSavedNotice = false
                            }
                        }
                    }

                    if syncTokenSavedNotice || kbSyncService.hasBearerToken {
                        Label("已检测到本地 Keychain 中的同步 Token", systemImage: "checkmark.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }

                    if let lastSyncAt = kbSyncService.lastSyncAt {
                        LabeledContent("上次同步", value: lastSyncAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let statusMessage = kbSyncService.statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let errorMessage = kbSyncService.errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("电脑资料库同步")
                } footer: {
                    Text("连接局域网内运行的 kb_sync_server，一键拉取最新讲义并回传已批注的 PDF。")
                }

                Section("Apple Pencil 与阅读") {
                    Toggle("打开 PDF 时默认「仅 Pencil 书写」", isOn: $pencilOnlyDefault)
                }

                Section {
                    HStack {
                        Text("本地手写批注缓存")
                        Spacer()
                        Text(cacheSizeText)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        showExportSheet = true
                    } label: {
                        Label("导出批注缓存目录", systemImage: "square.and.arrow.up")
                    }

                    Button(role: .destructive) {
                        showClearCacheConfirm = true
                    } label: {
                        Label("清空全部手写批注缓存", systemImage: "trash")
                    }
                } header: {
                    Text("本地优先存储")
                } footer: {
                    Text("所有 PencilKit 原生笔迹均按 (documentHash, pageIndex) 原子写入本机 Application Support 目录，无需联网。")
                }

                Section("关于") {
                    LabeledContent("应用名称", value: "StudyOS")
                    LabeledContent("Bundle ID", value: "com.studyos.app")
                    LabeledContent("架构", value: "SwiftUI + PDFKit + PencilKit")
                }
            }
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
        }
    }

    private func refreshCacheSize() {
        let bytes = DrawingStore.shared.totalCacheSizeBytes()
        cacheSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

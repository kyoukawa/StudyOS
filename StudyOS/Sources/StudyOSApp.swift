import SwiftUI

@main
struct StudyOSApp: App {
    @StateObject private var workspaceStore = WorkspaceStore()
    @StateObject private var aiClient = AIClient()
    @StateObject private var kbSyncService = KBSyncService()
    @StateObject private var googleDriveAuth = GoogleDriveAuthService()
    @StateObject private var googleDriveSync = GoogleDriveSyncService()
    @AppStorage("studyos.pencilOnlyDefault") private var pencilOnlyDefault: Bool = true

    var body: some Scene {
        WindowGroup {
            MainSplitView(pencilOnlyDefault: pencilOnlyDefault)
                .environmentObject(workspaceStore)
                .environmentObject(aiClient)
                .environmentObject(kbSyncService)
                .environmentObject(googleDriveAuth)
                .environmentObject(googleDriveSync)
                .onOpenURL { url in
                    if googleDriveAuth.handleRedirectURL(url) {
                        return
                    }
                    guard url.isFileURL else { return }
                    Task { @MainActor in
                        do {
                            if let node = try await workspaceStore.importDocument(from: url) {
                                workspaceStore.openDocument(node)
                            }
                        } catch {
                            workspaceStore.errorBanner = "导入文件失败：\(error.localizedDescription)"
                        }
                    }
                }
        }
    }
}

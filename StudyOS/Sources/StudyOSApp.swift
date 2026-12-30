import SwiftUI
import UIKit

enum StudyOSSceneActivity {
    static let openDocumentActivityType = "com.studyos.app.openDocument"
    static let documentKeyField = "documentKey"
    static let relativePathField = "relativePath"
    static let pageIndexField = "pageIndex"

    static func makeOpenDocumentActivity(for node: DocumentNode, pageIndex: Int) -> NSUserActivity {
        let activity = NSUserActivity(activityType: openDocumentActivityType)
        activity.title = node.name
        activity.userInfo = [
            documentKeyField: node.logicalKey,
            relativePathField: node.relativePath,
            pageIndexField: max(0, pageIndex)
        ]
        return activity
    }

    @MainActor
    @discardableResult
    static func requestNewWindow(for node: DocumentNode, pageIndex: Int) -> Bool {
        guard UIApplication.shared.supportsMultipleScenes else { return false }
        let activity = makeOpenDocumentActivity(for: node, pageIndex: pageIndex)
        UIApplication.shared.requestSceneSessionActivation(
            nil,
            userActivity: activity,
            options: nil,
            errorHandler: nil
        )
        return true
    }
}

/// Per-scene root container so each iPadOS Split View / Stage Manager window maintains
/// an isolated `WorkspaceStore` (independent tabs & page navigation) while sharing
/// `DrawingStore.shared` and Google Drive sync services for live concurrent editing.
private struct StudyOSSceneRootView: View {
    let pencilOnlyDefault: Bool
    @ObservedObject var aiClient: AIClient
    @ObservedObject var kbSyncService: KBSyncService
    @ObservedObject var googleDriveAuth: GoogleDriveAuthService
    @ObservedObject var googleDriveSync: GoogleDriveSyncService

    @StateObject private var workspaceStore = WorkspaceStore()

    var body: some View {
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
            .onContinueUserActivity(StudyOSSceneActivity.openDocumentActivityType) { activity in
                let info = activity.userInfo
                let targetKey = (info?[StudyOSSceneActivity.documentKeyField] as? String) ?? ""
                let relPath = (info?[StudyOSSceneActivity.relativePathField] as? String) ?? ""
                let pageIndex = (info?[StudyOSSceneActivity.pageIndexField] as? Int) ?? 0
                let resolvedKey = targetKey.isEmpty ? StableKeyBuilder.logicalKey(for: relPath) : targetKey
                guard !resolvedKey.isEmpty else { return }

                Task { @MainActor in
                    // Wait briefly if initial directory scan is still in flight on a fresh scene.
                    for _ in 0..<15 {
                        if let node = workspaceStore.findDocumentNode(logicalKey: resolvedKey) {
                            workspaceStore.openDocument(node, atPage: max(0, pageIndex))
                            return
                        }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
            }
    }
}

@main
struct StudyOSApp: App {
    @StateObject private var aiClient = AIClient()
    @StateObject private var kbSyncService = KBSyncService()
    @StateObject private var googleDriveAuth = GoogleDriveAuthService()
    @StateObject private var googleDriveSync = GoogleDriveSyncService()
    @AppStorage("studyos.pencilOnlyDefault") private var pencilOnlyDefault: Bool = true

    var body: some Scene {
        WindowGroup {
            StudyOSSceneRootView(
                pencilOnlyDefault: pencilOnlyDefault,
                aiClient: aiClient,
                kbSyncService: kbSyncService,
                googleDriveAuth: googleDriveAuth,
                googleDriveSync: googleDriveSync
            )
        }
    }
}

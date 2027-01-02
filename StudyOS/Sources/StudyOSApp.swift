import CoreSpotlight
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
        activity.isEligibleForSearch = true
        activity.isEligibleForHandoff = true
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

private struct StudyOSSceneRootView: View {
    let pencilOnlyDefault: Bool
    let kbSyncService: KBSyncService
    let googleDriveAuth: GoogleDriveAuthService
    let googleDriveSync: GoogleDriveSyncService
    let queueService: StudyQueueService

    @StateObject private var workspaceStore = WorkspaceStore()

    var body: some View {
        MainSplitView(
            pencilOnlyDefault: pencilOnlyDefault,
            kbSyncService: kbSyncService,
            googleDriveAuth: googleDriveAuth,
            googleDriveSync: googleDriveSync
        )
            .environmentObject(workspaceStore)
            .environmentObject(kbSyncService)
            .environmentObject(googleDriveAuth)
            .environmentObject(googleDriveSync)
            .environmentObject(queueService)
            .onOpenURL { url in
                if googleDriveAuth.handleRedirectURL(url) {
                    return
                }
                if StudyDeepLink.parse(url) != nil {
                    NotificationCenter.default.post(name: .studyOSHandleDeepLink, object: url)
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
                openDocumentWhenReady(logicalKey: resolvedKey, pageIndex: pageIndex)
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let parsed = StudySpotlightIndexer.parseSpotlightIdentifier(id) else {
                    return
                }
                openDocumentWhenReady(logicalKey: parsed.logicalKey, pageIndex: parsed.pageIndex)
            }
    }

    private func openDocumentWhenReady(logicalKey: String, pageIndex: Int) {
        Task { @MainActor in
            for _ in 0..<15 {
                if let node = workspaceStore.findDocumentNode(logicalKey: logicalKey) {
                    workspaceStore.openDocument(node, atPage: max(0, pageIndex))
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }
}

@main
struct StudyOSApp: App {
    @UIApplicationDelegateAdaptor(StudyOSAppDelegate.self) private var appDelegate
    @StateObject private var kbSyncService = KBSyncService()
    @StateObject private var googleDriveAuth = GoogleDriveAuthService()
    @StateObject private var googleDriveSync = GoogleDriveSyncService()
    @StateObject private var queueService = StudyQueueService()
    @AppStorage("studyos.pencilOnlyDefault") private var pencilOnlyDefault: Bool = true

    init() {
        StudyShortcutsProvider.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            StudyOSSceneRootView(
                pencilOnlyDefault: pencilOnlyDefault,
                kbSyncService: kbSyncService,
                googleDriveAuth: googleDriveAuth,
                googleDriveSync: googleDriveSync,
                queueService: queueService
            )
        }
    }
}

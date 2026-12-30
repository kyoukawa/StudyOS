import Foundation
import Network
import SwiftUI

enum StudySyncBackend: String, CaseIterable, Identifiable {
    case googleDrive = "googleDrive"
    case pcServer = "pcServer"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .googleDrive: return "Google Drive 直连"
        case .pcServer: return "局域网电脑同步"
        }
    }
}

struct DriveFolderOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

private struct CachedDriveFile: Codable, Sendable {
    let fileID: String
    let md5Checksum: String?
    let modifiedTime: String?
    let size: String?
}

private struct CachedArtifactMeta: Codable, Sendable {
    var fileID: String?
    var remoteMD5: String?
    var modifiedTime: String?
}

private struct SyncFolderState: Codable, Sendable {
    var uploadFolderID: String?
    var uploadFolderUsesDriveRoot: Bool = false
    var docFolderIDs: [String: String] = [:]
    var artifacts: [String: CachedArtifactMeta] = [:]
}

private struct RemoteSyncItem: Sendable {
    let relativePath: String
    let segments: [String]
    let metadata: DriveFileMetadata
}

private struct PendingDownloadItem: Sendable {
    let item: RemoteSyncItem
    let relPath: String
    let destURL: URL
    let mirrorURL: URL?
    let isUpdate: Bool
    let isCard: Bool
}

private struct UploadArtifactPlan: Sendable {
    let name: String
    let uploadName: String
    let data: Data
    let mimeType: String
    let hash: String
    let md5: String
    let existingID: String?
    let isDrawing: Bool
}

private struct UploadArtifactResult: Sendable {
    let logicalName: String
    let uploadedName: String
    let hash: String
    let byteCount: Int
    let localMD5: String
    let remoteMeta: DriveFileMetadata?
    let error: Error?
}

private enum ConflictResolution: Sendable {
    case merged(data: Data, hash: String, md5: String)
    case conflictCopy(uploadName: String)
}

/// Per-document single-flight serial coalescing queue.
/// Guarantees two uploads never overlap for the same `logicalKey`, and merges dirty
/// page/notebook indices arriving mid-upload into the next immediate drain pass.
private actor SerialInkUploadCoalescer {
    private struct PendingBatch {
        var pages: Set<Int>?
        var notebooks: Set<Int>?
        var waiters: [CheckedContinuation<GoogleDriveSyncService.SingleDocUploadOutcome, Never>]
    }

    private var runningKeys: Set<String> = []
    private var pendingByKey: [String: PendingBatch] = [:]

    func enqueue(
        documentKey: String,
        pages: Set<Int>?,
        notebooks: Set<Int>?,
        runner: @escaping @Sendable (Set<Int>?, Set<Int>?) async -> GoogleDriveSyncService.SingleDocUploadOutcome
    ) async -> GoogleDriveSyncService.SingleDocUploadOutcome {
        if runningKeys.contains(documentKey) {
            return await withCheckedContinuation { continuation in
                if var existing = pendingByKey[documentKey] {
                    existing.pages = Self.mergeOptionalSet(existing.pages, pages)
                    existing.notebooks = Self.mergeOptionalSet(existing.notebooks, notebooks)
                    existing.waiters.append(continuation)
                    pendingByKey[documentKey] = existing
                } else {
                    pendingByKey[documentKey] = PendingBatch(
                        pages: pages,
                        notebooks: notebooks,
                        waiters: [continuation]
                    )
                }
            }
        }

        runningKeys.insert(documentKey)
        var nextPages = pages
        var nextNotebooks = notebooks
        var nextWaiters: [CheckedContinuation<GoogleDriveSyncService.SingleDocUploadOutcome, Never>] = []
        var firstOutcome: GoogleDriveSyncService.SingleDocUploadOutcome = .skipped

        while true {
            let outcome = await runner(nextPages, nextNotebooks)
            if nextWaiters.isEmpty {
                firstOutcome = outcome
            } else {
                for waiter in nextWaiters {
                    waiter.resume(returning: outcome)
                }
            }

            guard let pending = pendingByKey.removeValue(forKey: documentKey) else {
                runningKeys.remove(documentKey)
                return firstOutcome
            }
            nextPages = pending.pages
            nextNotebooks = pending.notebooks
            nextWaiters = pending.waiters
        }
    }

    private static func mergeOptionalSet(_ lhs: Set<Int>?, _ rhs: Set<Int>?) -> Set<Int>? {
        guard let lhs, let rhs else { return nil }
        return lhs.union(rhs)
    }
}

@MainActor
final class GoogleDriveSyncService: ObservableObject {
    static let suggestedRootFolderName = "StudyOS_Library"
    static let uploadFolderName = "00_StudyOS笔迹回传"
    static let excludedFolderNames: Set<String> = Set(
        ["99_待清理旧版", "GoodNotes", "00_StudyOS笔迹回传", "tex源码"]
            .map { $0.precomposedStringWithCanonicalMapping }
    )
    static let supportedExtensions: Set<String> = ["pdf", "html", "htm", "md", "markdown", "tex"]
    static let backgroundAutoSyncKey = "studyos.backgroundAutoSync"
    static let previewPDFOnManualSyncKey = "studyos.previewPDFOnManualSync"

    private static let syncCacheDefaultsKey = "studyos.gdriveFileSyncCache"
    private static let folderStateDefaultsKey = "studyos.gdriveFolderState"
    private static let changesPageTokenPrefix = "studyos.gdriveChangesPageToken."
    private static let lastSyncDefaultsKey = "studyos.gdriveLastSyncAt"
    private static let rootFolderIDDefaultsKey = "studyos.gdriveRootFolderID"
    private static let rootFolderNameDefaultsKey = "studyos.gdriveRootFolderName"
    private static let studyUICardModifiedDefaultsKey = "studyos.studyuiCardModifiedTimes"
    private static let maxRecursionDepth = 6
    private static let maxConcurrentDownloads = 6
    private static let maxConcurrentUploads = 4

    private let api = GoogleDriveAPIClient()
    private let uploadCoalescer = SerialInkUploadCoalescer()

    private var pathMonitor: NWPathMonitor?
    private let pathMonitorQueue = DispatchQueue(label: "com.studyos.app.network-monitor", qos: .utility)
    private var lastNetworkSatisfied: Bool?

    @Published var isSyncing: Bool = false
    @Published var isBackgroundSyncing: Bool = false
    @Published var uploadingDocumentPaths: Set<String> = []
    @Published var isManualSyncActive: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var lastSyncAt: Date?
    @Published var lastSyncDurationSeconds: TimeInterval?
    @Published private(set) var selectedRootFolderID: String = ""
    @Published private(set) var selectedRootFolderName: String = ""

    var hasSelectedRootFolder: Bool { !selectedRootFolderID.isEmpty }
    var isSilentSyncActive: Bool { isBackgroundSyncing }

    var includeFlattenedPreviewPDF: Bool {
        get { UserDefaults.standard.bool(forKey: Self.previewPDFOnManualSyncKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.previewPDFOnManualSyncKey) }
    }

    var backgroundAutoSyncEnabled: Bool {
        get {
            guard UserDefaults.standard.object(forKey: Self.backgroundAutoSyncKey) != nil else { return true }
            return UserDefaults.standard.bool(forKey: Self.backgroundAutoSyncKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.backgroundAutoSyncKey)
        }
    }

    static func changesPageTokenKey(for rootFolderID: String) -> String {
        "\(changesPageTokenPrefix)\(rootFolderID)"
    }

    /// Returns `true` only when the remote file has diverged from our last uploaded base MD5
    /// and differs from our new local MD5. Comparing against `lastUploadedMD5` (not `localMD5`)
    /// prevents false `_conflict_` copies when uploading consecutive edits from the same device.
    nonisolated static func shouldCreateConflictCopy(
        localMD5: String,
        remoteMD5: String?,
        lastUploadedMD5: String?
    ) -> Bool {
        guard let remote = remoteMD5?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !remote.isEmpty else {
            return false
        }
        let local = localMD5.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if remote == local {
            return false
        }
        guard let base = lastUploadedMD5?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !base.isEmpty else {
            return false
        }
        return remote != base
    }

    init() {
        let ts = UserDefaults.standard.double(forKey: Self.lastSyncDefaultsKey)
        if ts > 0 { lastSyncAt = Date(timeIntervalSince1970: ts) }
        selectedRootFolderID = UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey) ?? ""
        selectedRootFolderName = UserDefaults.standard.string(forKey: Self.rootFolderNameDefaultsKey) ?? ""
    }

    func setRootFolder(id: String, name: String) {
        let oldID = selectedRootFolderID
        let changed = id != oldID
        selectedRootFolderID = id
        selectedRootFolderName = name
        UserDefaults.standard.set(id, forKey: Self.rootFolderIDDefaultsKey)
        UserDefaults.standard.set(name, forKey: Self.rootFolderNameDefaultsKey)
        if changed {
            UserDefaults.standard.removeObject(forKey: Self.syncCacheDefaultsKey)
            UserDefaults.standard.removeObject(forKey: Self.folderStateDefaultsKey)
            if !oldID.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.changesPageTokenKey(for: oldID))
            }
            if !id.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.changesPageTokenKey(for: id))
            }
            errorMessage = nil
        }
    }

    func clearRootFolderAndCache() {
        let oldID = effectiveRootFolderID()
        selectedRootFolderID = ""
        selectedRootFolderName = ""
        UserDefaults.standard.removeObject(forKey: Self.rootFolderIDDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.rootFolderNameDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.syncCacheDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.folderStateDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.studyUICardModifiedDefaultsKey)
        if !oldID.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.changesPageTokenKey(for: oldID))
        }
        errorMessage = nil
        statusMessage = nil
    }

    private func makeRefreshClosure(authService: GoogleDriveAuthService) -> @Sendable () async throws -> String {
        { try await authService.forceRefreshAccessToken() }
    }

    private func effectiveRootFolderID() -> String {
        selectedRootFolderID.isEmpty
            ? (UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey) ?? "")
            : selectedRootFolderID
    }

    func listFolders(parentID: String, authService: GoogleDriveAuthService) async throws -> [DriveFolderOption] {
        let token = try await authService.validAccessToken()
        let escapedParent = GoogleDriveAPIClient.escapeQueryValue(parentID)
        let query = "mimeType = '\(GoogleDriveAPIClient.folderMimeType)' and '\(escapedParent)' in parents and trashed = false"
        let files = try await api.listFiles(
            query: query,
            pageSize: 100,
            accessToken: token,
            refreshToken: makeRefreshClosure(authService: authService)
        )
        return files
            .map { DriveFolderOption(id: $0.id, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func createSubfolder(named name: String, parentID: String, authService: GoogleDriveAuthService) async throws -> DriveFolderOption {
        let token = try await authService.validAccessToken()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = try await api.createFolder(
            named: trimmed.isEmpty ? Self.suggestedRootFolderName : trimmed,
            parentID: parentID == "root" ? nil : parentID,
            accessToken: token,
            refreshToken: makeRefreshClosure(authService: authService)
        )
        return DriveFolderOption(id: folder.id, name: folder.name)
    }

    // MARK: - Network Recovery Monitor

    func startNetworkMonitor(authService: GoogleDriveAuthService, workspaceStore: WorkspaceStore) {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak authService, weak workspaceStore] path in
            let isSatisfied = (path.status == .satisfied)
            Task { @MainActor [weak self, weak authService, weak workspaceStore] in
                guard let self, let authService, let workspaceStore else { return }
                let wasSatisfied = self.lastNetworkSatisfied
                self.lastNetworkSatisfied = isSatisfied
                guard isSatisfied else { return }
                let recovered = (wasSatisfied == false) || (wasSatisfied == nil && !OfflineUploadQueue.shared.isEmpty)
                guard recovered, self.backgroundAutoSyncEnabled, authService.isSignedIn else { return }
                await self.performSilentDeltaSync(authService: authService, workspaceStore: workspaceStore)
            }
        }
        monitor.start(queue: pathMonitorQueue)
    }

    func stopNetworkMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    // MARK: - Silent Delta Sync & Full Bidirectional Sync

    func performSilentDeltaSync(authService: GoogleDriveAuthService, workspaceStore: WorkspaceStore) async {
        guard authService.isSignedIn, !isSyncing else { return }
        await drainOfflineQueue(authService: authService, workspaceStore: workspaceStore, silent: true)
        guard !effectiveRootFolderID().isEmpty else { return }
        await runSync(authService: authService, workspaceStore: workspaceStore, isManual: false, silent: true)
    }

    func sync(authService: GoogleDriveAuthService, workspaceStore: WorkspaceStore, isManual: Bool = false) async {
        await runSync(authService: authService, workspaceStore: workspaceStore, isManual: isManual, silent: !isManual)
    }

    private func runSync(
        authService: GoogleDriveAuthService,
        workspaceStore: WorkspaceStore,
        isManual: Bool,
        silent: Bool
    ) async {
        guard !isSyncing else { return }
        isSyncing = true
        isManualSyncActive = isManual
        isBackgroundSyncing = silent
        defer {
            isSyncing = false
            isManualSyncActive = false
            isBackgroundSyncing = false
        }

        func setStatus(_ message: String?) {
            if !silent { statusMessage = message }
        }

        let startTime = Date()
        if !silent { errorMessage = nil }
        setStatus("正在校验 Google Drive 授权…")

        do {
            var accessToken = try await authService.validAccessToken()
            let refresh = makeRefreshClosure(authService: authService)
            let rootFolderID = effectiveRootFolderID()
            guard !rootFolderID.isEmpty else {
                throw GoogleDriveSyncError.rootFolderNotSelected
            }

            guard let syncRoot = workspaceStore.mountedFolderURL
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw GoogleDriveSyncError.documentsDirectoryUnavailable
            }

            let accessedScope = syncRoot.startAccessingSecurityScopedResource()
            defer { if accessedScope { syncRoot.stopAccessingSecurityScopedResource() } }

            let fm = FileManager.default
            var cache = loadSyncCache()
            var folderState = loadFolderState()
            var pathByFileID = Dictionary(uniqueKeysWithValues: cache.map { ($0.value.fileID, $0.key) })
            var docFolderByID = Dictionary(uniqueKeysWithValues: folderState.docFolderIDs.map { ($0.value, $0.key) })
            var studyUIModTimes = (UserDefaults.standard.dictionary(forKey: Self.studyUICardModifiedDefaultsKey) as? [String: String]) ?? [:]
            let tokenKey = Self.changesPageTokenKey(for: rootFolderID)
            let cardCacheDir = StudyUICardStore.cacheDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
            let cardCacheComponents = SyncPathSanitizer.normalizedPathComponents(for: cardCacheDir)
            let canonicalRoot = syncRoot.resolvingSymlinksInPath().standardizedFileURL
            let rootComponents = SyncPathSanitizer.normalizedPathComponents(for: canonicalRoot)

            var added = 0, updated = 0, moved = 0, skipped = 0, removed = 0, failedDownloads = 0
            var didUpdateStudyUICards = false
            var didRunDeltaFastPath = false
            var needsFullScan = false

            if let savedToken = UserDefaults.standard.string(forKey: tokenKey), !savedToken.isEmpty, !cache.isEmpty {
                setStatus("正在检查 Google Drive 增量变更…")
                do {
                    let delta = try await api.listChanges(
                        pageToken: savedToken,
                        pageSize: 500,
                        accessToken: accessToken,
                        refreshToken: refresh
                    )
                    didRunDeltaFastPath = true

                    if delta.changes.isEmpty {
                        if let nextToken = delta.newStartPageToken, !nextToken.isEmpty {
                            UserDefaults.standard.set(nextToken, forKey: tokenKey)
                        }
                    } else {
                        var deltaDownloads: [PendingDownloadItem] = []

                        for change in delta.changes {
                            let fileID = change.fileId
                            let isRemoved = (change.removed == true) || (change.file?.trashed == true)

                            if isRemoved {
                                if let stalePath = pathByFileID.removeValue(forKey: fileID) {
                                    if let staleSegs = SyncPathSanitizer.validateRelativePath(stalePath) {
                                        let fileName = (staleSegs.last ?? "").precomposedStringWithCanonicalMapping
                                        if Self.isStudyUICardFile(fileName) {
                                            let staleCardURL = cardCacheDir.appendingPathComponent(fileName)
                                            if SyncPathSanitizer.isStrictlyInsideRoot(staleCardURL, rootComponents: cardCacheComponents),
                                               fm.fileExists(atPath: staleCardURL.path) {
                                                try? fm.removeItem(at: staleCardURL)
                                                removed += 1
                                            }
                                            let mirrorURL = staleSegs.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                                            if SyncPathSanitizer.isStrictlyInsideRoot(mirrorURL, rootComponents: rootComponents),
                                               fm.fileExists(atPath: mirrorURL.path) {
                                                try? fm.removeItem(at: mirrorURL)
                                            }
                                            studyUIModTimes.removeValue(forKey: fileID)
                                            didUpdateStudyUICards = true
                                        } else {
                                            let staleURL = staleSegs.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                                            if SyncPathSanitizer.isStrictlyInsideRoot(staleURL, rootComponents: rootComponents),
                                               Self.isSupportedDocumentFile(fileName),
                                               fm.fileExists(atPath: staleURL.path) {
                                                try? fm.removeItem(at: staleURL)
                                                removed += 1
                                            }
                                        }
                                    }
                                    cache.removeValue(forKey: stalePath)
                                } else if studyUIModTimes.removeValue(forKey: fileID) != nil {
                                    didUpdateStudyUICards = true
                                }
                                continue
                            }

                            guard let file = change.file else { continue }
                            let normName = file.name.precomposedStringWithCanonicalMapping
                            if normName.hasPrefix(".") { continue }

                            if let parents = file.parents,
                               let docFolder = parents.compactMap({ docFolderByID[$0] }).first,
                               Self.isInkArtifactFile(normName) {
                                let key = Self.artifactKey(docFolder: docFolder, fileName: normName)
                                var meta = folderState.artifacts[key] ?? CachedArtifactMeta()
                                meta.fileID = file.id
                                meta.remoteMD5 = file.md5Checksum
                                meta.modifiedTime = file.modifiedTime
                                folderState.artifacts[key] = meta
                                continue
                            }

                            if let uploadID = folderState.uploadFolderID, file.parents?.contains(uploadID) == true {
                                continue
                            }
                            if Self.isInkArtifactFile(normName) {
                                continue
                            }

                            if file.mimeType == GoogleDriveAPIClient.folderMimeType {
                                if file.id == folderState.uploadFolderID
                                    || docFolderByID[file.id] != nil
                                    || Self.shouldExcludeFolder(named: normName) {
                                    continue
                                }
                                needsFullScan = true
                                break
                            }

                            if let mime = file.mimeType, mime.hasPrefix("application/vnd.google-apps.") {
                                continue
                            }

                            if Self.isStudyUICardFile(normName) {
                                guard let trackedPath = pathByFileID[file.id],
                                      (trackedPath as NSString).lastPathComponent.precomposedStringWithCanonicalMapping == normName,
                                      let segs = SyncPathSanitizer.validateRelativePath(trackedPath) else {
                                    needsFullScan = true
                                    break
                                }
                                let cardURL = cardCacheDir.appendingPathComponent(normName)
                                guard SyncPathSanitizer.isStrictlyInsideRoot(cardURL, rootComponents: cardCacheComponents) else {
                                    continue
                                }
                                if isUnchanged(item: file, at: cardURL, cached: cache[trackedPath], fileManager: fm) {
                                    skipped += 1
                                    continue
                                }
                                let candidateMirror = segs.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                                let mirrorURL = SyncPathSanitizer.isStrictlyInsideRoot(candidateMirror, rootComponents: rootComponents)
                                    ? candidateMirror : nil
                                let remoteItem = RemoteSyncItem(relativePath: trackedPath, segments: segs, metadata: file)
                                deltaDownloads.append(PendingDownloadItem(
                                    item: remoteItem,
                                    relPath: trackedPath,
                                    destURL: cardURL,
                                    mirrorURL: mirrorURL,
                                    isUpdate: true,
                                    isCard: true
                                ))
                            } else if Self.isSupportedDocumentFile(normName) {
                                guard let trackedPath = pathByFileID[file.id],
                                      (trackedPath as NSString).lastPathComponent.precomposedStringWithCanonicalMapping == normName,
                                      let segs = SyncPathSanitizer.validateRelativePath(trackedPath) else {
                                    needsFullScan = true
                                    break
                                }
                                let destURL = segs.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                                guard SyncPathSanitizer.isStrictlyInsideRoot(destURL, rootComponents: rootComponents) else {
                                    failedDownloads += 1
                                    continue
                                }
                                if isUnchanged(item: file, at: destURL, cached: cache[trackedPath], fileManager: fm) {
                                    skipped += 1
                                    continue
                                }
                                let remoteItem = RemoteSyncItem(relativePath: trackedPath, segments: segs, metadata: file)
                                deltaDownloads.append(PendingDownloadItem(
                                    item: remoteItem,
                                    relPath: trackedPath,
                                    destURL: destURL,
                                    mirrorURL: nil,
                                    isUpdate: true,
                                    isCard: false
                                ))
                            }
                        }

                        if !needsFullScan {
                            let stats = try await downloadPendingItems(
                                deltaDownloads,
                                accessToken: &accessToken,
                                authService: authService,
                                silent: silent,
                                cache: &cache,
                                pathByFileID: &pathByFileID,
                                studyUIModTimes: &studyUIModTimes,
                                didUpdateStudyUICards: &didUpdateStudyUICards
                            )
                            added += stats.added
                            updated += stats.updated
                            failedDownloads += stats.failed
                            if let nextToken = delta.newStartPageToken, !nextToken.isEmpty {
                                UserDefaults.standard.set(nextToken, forKey: tokenKey)
                            }
                        }
                    }
                } catch GoogleDriveSyncError.changeTokenExpired,
                        GoogleDriveSyncError.notFound,
                        GoogleDriveSyncError.httpStatus(400, _),
                        GoogleDriveSyncError.httpStatus(410, _) {
                    UserDefaults.standard.removeObject(forKey: tokenKey)
                    didRunDeltaFastPath = false
                    needsFullScan = true
                }
            } else {
                needsFullScan = true
            }

            if needsFullScan || !didRunDeltaFastPath {
                didRunDeltaFastPath = false
                added = 0
                updated = 0
                moved = 0
                skipped = 0
                removed = 0
                failedDownloads = 0

                setStatus("正在快速扫描 Google Drive 资料目录…")
                let preScanStartToken = try? await api.fetchStartPageToken(accessToken: accessToken, refreshToken: refresh)
                let remoteItems = try await collectRemoteFilesFlat(
                    rootFolderID: rootFolderID,
                    accessToken: accessToken,
                    refreshToken: refresh
                )

                var seenRemoteIDs: Set<String> = []
                var seenPaths: Set<String> = []
                var pendingDownloads: [PendingDownloadItem] = []

                for item in remoteItems {
                    let normPath = item.relativePath.precomposedStringWithCanonicalMapping
                    guard let segments = SyncPathSanitizer.validateRelativeSegments(item.segments, rawPath: normPath) else {
                        failedDownloads += 1
                        continue
                    }
                    let fileName = (segments.last ?? "").precomposedStringWithCanonicalMapping
                    let isCard = Self.isStudyUICardFile(fileName)
                    let destURL: URL
                    let mirrorURL: URL?

                    if isCard {
                        let candidate = cardCacheDir.appendingPathComponent(fileName)
                        guard SyncPathSanitizer.isStrictlyInsideRoot(candidate, rootComponents: cardCacheComponents) else {
                            failedDownloads += 1
                            continue
                        }
                        destURL = candidate
                        let candidateMirror = segments.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                        mirrorURL = SyncPathSanitizer.isStrictlyInsideRoot(candidateMirror, rootComponents: rootComponents)
                            ? candidateMirror : nil
                    } else {
                        let candidate = segments.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                        guard SyncPathSanitizer.isStrictlyInsideRoot(candidate, rootComponents: rootComponents) else {
                            failedDownloads += 1
                            continue
                        }
                        destURL = candidate
                        mirrorURL = nil
                    }

                    seenRemoteIDs.insert(item.metadata.id)
                    seenPaths.insert(normPath)

                    if isUnchanged(item: item.metadata, at: destURL, cached: cache[normPath], fileManager: fm) {
                        skipped += 1
                        continue
                    }

                    // Zero-download rename/move detection via Drive fileID (non-card documents)
                    if !isCard,
                       let oldPath = pathByFileID[item.metadata.id],
                       oldPath != normPath,
                       let oldCached = cache[oldPath],
                       let oldSegments = SyncPathSanitizer.validateRelativePath(oldPath) {
                        let oldURL = oldSegments.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                        if oldURL != destURL,
                           SyncPathSanitizer.isStrictlyInsideRoot(oldURL, rootComponents: rootComponents),
                           isUnchanged(item: item.metadata, at: oldURL, cached: oldCached, fileManager: fm) {
                            do {
                                try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                                if fm.fileExists(atPath: destURL.path) { try fm.removeItem(at: destURL) }
                                try fm.moveItem(at: oldURL, to: destURL)
                                cache.removeValue(forKey: oldPath)
                                cache[normPath] = oldCached
                                pathByFileID[item.metadata.id] = normPath
                                moved += 1
                                skipped += 1
                                continue
                            } catch {
                                print("[GoogleDriveSync] Move fallback to download: \(normPath)")
                            }
                        }
                    }

                    let isUpdate = cache[normPath] != nil || pathByFileID[item.metadata.id] != nil
                    pendingDownloads.append(PendingDownloadItem(
                        item: item,
                        relPath: normPath,
                        destURL: destURL,
                        mirrorURL: mirrorURL,
                        isUpdate: isUpdate,
                        isCard: isCard
                    ))
                }

                let stats = try await downloadPendingItems(
                    pendingDownloads,
                    accessToken: &accessToken,
                    authService: authService,
                    silent: silent,
                    cache: &cache,
                    pathByFileID: &pathByFileID,
                    studyUIModTimes: &studyUIModTimes,
                    didUpdateStudyUICards: &didUpdateStudyUICards
                )
                added += stats.added
                updated += stats.updated
                failedDownloads += stats.failed

                // Clean up deleted remote files strictly inside their respective roots
                for stalePath in cache.keys.filter({ !seenPaths.contains($0) }) {
                    guard let staleEntry = cache[stalePath] else { continue }
                    if !seenRemoteIDs.contains(staleEntry.fileID),
                       let staleSegs = SyncPathSanitizer.validateRelativePath(stalePath) {
                        let staleFileName = (staleSegs.last ?? "").precomposedStringWithCanonicalMapping
                        if Self.isStudyUICardFile(staleFileName) {
                            let staleCardURL = cardCacheDir.appendingPathComponent(staleFileName)
                            if SyncPathSanitizer.isStrictlyInsideRoot(staleCardURL, rootComponents: cardCacheComponents),
                               fm.fileExists(atPath: staleCardURL.path) {
                                try? fm.removeItem(at: staleCardURL)
                                removed += 1
                            }
                            let staleMirrorURL = staleSegs.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                            if SyncPathSanitizer.isStrictlyInsideRoot(staleMirrorURL, rootComponents: rootComponents),
                               fm.fileExists(atPath: staleMirrorURL.path) {
                                try? fm.removeItem(at: staleMirrorURL)
                            }
                            studyUIModTimes.removeValue(forKey: staleEntry.fileID)
                            didUpdateStudyUICards = true
                        } else {
                            let staleURL = staleSegs.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                            if SyncPathSanitizer.isStrictlyInsideRoot(staleURL, rootComponents: rootComponents),
                               Self.isSupportedDocumentFile(staleFileName),
                               fm.fileExists(atPath: staleURL.path) {
                                try? fm.removeItem(at: staleURL)
                                removed += 1
                            }
                        }
                    }
                    cache.removeValue(forKey: stalePath)
                }

                if let preScanStartToken, !preScanStartToken.isEmpty {
                    UserDefaults.standard.set(preScanStartToken, forKey: tokenKey)
                }
            }

            saveSyncCache(cache)
            saveFolderState(folderState)
            if didUpdateStudyUICards {
                UserDefaults.standard.set(studyUIModTimes, forKey: Self.studyUICardModifiedDefaultsKey)
                await StudyUICardStore.shared.reloadLocalCatalogAsync(mountedRootURL: workspaceStore.mountedFolderURL)
                NotificationCenter.default.post(name: .studyUICardsDidUpdate, object: nil)
            }

            // Upload changed layered ink packages; preview PDF is only flattened on manual full sync when opted in
            let includePreviewPDF = isManual && UserDefaults.standard.bool(forKey: Self.previewPDFOnManualSyncKey)
            let pdfNodes = collectPDFNodes(from: workspaceStore.rootNodes)
            var uploadedDocs = 0, uploadedFiles = 0, failedUploads = 0
            var usedRootFallback = folderState.uploadFolderUsesDriveRoot
            var createdRootFallback = false
            var uploadFolderID = folderState.uploadFolderID

            for node in pdfNodes {
                let normRelPath = node.relativePath.precomposedStringWithCanonicalMapping
                let normName = node.name.precomposedStringWithCanonicalMapping
                guard let package = await DrawingStore.shared.exportLayeredInkPackageAsync(
                    documentKey: node.logicalKey,
                    sourcePDFURL: node.url,
                    relativePath: normRelPath,
                    docBaseName: normName,
                    onlyChangedSinceLastUpload: true
                ) else {
                    continue
                }

                do {
                    if uploadFolderID == nil {
                        setStatus("正在准备「\(Self.uploadFolderName)」回传目录…")
                        let resolved = try await ensureUploadFolder(
                            underRootID: rootFolderID,
                            accessToken: accessToken,
                            refreshToken: refresh,
                            folderState: &folderState
                        )
                        uploadFolderID = resolved.folderID
                        usedRootFallback = resolved.usedDriveRootFallback
                        if resolved.createdAppOwnedAtRoot { createdRootFallback = true }
                    }
                    guard let targetID = uploadFolderID else { continue }

                    do {
                        uploadedFiles += try await uploadInkPackage(
                            package,
                            node: node,
                            underUploadFolderID: targetID,
                            accessToken: accessToken,
                            authService: authService,
                            includePreviewPDF: includePreviewPDF,
                            folderState: &folderState,
                            silent: silent
                        )
                        uploadedDocs += 1
                    } catch let err as GoogleDriveSyncError {
                        switch err {
                        case .forbidden, .notFound:
                            guard !createdRootFallback else { throw err }
                            folderState.uploadFolderID = nil
                            folderState.uploadFolderUsesDriveRoot = false
                            let fallback = try await api.createFolder(
                                named: Self.uploadFolderName,
                                parentID: nil,
                                accessToken: accessToken,
                                refreshToken: refresh
                            )
                            folderState.uploadFolderID = fallback.id
                            folderState.uploadFolderUsesDriveRoot = true
                            saveFolderState(folderState)
                            uploadFolderID = fallback.id
                            usedRootFallback = true
                            createdRootFallback = true
                            uploadedFiles += try await uploadInkPackage(
                                package,
                                node: node,
                                underUploadFolderID: fallback.id,
                                accessToken: accessToken,
                                authService: authService,
                                includePreviewPDF: includePreviewPDF,
                                folderState: &folderState,
                                forceRefreshFolders: true,
                                silent: silent
                            )
                            uploadedDocs += 1
                        default:
                            throw err
                        }
                    }
                } catch GoogleDriveSyncError.unauthorized {
                    throw GoogleDriveSyncError.unauthorized
                } catch GoogleDriveAuthError.sessionExpired {
                    throw GoogleDriveAuthError.sessionExpired
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failedUploads += 1
                }
            }

            docFolderByID = Dictionary(uniqueKeysWithValues: folderState.docFolderIDs.map { ($0.value, $0.key) })
            saveFolderState(folderState)

            if added > 0 || updated > 0 || moved > 0 || removed > 0 || !didRunDeltaFastPath {
                workspaceStore.rescanWorkspace()
            }
            let now = Date()
            lastSyncAt = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncDefaultsKey)
            let elapsed = Date().timeIntervalSince(startTime)
            lastSyncDurationSeconds = elapsed
            if !silent {
                let modeTag = didRunDeltaFastPath ? "增量" : "全量"
                let fallbackNote = usedRootFallback ? "（回传至云端根目录）" : ""
                let dlFailNote = failedDownloads > 0 ? "，下载失败 \(failedDownloads) 份" : ""
                let upFailNote = failedUploads > 0 ? "，回传失败 \(failedUploads) 份" : ""
                statusMessage = String(
                    format: "%@同步完成：新增 %d / 更新 %d / 移动 %d / 跳过 %d / 清理 %d，回传批注 %d 份（%d 文件）%@%@%@（%.1fs）",
                    modeTag, added, updated, moved, skipped, removed, uploadedDocs, uploadedFiles, dlFailNote, upFailNote, fallbackNote, elapsed
                )
            }
        } catch {
            if silent {
                print("[GoogleDriveSync] Silent sync error: \(error.localizedDescription)")
            } else {
                errorMessage = "Google Drive 同步失败：\(error.localizedDescription)"
                statusMessage = nil
            }
        }
    }

    private func downloadPendingItems(
        _ pendingDownloads: [PendingDownloadItem],
        accessToken: inout String,
        authService: GoogleDriveAuthService,
        silent: Bool,
        cache: inout [String: CachedDriveFile],
        pathByFileID: inout [String: String],
        studyUIModTimes: inout [String: String],
        didUpdateStudyUICards: inout Bool
    ) async throws -> (added: Int, updated: Int, failed: Int) {
        guard !pendingDownloads.isEmpty else { return (0, 0, 0) }
        var added = 0, updated = 0, failed = 0
        var cursor = 0
        var completed = 0

        while cursor < pendingDownloads.count {
            let end = min(cursor + Self.maxConcurrentDownloads, pendingDownloads.count)
            let batch = Array(pendingDownloads[cursor..<end])
            cursor = end
            if !silent {
                statusMessage = "正在下载（\(completed + 1)–\(end)/\(pendingDownloads.count)）…"
            }

            let tokenSnap = accessToken
            let apiClient = api
            let batchResults = await withTaskGroup(of: (String, CachedDriveFile?, Bool, Bool, Error?).self) { group in
                for task in batch {
                    group.addTask {
                        do {
                            let data = try await apiClient.downloadFileDataWithRetry(
                                fileID: task.item.metadata.id,
                                expectedSize: task.item.metadata.size.flatMap(Int.init),
                                context: task.relPath,
                                accessToken: tokenSnap
                            )
                            if task.isCard {
                                guard StudyUIParser.validate(data: data) != nil else {
                                    return (task.relPath, nil, task.isUpdate, false, nil)
                                }
                            }
                            try SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: task.destURL)
                            if task.isCard, let mirrorURL = task.mirrorURL, mirrorURL != task.destURL {
                                try? SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: mirrorURL)
                            }
                            let entry = CachedDriveFile(
                                fileID: task.item.metadata.id,
                                md5Checksum: task.item.metadata.md5Checksum,
                                modifiedTime: task.item.metadata.modifiedTime,
                                size: task.item.metadata.size
                            )
                            return (task.relPath, entry, task.isUpdate, task.isCard, nil)
                        } catch {
                            return (task.relPath, nil, task.isUpdate, task.isCard, error)
                        }
                    }
                }
                var collected: [(String, CachedDriveFile?, Bool, Bool, Error?)] = []
                for await res in group { collected.append(res) }
                return collected
            }

            for (relPath, entry, isUpdate, isCard, err) in batchResults {
                completed += 1
                if let err {
                    if case GoogleDriveSyncError.unauthorized = err,
                       let retryTask = batch.first(where: { $0.relPath == relPath }) {
                        accessToken = try await authService.forceRefreshAccessToken()
                        do {
                            let data = try await api.downloadFileDataWithRetry(
                                fileID: retryTask.item.metadata.id,
                                expectedSize: retryTask.item.metadata.size.flatMap(Int.init),
                                context: relPath,
                                accessToken: accessToken
                            )
                            if retryTask.isCard {
                                guard StudyUIParser.validate(data: data) != nil else { continue }
                            }
                            try SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: retryTask.destURL)
                            if retryTask.isCard, let mirrorURL = retryTask.mirrorURL, mirrorURL != retryTask.destURL {
                                try? SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: mirrorURL)
                            }
                            let refreshedEntry = CachedDriveFile(
                                fileID: retryTask.item.metadata.id,
                                md5Checksum: retryTask.item.metadata.md5Checksum,
                                modifiedTime: retryTask.item.metadata.modifiedTime,
                                size: retryTask.item.metadata.size
                            )
                            cache[relPath] = refreshedEntry
                            pathByFileID[refreshedEntry.fileID] = relPath
                            if retryTask.isCard {
                                if let mod = retryTask.item.metadata.modifiedTime, !mod.isEmpty {
                                    studyUIModTimes[refreshedEntry.fileID] = mod
                                }
                                didUpdateStudyUICards = true
                            }
                            if retryTask.isUpdate { updated += 1 } else { added += 1 }
                            continue
                        } catch GoogleDriveSyncError.unauthorized {
                            throw GoogleDriveSyncError.unauthorized
                        } catch {
                            failed += 1
                            continue
                        }
                    } else if err is CancellationError {
                        throw CancellationError()
                    }
                    failed += 1
                } else if let entry {
                    cache[relPath] = entry
                    pathByFileID[entry.fileID] = relPath
                    if isCard {
                        if let mod = entry.modifiedTime, !mod.isEmpty {
                            studyUIModTimes[entry.fileID] = mod
                        }
                        didUpdateStudyUICards = true
                    }
                    if isUpdate { updated += 1 } else { added += 1 }
                }
            }
        }

        return (added, updated, failed)
    }

    // MARK: - Single-Document Priority Ink Upload (Coalesced)

    enum SingleDocUploadOutcome: Sendable {
        case uploaded, skipped, failed, timedOut
    }

    @discardableResult
    func uploadSingleDocumentInk(
        for node: DocumentNode,
        authService: GoogleDriveAuthService,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil
    ) async -> Bool {
        await uploadSingleDocumentInkDetailed(
            for: node,
            authService: authService,
            targetPageIndices: targetPageIndices,
            targetNotebookIndices: targetNotebookIndices
        ) == .uploaded
    }

    func uploadSingleDocumentInkWithTimeout(
        for node: DocumentNode,
        authService: GoogleDriveAuthService,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil,
        timeoutSeconds: Double = 5.0
    ) async -> SingleDocUploadOutcome {
        guard authService.isSignedIn, node.kind == .pdf else { return .skipped }
        let clamped = max(1.0, timeoutSeconds)
        final class ResumeGate { var hasResumed = false }
        let gate = ResumeGate()
        return await withCheckedContinuation { continuation in
            let uploadTask = Task { @MainActor in
                let result = await self.uploadSingleDocumentInkDetailed(
                    for: node,
                    authService: authService,
                    targetPageIndices: targetPageIndices,
                    targetNotebookIndices: targetNotebookIndices
                )
                guard !gate.hasResumed else { return }
                gate.hasResumed = true
                continuation.resume(returning: result)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                guard !gate.hasResumed else { return }
                gate.hasResumed = true
                _ = uploadTask
                continuation.resume(returning: .timedOut)
            }
        }
    }

    private func uploadSingleDocumentInkDetailed(
        for node: DocumentNode,
        authService: GoogleDriveAuthService,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil
    ) async -> SingleDocUploadOutcome {
        guard authService.isSignedIn, node.kind == .pdf else { return .skipped }
        return await uploadCoalescer.enqueue(
            documentKey: node.logicalKey,
            pages: targetPageIndices,
            notebooks: targetNotebookIndices,
            runner: { @Sendable [weak self] mergedPages, mergedNotebooks in
                guard let self else { return .skipped }
                return await self.performSingleDocumentInkUpload(
                    for: node,
                    authService: authService,
                    targetPageIndices: mergedPages,
                    targetNotebookIndices: mergedNotebooks
                )
            }
        )
    }

    private func performSingleDocumentInkUpload(
        for node: DocumentNode,
        authService: GoogleDriveAuthService,
        targetPageIndices: Set<Int>?,
        targetNotebookIndices: Set<Int>?
    ) async -> SingleDocUploadOutcome {
        guard authService.isSignedIn, node.kind == .pdf else { return .skipped }
        let normRelPath = node.relativePath.precomposedStringWithCanonicalMapping
        let normName = node.name.precomposedStringWithCanonicalMapping
        guard let package = await DrawingStore.shared.exportLayeredInkPackageAsync(
            documentKey: node.logicalKey,
            sourcePDFURL: node.url,
            relativePath: normRelPath,
            docBaseName: normName,
            onlyChangedSinceLastUpload: true,
            targetPageIndices: targetPageIndices,
            targetNotebookIndices: targetNotebookIndices
        ) else {
            return .skipped
        }

        uploadingDocumentPaths.insert(normRelPath)
        defer { uploadingDocumentPaths.remove(normRelPath) }

        var folderState = loadFolderState()
        do {
            let accessToken = try await authService.validAccessToken()
            let refresh = makeRefreshClosure(authService: authService)
            let rootFolderID = effectiveRootFolderID()
            guard !rootFolderID.isEmpty else {
                throw GoogleDriveSyncError.rootFolderNotSelected
            }
            let resolved = try await ensureUploadFolder(
                underRootID: rootFolderID,
                accessToken: accessToken,
                refreshToken: refresh,
                folderState: &folderState
            )
            do {
                // Realtime single-doc uploads never flatten `_preview.pdf`
                _ = try await uploadInkPackage(
                    package,
                    node: node,
                    underUploadFolderID: resolved.folderID,
                    accessToken: accessToken,
                    authService: authService,
                    includePreviewPDF: false,
                    folderState: &folderState,
                    silent: true
                )
            } catch GoogleDriveSyncError.forbidden, GoogleDriveSyncError.notFound {
                folderState.uploadFolderID = nil
                folderState.uploadFolderUsesDriveRoot = false
                let fallback = try await api.createFolder(
                    named: Self.uploadFolderName,
                    parentID: nil,
                    accessToken: accessToken,
                    refreshToken: refresh
                )
                folderState.uploadFolderID = fallback.id
                folderState.uploadFolderUsesDriveRoot = true
                saveFolderState(folderState)
                _ = try await uploadInkPackage(
                    package,
                    node: node,
                    underUploadFolderID: fallback.id,
                    accessToken: accessToken,
                    authService: authService,
                    includePreviewPDF: false,
                    folderState: &folderState,
                    forceRefreshFolders: true,
                    silent: true
                )
            }
            saveFolderState(folderState)
            OfflineUploadQueue.shared.markUploaded(
                relativePath: normRelPath,
                pageIndices: targetPageIndices,
                notebookIndices: targetNotebookIndices
            )
            return .uploaded
        } catch {
            saveFolderState(folderState)
            OfflineUploadQueue.shared.enqueue(
                relativePath: normRelPath,
                pageIndices: targetPageIndices,
                notebookIndices: targetNotebookIndices
            )
            return .failed
        }
    }

    // MARK: - StudyUI Hot-Update & Offline Queue Drain

    func refreshStudyUICards(authService: GoogleDriveAuthService) async throws -> Int {
        guard authService.isSignedIn else { return 0 }
        let token = try await authService.validAccessToken()
        let refresh = makeRefreshClosure(authService: authService)
        let files = try await api.listFiles(
            query: "name contains '.studyui.json' and trashed = false",
            pageSize: 100,
            accessToken: token,
            refreshToken: refresh
        )

        let cacheDir = StudyUICardStore.cacheDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        let cacheComponents = SyncPathSanitizer.normalizedPathComponents(for: cacheDir)
        var knownModified = (UserDefaults.standard.dictionary(forKey: Self.studyUICardModifiedDefaultsKey) as? [String: String]) ?? [:]
        var updatedCount = 0

        for file in files where file.trashed != true {
            let safeName = file.name.precomposedStringWithCanonicalMapping
            guard Self.isStudyUICardFile(safeName) else { continue }
            let targetURL = cacheDir.appendingPathComponent(safeName)
            guard SyncPathSanitizer.isStrictlyInsideRoot(targetURL, rootComponents: cacheComponents) else { continue }
            let remoteModified = file.modifiedTime ?? ""

            if !remoteModified.isEmpty,
               knownModified[file.id] == remoteModified,
               FileManager.default.fileExists(atPath: targetURL.path) {
                continue
            }

            let data = try await api.downloadFileDataWithRetry(
                fileID: file.id,
                context: safeName,
                accessToken: token,
                refreshToken: refresh
            )
            guard StudyUIParser.validate(data: data) != nil else { continue }
            try SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: targetURL)
            if !remoteModified.isEmpty { knownModified[file.id] = remoteModified }
            updatedCount += 1
        }

        UserDefaults.standard.set(knownModified, forKey: Self.studyUICardModifiedDefaultsKey)
        if updatedCount > 0 {
            NotificationCenter.default.post(name: .studyUICardsDidUpdate, object: nil)
        }
        return updatedCount
    }

    func drainOfflineQueue(authService: GoogleDriveAuthService, workspaceStore: WorkspaceStore) async {
        await drainOfflineQueue(authService: authService, workspaceStore: workspaceStore, silent: true)
    }

    private func drainOfflineQueue(
        authService: GoogleDriveAuthService,
        workspaceStore: WorkspaceStore,
        silent: Bool
    ) async {
        guard authService.isSignedIn, !isSyncing, !OfflineUploadQueue.shared.isEmpty else { return }
        if silent { isBackgroundSyncing = true }
        defer { if silent { isBackgroundSyncing = false } }

        func findNode(relativePath: String, in nodes: [DocumentNode]) -> DocumentNode? {
            for node in nodes {
                if !node.isDirectory && node.relativePath.precomposedStringWithCanonicalMapping == relativePath {
                    return node
                }
                if let children = node.children, let found = findNode(relativePath: relativePath, in: children) {
                    return found
                }
            }
            return nil
        }

        for entry in OfflineUploadQueue.shared.pendingEntries() {
            guard let node = findNode(relativePath: entry.relativePath, in: workspaceStore.rootNodes),
                  node.kind == .pdf else { continue }
            let pages: Set<Int>? = entry.pageIndices.isEmpty ? nil : Set(entry.pageIndices)
            let notebooks: Set<Int>? = entry.notebookIndices.isEmpty ? nil : Set(entry.notebookIndices)
            let outcome = await uploadSingleDocumentInkDetailed(
                for: node,
                authService: authService,
                targetPageIndices: pages,
                targetNotebookIndices: notebooks
            )
            if outcome == .skipped {
                OfflineUploadQueue.shared.markUploaded(
                    relativePath: entry.relativePath,
                    pageIndices: pages,
                    notebookIndices: notebooks
                )
            }
        }
    }

    // MARK: - Package Upload (Fast-Path PATCH, Base-MD5 Conflict Check & CRDT Union Merge)

    private func uploadInkPackage(
        _ package: LayeredInkPackage,
        node: DocumentNode,
        underUploadFolderID targetFolderID: String,
        accessToken: String,
        authService: GoogleDriveAuthService,
        includePreviewPDF: Bool,
        folderState: inout SyncFolderState,
        forceRefreshFolders: Bool = false,
        silent: Bool = false
    ) async throws -> Int {
        let refresh = makeRefreshClosure(authService: authService)
        let normDocFolder = package.docBaseName.precomposedStringWithCanonicalMapping

        let docFolderID: String
        let usedCachedFolder: Bool
        var existingIDByName: [String: String] = [:]
        var existingMetaByName: [String: DriveFileMetadata] = [:]

        if !forceRefreshFolders, let cachedDocID = folderState.docFolderIDs[normDocFolder], !cachedDocID.isEmpty {
            docFolderID = cachedDocID
            usedCachedFolder = true
        } else {
            docFolderID = try await api.ensureSubfolder(
                named: normDocFolder,
                parentID: targetFolderID,
                accessToken: accessToken,
                refreshToken: refresh
            )
            folderState.docFolderIDs[normDocFolder] = docFolderID
            usedCachedFolder = false

            let existingChildren = try await api.listFiles(
                query: "'\(GoogleDriveAPIClient.escapeQueryValue(docFolderID))' in parents and trashed = false",
                pageSize: 1000,
                accessToken: accessToken,
                refreshToken: refresh
            )
            for child in existingChildren where child.trashed != true {
                let norm = child.name.precomposedStringWithCanonicalMapping
                existingIDByName[norm] = child.id
                existingMetaByName[norm] = child
                folderState.artifacts[Self.artifactKey(docFolder: normDocFolder, fileName: norm)] = CachedArtifactMeta(
                    fileID: child.id,
                    remoteMD5: child.md5Checksum,
                    modifiedTime: child.modifiedTime
                )
            }
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())

        let metaFileName = "\(package.docId).meta.json".precomposedStringWithCanonicalMapping
        var artifacts: [UploadArtifactPlan] = []
        var metaUpload: (name: String, data: Data, mimeType: String, hash: String, md5: String, existingID: String?)?

        for file in package.files {
            let normName = file.fileName.precomposedStringWithCanonicalMapping
            let hash = SyncPathSanitizer.sha256Hex(of: file.data)
            let localMD5 = SyncPathSanitizer.md5Hex(of: file.data)
            let record = DrawingStore.shared.uploadedInkRecord(documentKey: node.logicalKey, fileName: normName)
            let cachedArtifact = folderState.artifacts[Self.artifactKey(docFolder: normDocFolder, fileName: normName)]

            let existingID = usedCachedFolder
                ? (record?.remoteFileID ?? cachedArtifact?.fileID)
                : existingIDByName[normName]

            if normName == metaFileName {
                metaUpload = (normName, file.data, file.mimeType, hash, localMD5, existingID)
                continue
            }
            if DrawingStore.shared.hasUploadedInkMatch(documentKey: node.logicalKey, fileName: normName, sha256: hash, byteCount: file.data.count) {
                continue
            }

            var uploadName = normName
            var uploadData = file.data
            var uploadHash = hash
            var uploadMD5 = localMD5
            var targetFileID = existingID
            let isDrawing = normName.lowercased().hasSuffix(".drawing")

            if isDrawing, let remoteID = existingID {
                let remoteMD5 = existingMetaByName[normName]?.md5Checksum ?? cachedArtifact?.remoteMD5
                if Self.shouldCreateConflictCopy(
                    localMD5: localMD5,
                    remoteMD5: remoteMD5,
                    lastUploadedMD5: record?.lastUploadedMD5
                ) {
                    let resolution = try await resolveDrawingConflict(
                        docId: package.docId,
                        documentKey: node.logicalKey,
                        fileName: normName,
                        localData: file.data,
                        remoteFileID: remoteID,
                        stamp: stamp,
                        accessToken: accessToken,
                        refreshToken: refresh
                    )
                    switch resolution {
                    case .merged(let mergedData, let mergedHash, let mergedMD5):
                        uploadData = mergedData
                        uploadHash = mergedHash
                        uploadMD5 = mergedMD5
                    case .conflictCopy(let conflictFileName):
                        uploadName = conflictFileName
                        targetFileID = nil
                    }
                }
            }

            artifacts.append(UploadArtifactPlan(
                name: normName,
                uploadName: uploadName,
                data: uploadData,
                mimeType: file.mimeType,
                hash: uploadHash,
                md5: uploadMD5,
                existingID: targetFileID,
                isDrawing: isDrawing
            ))
        }

        var tempPreviewURL: URL?
        if includePreviewPDF,
           let tempURL = await DrawingStore.shared.flattenAnnotatedPDFAsync(documentKey: node.logicalKey, sourcePDFURL: node.url) {
            tempPreviewURL = tempURL
            let previewName = "\(normDocFolder)_preview.pdf".precomposedStringWithCanonicalMapping
            if let pdfData = try? Data(contentsOf: tempURL) {
                let pdfHash = SyncPathSanitizer.sha256Hex(of: pdfData)
                let pdfMD5 = SyncPathSanitizer.md5Hex(of: pdfData)
                if !DrawingStore.shared.hasUploadedInkMatch(documentKey: node.logicalKey, fileName: previewName, sha256: pdfHash, byteCount: pdfData.count) {
                    let previewRecord = DrawingStore.shared.uploadedInkRecord(documentKey: node.logicalKey, fileName: previewName)
                    let cachedPreview = folderState.artifacts[Self.artifactKey(docFolder: normDocFolder, fileName: previewName)]
                    let existingPreviewID = usedCachedFolder
                        ? (previewRecord?.remoteFileID ?? cachedPreview?.fileID)
                        : existingIDByName[previewName]
                    artifacts.append(UploadArtifactPlan(
                        name: previewName,
                        uploadName: previewName,
                        data: pdfData,
                        mimeType: "application/pdf",
                        hash: pdfHash,
                        md5: pdfMD5,
                        existingID: existingPreviewID,
                        isDrawing: false
                    ))
                }
            }
        }
        defer { if let tempPreviewURL { try? FileManager.default.removeItem(at: tempPreviewURL) } }

        var uploadedCount = 0
        let total = artifacts.count + (metaUpload != nil ? 1 : 0)
        var failedArtifacts: [(logicalName: String, uploadedName: String, error: Error)] = []
        let apiClient = api

        if !artifacts.isEmpty {
            await withTaskGroup(of: UploadArtifactResult.self) { group in
                var nextIdx = 0
                func enqueueNext() {
                    guard nextIdx < artifacts.count else { return }
                    let entry = artifacts[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        do {
                            let meta = try await apiClient.upsertFileWithRetry(
                                name: entry.uploadName,
                                parentID: docFolderID,
                                existingFileID: entry.existingID,
                                data: entry.data,
                                mimeType: entry.mimeType,
                                accessToken: accessToken,
                                refreshToken: refresh
                            )
                            return UploadArtifactResult(
                                logicalName: entry.name,
                                uploadedName: entry.uploadName,
                                hash: entry.hash,
                                byteCount: entry.data.count,
                                localMD5: entry.md5,
                                remoteMeta: meta,
                                error: nil
                            )
                        } catch GoogleDriveSyncError.conflict {
                            let safeConflict = Self.conflictName(for: entry.name, stamp: stamp)
                            do {
                                let meta = try await apiClient.upsertFileWithRetry(
                                    name: safeConflict,
                                    parentID: docFolderID,
                                    existingFileID: nil,
                                    data: entry.data,
                                    mimeType: entry.mimeType,
                                    accessToken: accessToken,
                                    refreshToken: refresh
                                )
                                return UploadArtifactResult(
                                    logicalName: entry.name,
                                    uploadedName: safeConflict,
                                    hash: entry.hash,
                                    byteCount: entry.data.count,
                                    localMD5: entry.md5,
                                    remoteMeta: meta,
                                    error: nil
                                )
                            } catch {
                                return UploadArtifactResult(
                                    logicalName: entry.name,
                                    uploadedName: safeConflict,
                                    hash: entry.hash,
                                    byteCount: entry.data.count,
                                    localMD5: entry.md5,
                                    remoteMeta: nil,
                                    error: error
                                )
                            }
                        } catch {
                            return UploadArtifactResult(
                                logicalName: entry.name,
                                uploadedName: entry.uploadName,
                                hash: entry.hash,
                                byteCount: entry.data.count,
                                localMD5: entry.md5,
                                remoteMeta: nil,
                                error: error
                            )
                        }
                    }
                }

                for _ in 0..<min(Self.maxConcurrentUploads, artifacts.count) { enqueueNext() }
                var done = 0
                while let result = await group.next() {
                    done += 1
                    if !silent {
                        statusMessage = "正在并发回传（\(done)/\(total)）：\(normDocFolder)"
                    }
                    if let err = result.error {
                        failedArtifacts.append((result.logicalName, result.uploadedName, err))
                    } else if let remoteMeta = result.remoteMeta {
                        let confirmedMD5 = remoteMeta.md5Checksum ?? result.localMD5
                        folderState.artifacts[Self.artifactKey(docFolder: normDocFolder, fileName: result.uploadedName)] = CachedArtifactMeta(
                            fileID: remoteMeta.id,
                            remoteMD5: confirmedMD5,
                            modifiedTime: remoteMeta.modifiedTime
                        )
                        DrawingStore.shared.markInkFileUploaded(
                            documentKey: node.logicalKey,
                            fileName: result.uploadedName,
                            sha256: result.hash,
                            byteCount: result.byteCount,
                            lastUploadedMD5: confirmedMD5,
                            remoteFileID: remoteMeta.id
                        )
                        uploadedCount += 1
                    }
                    enqueueNext()
                }
            }
        }

        if !failedArtifacts.isEmpty {
            var sawNotFound = false
            for (logicalName, _, err) in failedArtifacts {
                if case GoogleDriveSyncError.unauthorized = err { throw GoogleDriveSyncError.unauthorized }
                if err is CancellationError { throw CancellationError() }
                if case GoogleDriveSyncError.notFound = err {
                    sawNotFound = true
                    folderState.artifacts.removeValue(forKey: Self.artifactKey(docFolder: normDocFolder, fileName: logicalName))
                    if let existingRecord = DrawingStore.shared.uploadedInkRecord(documentKey: node.logicalKey, fileName: logicalName) {
                        DrawingStore.shared.markInkFileUploaded(
                            documentKey: node.logicalKey,
                            fileName: logicalName,
                            sha256: existingRecord.sha256,
                            byteCount: existingRecord.byteCount,
                            sourceModifiedAt: existingRecord.sourceModifiedAt,
                            lastUploadedMD5: existingRecord.lastUploadedMD5,
                            remoteFileID: nil
                        )
                    }
                }
            }
            if sawNotFound && usedCachedFolder && !forceRefreshFolders {
                folderState.docFolderIDs.removeValue(forKey: normDocFolder)
                return try await uploadInkPackage(
                    package,
                    node: node,
                    underUploadFolderID: targetFolderID,
                    accessToken: accessToken,
                    authService: authService,
                    includePreviewPDF: includePreviewPDF,
                    folderState: &folderState,
                    forceRefreshFolders: true,
                    silent: silent
                )
            }
            throw GoogleDriveSyncError.partialUploadFailure(normDocFolder, failedArtifacts.map(\.uploadedName).sorted())
        }

        if let meta = metaUpload {
            if !silent {
                statusMessage = "正在提交索引（\(total)/\(total)）：\(normDocFolder)"
            }
            do {
                let uploadedMeta = try await api.upsertFileWithRetry(
                    name: meta.name,
                    parentID: docFolderID,
                    existingFileID: meta.existingID,
                    data: meta.data,
                    mimeType: meta.mimeType,
                    accessToken: accessToken,
                    refreshToken: refresh
                )
                let confirmedMD5 = uploadedMeta.md5Checksum ?? meta.md5
                folderState.artifacts[Self.artifactKey(docFolder: normDocFolder, fileName: meta.name)] = CachedArtifactMeta(
                    fileID: uploadedMeta.id,
                    remoteMD5: confirmedMD5,
                    modifiedTime: uploadedMeta.modifiedTime
                )
                DrawingStore.shared.markInkFileUploaded(
                    documentKey: node.logicalKey,
                    fileName: meta.name,
                    sha256: meta.hash,
                    byteCount: meta.data.count,
                    lastUploadedMD5: confirmedMD5,
                    remoteFileID: uploadedMeta.id
                )
            } catch GoogleDriveSyncError.notFound {
                folderState.artifacts.removeValue(forKey: Self.artifactKey(docFolder: normDocFolder, fileName: meta.name))
                if let existingRecord = DrawingStore.shared.uploadedInkRecord(documentKey: node.logicalKey, fileName: meta.name) {
                    DrawingStore.shared.markInkFileUploaded(
                        documentKey: node.logicalKey,
                        fileName: meta.name,
                        sha256: existingRecord.sha256,
                        byteCount: existingRecord.byteCount,
                        sourceModifiedAt: existingRecord.sourceModifiedAt,
                        lastUploadedMD5: existingRecord.lastUploadedMD5,
                        remoteFileID: nil
                    )
                }
                if usedCachedFolder && !forceRefreshFolders {
                    folderState.docFolderIDs.removeValue(forKey: normDocFolder)
                    return try await uploadInkPackage(
                        package,
                        node: node,
                        underUploadFolderID: targetFolderID,
                        accessToken: accessToken,
                        authService: authService,
                        includePreviewPDF: includePreviewPDF,
                        folderState: &folderState,
                        forceRefreshFolders: true,
                        silent: silent
                    )
                }
                throw GoogleDriveSyncError.notFound(meta.name)
            }
            if !package.metaSignatureHash.isEmpty {
                DrawingStore.shared.markInkFileUploaded(
                    documentKey: node.logicalKey,
                    fileName: "\(metaFileName).sig",
                    sha256: package.metaSignatureHash,
                    byteCount: package.metaSignatureByteCount
                )
            }
            uploadedCount += 1
        }

        return uploadedCount
    }

    private func resolveDrawingConflict(
        docId: String,
        documentKey: String,
        fileName: String,
        localData: Data,
        remoteFileID: String,
        stamp: String,
        accessToken: String,
        refreshToken: @escaping @Sendable () async throws -> String
    ) async throws -> ConflictResolution {
        let remoteData: Data
        do {
            remoteData = try await api.downloadFileDataWithRetry(
                fileID: remoteFileID,
                context: fileName,
                accessToken: accessToken,
                refreshToken: refreshToken
            )
        } catch GoogleDriveSyncError.unauthorized {
            throw GoogleDriveSyncError.unauthorized
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .conflictCopy(uploadName: Self.conflictName(for: fileName, stamp: stamp))
        }

        guard let remoteDoc = StudyInkCodec.decodeStrict(remoteData),
              let localDoc = StudyInkCodec.decodeStrict(localData) else {
            return .conflictCopy(uploadName: Self.conflictName(for: fileName, stamp: stamp))
        }

        let merged = StudyInkMerger.merge(local: localDoc, remote: remoteDoc)
        saveMergedInkDocument(merged, docId: docId, documentKey: documentKey, fileName: fileName)
        let mergedData = StudyInkCodec.encode(merged)
        return .merged(
            data: mergedData,
            hash: SyncPathSanitizer.sha256Hex(of: mergedData),
            md5: SyncPathSanitizer.md5Hex(of: mergedData)
        )
    }

    private func saveMergedInkDocument(
        _ doc: StudyInkDocument,
        docId: String,
        documentKey: String,
        fileName: String
    ) {
        guard fileName.lowercased().hasSuffix(".drawing") else { return }
        let stem = String(fileName.dropLast(".drawing".count))
        let prefix = "\(docId)_"
        guard stem.hasPrefix(prefix) else { return }
        let suffix = String(stem.dropFirst(prefix.count))

        if suffix.hasPrefix("notebook_p"), let pageIndex = Int(suffix.dropFirst("notebook_p".count)) {
            DrawingStore.shared.saveNotebookInkDocument(doc, documentKey: documentKey, pageIndex: pageIndex)
        } else if suffix.hasPrefix("margin_p") {
            let parts = suffix.dropFirst("margin_p".count).split(separator: "_", maxSplits: 1)
            if let first = parts.first, let pageIndex = Int(first) {
                let subpageIndex = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
                DrawingStore.shared.saveMarginInkDocument(doc, documentKey: documentKey, pageIndex: pageIndex, subpageIndex: subpageIndex)
            }
        } else if suffix.hasPrefix("scratch_") {
            let scratchID = String(suffix.dropFirst("scratch_".count))
            if !scratchID.isEmpty {
                DrawingStore.shared.saveScratchInkDocument(doc, documentKey: documentKey, scratchID: scratchID)
            }
        } else if suffix.hasPrefix("p"), let pageIndex = Int(suffix.dropFirst(1)) {
            DrawingStore.shared.saveInkDocument(doc, documentKey: documentKey, pageIndex: pageIndex)
        }
    }

    // MARK: - Helpers

    private func collectRemoteFilesFlat(
        rootFolderID: String,
        accessToken: String,
        refreshToken: @escaping @Sendable () async throws -> String
    ) async throws -> [RemoteSyncItem] {
        let fMime = GoogleDriveAPIClient.folderMimeType
        let query = "trashed = false and (mimeType = '\(fMime)' or mimeType = 'application/pdf' or name contains '.html' or name contains '.htm' or name contains '.md' or name contains '.tex' or name contains '.studyui.json')"
        let allEntries = try await api.listFiles(
            query: query,
            pageSize: 1000,
            accessToken: accessToken,
            refreshToken: refreshToken
        )

        var childrenByParent: [String: [DriveFileMetadata]] = [:]
        for entry in allEntries where entry.trashed != true {
            guard let parents = entry.parents else { continue }
            for parentID in parents { childrenByParent[parentID, default: []].append(entry) }
        }

        var results: [RemoteSyncItem] = []
        var visited: Set<String> = [rootFolderID]

        func walk(folderID: String, parentSegments: [String], depth: Int) {
            guard depth <= Self.maxRecursionDepth, let children = childrenByParent[folderID] else { return }
            for entry in children {
                let normName = entry.name.precomposedStringWithCanonicalMapping
                if normName.hasPrefix(".") { continue }
                if entry.mimeType == fMime {
                    guard !Self.shouldExcludeFolder(named: normName), visited.insert(entry.id).inserted else { continue }
                    walk(folderID: entry.id, parentSegments: parentSegments + [normName], depth: depth + 1)
                } else {
                    if let mime = entry.mimeType, mime.hasPrefix("application/vnd.google-apps.") { continue }
                    guard Self.isSupportedDocumentFile(normName) || Self.isStudyUICardFile(normName) else { continue }
                    let segments = parentSegments + [normName]
                    results.append(RemoteSyncItem(
                        relativePath: segments.joined(separator: "/").precomposedStringWithCanonicalMapping,
                        segments: segments,
                        metadata: entry
                    ))
                }
            }
        }

        walk(folderID: rootFolderID, parentSegments: [], depth: 0)
        return results
    }

    private func ensureUploadFolder(
        underRootID rootFolderID: String,
        accessToken: String,
        refreshToken: @escaping @Sendable () async throws -> String,
        folderState: inout SyncFolderState,
        forceRefresh: Bool = false
    ) async throws -> (folderID: String, usedDriveRootFallback: Bool, createdAppOwnedAtRoot: Bool) {
        if !forceRefresh, let cachedID = folderState.uploadFolderID, !cachedID.isEmpty {
            return (cachedID, folderState.uploadFolderUsesDriveRoot, false)
        }
        if let existing = try await api.findFolder(named: Self.uploadFolderName, parentID: rootFolderID, accessToken: accessToken, refreshToken: refreshToken) {
            folderState.uploadFolderID = existing.id
            folderState.uploadFolderUsesDriveRoot = false
            saveFolderState(folderState)
            return (existing.id, false, false)
        }
        do {
            let created = try await api.createFolder(named: Self.uploadFolderName, parentID: rootFolderID, accessToken: accessToken, refreshToken: refreshToken)
            folderState.uploadFolderID = created.id
            folderState.uploadFolderUsesDriveRoot = false
            saveFolderState(folderState)
            return (created.id, false, false)
        } catch GoogleDriveSyncError.forbidden, GoogleDriveSyncError.notFound {
            if let rootExisting = try await api.findFolder(named: Self.uploadFolderName, parentID: "root", accessToken: accessToken, refreshToken: refreshToken) {
                folderState.uploadFolderID = rootExisting.id
                folderState.uploadFolderUsesDriveRoot = true
                saveFolderState(folderState)
                return (rootExisting.id, true, false)
            }
            let rootCreated = try await api.createFolder(named: Self.uploadFolderName, parentID: nil, accessToken: accessToken, refreshToken: refreshToken)
            folderState.uploadFolderID = rootCreated.id
            folderState.uploadFolderUsesDriveRoot = true
            saveFolderState(folderState)
            return (rootCreated.id, true, true)
        }
    }

    private func isUnchanged(item: DriveFileMetadata, at destURL: URL, cached: CachedDriveFile?, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: destURL.path), let cached, cached.fileID == item.id else { return false }
        if let sizeStr = item.size, let expected = Int64(sizeStr), expected > 0,
           let attrs = try? fileManager.attributesOfItem(atPath: destURL.path),
           let diskSize = (attrs[.size] as? NSNumber)?.int64Value, diskSize != expected {
            return false
        }
        if let remoteMD5 = item.md5Checksum, !remoteMD5.isEmpty {
            return cached.md5Checksum?.lowercased() == remoteMD5.lowercased()
        }
        return (item.modifiedTime != nil && cached.modifiedTime == item.modifiedTime) && (item.size == nil || cached.size == item.size)
    }

    private func loadSyncCache() -> [String: CachedDriveFile] {
        guard let data = UserDefaults.standard.data(forKey: Self.syncCacheDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: CachedDriveFile].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: decoded.map { ($0.key.precomposedStringWithCanonicalMapping, $0.value) })
    }

    private func saveSyncCache(_ cache: [String: CachedDriveFile]) {
        let normalized = Dictionary(uniqueKeysWithValues: cache.map { ($0.key.precomposedStringWithCanonicalMapping, $0.value) })
        if let data = try? JSONEncoder().encode(normalized) {
            UserDefaults.standard.set(data, forKey: Self.syncCacheDefaultsKey)
        }
    }

    private func loadFolderState() -> SyncFolderState {
        guard let data = UserDefaults.standard.data(forKey: Self.folderStateDefaultsKey),
              let decoded = try? JSONDecoder().decode(SyncFolderState.self, from: data) else {
            return SyncFolderState()
        }
        return decoded
    }

    private func saveFolderState(_ state: SyncFolderState) {
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.folderStateDefaultsKey)
        }
    }

    private nonisolated static func artifactKey(docFolder: String, fileName: String) -> String {
        "\(docFolder.precomposedStringWithCanonicalMapping)|\(fileName.precomposedStringWithCanonicalMapping)"
    }

    nonisolated static func isStudyUICardFile(_ fileName: String) -> Bool {
        let norm = fileName.precomposedStringWithCanonicalMapping
        let lower = norm.lowercased()
        return lower.hasSuffix(".studyui.json") && lower.count > ".studyui.json".count && !norm.hasPrefix(".")
    }

    private nonisolated static func isSupportedDocumentFile(_ fileName: String) -> Bool {
        let ext = (fileName.precomposedStringWithCanonicalMapping as NSString).pathExtension.lowercased()
        return supportedExtensions.contains(ext)
    }

    private nonisolated static func isInkArtifactFile(_ fileName: String) -> Bool {
        let lower = fileName.precomposedStringWithCanonicalMapping.lowercased()
        return lower.hasSuffix(".drawing")
            || lower.hasSuffix("_ink.png")
            || lower.hasSuffix(".meta.json")
            || lower.hasSuffix("_preview.pdf")
    }

    private nonisolated static func conflictName(for fileName: String, stamp: String) -> String {
        let ns = fileName as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension
        return ext.isEmpty ? "\(base)_conflict_\(stamp)" : "\(base)_conflict_\(stamp).\(ext)"
    }

    private static func shouldExcludeFolder(named normalizedName: String) -> Bool {
        excludedFolderNames.contains(normalizedName) || normalizedName.contains("待清理")
    }

    private func collectPDFNodes(from nodes: [DocumentNode]) -> [DocumentNode] {
        var result: [DocumentNode] = []
        for node in nodes {
            if node.isDirectory {
                guard !Self.shouldExcludeFolder(named: node.name.precomposedStringWithCanonicalMapping) else { continue }
                if let children = node.children { result.append(contentsOf: collectPDFNodes(from: children)) }
            } else if node.kind == .pdf, !node.relativePath.precomposedStringWithCanonicalMapping.contains("待清理") {
                result.append(node)
            }
        }
        return result
    }
}

import Foundation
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

private struct RemoteSyncItem: Sendable {
    let relativePath: String
    let segments: [String]
    let metadata: DriveFileMetadata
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

    private static let syncCacheDefaultsKey = "studyos.gdriveFileSyncCache"
    private static let lastSyncDefaultsKey = "studyos.gdriveLastSyncAt"
    private static let rootFolderIDDefaultsKey = "studyos.gdriveRootFolderID"
    private static let rootFolderNameDefaultsKey = "studyos.gdriveRootFolderName"
    private static let maxRecursionDepth = 6
    private static let maxConcurrentDownloads = 6
    private static let maxConcurrentUploads = 4

    private let api = GoogleDriveAPIClient()

    @Published var isSyncing: Bool = false
    @Published var uploadingDocumentPaths: Set<String> = []
    @Published var isManualSyncActive: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var lastSyncAt: Date?
    @Published var lastSyncDurationSeconds: TimeInterval?
    @Published private(set) var selectedRootFolderID: String = ""
    @Published private(set) var selectedRootFolderName: String = ""

    var hasSelectedRootFolder: Bool { !selectedRootFolderID.isEmpty }
    var includeFlattenedPreviewPDF: Bool = true

    init() {
        let ts = UserDefaults.standard.double(forKey: Self.lastSyncDefaultsKey)
        if ts > 0 { lastSyncAt = Date(timeIntervalSince1970: ts) }
        selectedRootFolderID = UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey) ?? ""
        selectedRootFolderName = UserDefaults.standard.string(forKey: Self.rootFolderNameDefaultsKey) ?? ""
    }

    func setRootFolder(id: String, name: String) {
        let changed = id != selectedRootFolderID
        selectedRootFolderID = id
        selectedRootFolderName = name
        UserDefaults.standard.set(id, forKey: Self.rootFolderIDDefaultsKey)
        UserDefaults.standard.set(name, forKey: Self.rootFolderNameDefaultsKey)
        if changed {
            UserDefaults.standard.removeObject(forKey: Self.syncCacheDefaultsKey)
            errorMessage = nil
        }
    }

    func clearRootFolderAndCache() {
        selectedRootFolderID = ""
        selectedRootFolderName = ""
        UserDefaults.standard.removeObject(forKey: Self.rootFolderIDDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.rootFolderNameDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.syncCacheDefaultsKey)
        errorMessage = nil
        statusMessage = nil
    }

    private func makeRefreshClosure(authService: GoogleDriveAuthService) -> @Sendable () async throws -> String {
        { try await authService.forceRefreshAccessToken() }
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

    // MARK: - Full Incremental Bidirectional Sync

    func sync(authService: GoogleDriveAuthService, workspaceStore: WorkspaceStore, isManual: Bool = false) async {
        guard !isSyncing else { return }
        isSyncing = true
        isManualSyncActive = isManual
        defer { isSyncing = false }

        let startTime = Date()
        errorMessage = nil
        statusMessage = "正在校验 Google Drive 授权…"

        do {
            var accessToken = try await authService.validAccessToken()
            let refresh = makeRefreshClosure(authService: authService)
            let rootFolderID = selectedRootFolderID.isEmpty
                ? (UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey) ?? "")
                : selectedRootFolderID
            guard !rootFolderID.isEmpty else {
                throw GoogleDriveSyncError.rootFolderNotSelected
            }

            statusMessage = "正在快速扫描 Google Drive 资料目录…"
            let remoteItems = try await collectRemoteFilesFlat(
                rootFolderID: rootFolderID,
                accessToken: accessToken,
                refreshToken: refresh
            )

            guard let syncRoot = workspaceStore.mountedFolderURL
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw GoogleDriveSyncError.documentsDirectoryUnavailable
            }

            let accessedScope = syncRoot.startAccessingSecurityScopedResource()
            defer { if accessedScope { syncRoot.stopAccessingSecurityScopedResource() } }

            let fm = FileManager.default
            var cache = loadSyncCache()
            var pathByFileID = Dictionary(uniqueKeysWithValues: cache.map { ($0.value.fileID, $0.key) })
            var seenRemoteIDs: Set<String> = []
            var seenPaths: Set<String> = []
            var pendingDownloads: [(item: RemoteSyncItem, relPath: String, destURL: URL, isUpdate: Bool)] = []
            var added = 0, updated = 0, moved = 0, skipped = 0, removed = 0, failedDownloads = 0

            let canonicalRoot = syncRoot.resolvingSymlinksInPath().standardizedFileURL
            let rootComponents = SyncPathSanitizer.normalizedPathComponents(for: canonicalRoot)

            for item in remoteItems {
                let normPath = item.relativePath.precomposedStringWithCanonicalMapping
                guard let segments = SyncPathSanitizer.validateRelativeSegments(item.segments, rawPath: normPath) else {
                    failedDownloads += 1
                    continue
                }
                let destURL = segments.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                guard SyncPathSanitizer.isStrictlyInsideRoot(destURL, rootComponents: rootComponents) else {
                    failedDownloads += 1
                    continue
                }
                seenRemoteIDs.insert(item.metadata.id)
                seenPaths.insert(normPath)

                if isUnchanged(item: item.metadata, at: destURL, cached: cache[normPath], fileManager: fm) {
                    skipped += 1
                    continue
                }

                // Zero-download rename/move detection via Drive fileID
                if let oldPath = pathByFileID[item.metadata.id],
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
                pendingDownloads.append((item, normPath, destURL, isUpdate))
            }

            // Bounded concurrent downloads (max 6)
            var cursor = 0
            var completed = 0
            while cursor < pendingDownloads.count {
                let end = min(cursor + Self.maxConcurrentDownloads, pendingDownloads.count)
                let batch = Array(pendingDownloads[cursor..<end])
                cursor = end
                statusMessage = "正在下载（\(completed + 1)–\(end)/\(pendingDownloads.count)）…"

                let tokenSnap = accessToken
                let apiClient = api
                let batchResults = await withTaskGroup(of: (String, CachedDriveFile?, Bool, Error?).self) { group in
                    for task in batch {
                        group.addTask {
                            do {
                                let data = try await apiClient.downloadFileDataWithRetry(
                                    fileID: task.item.metadata.id,
                                    expectedSize: task.item.metadata.size.flatMap(Int.init),
                                    context: task.relPath,
                                    accessToken: tokenSnap
                                )
                                try SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: task.destURL)
                                let entry = CachedDriveFile(
                                    fileID: task.item.metadata.id,
                                    md5Checksum: task.item.metadata.md5Checksum,
                                    modifiedTime: task.item.metadata.modifiedTime,
                                    size: task.item.metadata.size
                                )
                                return (task.relPath, entry, task.isUpdate, nil)
                            } catch {
                                return (task.relPath, nil, task.isUpdate, error)
                            }
                        }
                    }
                    var collected: [(String, CachedDriveFile?, Bool, Error?)] = []
                    for await res in group { collected.append(res) }
                    return collected
                }

                for (relPath, entry, isUpdate, err) in batchResults {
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
                                try SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: retryTask.destURL)
                                cache[relPath] = CachedDriveFile(
                                    fileID: retryTask.item.metadata.id,
                                    md5Checksum: retryTask.item.metadata.md5Checksum,
                                    modifiedTime: retryTask.item.metadata.modifiedTime,
                                    size: retryTask.item.metadata.size
                                )
                                if retryTask.isUpdate { updated += 1 } else { added += 1 }
                                continue
                            } catch GoogleDriveSyncError.unauthorized {
                                throw GoogleDriveSyncError.unauthorized
                            } catch {
                                failedDownloads += 1
                                continue
                            }
                        } else if err is CancellationError {
                            throw CancellationError()
                        }
                        failedDownloads += 1
                    } else if let entry {
                        cache[relPath] = entry
                        pathByFileID[entry.fileID] = relPath
                        if isUpdate { updated += 1 } else { added += 1 }
                    }
                }
            }

            // Clean up deleted remote files strictly restricted to supported extensions inside sync root
            for stalePath in cache.keys.filter({ !seenPaths.contains($0) }) {
                guard let staleEntry = cache[stalePath] else { continue }
                if !seenRemoteIDs.contains(staleEntry.fileID),
                   let staleSegs = SyncPathSanitizer.validateRelativePath(stalePath) {
                    let staleURL = staleSegs.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                    if SyncPathSanitizer.isStrictlyInsideRoot(staleURL, rootComponents: rootComponents),
                       Self.supportedExtensions.contains(staleURL.pathExtension.lowercased()),
                       fm.fileExists(atPath: staleURL.path) {
                        try? fm.removeItem(at: staleURL)
                        removed += 1
                    }
                }
                cache.removeValue(forKey: stalePath)
            }
            saveSyncCache(cache)

            // Upload changed layered PencilKit ink packages asynchronously
            let pdfNodes = collectPDFNodes(from: workspaceStore.rootNodes)
            var uploadedDocs = 0, uploadedFiles = 0, failedUploads = 0
            var failureDetails: [String] = []
            var usedRootFallback = false
            var createdRootFallback = false
            var uploadFolderID: String?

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
                        statusMessage = "正在准备「\(Self.uploadFolderName)」回传目录…"
                        let resolved = try await ensureUploadFolder(underRootID: rootFolderID, accessToken: accessToken, refreshToken: refresh)
                        uploadFolderID = resolved.folderID
                        usedRootFallback = resolved.usedDriveRootFallback
                        if resolved.createdAppOwnedAtRoot { createdRootFallback = true }
                    }
                    guard let targetID = uploadFolderID else { continue }

                    do {
                        uploadedFiles += try await uploadInkPackage(package, node: node, underUploadFolderID: targetID, accessToken: accessToken, authService: authService)
                        uploadedDocs += 1
                    } catch let err as GoogleDriveSyncError {
                        switch err {
                        case .forbidden, .notFound:
                            guard !createdRootFallback else { throw err }
                            let fallback = try await api.createFolder(named: Self.uploadFolderName, parentID: nil, accessToken: accessToken, refreshToken: refresh)
                            uploadFolderID = fallback.id
                            usedRootFallback = true
                            createdRootFallback = true
                            uploadedFiles += try await uploadInkPackage(package, node: node, underUploadFolderID: fallback.id, accessToken: accessToken, authService: authService)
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
                    failureDetails.append(error.localizedDescription)
                }
            }

            workspaceStore.rescanWorkspace()
            let now = Date()
            lastSyncAt = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncDefaultsKey)
            let elapsed = Date().timeIntervalSince(startTime)
            lastSyncDurationSeconds = elapsed
            let fallbackNote = usedRootFallback ? "（回传至云端根目录）" : ""
            let dlFailNote = failedDownloads > 0 ? "，下载失败 \(failedDownloads) 份" : ""
            let upFailNote = failedUploads > 0 ? "，回传失败 \(failedUploads) 份" : ""
            statusMessage = String(
                format: "同步完成：新增 %d / 更新 %d / 移动 %d / 跳过 %d / 清理 %d，回传批注 %d 份（%d 文件）%@%@%@（%.1fs）",
                added, updated, moved, skipped, removed, uploadedDocs, uploadedFiles, dlFailNote, upFailNote, fallbackNote, elapsed
            )
        } catch {
            errorMessage = "Google Drive 同步失败：\(error.localizedDescription)"
            statusMessage = nil
        }
    }

    // MARK: - Single-Document Priority Ink Upload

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

        do {
            let accessToken = try await authService.validAccessToken()
            let refresh = makeRefreshClosure(authService: authService)
            let rootFolderID = selectedRootFolderID.isEmpty
                ? (UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey) ?? "")
                : selectedRootFolderID
            guard !rootFolderID.isEmpty else {
                throw GoogleDriveSyncError.rootFolderNotSelected
            }
            let resolved = try await ensureUploadFolder(underRootID: rootFolderID, accessToken: accessToken, refreshToken: refresh)
            do {
                _ = try await uploadInkPackage(package, node: node, underUploadFolderID: resolved.folderID, accessToken: accessToken, authService: authService)
            } catch GoogleDriveSyncError.forbidden, GoogleDriveSyncError.notFound {
                let fallback = try await api.createFolder(named: Self.uploadFolderName, parentID: nil, accessToken: accessToken, refreshToken: refresh)
                _ = try await uploadInkPackage(package, node: node, underUploadFolderID: fallback.id, accessToken: accessToken, authService: authService)
            }
            OfflineUploadQueue.shared.markUploaded(relativePath: normRelPath, pageIndices: targetPageIndices, notebookIndices: targetNotebookIndices)
            return .uploaded
        } catch {
            OfflineUploadQueue.shared.enqueue(relativePath: normRelPath, pageIndices: targetPageIndices, notebookIndices: targetNotebookIndices)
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

        let cacheDir = StudyUICardStore.cacheDirectoryURL
        let defaultsKey = "studyos.studyuiCardModifiedTimes"
        var knownModified = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
        var updatedCount = 0

        for file in files where file.trashed != true {
            let safeName = file.name.precomposedStringWithCanonicalMapping
            guard safeName.lowercased().hasSuffix(".studyui.json") else { continue }
            let targetURL = cacheDir.appendingPathComponent(safeName)
            let remoteModified = file.modifiedTime ?? ""

            if !remoteModified.isEmpty,
               knownModified[file.id] == remoteModified,
               FileManager.default.fileExists(atPath: targetURL.path) {
                continue
            }

            let data = try await api.downloadFileDataWithRetry(fileID: file.id, context: safeName, accessToken: token)
            guard StudyUIParser.validate(data: data) != nil else { continue }
            try SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: targetURL)
            if !remoteModified.isEmpty { knownModified[file.id] = remoteModified }
            updatedCount += 1
        }

        UserDefaults.standard.set(knownModified, forKey: defaultsKey)
        return updatedCount
    }

    func drainOfflineQueue(authService: GoogleDriveAuthService, workspaceStore: WorkspaceStore) async {
        guard authService.isSignedIn, !isSyncing, !OfflineUploadQueue.shared.isEmpty else { return }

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
                OfflineUploadQueue.shared.markUploaded(relativePath: entry.relativePath, pageIndices: pages, notebookIndices: notebooks)
            }
        }
    }

    // MARK: - Package Upload & Conflict Copies

    private func uploadInkPackage(
        _ package: LayeredInkPackage,
        node: DocumentNode,
        underUploadFolderID targetFolderID: String,
        accessToken: String,
        authService: GoogleDriveAuthService
    ) async throws -> Int {
        let refresh = makeRefreshClosure(authService: authService)
        let normDocFolder = package.docBaseName.precomposedStringWithCanonicalMapping
        let docFolderID = try await api.ensureSubfolder(
            named: normDocFolder,
            parentID: targetFolderID,
            accessToken: accessToken,
            refreshToken: refresh
        )

        let existingChildren = try await api.listFiles(
            query: "'\(GoogleDriveAPIClient.escapeQueryValue(docFolderID))' in parents and trashed = false",
            pageSize: 1000,
            accessToken: accessToken,
            refreshToken: refresh
        )
        var existingIDByName: [String: String] = [:]
        var existingMetaByName: [String: DriveFileMetadata] = [:]
        for child in existingChildren where child.trashed != true {
            let norm = child.name.precomposedStringWithCanonicalMapping
            existingIDByName[norm] = child.id
            existingMetaByName[norm] = child
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())

        let metaFileName = "\(package.docId).meta.json".precomposedStringWithCanonicalMapping
        var artifacts: [(name: String, uploadName: String, data: Data, mimeType: String, hash: String, existingID: String?)] = []
        var metaUpload: (name: String, data: Data, mimeType: String, hash: String, existingID: String?)?

        for file in package.files {
            let normName = file.fileName.precomposedStringWithCanonicalMapping
            let hash = SyncPathSanitizer.sha256Hex(of: file.data)
            if normName == metaFileName {
                metaUpload = (normName, file.data, file.mimeType, hash, existingIDByName[normName])
                continue
            }
            if DrawingStore.shared.hasUploadedInkMatch(documentKey: node.logicalKey, fileName: normName, sha256: hash, byteCount: file.data.count) {
                continue
            }
            var uploadName = normName
            var existingID = existingIDByName[normName]
            if normName.hasSuffix(".drawing"),
               let remoteMD5 = existingMetaByName[normName]?.md5Checksum?.lowercased(),
               !remoteMD5.isEmpty,
               SyncPathSanitizer.md5Hex(of: file.data) != remoteMD5 {
                uploadName = Self.conflictName(for: normName, stamp: stamp)
                existingID = nil
            }
            artifacts.append((normName, uploadName, file.data, file.mimeType, hash, existingID))
        }

        var tempPreviewURL: URL?
        if includeFlattenedPreviewPDF,
           let tempURL = await DrawingStore.shared.flattenAnnotatedPDFAsync(documentKey: node.logicalKey, sourcePDFURL: node.url) {
            tempPreviewURL = tempURL
            let previewName = "\(normDocFolder)_preview.pdf".precomposedStringWithCanonicalMapping
            if let pdfData = try? Data(contentsOf: tempURL) {
                let pdfHash = SyncPathSanitizer.sha256Hex(of: pdfData)
                if !DrawingStore.shared.hasUploadedInkMatch(documentKey: node.logicalKey, fileName: previewName, sha256: pdfHash, byteCount: pdfData.count) {
                    artifacts.append((previewName, previewName, pdfData, "application/pdf", pdfHash, existingIDByName[previewName]))
                }
            }
        }
        defer { if let tempPreviewURL { try? FileManager.default.removeItem(at: tempPreviewURL) } }

        var uploadedCount = 0
        let total = artifacts.count + (metaUpload != nil ? 1 : 0)
        var failedArtifacts: [(name: String, error: Error)] = []
        let apiClient = api

        if !artifacts.isEmpty {
            await withTaskGroup(of: (String, String, Int, Error?).self) { group in
                var nextIdx = 0
                func enqueueNext() {
                    guard nextIdx < artifacts.count else { return }
                    let entry = artifacts[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        do {
                            try await apiClient.upsertFileWithRetry(
                                name: entry.uploadName,
                                parentID: docFolderID,
                                existingFileID: entry.existingID,
                                data: entry.data,
                                mimeType: entry.mimeType,
                                accessToken: accessToken
                            )
                            return (entry.name, entry.hash, entry.data.count, nil)
                        } catch GoogleDriveSyncError.conflict {
                            let safeConflict = Self.conflictName(for: entry.name, stamp: stamp)
                            do {
                                try await apiClient.upsertFileWithRetry(
                                    name: safeConflict,
                                    parentID: docFolderID,
                                    existingFileID: nil,
                                    data: entry.data,
                                    mimeType: entry.mimeType,
                                    accessToken: accessToken
                                )
                                return (safeConflict, entry.hash, entry.data.count, nil)
                            } catch {
                                return (entry.name, entry.hash, entry.data.count, error)
                            }
                        } catch {
                            return (entry.name, entry.hash, entry.data.count, error)
                        }
                    }
                }

                for _ in 0..<min(Self.maxConcurrentUploads, artifacts.count) { enqueueNext() }
                var done = 0
                while let (name, hash, byteCount, err) = await group.next() {
                    done += 1
                    statusMessage = "正在并发回传（\(done)/\(total)）：\(normDocFolder)"
                    if let err {
                        failedArtifacts.append((name, err))
                    } else {
                        DrawingStore.shared.markInkFileUploaded(documentKey: node.logicalKey, fileName: name, sha256: hash, byteCount: byteCount)
                        uploadedCount += 1
                    }
                    enqueueNext()
                }
            }
        }

        if !failedArtifacts.isEmpty {
            for (_, err) in failedArtifacts {
                if case GoogleDriveSyncError.unauthorized = err { throw GoogleDriveSyncError.unauthorized }
                if err is CancellationError { throw CancellationError() }
            }
            throw GoogleDriveSyncError.partialUploadFailure(normDocFolder, failedArtifacts.map(\.name).sorted())
        }

        if let meta = metaUpload {
            statusMessage = "正在提交索引（\(total)/\(total)）：\(normDocFolder)"
            try await api.upsertFileWithRetry(
                name: meta.name,
                parentID: docFolderID,
                existingFileID: meta.existingID,
                data: meta.data,
                mimeType: meta.mimeType,
                accessToken: accessToken
            )
            DrawingStore.shared.markInkFileUploaded(documentKey: node.logicalKey, fileName: meta.name, sha256: meta.hash, byteCount: meta.data.count)
            if !package.metaSignatureHash.isEmpty {
                DrawingStore.shared.markInkFileUploaded(documentKey: node.logicalKey, fileName: "\(metaFileName).sig", sha256: package.metaSignatureHash, byteCount: package.metaSignatureByteCount)
            }
            uploadedCount += 1
        }

        return uploadedCount
    }

    // MARK: - Helpers

    private func collectRemoteFilesFlat(
        rootFolderID: String,
        accessToken: String,
        refreshToken: @escaping @Sendable () async throws -> String
    ) async throws -> [RemoteSyncItem] {
        let fMime = GoogleDriveAPIClient.folderMimeType
        let query = "trashed = false and (mimeType = '\(fMime)' or mimeType = 'application/pdf' or name contains '.html' or name contains '.htm' or name contains '.md' or name contains '.tex')"
        let allEntries = try await api.listFiles(query: query, pageSize: 1000, accessToken: accessToken, refreshToken: refreshToken)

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
                    let ext = (normName as NSString).pathExtension.lowercased()
                    guard Self.supportedExtensions.contains(ext) else { continue }
                    let segments = parentSegments + [normName]
                    results.append(RemoteSyncItem(relativePath: segments.joined(separator: "/").precomposedStringWithCanonicalMapping, segments: segments, metadata: entry))
                }
            }
        }

        walk(folderID: rootFolderID, parentSegments: [], depth: 0)
        return results
    }

    private func ensureUploadFolder(
        underRootID rootFolderID: String,
        accessToken: String,
        refreshToken: @escaping @Sendable () async throws -> String
    ) async throws -> (folderID: String, usedDriveRootFallback: Bool, createdAppOwnedAtRoot: Bool) {
        if let existing = try await api.findFolder(named: Self.uploadFolderName, parentID: rootFolderID, accessToken: accessToken, refreshToken: refreshToken) {
            return (existing.id, false, false)
        }
        do {
            let created = try await api.createFolder(named: Self.uploadFolderName, parentID: rootFolderID, accessToken: accessToken, refreshToken: refreshToken)
            return (created.id, false, false)
        } catch GoogleDriveSyncError.forbidden, GoogleDriveSyncError.notFound {
            if let rootExisting = try await api.findFolder(named: Self.uploadFolderName, parentID: "root", accessToken: accessToken, refreshToken: refreshToken) {
                return (rootExisting.id, true, false)
            }
            let rootCreated = try await api.createFolder(named: Self.uploadFolderName, parentID: nil, accessToken: accessToken, refreshToken: refreshToken)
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

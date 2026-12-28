import Foundation
import SwiftUI

enum StudySyncBackend: String, CaseIterable, Identifiable {
    case googleDrive = "googleDrive"
    case pcServer = "pcServer"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .googleDrive:
            return "Google Drive 直连"
        case .pcServer:
            return "局域网电脑同步"
        }
    }
}

private enum GoogleDriveSyncError: LocalizedError {
    case rootFolderNotFound(String)
    case documentsDirectoryUnavailable
    case invalidURL
    case invalidResponse
    case unauthorized
    case forbidden(String)
    case notFound(String)
    case httpStatus(Int, String)
    case unsafeRelativePath(String)
    case folderCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case .rootFolderNotFound(let name):
            return "未在 Google Drive 中找到「\(name)」文件夹，请确认该文件夹存在且当前账号有访问权限。"
        case .documentsDirectoryUnavailable:
            return "无法访问本地资料库目录。"
        case .invalidURL:
            return "无法构建 Google Drive API 请求地址。"
        case .invalidResponse:
            return "Google Drive 返回了无效响应。"
        case .unauthorized:
            return "Google Drive 鉴权失败（HTTP 401）：请在设置中重新授权登录。"
        case .forbidden(let context):
            return "Google Drive 拒绝访问（HTTP 403）：\(context)"
        case .notFound(let context):
            return "Google Drive 未找到目标资源（HTTP 404）：\(context)"
        case .httpStatus(let code, let context):
            return "Google Drive API 错误（HTTP \(code)）：\(context)"
        case .unsafeRelativePath(let path):
            return "检测到不安全的文件路径：\(path)"
        case .folderCreationFailed(let name):
            return "无法在 Google Drive 中创建「\(name)」文件夹。"
        }
    }
}

private struct DriveFileMetadata: Decodable {
    let id: String
    let name: String
    let mimeType: String?
    let md5Checksum: String?
    let modifiedTime: String?
    let size: String?
    let parents: [String]?
    let trashed: Bool?
}

private struct DriveFileListResponse: Decodable {
    let nextPageToken: String?
    let files: [DriveFileMetadata]
}

private struct DriveCreateFileBody: Encodable {
    let name: String
    let mimeType: String
    let parents: [String]?
}

private struct CachedDriveFile: Codable {
    let fileID: String
    let md5Checksum: String?
    let modifiedTime: String?
    let size: String?
}

private struct RemoteSyncItem {
    let relativePath: String
    let segments: [String]
    let metadata: DriveFileMetadata
}

@MainActor
final class GoogleDriveSyncService: ObservableObject {
    static let rootFolderName = "StudyOS_Library"
    static let uploadFolderName = "00_StudyOS笔迹回传"
    static let excludedFolderNames: Set<String> = Set(
        ["99_待清理旧版", "GoodNotes", "00_StudyOS笔迹回传", "tex源码"]
            .map { $0.precomposedStringWithCanonicalMapping }
    )
    static let supportedExtensions: Set<String> = ["pdf", "html", "htm", "md", "markdown", "tex"]

    private static let syncCacheDefaultsKey = "studyos.gdriveFileSyncCache"
    private static let lastSyncDefaultsKey = "studyos.gdriveLastSyncAt"
    private static let rootFolderIDDefaultsKey = "studyos.gdriveRootFolderID"
    private static let folderMimeType = "application/vnd.google-apps.folder"
    private static let maxRecursionDepth = 6
    private static let maxConcurrentDownloads = 6
    private static let maxConcurrentUploads = 4
    private static let filesAPIBase = "https://www.googleapis.com/drive/v3/files"
    private static let uploadAPIBase = "https://www.googleapis.com/upload/drive/v3/files"

    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    @Published var isSyncing: Bool = false
    @Published var isManualSyncActive: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var lastSyncAt: Date?
    @Published var lastSyncDurationSeconds: TimeInterval?
    var includeFlattenedPreviewPDF: Bool = true
    private var activeAccessToken: String = ""

    init() {
        let ts = UserDefaults.standard.double(forKey: Self.lastSyncDefaultsKey)
        if ts > 0 {
            lastSyncAt = Date(timeIntervalSince1970: ts)
        }
    }

    func sync(authService: GoogleDriveAuthService, workspaceStore: WorkspaceStore, isManual: Bool = false) async {
        guard !isSyncing else { return }
        isSyncing = true
        isManualSyncActive = isManual
        defer {
            isSyncing = false
            activeAccessToken = ""
        }

        let syncStartTime = Date()
        errorMessage = nil
        statusMessage = "正在校验 Google Drive 授权…"

        let session = Self.sharedSession

        do {
            activeAccessToken = try await authService.validAccessToken()

            // Step 1: Resolve root folder "StudyOS_Library" using cached ID when available
            let rootFolderID: String
            if let cachedRootID = UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey),
               !cachedRootID.isEmpty {
                rootFolderID = cachedRootID
            } else {
                statusMessage = "正在查找「\(Self.rootFolderName)」…"
                guard let rootFolder = try await findFolder(
                    named: Self.rootFolderName,
                    parentID: nil,
                    authService: authService,
                    session: session
                ) else {
                    throw GoogleDriveSyncError.rootFolderNotFound(Self.rootFolderName)
                }
                rootFolderID = rootFolder.id
                UserDefaults.standard.set(rootFolderID, forKey: Self.rootFolderIDDefaultsKey)
            }

            // Step 2: Single flat batch query + in-memory tree traversal (eliminates N serial folder requests)
            statusMessage = "正在快速扫描 Google Drive 资料目录…"
            var remoteItems = try await collectRemoteFilesFlat(
                rootFolderID: rootFolderID,
                authService: authService,
                session: session
            )
            // If cached rootFolderID yielded zero items, re-verify root folder once in case it was replaced/renamed
            if remoteItems.isEmpty,
               let refreshedRoot = try await findFolder(
                   named: Self.rootFolderName,
                   parentID: nil,
                   authService: authService,
                   session: session
               ),
               refreshedRoot.id != rootFolderID {
                UserDefaults.standard.set(refreshedRoot.id, forKey: Self.rootFolderIDDefaultsKey)
                remoteItems = try await collectRemoteFilesFlat(
                    rootFolderID: refreshedRoot.id,
                    authService: authService,
                    session: session
                )
            }

            // Step 3: Resolve local sync root and perform incremental pull
            guard let syncRoot = workspaceStore.mountedFolderURL
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw GoogleDriveSyncError.documentsDirectoryUnavailable
            }

            let accessedScope = syncRoot.startAccessingSecurityScopedResource()
            defer {
                if accessedScope {
                    syncRoot.stopAccessingSecurityScopedResource()
                }
            }

            let fm = FileManager.default
            var cache = loadSyncCache()
            var pathByFileID: [String: String] = [:]
            for (pathKey, entry) in cache {
                pathByFileID[entry.fileID] = pathKey
            }
            var seenRemoteFileIDs: Set<String> = []
            var seenRelativePaths: Set<String> = []
            var pendingDownloads: [(item: RemoteSyncItem, normalizedRelativePath: String, destinationURL: URL, isUpdate: Bool)] = []
            var addedCount = 0
            var updatedCount = 0
            var movedCount = 0
            var skippedCount = 0
            var removedCount = 0
            var failedFileCount = 0

            let canonicalSyncRoot = syncRoot.resolvingSymlinksInPath().standardizedFileURL
            let canonicalRootComponents = normalizedPathComponents(for: canonicalSyncRoot)

            for item in remoteItems {
                let normalizedRelativePath = item.relativePath.precomposedStringWithCanonicalMapping
                let segments: [String]
                do {
                    segments = try validateRelativeSegments(item.segments, rawPath: normalizedRelativePath)
                } catch {
                    print("[GoogleDriveSync] Skipped unsafe path: \(normalizedRelativePath)")
                    failedFileCount += 1
                    continue
                }

                let destinationURL = segments.reduce(canonicalSyncRoot) { url, seg in
                    url.appendingPathComponent(seg)
                }
                guard isStrictlyInsideRoot(destinationURL, rootComponents: canonicalRootComponents) else {
                    print("[GoogleDriveSync] Skipped path escaping sync root: \(normalizedRelativePath)")
                    failedFileCount += 1
                    continue
                }

                seenRemoteFileIDs.insert(item.metadata.id)
                seenRelativePaths.insert(normalizedRelativePath)

                if isUnchanged(item: item.metadata, at: destinationURL, cached: cache[normalizedRelativePath], fileManager: fm) {
                    skippedCount += 1
                    continue
                }

                // Handle moved/renamed remote files via fileID without re-downloading
                if let oldRelativePath = pathByFileID[item.metadata.id],
                   oldRelativePath != normalizedRelativePath,
                   let oldCached = cache[oldRelativePath],
                   let oldSegments = try? validateRelativeSegments(oldRelativePath.components(separatedBy: "/"), rawPath: oldRelativePath) {
                    let oldURL = oldSegments.reduce(canonicalSyncRoot) { url, seg in
                        url.appendingPathComponent(seg)
                    }
                    if oldURL != destinationURL,
                       isStrictlyInsideRoot(oldURL, rootComponents: canonicalRootComponents),
                       isUnchanged(item: item.metadata, at: oldURL, cached: oldCached, fileManager: fm) {
                        let parentDir = destinationURL.deletingLastPathComponent()
                        do {
                            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                            if fm.fileExists(atPath: destinationURL.path) {
                                try fm.removeItem(at: destinationURL)
                            }
                            try fm.moveItem(at: oldURL, to: destinationURL)
                            cache.removeValue(forKey: oldRelativePath)
                            cache[normalizedRelativePath] = oldCached
                            pathByFileID[item.metadata.id] = normalizedRelativePath
                            movedCount += 1
                            skippedCount += 1
                            continue
                        } catch {
                            print("[GoogleDriveSync] Move fallback to download for \(normalizedRelativePath): \(error.localizedDescription)")
                        }
                    }
                }

                let isUpdate = cache[normalizedRelativePath] != nil || pathByFileID[item.metadata.id] != nil
                pendingDownloads.append((item, normalizedRelativePath, destinationURL, isUpdate))
            }

            // Bounded concurrent downloads (max 3) writing to .part temp file before atomic replace
            let totalDownloads = pendingDownloads.count
            var completedDownloads = 0
            var cursor = 0
            while cursor < totalDownloads {
                let end = min(cursor + Self.maxConcurrentDownloads, totalDownloads)
                let batch = Array(pendingDownloads[cursor..<end])
                cursor = end

                statusMessage = "正在下载（\(completedDownloads + 1)–\(end)/\(totalDownloads)）…"

                let batchResults = await withTaskGroup(
                    of: (String, CachedDriveFile?, Bool, Error?).self,
                    returning: [(String, CachedDriveFile?, Bool, Error?)].self
                ) { group in
                    for taskItem in batch {
                        let accessTokenSnapshot = activeAccessToken
                        group.addTask {
                            do {
                                let fileData = try await self.downloadFileDataForBatch(
                                    fileID: taskItem.item.metadata.id,
                                    expectedSize: taskItem.item.metadata.size.flatMap { Int($0) },
                                    accessToken: accessTokenSnapshot,
                                    session: session
                                )
                                try Self.atomicWriteViaPartFile(data: fileData, to: taskItem.destinationURL)
                                let newEntry = CachedDriveFile(
                                    fileID: taskItem.item.metadata.id,
                                    md5Checksum: taskItem.item.metadata.md5Checksum,
                                    modifiedTime: taskItem.item.metadata.modifiedTime,
                                    size: taskItem.item.metadata.size
                                )
                                return (taskItem.normalizedRelativePath, newEntry, taskItem.isUpdate, nil)
                            } catch {
                                return (taskItem.normalizedRelativePath, nil, taskItem.isUpdate, error)
                            }
                        }
                    }
                    var results: [(String, CachedDriveFile?, Bool, Error?)] = []
                    for await result in group {
                        results.append(result)
                    }
                    return results
                }

                for (relativePath, newEntry, isUpdate, err) in batchResults {
                    completedDownloads += 1
                    if let err {
                        if case GoogleDriveSyncError.unauthorized = err {
                            let refreshedToken = try await authService.forceRefreshAccessToken()
                            activeAccessToken = refreshedToken
                            if let retryTask = batch.first(where: { $0.normalizedRelativePath == relativePath }) {
                                do {
                                    let fileData = try await downloadFileDataForBatch(
                                        fileID: retryTask.item.metadata.id,
                                        expectedSize: retryTask.item.metadata.size.flatMap { Int($0) },
                                        accessToken: refreshedToken,
                                        session: session
                                    )
                                    try Self.atomicWriteViaPartFile(data: fileData, to: retryTask.destinationURL)
                                    cache[relativePath] = CachedDriveFile(
                                        fileID: retryTask.item.metadata.id,
                                        md5Checksum: retryTask.item.metadata.md5Checksum,
                                        modifiedTime: retryTask.item.metadata.modifiedTime,
                                        size: retryTask.item.metadata.size
                                    )
                                    if retryTask.isUpdate { updatedCount += 1 } else { addedCount += 1 }
                                    continue
                                } catch GoogleDriveSyncError.unauthorized {
                                    throw GoogleDriveSyncError.unauthorized
                                } catch {
                                    print("[GoogleDriveSync] Retry failed for \(relativePath): \(error.localizedDescription)")
                                    failedFileCount += 1
                                    continue
                                }
                            }
                        } else if err is CancellationError {
                            throw CancellationError()
                        }
                        print("[GoogleDriveSync] Failed to download \(relativePath): \(err.localizedDescription)")
                        failedFileCount += 1
                    } else if let newEntry {
                        cache[relativePath] = newEntry
                        pathByFileID[newEntry.fileID] = relativePath
                        if isUpdate {
                            updatedCount += 1
                        } else {
                            addedCount += 1
                        }
                    }
                }
            }

            // Safe cleanup of stale local copies removed from Drive or moved into excluded folders.
            // Strictly restricted to supportedExtensions inside canonicalSyncRoot — never touches user ink/drafts.
            let stalePaths = cache.keys.filter { !seenRelativePaths.contains($0) }
            for stalePath in stalePaths {
                guard let staleEntry = cache[stalePath] else { continue }
                if seenRemoteFileIDs.contains(staleEntry.fileID) {
                    // File moved/renamed remotely; old index entry is superseded
                    cache.removeValue(forKey: stalePath)
                    continue
                }
                if let staleSegments = try? validateRelativeSegments(stalePath.components(separatedBy: "/"), rawPath: stalePath) {
                    let staleURL = staleSegments.reduce(canonicalSyncRoot) { url, seg in
                        url.appendingPathComponent(seg)
                    }
                    let ext = staleURL.pathExtension.lowercased()
                    if isStrictlyInsideRoot(staleURL, rootComponents: canonicalRootComponents),
                       Self.supportedExtensions.contains(ext),
                       fm.fileExists(atPath: staleURL.path) {
                        try? fm.removeItem(at: staleURL)
                        removedCount += 1
                    }
                }
                cache.removeValue(forKey: stalePath)
            }
            saveSyncCache(cache)

            // Step 4: Upload layered PencilKit ink packages to "00_StudyOS笔迹回传/<docBaseName>/"
            let pdfNodes = collectPDFNodes(from: workspaceStore.rootNodes)
            var uploadedCount = 0
            var uploadedFileCount = 0
            var uploadFailedCount = 0
            var usedRootUploadFallback = false
            var hasCreatedAppOwnedRootUploadFolder = false
            var uploadFolderID: String?

            for node in pdfNodes {
                let normalizedRelativePath = node.relativePath.precomposedStringWithCanonicalMapping
                let normalizedDocBaseName = node.name.precomposedStringWithCanonicalMapping
                guard let package = DrawingStore.shared.exportLayeredInkPackageIfPresent(
                    documentKey: node.logicalKey,
                    sourcePDFURL: node.url,
                    relativePath: normalizedRelativePath,
                    docBaseName: normalizedDocBaseName,
                    onlyChangedSinceLastUpload: true
                ) else {
                    continue
                }

                do {
                    if uploadFolderID == nil {
                        statusMessage = "正在准备「\(Self.uploadFolderName)」回传目录…"
                        let resolved = try await ensureUploadFolder(
                            underRootID: rootFolderID,
                            authService: authService,
                            session: session
                        )
                        uploadFolderID = resolved.folderID
                        usedRootUploadFallback = resolved.usedDriveRootFallback
                        if resolved.createdAppOwnedAtRoot {
                            hasCreatedAppOwnedRootUploadFolder = true
                        }
                    }

                    guard let targetFolderID = uploadFolderID else { continue }

                    do {
                        let filesUploaded = try await uploadInkPackage(
                            package,
                            node: node,
                            underUploadFolderID: targetFolderID,
                            fileManager: fm,
                            authService: authService,
                            session: session
                        )
                        uploadedFileCount += filesUploaded
                        uploadedCount += 1
                    } catch let uploadError as GoogleDriveSyncError {
                        switch uploadError {
                        case .forbidden, .notFound:
                            guard !hasCreatedAppOwnedRootUploadFolder else {
                                throw uploadError
                            }
                            statusMessage = "正在云端根目录创建「\(Self.uploadFolderName)」回传目录…"
                            let fallbackFolder = try await createFolder(
                                named: Self.uploadFolderName,
                                parentID: nil,
                                authService: authService,
                                session: session
                            )
                            uploadFolderID = fallbackFolder.id
                            usedRootUploadFallback = true
                            hasCreatedAppOwnedRootUploadFolder = true

                            let retryUploaded = try await uploadInkPackage(
                                package,
                                node: node,
                                underUploadFolderID: fallbackFolder.id,
                                fileManager: fm,
                                authService: authService,
                                session: session
                            )
                            uploadedFileCount += retryUploaded
                            uploadedCount += 1
                        default:
                            throw uploadError
                        }
                    }
                } catch GoogleDriveSyncError.unauthorized {
                    throw GoogleDriveSyncError.unauthorized
                } catch GoogleDriveAuthError.sessionExpired {
                    throw GoogleDriveAuthError.sessionExpired
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    print("[GoogleDriveSync] Failed to upload ink package for \(package.docBaseName): \(error.localizedDescription)")
                    uploadFailedCount += 1
                    continue
                }
            }

            // Step 5: Rescan workspace & update status
            workspaceStore.rescanWorkspace()
            let now = Date()
            lastSyncAt = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncDefaultsKey)

            let fallbackNote = usedRootUploadFallback
                ? "（回传至云端根目录「\(Self.uploadFolderName)」）"
                : ""
            let elapsed = Date().timeIntervalSince(syncStartTime)
            lastSyncDurationSeconds = elapsed
            let elapsedNote = String(format: "（耗时 %.1fs）", elapsed)
            let failedNote = failedFileCount > 0 ? "，下载失败 \(failedFileCount) 份" : ""
            let uploadFailedNote = uploadFailedCount > 0 ? "，回传失败 \(uploadFailedCount) 份" : ""
            statusMessage = "Google Drive 同步完成：新增 \(addedCount) / 更新 \(updatedCount) / 移动 \(movedCount) / 跳过 \(skippedCount) / 清理 \(removedCount)，回传批注 \(uploadedCount) 份（\(uploadedFileCount) 个文件）\(failedNote)\(uploadFailedNote)\(fallbackNote)\(elapsedNote)"
        } catch {
            let message = "Google Drive 同步失败：\(error.localizedDescription)"
            errorMessage = message
            statusMessage = nil
        }
    }

    // MARK: - Drive API Queries & Operations

    @discardableResult
    func uploadSingleDocumentInk(
        for node: DocumentNode,
        authService: GoogleDriveAuthService,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil
    ) async -> Bool {
        guard authService.isSignedIn, node.kind == .pdf else { return false }
        let normalizedRelativePath = node.relativePath.precomposedStringWithCanonicalMapping
        let normalizedDocBaseName = node.name.precomposedStringWithCanonicalMapping
        guard let package = DrawingStore.shared.exportLayeredInkPackageIfPresent(
            documentKey: node.logicalKey,
            sourcePDFURL: node.url,
            relativePath: normalizedRelativePath,
            docBaseName: normalizedDocBaseName,
            onlyChangedSinceLastUpload: true,
            targetPageIndices: targetPageIndices,
            targetNotebookIndices: targetNotebookIndices
        ) else {
            return false
        }

        let fm = FileManager.default
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            activeAccessToken = try await authService.validAccessToken()
            guard let rootFolder = try await findFolder(
                named: Self.rootFolderName,
                parentID: nil,
                authService: authService,
                session: session
            ) else {
                throw GoogleDriveSyncError.rootFolderNotFound(Self.rootFolderName)
            }
            let resolved = try await ensureUploadFolder(
                underRootID: rootFolder.id,
                authService: authService,
                session: session
            )
            do {
                _ = try await uploadInkPackage(
                    package,
                    node: node,
                    underUploadFolderID: resolved.folderID,
                    fileManager: fm,
                    authService: authService,
                    session: session
                )
            } catch GoogleDriveSyncError.forbidden, GoogleDriveSyncError.notFound {
                let fallbackFolder = try await createFolder(
                    named: Self.uploadFolderName,
                    parentID: nil,
                    authService: authService,
                    session: session
                )
                _ = try await uploadInkPackage(
                    package,
                    node: node,
                    underUploadFolderID: fallbackFolder.id,
                    fileManager: fm,
                    authService: authService,
                    session: session
                )
            }
            return true
        } catch {
            print("[GoogleDriveSync] Single-doc ink upload failed for \(normalizedDocBaseName): \(error.localizedDescription)")
            return false
        }
    }

    private func uploadInkPackage(
        _ package: LayeredInkPackage,
        node: DocumentNode,
        underUploadFolderID targetFolderID: String,
        fileManager: FileManager,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> Int {
        let normalizedDocFolderName = package.docBaseName.precomposedStringWithCanonicalMapping
        let docFolderID = try await ensureSubfolder(
            named: normalizedDocFolderName,
            parentID: targetFolderID,
            authService: authService,
            session: session
        )

        // Fetch existing child files ONCE to avoid N per-file findFile round trips
        let existingChildren = try await listFiles(
            query: "'\(escapeDriveQueryValue(docFolderID))' in parents and trashed = false",
            pageSize: 1000,
            authService: authService,
            session: session
        )
        var existingFileIDByName: [String: String] = [:]
        for child in existingChildren where child.trashed != true {
            existingFileIDByName[child.name.precomposedStringWithCanonicalMapping] = child.id
        }

        let metaFileName = "\(package.docId).meta.json".precomposedStringWithCanonicalMapping
        var toUpload: [(name: String, data: Data, mimeType: String, hash: String, existingID: String?)] = []

        for file in package.files {
            let normalizedFileName = file.fileName.precomposedStringWithCanonicalMapping
            let fileHash = DrawingStore.sha256Hex(of: file.data)
            let byteCount = file.data.count

            // Skip unchanged binary artifacts (e.g. .drawing / _ink.png) when already uploaded
            if normalizedFileName != metaFileName,
               DrawingStore.shared.hasUploadedInkMatch(
                   documentKey: node.logicalKey,
                   fileName: normalizedFileName,
                   sha256: fileHash,
                   byteCount: byteCount
               ) {
                continue
            }
            toUpload.append((normalizedFileName, file.data, file.mimeType, fileHash, existingFileIDByName[normalizedFileName]))
        }

        var tempPreviewURL: URL? = nil
        if includeFlattenedPreviewPDF,
           let tempURL = DrawingStore.shared.flattenAnnotatedPDFIfPresent(
               documentKey: node.logicalKey,
               sourcePDFURL: node.url
           ) {
            tempPreviewURL = tempURL
            let previewName = "\(normalizedDocFolderName)_preview.pdf".precomposedStringWithCanonicalMapping
            let pdfData = try Data(contentsOf: tempURL)
            let pdfHash = DrawingStore.sha256Hex(of: pdfData)
            if !DrawingStore.shared.hasUploadedInkMatch(
                documentKey: node.logicalKey,
                fileName: previewName,
                sha256: pdfHash,
                byteCount: pdfData.count
            ) {
                toUpload.append((previewName, pdfData, "application/pdf", pdfHash, existingFileIDByName[previewName]))
            }
        }
        defer {
            if let tempPreviewURL {
                try? fileManager.removeItem(at: tempPreviewURL)
            }
        }

        var uploadedFiles = 0
        let totalToUpload = toUpload.count
        var cursor = 0
        while cursor < totalToUpload {
            let end = min(cursor + Self.maxConcurrentUploads, totalToUpload)
            let batch = Array(toUpload[cursor..<end])
            cursor = end
            statusMessage = "正在回传（\(uploadedFiles + 1)–\(end)/\(totalToUpload)）：\(normalizedDocFolderName)"

            let accessTokenSnapshot = activeAccessToken
            let results = await withTaskGroup(
                of: (String, String, Int, Error?).self,
                returning: [(String, String, Int, Error?)].self
            ) { group in
                for entry in batch {
                    group.addTask {
                        do {
                            try await self.upsertFileFastForBatch(
                                name: entry.name,
                                parentID: docFolderID,
                                existingFileID: entry.existingID,
                                data: entry.data,
                                mimeType: entry.mimeType,
                                accessToken: accessTokenSnapshot,
                                session: session
                            )
                            return (entry.name, entry.hash, entry.data.count, nil)
                        } catch {
                            return (entry.name, entry.hash, entry.data.count, error)
                        }
                    }
                }
                var collected: [(String, String, Int, Error?)] = []
                for await r in group {
                    collected.append(r)
                }
                return collected
            }

            for (name, hash, byteCount, err) in results {
                if let err {
                    throw err
                }
                DrawingStore.shared.markInkFileUploaded(
                    documentKey: node.logicalKey,
                    fileName: name,
                    sha256: hash,
                    byteCount: byteCount
                )
                if name == metaFileName, !package.metaSignatureHash.isEmpty {
                    DrawingStore.shared.markInkFileUploaded(
                        documentKey: node.logicalKey,
                        fileName: "\(metaFileName).sig",
                        sha256: package.metaSignatureHash,
                        byteCount: package.metaSignatureByteCount
                    )
                }
                uploadedFiles += 1
            }
        }

        return uploadedFiles
    }

    private func authorizedData(
        for request: URLRequest,
        context: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> Data {
        var authedRequest = request
        authedRequest.setValue("Bearer \(activeAccessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: authedRequest)
        do {
            try validateHTTPResponse(response, context: context)
            return data
        } catch GoogleDriveSyncError.unauthorized {
            let refreshedToken = try await authService.forceRefreshAccessToken()
            activeAccessToken = refreshedToken
            var retryRequest = request
            retryRequest.setValue("Bearer \(refreshedToken)", forHTTPHeaderField: "Authorization")
            let (retryData, retryResponse) = try await session.data(for: retryRequest)
            try validateHTTPResponse(retryResponse, context: context)
            return retryData
        }
    }

    private func authorizedUpload(
        for request: URLRequest,
        from bodyData: Data,
        context: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> Data {
        var authedRequest = request
        authedRequest.setValue("Bearer \(activeAccessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.upload(for: authedRequest, from: bodyData)
        do {
            try validateHTTPResponse(response, context: context)
            return data
        } catch GoogleDriveSyncError.unauthorized {
            let refreshedToken = try await authService.forceRefreshAccessToken()
            activeAccessToken = refreshedToken
            var retryRequest = request
            retryRequest.setValue("Bearer \(refreshedToken)", forHTTPHeaderField: "Authorization")
            let (retryData, retryResponse) = try await session.upload(for: retryRequest, from: bodyData)
            try validateHTTPResponse(retryResponse, context: context)
            return retryData
        }
    }

    private func findFolder(
        named name: String,
        parentID: String?,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> DriveFileMetadata? {
        let escapedName = escapeDriveQueryValue(name)
        var clauses = [
            "name = '\(escapedName)'",
            "mimeType = '\(Self.folderMimeType)'",
            "trashed = false"
        ]
        if let parentID {
            clauses.append("'\(escapeDriveQueryValue(parentID))' in parents")
        }
        let files = try await listFiles(
            query: clauses.joined(separator: " and "),
            pageSize: 20,
            authService: authService,
            session: session
        )
        return files.first
    }

    private func findFile(
        named name: String,
        parentID: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> DriveFileMetadata? {
        let escapedName = escapeDriveQueryValue(name)
        let query = [
            "name = '\(escapedName)'",
            "mimeType != '\(Self.folderMimeType)'",
            "'\(escapeDriveQueryValue(parentID))' in parents",
            "trashed = false"
        ].joined(separator: " and ")
        let files = try await listFiles(
            query: query,
            pageSize: 20,
            authService: authService,
            session: session
        )
        return files.first
    }

    /// Flat batch listing: fetches all non-trashed folders and readable study files in 1–2 API calls,
    /// then reconstructs the tree in memory starting from rootFolderID while excluding non-reading directories.
    private func collectRemoteFilesFlat(
        rootFolderID: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> [RemoteSyncItem] {
        let query = "trashed = false and (mimeType = '\(Self.folderMimeType)' or mimeType = 'application/pdf' or name contains '.html' or name contains '.htm' or name contains '.md' or name contains '.tex')"
        let allEntries = try await listFiles(
            query: query,
            pageSize: 1000,
            authService: authService,
            session: session
        )

        var childrenByParent: [String: [DriveFileMetadata]] = [:]
        childrenByParent.reserveCapacity(128)
        for entry in allEntries {
            guard entry.trashed != true, let parents = entry.parents else { continue }
            for parentID in parents {
                childrenByParent[parentID, default: []].append(entry)
            }
        }

        var results: [RemoteSyncItem] = []
        var visitedFolders: Set<String> = [rootFolderID]

        func walk(folderID: String, parentSegments: [String], depth: Int) {
            guard depth <= Self.maxRecursionDepth,
                  let children = childrenByParent[folderID] else {
                return
            }
            for entry in children {
                let normalizedName = entry.name.precomposedStringWithCanonicalMapping
                if normalizedName.hasPrefix(".") {
                    continue
                }
                if entry.mimeType == Self.folderMimeType {
                    if Self.shouldExcludeFolder(named: normalizedName) {
                        continue
                    }
                    guard !visitedFolders.contains(entry.id) else { continue }
                    visitedFolders.insert(entry.id)
                    walk(folderID: entry.id, parentSegments: parentSegments + [normalizedName], depth: depth + 1)
                } else {
                    if let mime = entry.mimeType, mime.hasPrefix("application/vnd.google-apps.") {
                        continue
                    }
                    let ext = (normalizedName as NSString).pathExtension.lowercased()
                    guard Self.supportedExtensions.contains(ext) else {
                        continue
                    }
                    let segments = parentSegments + [normalizedName]
                    let relativePath = segments.joined(separator: "/").precomposedStringWithCanonicalMapping
                    results.append(RemoteSyncItem(relativePath: relativePath, segments: segments, metadata: entry))
                }
            }
        }

        walk(folderID: rootFolderID, parentSegments: [], depth: 0)
        return results
    }

    nonisolated private func upsertFileFastForBatch(
        name: String,
        parentID: String,
        existingFileID: String?,
        data: Data,
        mimeType: String,
        accessToken: String,
        session: URLSession
    ) async throws {
        let request: URLRequest
        let payload: Data
        if let existingFileID {
            guard let url = URL(string: "\(Self.uploadAPIBase)/\(existingFileID)?uploadType=media") else {
                throw GoogleDriveSyncError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "PATCH"
            req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request = req
            payload = data
        } else {
            guard let url = URL(string: "\(Self.uploadAPIBase)?uploadType=multipart&fields=id,name") else {
                throw GoogleDriveSyncError.invalidURL
            }
            let boundary = "StudyOS-\(UUID().uuidString)"
            let metadata = DriveCreateFileBody(name: name, mimeType: mimeType, parents: [parentID])
            let metadataJSON = try JSONEncoder().encode(metadata)
            var body = Data()
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
            body.append(metadataJSON)
            body.append(Data("\r\n--\(boundary)\r\n".utf8))
            body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request = req
            payload = body
        }
        let (_, response) = try await session.upload(for: request, from: payload)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveSyncError.invalidResponse
        }
        switch http.statusCode {
        case 200...299:
            return
        case 401:
            throw GoogleDriveSyncError.unauthorized
        case 403:
            throw GoogleDriveSyncError.forbidden(name)
        case 404:
            throw GoogleDriveSyncError.notFound(name)
        default:
            throw GoogleDriveSyncError.httpStatus(http.statusCode, name)
        }
    }

    private func collectRemoteFiles(
        inFolderID folderID: String,
        parentSegments: [String],
        depth: Int,
        authService: GoogleDriveAuthService,
        session: URLSession,
        into results: inout [RemoteSyncItem]
    ) async throws {
        let query = "'\(escapeDriveQueryValue(folderID))' in parents and trashed = false"
        let children = try await listFiles(
            query: query,
            pageSize: 1000,
            authService: authService,
            session: session
        )

        for entry in children {
            if entry.trashed == true {
                continue
            }
            let normalizedName = entry.name.precomposedStringWithCanonicalMapping
            if normalizedName.hasPrefix(".") {
                continue
            }
            if entry.mimeType == Self.folderMimeType {
                if Self.shouldExcludeFolder(named: normalizedName) {
                    continue
                }
                if depth >= Self.maxRecursionDepth {
                    continue
                }
                try await collectRemoteFiles(
                    inFolderID: entry.id,
                    parentSegments: parentSegments + [normalizedName],
                    depth: depth + 1,
                    authService: authService,
                    session: session,
                    into: &results
                )
            } else {
                if let mime = entry.mimeType, mime.hasPrefix("application/vnd.google-apps.") {
                    continue
                }
                let ext = (normalizedName as NSString).pathExtension.lowercased()
                guard Self.supportedExtensions.contains(ext) else {
                    continue
                }
                let segments = parentSegments + [normalizedName]
                let relativePath = segments.joined(separator: "/").precomposedStringWithCanonicalMapping
                results.append(RemoteSyncItem(relativePath: relativePath, segments: segments, metadata: entry))
            }
        }
    }

    private func listFiles(
        query: String,
        pageSize: Int,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> [DriveFileMetadata] {
        var collected: [DriveFileMetadata] = []
        var pageToken: String?

        repeat {
            guard var components = URLComponents(string: Self.filesAPIBase) else {
                throw GoogleDriveSyncError.invalidURL
            }
            var items: [URLQueryItem] = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "spaces", value: "drive"),
                URLQueryItem(name: "pageSize", value: String(pageSize)),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime,size,parents,trashed)")
            ]
            if let pageToken, !pageToken.isEmpty {
                items.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = items
            guard let url = components.url else {
                throw GoogleDriveSyncError.invalidURL
            }

            let request = URLRequest(url: url)
            let data = try await authorizedData(
                for: request,
                context: "files.list",
                authService: authService,
                session: session
            )
            let decoded = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
            collected.append(contentsOf: decoded.files)
            pageToken = decoded.nextPageToken
        } while pageToken != nil && !(pageToken?.isEmpty ?? true)

        return collected
    }

    private func downloadFile(
        fileID: String,
        context: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> Data {
        guard var components = URLComponents(string: "\(Self.filesAPIBase)/\(fileID)") else {
            throw GoogleDriveSyncError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "alt", value: "media")]
        guard let url = components.url else {
            throw GoogleDriveSyncError.invalidURL
        }

        let request = URLRequest(url: url)
        return try await authorizedData(
            for: request,
            context: context,
            authService: authService,
            session: session
        )
    }

    private func ensureUploadFolder(
        underRootID rootFolderID: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> (folderID: String, usedDriveRootFallback: Bool, createdAppOwnedAtRoot: Bool) {
        if let existing = try await findFolder(
            named: Self.uploadFolderName,
            parentID: rootFolderID,
            authService: authService,
            session: session
        ) {
            return (existing.id, false, false)
        }

        do {
            let created = try await createFolder(
                named: Self.uploadFolderName,
                parentID: rootFolderID,
                authService: authService,
                session: session
            )
            return (created.id, false, false)
        } catch GoogleDriveSyncError.forbidden, GoogleDriveSyncError.notFound {
            // drive.file scope may reject creating children inside a folder not created by this app.
            if let rootExisting = try await findFolder(
                named: Self.uploadFolderName,
                parentID: "root",
                authService: authService,
                session: session
            ) {
                return (rootExisting.id, true, false)
            }
            let rootCreated = try await createFolder(
                named: Self.uploadFolderName,
                parentID: nil,
                authService: authService,
                session: session
            )
            return (rootCreated.id, true, true)
        }
    }

    private func createFolder(
        named name: String,
        parentID: String?,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> DriveFileMetadata {
        guard let url = URL(string: "\(Self.filesAPIBase)?fields=id,name,mimeType") else {
            throw GoogleDriveSyncError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let payload = DriveCreateFileBody(
            name: name,
            mimeType: Self.folderMimeType,
            parents: parentID.map { [$0] }
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let data = try await authorizedData(
            for: request,
            context: name,
            authService: authService,
            session: session
        )
        let created = try JSONDecoder().decode(DriveFileMetadata.self, from: data)
        guard !created.id.isEmpty else {
            throw GoogleDriveSyncError.folderCreationFailed(name)
        }
        return created
    }

    private func ensureSubfolder(
        named name: String,
        parentID: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws -> String {
        if let existing = try await findFolder(
            named: name,
            parentID: parentID,
            authService: authService,
            session: session
        ) {
            return existing.id
        }
        let created = try await createFolder(
            named: name,
            parentID: parentID,
            authService: authService,
            session: session
        )
        return created.id
    }

    private func upsertFile(
        name: String,
        parentID: String,
        data: Data,
        mimeType: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws {
        if let existing = try await findFile(
            named: name,
            parentID: parentID,
            authService: authService,
            session: session
        ) {
            try await updateFileMedia(
                fileID: existing.id,
                data: data,
                mimeType: mimeType,
                context: name,
                authService: authService,
                session: session
            )
        } else {
            try await createMultipartFile(
                name: name,
                parentID: parentID,
                data: data,
                mimeType: mimeType,
                authService: authService,
                session: session
            )
        }
    }

    private func updateFileMedia(
        fileID: String,
        data: Data,
        mimeType: String,
        context: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws {
        guard let url = URL(string: "\(Self.uploadAPIBase)/\(fileID)?uploadType=media") else {
            throw GoogleDriveSyncError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")

        _ = try await authorizedUpload(
            for: request,
            from: data,
            context: context,
            authService: authService,
            session: session
        )
    }

    private func createMultipartFile(
        name: String,
        parentID: String,
        data: Data,
        mimeType: String,
        authService: GoogleDriveAuthService,
        session: URLSession
    ) async throws {
        guard let url = URL(string: "\(Self.uploadAPIBase)?uploadType=multipart&fields=id,name") else {
            throw GoogleDriveSyncError.invalidURL
        }
        let boundary = "StudyOS-\(UUID().uuidString)"
        let metadata = DriveCreateFileBody(
            name: name,
            mimeType: mimeType,
            parents: [parentID]
        )
        let metadataJSON = try JSONEncoder().encode(metadata)

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metadataJSON)
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        _ = try await authorizedUpload(
            for: request,
            from: body,
            context: name,
            authService: authService,
            session: session
        )
    }

    // MARK: - Helpers

    private func validateHTTPResponse(_ response: URLResponse, context: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveSyncError.invalidResponse
        }
        switch http.statusCode {
        case 200...299:
            return
        case 401:
            throw GoogleDriveSyncError.unauthorized
        case 403:
            throw GoogleDriveSyncError.forbidden(context)
        case 404:
            throw GoogleDriveSyncError.notFound(context)
        default:
            throw GoogleDriveSyncError.httpStatus(http.statusCode, context)
        }
    }

    private func escapeDriveQueryValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    private func validateRelativeSegments(_ segments: [String], rawPath: String) throws -> [String] {
        guard !segments.isEmpty,
              !rawPath.isEmpty,
              !rawPath.hasPrefix("/"),
              !rawPath.hasPrefix("\\"),
              !rawPath.contains("\\"),
              !rawPath.contains(":"),
              !rawPath.contains("\0"),
              !containsControlCharacters(rawPath) else {
            throw GoogleDriveSyncError.unsafeRelativePath(rawPath)
        }
        for seg in segments {
            if seg.isEmpty ||
                seg == "." ||
                seg == ".." ||
                seg.contains("/") ||
                seg.contains("\\") ||
                seg.contains(":") ||
                seg.contains("\0") ||
                containsControlCharacters(seg) {
                throw GoogleDriveSyncError.unsafeRelativePath(rawPath)
            }
        }
        return segments
    }

    private func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

    private func normalizedPathComponents(for url: URL) -> [String] {
        var components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            .map { $0.precomposedStringWithCanonicalMapping }
        while components.count > 1 && components.last == "/" {
            components.removeLast()
        }
        return components
    }

    private func isStrictlyInsideRoot(_ candidateURL: URL, rootComponents: [String]) -> Bool {
        let candidateComponents = normalizedPathComponents(for: candidateURL)
        guard candidateComponents.count > rootComponents.count else {
            return false
        }
        return Array(candidateComponents.prefix(rootComponents.count)) == rootComponents
    }

    nonisolated private func downloadFileDataForBatch(
        fileID: String,
        expectedSize: Int?,
        accessToken: String,
        session: URLSession
    ) async throws -> Data {
        guard var components = URLComponents(string: "\(Self.filesAPIBase)/\(fileID)") else {
            throw GoogleDriveSyncError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "alt", value: "media")]
        guard let url = components.url else {
            throw GoogleDriveSyncError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveSyncError.invalidResponse
        }
        switch http.statusCode {
        case 200...299:
            break
        case 401:
            throw GoogleDriveSyncError.unauthorized
        case 403:
            throw GoogleDriveSyncError.forbidden(fileID)
        case 404:
            throw GoogleDriveSyncError.notFound(fileID)
        default:
            throw GoogleDriveSyncError.httpStatus(http.statusCode, fileID)
        }
        if let expectedSize, expectedSize > 0, data.count != expectedSize {
            throw GoogleDriveSyncError.invalidResponse
        }
        return data
    }

    nonisolated private static func atomicWriteViaPartFile(data: Data, to destinationURL: URL) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let partURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).part")
        do {
            try data.write(to: partURL, options: [.atomic])
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: partURL)
            } else {
                try fm.moveItem(at: partURL, to: destinationURL)
            }
        } catch {
            try? fm.removeItem(at: partURL)
            throw error
        }
    }

    private func isUnchanged(
        item: DriveFileMetadata,
        at destinationURL: URL,
        cached: CachedDriveFile?,
        fileManager: FileManager
    ) -> Bool {
        guard fileManager.fileExists(atPath: destinationURL.path),
              let cached,
              cached.fileID == item.id else {
            return false
        }
        // Guard against truncated/corrupted local files by checking actual disk size
        if let remoteSizeStr = item.size,
           let expectedSize = Int64(remoteSizeStr),
           expectedSize > 0,
           let attrs = try? fileManager.attributesOfItem(atPath: destinationURL.path),
           let diskSize = (attrs[.size] as? NSNumber)?.int64Value,
           diskSize != expectedSize {
            return false
        }
        if let remoteMD5 = item.md5Checksum, !remoteMD5.isEmpty {
            return cached.md5Checksum?.lowercased() == remoteMD5.lowercased()
        }
        let modifiedMatches = (item.modifiedTime != nil && cached.modifiedTime == item.modifiedTime)
        let sizeMatches = (item.size != nil && cached.size == item.size)
        return modifiedMatches && (item.size == nil || sizeMatches)
    }

    private func loadSyncCache() -> [String: CachedDriveFile] {
        guard let data = UserDefaults.standard.data(forKey: Self.syncCacheDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: CachedDriveFile].self, from: data) else {
            return [:]
        }
        var normalized: [String: CachedDriveFile] = [:]
        normalized.reserveCapacity(decoded.count)
        for (key, value) in decoded {
            normalized[key.precomposedStringWithCanonicalMapping] = value
        }
        return normalized
    }

    private func saveSyncCache(_ cache: [String: CachedDriveFile]) {
        var normalized: [String: CachedDriveFile] = [:]
        normalized.reserveCapacity(cache.count)
        for (key, value) in cache {
            normalized[key.precomposedStringWithCanonicalMapping] = value
        }
        if let encoded = try? JSONEncoder().encode(normalized) {
            UserDefaults.standard.set(encoded, forKey: Self.syncCacheDefaultsKey)
        }
    }

    private static func shouldExcludeFolder(named normalizedName: String) -> Bool {
        if excludedFolderNames.contains(normalizedName) {
            return true
        }
        return normalizedName.contains("待清理")
    }

    private func collectPDFNodes(from nodes: [DocumentNode]) -> [DocumentNode] {
        var result: [DocumentNode] = []
        for node in nodes {
            if node.isDirectory {
                let normalizedName = node.name.precomposedStringWithCanonicalMapping
                if Self.shouldExcludeFolder(named: normalizedName) {
                    continue
                }
                if let children = node.children {
                    result.append(contentsOf: collectPDFNodes(from: children))
                }
            } else if node.kind == .pdf {
                let normalizedPath = node.relativePath.precomposedStringWithCanonicalMapping
                if normalizedPath.contains("待清理") {
                    continue
                }
                result.append(node)
            }
        }
        return result
    }
}

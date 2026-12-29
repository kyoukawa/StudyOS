import CryptoKit
import Foundation
import SwiftUI

/// Persistent queue of documents & page indices that failed or timed out while uploading.
/// Stored in Application Support so offline strokes survive app restarts and auto-drain on recovery.
@MainActor
final class OfflineUploadQueue: ObservableObject {
    static let shared = OfflineUploadQueue()

    struct Entry: Codable, Equatable {
        let relativePath: String
        var pageIndices: [Int]
        var notebookIndices: [Int]
        var updatedAt: TimeInterval
    }

    private let fileURL: URL
    @Published private(set) var entriesByPath: [String: Entry] = [:]

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent(".studyos-ink", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("offline_upload_queue.json")
        load()
    }

    var isEmpty: Bool { entriesByPath.isEmpty }

    func enqueue(relativePath: String, pageIndices: Set<Int>?, notebookIndices: Set<Int>?) {
        let key = relativePath.precomposedStringWithCanonicalMapping
        guard !key.isEmpty else { return }
        var existing = entriesByPath[key] ?? Entry(relativePath: key, pageIndices: [], notebookIndices: [], updatedAt: Date().timeIntervalSince1970)
        if let pageIndices {
            existing.pageIndices = Array(Set(existing.pageIndices).union(pageIndices)).sorted()
        }
        if let notebookIndices {
            existing.notebookIndices = Array(Set(existing.notebookIndices).union(notebookIndices)).sorted()
        }
        existing.updatedAt = Date().timeIntervalSince1970
        entriesByPath[key] = existing
        save()
    }

    func markUploaded(relativePath: String, pageIndices: Set<Int>?, notebookIndices: Set<Int>?) {
        let key = relativePath.precomposedStringWithCanonicalMapping
        guard var existing = entriesByPath[key] else { return }
        if let pageIndices {
            existing.pageIndices = Array(Set(existing.pageIndices).subtracting(pageIndices)).sorted()
        } else {
            existing.pageIndices.removeAll()
        }
        if let notebookIndices {
            existing.notebookIndices = Array(Set(existing.notebookIndices).subtracting(notebookIndices)).sorted()
        } else if pageIndices == nil {
            existing.notebookIndices.removeAll()
        }
        if existing.pageIndices.isEmpty && existing.notebookIndices.isEmpty {
            entriesByPath.removeValue(forKey: key)
        } else {
            existing.updatedAt = Date().timeIntervalSince1970
            entriesByPath[key] = existing
        }
        save()
    }

    func pendingEntries() -> [Entry] {
        entriesByPath.values.sorted { $0.updatedAt < $1.updatedAt }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return
        }
        entriesByPath = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entriesByPath) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }
}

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
    case rootFolderNotSelected
    case rootFolderNotFound(String)
    case documentsDirectoryUnavailable
    case invalidURL
    case invalidResponse
    case unauthorized
    case forbidden(String)
    case notFound(String)
    case conflict(String)
    case httpStatus(Int, String)
    case unsafeRelativePath(String)
    case folderCreationFailed(String)
    case partialUploadFailure(String, [String])

    var errorDescription: String? {
        switch self {
        case .rootFolderNotSelected:
            return "请先在「设置 → 资料库根目录」中选择一个 Google Drive 文件夹。"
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
        case .conflict(let context):
            return "Google Drive 检测到版本冲突（HTTP 409/412），已保留副本：\(context)"
        case .httpStatus(let code, let context):
            return "Google Drive API 错误（HTTP \(code)）：\(context)"
        case .unsafeRelativePath(let path):
            return "检测到不安全的文件路径：\(path)"
        case .folderCreationFailed(let name):
            return "无法在 Google Drive 中创建「\(name)」文件夹。"
        case .partialUploadFailure(let docName, let failedFiles):
            let preview = failedFiles.prefix(6).joined(separator: "、")
            let suffix = failedFiles.count > 6 ? " 等 \(failedFiles.count) 个文件" : ""
            return "「\(docName)」部分文件回传失败（已跳过更新 meta.json）：\(preview)\(suffix)"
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

struct DriveFolderOption: Identifiable, Equatable {
    let id: String
    let name: String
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
    private static let folderMimeType = "application/vnd.google-apps.folder"
    private static let maxRecursionDepth = 6
    private static let maxConcurrentDownloads = 6
    private static let maxConcurrentUploads = 4
    private static let maxRetryAttempts = 2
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
    @Published var uploadingDocumentPaths: Set<String> = []
    @Published var isManualSyncActive: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var lastSyncAt: Date?
    @Published var lastSyncDurationSeconds: TimeInterval?
    @Published private(set) var selectedRootFolderID: String = ""
    @Published private(set) var selectedRootFolderName: String = ""

    var hasSelectedRootFolder: Bool {
        !selectedRootFolderID.isEmpty
    }
    var includeFlattenedPreviewPDF: Bool = true
    private var activeAccessToken: String = ""

    init() {
        let ts = UserDefaults.standard.double(forKey: Self.lastSyncDefaultsKey)
        if ts > 0 {
            lastSyncAt = Date(timeIntervalSince1970: ts)
        }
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

    func listFolders(parentID: String, authService: GoogleDriveAuthService) async throws -> [DriveFolderOption] {
        activeAccessToken = try await authService.validAccessToken()
        defer { activeAccessToken = "" }
        let escapedParent = escapeDriveQueryValue(parentID)
        let query = [
            "mimeType = '\(Self.folderMimeType)'",
            "'\(escapedParent)' in parents",
            "trashed = false"
        ].joined(separator: " and ")
        let files = try await listFiles(
            query: query,
            pageSize: 100,
            authService: authService,
            session: Self.sharedSession
        )
        return files
            .map { DriveFolderOption(id: $0.id, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func createSubfolder(named name: String, parentID: String, authService: GoogleDriveAuthService) async throws -> DriveFolderOption {
        activeAccessToken = try await authService.validAccessToken()
        defer { activeAccessToken = "" }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = try await createFolder(
            named: trimmed.isEmpty ? Self.suggestedRootFolderName : trimmed,
            parentID: parentID == "root" ? nil : parentID,
            authService: authService,
            session: Self.sharedSession
        )
        return DriveFolderOption(id: folder.id, name: folder.name)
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

            // Step 1: Require user-selected Google Drive root folder (no hardcoded personal folder)
            let rootFolderID = selectedRootFolderID.isEmpty
                ? (UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey) ?? "")
                : selectedRootFolderID
            guard !rootFolderID.isEmpty else {
                throw GoogleDriveSyncError.rootFolderNotSelected
            }

            // Step 2: Single flat batch query + in-memory tree traversal (eliminates N serial folder requests)
            statusMessage = "正在快速扫描 Google Drive 资料目录…"
            let remoteItems = try await collectRemoteFilesFlat(
                rootFolderID: rootFolderID,
                authService: authService,
                session: session
            )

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
                                let fileData = try await self.downloadFileDataWithRetry(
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
            var uploadFailureDetails: [String] = []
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
                    uploadFailureDetails.append(error.localizedDescription)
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
            let uploadFailedNote: String
            if uploadFailedCount > 0 {
                let detailPreview = uploadFailureDetails.prefix(2).joined(separator: "；")
                uploadFailedNote = detailPreview.isEmpty
                    ? "，回传失败 \(uploadFailedCount) 份"
                    : "，回传失败 \(uploadFailedCount) 份（\(detailPreview)）"
            } else {
                uploadFailedNote = ""
            }
            statusMessage = "Google Drive 同步完成：新增 \(addedCount) / 更新 \(updatedCount) / 移动 \(movedCount) / 跳过 \(skippedCount) / 清理 \(removedCount)，回传批注 \(uploadedCount) 份（\(uploadedFileCount) 个文件）\(failedNote)\(uploadFailedNote)\(fallbackNote)\(elapsedNote)"
        } catch {
            let message = "Google Drive 同步失败：\(error.localizedDescription)"
            errorMessage = message
            statusMessage = nil
        }
    }

    // MARK: - Drive API Queries & Operations

    enum SingleDocUploadOutcome: Sendable {
        case uploaded
        case skipped
        case failed
        case timedOut
    }

    @discardableResult
    func uploadSingleDocumentInk(
        for node: DocumentNode,
        authService: GoogleDriveAuthService,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil
    ) async -> Bool {
        let outcome = await uploadSingleDocumentInkDetailed(
            for: node,
            authService: authService,
            targetPageIndices: targetPageIndices,
            targetNotebookIndices: targetNotebookIndices
        )
        return outcome == .uploaded
    }

    func uploadSingleDocumentInkWithTimeout(
        for node: DocumentNode,
        authService: GoogleDriveAuthService,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil,
        timeoutSeconds: Double = 5.0
    ) async -> SingleDocUploadOutcome {
        guard authService.isSignedIn, node.kind == .pdf else { return .skipped }
        let clampedTimeout = max(1.0, timeoutSeconds)
        final class ResumeGate {
            var hasResumed = false
        }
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
                try? await Task.sleep(nanoseconds: UInt64(clampedTimeout * 1_000_000_000))
                guard !gate.hasResumed else { return }
                gate.hasResumed = true
                // Keep uploadTask running in background so pending page artifacts + meta.json still finish cleanly.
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
            return .skipped
        }

        let fm = FileManager.default
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        uploadingDocumentPaths.insert(normalizedRelativePath)
        defer {
            uploadingDocumentPaths.remove(normalizedRelativePath)
            session.finishTasksAndInvalidate()
        }

        do {
            activeAccessToken = try await authService.validAccessToken()
            let rootFolderID = selectedRootFolderID.isEmpty
                ? (UserDefaults.standard.string(forKey: Self.rootFolderIDDefaultsKey) ?? "")
                : selectedRootFolderID
            guard !rootFolderID.isEmpty else {
                throw GoogleDriveSyncError.rootFolderNotSelected
            }
            let resolved = try await ensureUploadFolder(
                underRootID: rootFolderID,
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
            OfflineUploadQueue.shared.markUploaded(
                relativePath: normalizedRelativePath,
                pageIndices: targetPageIndices,
                notebookIndices: targetNotebookIndices
            )
            return .uploaded
        } catch {
            OfflineUploadQueue.shared.enqueue(
                relativePath: normalizedRelativePath,
                pageIndices: targetPageIndices,
                notebookIndices: targetNotebookIndices
            )
            print("[GoogleDriveSync] Single-doc ink upload failed for \(normalizedDocBaseName): \(error.localizedDescription)")
            return .failed
        }
    }

    /// Hot-updates declarative `.studyui.json` classroom cards from Google Drive into local cache.
    /// Validates JSON decoding as `StudyUINode` before atomically replacing cached copies.
    func refreshStudyUICards(authService: GoogleDriveAuthService) async throws -> Int {
        guard authService.isSignedIn else { return 0 }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        activeAccessToken = try await authService.validAccessToken()
        let query = "name contains '.studyui.json' and trashed = false"
        let files = try await listFiles(
            query: query,
            pageSize: 100,
            authService: authService,
            session: session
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

            let data = try await downloadFile(
                fileID: file.id,
                context: safeName,
                authService: authService,
                session: session
            )
            // Validate before replacing so a broken JSON never overwrites a working card.
            guard StudyUIParser.validate(data: data) != nil else {
                print("[GoogleDriveSync] Skipped invalid StudyUI JSON: \(safeName)")
                continue
            }
            let tmpURL = cacheDir.appendingPathComponent(".tmp_\(UUID().uuidString)_\(safeName)")
            try data.write(to: tmpURL, options: .atomic)
            if FileManager.default.fileExists(atPath: targetURL.path) {
                _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: targetURL)
            }
            if !remoteModified.isEmpty {
                knownModified[file.id] = remoteModified
            }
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

        let entries = OfflineUploadQueue.shared.pendingEntries()
        for entry in entries {
            guard let node = findNode(relativePath: entry.relativePath, in: workspaceStore.rootNodes),
                  node.kind == .pdf else {
                continue
            }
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
        var existingMetadataByName: [String: DriveFileMetadata] = [:]
        for child in existingChildren where child.trashed != true {
            let norm = child.name.precomposedStringWithCanonicalMapping
            existingFileIDByName[norm] = child.id
            existingMetadataByName[norm] = child
        }

        let conflictFormatter = DateFormatter()
        conflictFormatter.locale = Locale(identifier: "en_US_POSIX")
        conflictFormatter.dateFormat = "yyyyMMdd-HHmmss"
        let conflictStamp = conflictFormatter.string(from: Date())
        var conflictCopyNames: [String] = []

        func makeConflictName(for fileName: String) -> String {
            let ns = fileName as NSString
            let base = ns.deletingPathExtension
            let ext = ns.pathExtension
            return ext.isEmpty
                ? "\(base)_conflict_\(conflictStamp)"
                : "\(base)_conflict_\(conflictStamp).\(ext)"
        }

        let metaFileName = "\(package.docId).meta.json".precomposedStringWithCanonicalMapping
        var artifactUploads: [(name: String, uploadName: String, data: Data, mimeType: String, hash: String, existingID: String?)] = []
        var metaUpload: (name: String, data: Data, mimeType: String, hash: String, existingID: String?)?

        for file in package.files {
            let normalizedFileName = file.fileName.precomposedStringWithCanonicalMapping
            let fileHash = DrawingStore.sha256Hex(of: file.data)
            let byteCount = file.data.count

            if normalizedFileName == metaFileName {
                metaUpload = (normalizedFileName, file.data, file.mimeType, fileHash, existingFileIDByName[normalizedFileName])
                continue
            }

            // Skip unchanged binary artifacts (e.g. .drawing / _ink.png) when already uploaded
            if DrawingStore.shared.hasUploadedInkMatch(
                documentKey: node.logicalKey,
                fileName: normalizedFileName,
                sha256: fileHash,
                byteCount: byteCount
            ) {
                continue
            }

            // Conflict protection: never silently overwrite a remote .drawing whose MD5 changed unexpectedly
            var uploadName = normalizedFileName
            var targetExistingID = existingFileIDByName[normalizedFileName]
            if normalizedFileName.hasSuffix(".drawing"),
               let remoteMeta = existingMetadataByName[normalizedFileName],
               let remoteMD5 = remoteMeta.md5Checksum?.lowercased(),
               !remoteMD5.isEmpty {
                let localMD5 = Insecure.MD5.hash(data: file.data).map { String(format: "%02x", $0) }.joined()
                if localMD5 != remoteMD5 {
                    uploadName = makeConflictName(for: normalizedFileName)
                    targetExistingID = nil
                    conflictCopyNames.append(uploadName)
                }
            }
            artifactUploads.append((normalizedFileName, uploadName, file.data, file.mimeType, fileHash, targetExistingID))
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
                artifactUploads.append((previewName, previewName, pdfData, "application/pdf", pdfHash, existingFileIDByName[previewName]))
            }
        }
        defer {
            if let tempPreviewURL {
                try? fileManager.removeItem(at: tempPreviewURL)
            }
        }

        var uploadedFiles = 0
        let totalToUpload = artifactUploads.count + (metaUpload != nil ? 1 : 0)
        let accessTokenSnapshot = activeAccessToken

        // Phase 1: Upload all .drawing / _ink.png / _preview.pdf artifacts with sliding-window concurrency (max 4).
        // Each file retries up to 2 times with exponential backoff on 429 / 5xx / transient network errors.
        // HTTP 409/412 conflicts are saved as conflict copies instead of overwriting remote ink.
        var failedArtifacts: [(name: String, error: Error)] = []
        if !artifactUploads.isEmpty {
            await withTaskGroup(of: (String, String, Int, Error?).self) { group in
                var nextIndex = 0

                func enqueueNext() {
                    guard nextIndex < artifactUploads.count else { return }
                    let entry = artifactUploads[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        do {
                            try await self.upsertFileWithRetry(
                                name: entry.uploadName,
                                parentID: docFolderID,
                                existingFileID: entry.existingID,
                                data: entry.data,
                                mimeType: entry.mimeType,
                                accessToken: accessTokenSnapshot,
                                session: session
                            )
                            return (entry.name, entry.hash, entry.data.count, nil)
                        } catch GoogleDriveSyncError.conflict {
                            let fallbackName = await makeConflictName(for: entry.name)
                            do {
                                try await self.upsertFileWithRetry(
                                    name: fallbackName,
                                    parentID: docFolderID,
                                    existingFileID: nil,
                                    data: entry.data,
                                    mimeType: entry.mimeType,
                                    accessToken: accessTokenSnapshot,
                                    session: session
                                )
                                return (fallbackName, entry.hash, entry.data.count, nil)
                            } catch {
                                return (entry.name, entry.hash, entry.data.count, error)
                            }
                        } catch {
                            return (entry.name, entry.hash, entry.data.count, error)
                        }
                    }
                }

                let initialCount = min(Self.maxConcurrentUploads, artifactUploads.count)
                for _ in 0..<initialCount {
                    enqueueNext()
                }

                var completed = 0
                while let (name, hash, byteCount, err) = await group.next() {
                    completed += 1
                    statusMessage = "正在并发回传（\(completed)/\(totalToUpload)）：\(normalizedDocFolderName)"
                    if let err {
                        failedArtifacts.append((name, err))
                    } else {
                        DrawingStore.shared.markInkFileUploaded(
                            documentKey: node.logicalKey,
                            fileName: name,
                            sha256: hash,
                            byteCount: byteCount
                        )
                        uploadedFiles += 1
                    }
                    enqueueNext()
                }
            }
        }

        // Phase 2 (strict barrier): NEVER upload .meta.json if any artifact failed.
        if !failedArtifacts.isEmpty {
            for (_, err) in failedArtifacts {
                if case GoogleDriveSyncError.unauthorized = err {
                    throw GoogleDriveSyncError.unauthorized
                }
                if err is CancellationError {
                    throw CancellationError()
                }
            }
            let failedNames = failedArtifacts.map { $0.name }.sorted()
            print("[GoogleDriveSync] Partial upload failure for \(normalizedDocFolderName), skipped meta.json: \(failedNames.joined(separator: ", "))")
            throw GoogleDriveSyncError.partialUploadFailure(normalizedDocFolderName, failedNames)
        }

        if let meta = metaUpload {
            statusMessage = "正在提交索引（\(totalToUpload)/\(totalToUpload)）：\(normalizedDocFolderName)"
            try await upsertFileWithRetry(
                name: meta.name,
                parentID: docFolderID,
                existingFileID: meta.existingID,
                data: meta.data,
                mimeType: meta.mimeType,
                accessToken: accessTokenSnapshot,
                session: session
            )
            DrawingStore.shared.markInkFileUploaded(
                documentKey: node.logicalKey,
                fileName: meta.name,
                sha256: meta.hash,
                byteCount: meta.data.count
            )
            if !package.metaSignatureHash.isEmpty {
                DrawingStore.shared.markInkFileUploaded(
                    documentKey: node.logicalKey,
                    fileName: "\(metaFileName).sig",
                    sha256: package.metaSignatureHash,
                    byteCount: package.metaSignatureByteCount
                )
            }
            uploadedFiles += 1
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

    nonisolated private static func isRetryableError(_ error: Error) -> Bool {
        if let driveError = error as? GoogleDriveSyncError {
            switch driveError {
            case .httpStatus(let code, _):
                return code == 429 || (500...599).contains(code)
            case .invalidResponse:
                return true
            default:
                return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet:
                return true
            default:
                return false
            }
        }
        return false
    }

    nonisolated private func upsertFileWithRetry(
        name: String,
        parentID: String,
        existingFileID: String?,
        data: Data,
        mimeType: String,
        accessToken: String,
        session: URLSession
    ) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                try await upsertFileFastForBatch(
                    name: name,
                    parentID: parentID,
                    existingFileID: existingFileID,
                    data: data,
                    mimeType: mimeType,
                    accessToken: accessToken,
                    session: session
                )
                return
            } catch {
                guard attempt < Self.maxRetryAttempts, Self.isRetryableError(error) else {
                    throw error
                }
                let backoffNs: UInt64 = attempt == 0 ? 500_000_000 : 1_200_000_000
                attempt += 1
                try await Task.sleep(nanoseconds: backoffNs)
            }
        }
    }

    nonisolated private func downloadFileDataWithRetry(
        fileID: String,
        expectedSize: Int?,
        accessToken: String,
        session: URLSession
    ) async throws -> Data {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await downloadFileDataForBatch(
                    fileID: fileID,
                    expectedSize: expectedSize,
                    accessToken: accessToken,
                    session: session
                )
            } catch {
                guard attempt < Self.maxRetryAttempts, Self.isRetryableError(error) else {
                    throw error
                }
                let backoffNs: UInt64 = attempt == 0 ? 500_000_000 : 1_200_000_000
                attempt += 1
                try await Task.sleep(nanoseconds: backoffNs)
            }
        }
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
        case 409, 412:
            throw GoogleDriveSyncError.conflict(name)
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

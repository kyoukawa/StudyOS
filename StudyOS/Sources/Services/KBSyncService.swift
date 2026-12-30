import Foundation
import SwiftUI

struct SyncManifest: Codable, Sendable {
    let generated_at: String
    let files: [SyncManifestEntry]
}

struct SyncManifestEntry: Codable, Sendable {
    let path: String
    let size: Int64
    let mtime: Double
    let sha256: String
}

private enum KBSyncError: LocalizedError {
    case invalidServerURL
    case documentsDirectoryUnavailable
    case invalidResponse
    case unauthorized
    case forbidden(String)
    case httpStatus(Int, String)
    case unsafeRelativePath(String)
    case hashMismatch(String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL: return "请先在设置中配置有效的同步服务器地址（例如 http://192.168.x.x:8765）"
        case .documentsDirectoryUnavailable: return "无法访问本地资料库目录。"
        case .invalidResponse: return "服务器返回了无效响应。"
        case .unauthorized: return "鉴权失败（HTTP 401）：请检查设置中的 Bearer Token。"
        case .forbidden(let ctx): return "访问被拒绝（HTTP 403）：\(ctx)"
        case .httpStatus(let code, let ctx): return "服务器返回错误（HTTP \(code)）：\(ctx)"
        case .unsafeRelativePath(let path): return "检测到不安全的文件路径：\(path)"
        case .hashMismatch(let path): return "文件校验失败（SHA-256 不匹配）：\(path)"
        }
    }
}

@MainActor
final class KBSyncService: ObservableObject {
    private static let serverURLDefaultsKey = "studyos.kbSyncServerURL"
    private static let fileHashesDefaultsKey = "studyos.kbSyncFileHashes"

    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    @Published var serverURLString: String {
        didSet { UserDefaults.standard.set(serverURLString, forKey: Self.serverURLDefaultsKey) }
    }
    @Published var isSyncing: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var lastSyncAt: Date?

    var hasBearerToken: Bool {
        !(KeychainStore.load(key: KeychainStore.Keys.syncBearerToken)?.isEmpty ?? true)
    }

    init() {
        serverURLString = UserDefaults.standard.string(forKey: Self.serverURLDefaultsKey) ?? ""
    }

    func sync(workspaceStore: WorkspaceStore) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        errorMessage = nil
        statusMessage = "正在连接同步服务器…"

        guard let baseURLString = normalizedBaseURLString(from: serverURLString) else {
            errorMessage = KBSyncError.invalidServerURL.localizedDescription
            statusMessage = nil
            return
        }

        let token = KeychainStore.load(key: KeychainStore.Keys.syncBearerToken)
        let session = Self.sharedSession

        do {
            guard let manifestURL = URL(string: "\(baseURLString)/manifest.json") else {
                throw KBSyncError.invalidServerURL
            }
            var manifestReq = URLRequest(url: manifestURL)
            applyAuth(to: &manifestReq, token: token)
            let (manifestData, manifestResp) = try await session.data(for: manifestReq)
            try validateHTTPResponse(manifestResp, context: "manifest.json")
            let manifest = try JSONDecoder().decode(SyncManifest.self, from: manifestData)

            guard let syncRoot = workspaceStore.mountedFolderURL
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw KBSyncError.documentsDirectoryUnavailable
            }

            let accessedScope = syncRoot.startAccessingSecurityScopedResource()
            defer { if accessedScope { syncRoot.stopAccessingSecurityScopedResource() } }

            let fm = FileManager.default
            var cachedHashes = UserDefaults.standard.dictionary(forKey: Self.fileHashesDefaultsKey) as? [String: String] ?? [:]
            var downloadedCount = 0
            var skippedCount = 0
            var didUpdateStudyUICards = false
            var updatedCardCount = 0
            var invalidCardCount = 0

            let canonicalRoot = syncRoot.resolvingSymlinksInPath().standardizedFileURL
            let rootComponents = SyncPathSanitizer.normalizedPathComponents(for: canonicalRoot)
            let studyUICacheDir = StudyUICardStore.cacheDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
            let studyUICacheComponents = SyncPathSanitizer.normalizedPathComponents(for: studyUICacheDir)

            for (index, entry) in manifest.files.enumerated() {
                guard let segments = SyncPathSanitizer.validateRelativePath(entry.path) else {
                    throw KBSyncError.unsafeRelativePath(entry.path)
                }
                let rawFileName = (segments.last ?? "").precomposedStringWithCanonicalMapping
                let lowerFileName = rawFileName.lowercased()
                let isStudyUICard = lowerFileName.hasSuffix(".studyui.json")
                    && lowerFileName.count > ".studyui.json".count
                    && !rawFileName.hasPrefix(".")
                // Defense-in-depth: never download plain `.json` outside the compound `.studyui.json` suffix.
                if lowerFileName.hasSuffix(".json") && !isStudyUICard {
                    continue
                }

                let destinationURL: URL
                if isStudyUICard {
                    let candidate = studyUICacheDir.appendingPathComponent(rawFileName)
                    guard SyncPathSanitizer.isStrictlyInsideRoot(candidate, rootComponents: studyUICacheComponents) else {
                        throw KBSyncError.unsafeRelativePath(entry.path)
                    }
                    destinationURL = candidate
                } else {
                    let candidate = segments.reduce(canonicalRoot) { $0.appendingPathComponent($1) }
                    guard SyncPathSanitizer.isStrictlyInsideRoot(candidate, rootComponents: rootComponents) else {
                        throw KBSyncError.unsafeRelativePath(entry.path)
                    }
                    destinationURL = candidate
                }

                let expectedHash = entry.sha256.lowercased()
                if fm.fileExists(atPath: destinationURL.path),
                   let cached = cachedHashes[entry.path],
                   cached.lowercased() == expectedHash,
                   let attrs = try? fm.attributesOfItem(atPath: destinationURL.path),
                   (attrs[.size] as? NSNumber)?.int64Value == entry.size {
                    skippedCount += 1
                    continue
                }

                statusMessage = "正在下载（\(index + 1)/\(manifest.files.count)）：\(rawFileName)"
                let encodedSegments = try segments.map { seg -> String in
                    guard let encoded = seg.addingPercentEncoding(withAllowedCharacters: SyncPathSanitizer.pathSegmentAllowed) else {
                        throw KBSyncError.unsafeRelativePath(entry.path)
                    }
                    return encoded
                }.joined(separator: "/")

                guard let fileURL = URL(string: "\(baseURLString)/files/\(encodedSegments)") else {
                    throw KBSyncError.unsafeRelativePath(entry.path)
                }

                var fileReq = URLRequest(url: fileURL)
                applyAuth(to: &fileReq, token: token)
                let (fileData, fileResp) = try await session.data(for: fileReq)
                try validateHTTPResponse(fileResp, context: entry.path)

                let actualHash = SyncPathSanitizer.sha256Hex(of: fileData)
                if !expectedHash.isEmpty && actualHash != expectedHash {
                    throw KBSyncError.hashMismatch(entry.path)
                }
                if isStudyUICard {
                    guard StudyUIParser.validate(data: fileData) != nil else {
                        invalidCardCount += 1
                        continue
                    }
                    try SyncPathSanitizer.atomicWriteViaPartFile(data: fileData, to: destinationURL)
                    cachedHashes[entry.path] = actualHash
                    didUpdateStudyUICards = true
                    updatedCardCount += 1
                    downloadedCount += 1
                    continue
                }
                cachedHashes[entry.path] = actualHash
                try SyncPathSanitizer.atomicWriteViaPartFile(data: fileData, to: destinationURL)
                downloadedCount += 1
            }

            UserDefaults.standard.set(cachedHashes, forKey: Self.fileHashesDefaultsKey)

            let pdfNodes = collectPDFNodes(from: workspaceStore.rootNodes)
            var uploadedCount = 0
            var serverSupportsLayered = true

            for node in pdfNodes {
                if serverSupportsLayered,
                   let package = await DrawingStore.shared.exportLayeredInkPackageAsync(
                       documentKey: node.logicalKey,
                       sourcePDFURL: node.url,
                       relativePath: node.relativePath,
                       docBaseName: node.name
                   ),
                   let encodedDocBase = package.docBaseName.addingPercentEncoding(withAllowedCharacters: SyncPathSanitizer.pathSegmentAllowed) {
                    for file in package.files {
                        guard let encodedName = file.fileName.addingPercentEncoding(withAllowedCharacters: SyncPathSanitizer.pathSegmentAllowed),
                              let layeredURL = URL(string: "\(baseURLString)/layered/\(encodedDocBase)/\(encodedName)") else {
                            continue
                        }
                        statusMessage = "正在回传分层笔迹：\(package.docBaseName)/\(file.fileName)"
                        var req = URLRequest(url: layeredURL)
                        req.httpMethod = "PUT"
                        req.setValue(file.mimeType, forHTTPHeaderField: "Content-Type")
                        applyAuth(to: &req, token: token)
                        let (_, resp) = try await session.upload(for: req, from: file.data)
                        if let http = resp as? HTTPURLResponse, http.statusCode == 404 || http.statusCode == 405 {
                            serverSupportsLayered = false
                            break
                        }
                        try validateHTTPResponse(resp, context: file.fileName)
                    }
                }

                if let tempURL = await DrawingStore.shared.flattenAnnotatedPDFAsync(
                    documentKey: node.logicalKey,
                    sourcePDFURL: node.url
                ) {
                    defer { try? fm.removeItem(at: tempURL) }
                    statusMessage = "正在回传批注：\(node.name)"
                    let safeName = SyncPathSanitizer.sanitizedUploadFilename(from: node.name)
                    guard let encodedName = safeName.addingPercentEncoding(withAllowedCharacters: SyncPathSanitizer.pathSegmentAllowed),
                          let uploadURL = URL(string: "\(baseURLString)/annotated/\(encodedName)") else {
                        throw KBSyncError.unsafeRelativePath(safeName)
                    }
                    var req = URLRequest(url: uploadURL)
                    req.httpMethod = "PUT"
                    req.setValue("application/pdf", forHTTPHeaderField: "Content-Type")
                    applyAuth(to: &req, token: token)
                    let (_, resp) = try await session.upload(for: req, fromFile: tempURL)
                    try validateHTTPResponse(resp, context: safeName)
                    uploadedCount += 1
                }
            }

            workspaceStore.rescanWorkspace()
            if didUpdateStudyUICards {
                await StudyUICardStore.shared.reloadLocalCatalogAsync(mountedRootURL: workspaceStore.mountedFolderURL)
                NotificationCenter.default.post(name: .studyUICardsDidUpdate, object: nil)
            }
            lastSyncAt = Date()
            let cardSuffix = updatedCardCount > 0 ? "，热更新卡片 \(updatedCardCount) 张" : ""
            let invalidSuffix = invalidCardCount > 0 ? "，跳过无效卡片 \(invalidCardCount) 张" : ""
            statusMessage = "同步完成：下载 \(downloadedCount) 份，跳过 \(skippedCount) 份，回传批注 \(uploadedCount) 份\(cardSuffix)\(invalidSuffix)"
        } catch {
            errorMessage = "同步失败：\(error.localizedDescription)"
            statusMessage = nil
        }
    }

    private func normalizedBaseURLString(from raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func applyAuth(to request: inout URLRequest, token: String?) {
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    private func validateHTTPResponse(_ response: URLResponse, context: String) throws {
        guard let http = response as? HTTPURLResponse else { throw KBSyncError.invalidResponse }
        switch http.statusCode {
        case 200...299: return
        case 401: throw KBSyncError.unauthorized
        case 403: throw KBSyncError.forbidden(context)
        default: throw KBSyncError.httpStatus(http.statusCode, context)
        }
    }

    private func collectPDFNodes(from nodes: [DocumentNode]) -> [DocumentNode] {
        var result: [DocumentNode] = []
        for node in nodes {
            if node.isDirectory {
                if let children = node.children { result.append(contentsOf: collectPDFNodes(from: children)) }
            } else if node.kind == .pdf {
                result.append(node)
            }
        }
        return result
    }
}

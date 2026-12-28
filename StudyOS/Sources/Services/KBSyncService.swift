import CryptoKit
import Foundation
import SwiftUI

struct SyncManifest: Codable {
    let generated_at: String
    let files: [SyncManifestEntry]
}

struct SyncManifestEntry: Codable {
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
        case .invalidServerURL:
            return "请先在设置中配置有效的同步服务器地址（例如 http://192.168.x.x:8765）"
        case .documentsDirectoryUnavailable:
            return "无法访问本地资料库目录。"
        case .invalidResponse:
            return "服务器返回了无效响应。"
        case .unauthorized:
            return "鉴权失败（HTTP 401）：请检查设置中的 Bearer Token。"
        case .forbidden(let context):
            return "访问被拒绝（HTTP 403）：\(context)"
        case .httpStatus(let code, let context):
            return "服务器返回错误（HTTP \(code)）：\(context)"
        case .unsafeRelativePath(let path):
            return "检测到不安全的文件路径：\(path)"
        case .hashMismatch(let path):
            return "文件校验失败（SHA-256 不匹配）：\(path)"
        }
    }
}

@MainActor
final class KBSyncService: ObservableObject {
    private static let serverURLDefaultsKey = "studyos.kbSyncServerURL"
    private static let fileHashesDefaultsKey = "studyos.kbSyncFileHashes"

    private static let pathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/;?")
        return set
    }()

    @Published var serverURLString: String {
        didSet {
            UserDefaults.standard.set(serverURLString, forKey: Self.serverURLDefaultsKey)
        }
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
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            // Step 1: Fetch manifest.json
            guard let manifestURL = URL(string: "\(baseURLString)/manifest.json") else {
                throw KBSyncError.invalidServerURL
            }
            var manifestReq = URLRequest(url: manifestURL)
            applyAuth(to: &manifestReq, token: token)
            let (manifestData, manifestResp) = try await session.data(for: manifestReq)
            try validateHTTPResponse(manifestResp, context: "manifest.json")
            let manifest = try JSONDecoder().decode(SyncManifest.self, from: manifestData)

            // Step 2: Resolve sync root and download changed files
            guard let syncRoot = workspaceStore.mountedFolderURL
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw KBSyncError.documentsDirectoryUnavailable
            }

            let accessedScope = syncRoot.startAccessingSecurityScopedResource()
            defer {
                if accessedScope {
                    syncRoot.stopAccessingSecurityScopedResource()
                }
            }

            let fm = FileManager.default
            var cachedHashes = UserDefaults.standard.dictionary(forKey: Self.fileHashesDefaultsKey) as? [String: String] ?? [:]
            var downloadedCount = 0
            var skippedCount = 0

            let totalFiles = manifest.files.count
            let canonicalSyncRoot = syncRoot.resolvingSymlinksInPath().standardizedFileURL
            let canonicalRootComponents = normalizedPathComponents(for: canonicalSyncRoot)

            for (index, entry) in manifest.files.enumerated() {
                let segments = try validateRelativePath(entry.path)
                let destinationURL = segments.reduce(canonicalSyncRoot) { url, segment in
                    url.appendingPathComponent(segment)
                }
                guard isStrictlyInsideRoot(destinationURL, rootComponents: canonicalRootComponents) else {
                    throw KBSyncError.unsafeRelativePath(entry.path)
                }

                let expectedHash = entry.sha256.lowercased()
                if fm.fileExists(atPath: destinationURL.path),
                   let cached = cachedHashes[entry.path],
                   cached.lowercased() == expectedHash,
                   let attrs = try? fm.attributesOfItem(atPath: destinationURL.path),
                   let localSize = attrs[.size] as? NSNumber,
                   localSize.int64Value == entry.size {
                    skippedCount += 1
                    continue
                }

                statusMessage = "正在下载（\(index + 1)/\(totalFiles)）：\(segments.last ?? entry.path)"
                let encodedSegments = try segments.map { segment -> String in
                    guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) else {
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

                if !expectedHash.isEmpty {
                    let actualHash = sha256Hex(fileData)
                    guard actualHash == expectedHash else {
                        throw KBSyncError.hashMismatch(entry.path)
                    }
                    cachedHashes[entry.path] = actualHash
                } else {
                    cachedHashes[entry.path] = sha256Hex(fileData)
                }

                let parentDir = destinationURL.deletingLastPathComponent()
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try fileData.write(to: destinationURL, options: [.atomic])
                downloadedCount += 1
            }

            UserDefaults.standard.set(cachedHashes, forKey: Self.fileHashesDefaultsKey)

            // Step 3: Best-effort layered ink upload + flattened annotated PDF upload
            let pdfNodes = collectPDFNodes(from: workspaceStore.rootNodes)
            var uploadedCount = 0
            var serverSupportsLayered = true

            for node in pdfNodes {
                if serverSupportsLayered,
                   let package = DrawingStore.shared.exportLayeredInkPackageIfPresent(
                       documentKey: node.logicalKey,
                       sourcePDFURL: node.url,
                       relativePath: node.relativePath,
                       docBaseName: node.name
                   ),
                   let encodedDocBaseName = package.docBaseName.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) {
                    for file in package.files {
                        guard let encodedFileName = file.fileName.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed),
                              let layeredURL = URL(string: "\(baseURLString)/layered/\(encodedDocBaseName)/\(encodedFileName)") else {
                            continue
                        }

                        statusMessage = "正在回传分层笔迹：\(package.docBaseName)/\(file.fileName)"
                        var layeredReq = URLRequest(url: layeredURL)
                        layeredReq.httpMethod = "PUT"
                        layeredReq.setValue(file.mimeType, forHTTPHeaderField: "Content-Type")
                        applyAuth(to: &layeredReq, token: token)

                        let (_, layeredResp) = try await session.upload(for: layeredReq, from: file.data)
                        if let http = layeredResp as? HTTPURLResponse,
                           http.statusCode == 404 || http.statusCode == 405 {
                            serverSupportsLayered = false
                            break
                        }
                        try validateHTTPResponse(layeredResp, context: file.fileName)
                    }
                }

                if let tempURL = DrawingStore.shared.flattenAnnotatedPDFIfPresent(
                    documentKey: node.logicalKey,
                    sourcePDFURL: node.url
                ) {
                    defer { try? fm.removeItem(at: tempURL) }

                    statusMessage = "正在回传批注：\(node.name)"
                    let safeName = sanitizedUploadFilename(from: node.name)
                    guard let encodedName = safeName.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed),
                          let uploadURL = URL(string: "\(baseURLString)/annotated/\(encodedName)") else {
                        throw KBSyncError.unsafeRelativePath(safeName)
                    }

                    var uploadReq = URLRequest(url: uploadURL)
                    uploadReq.httpMethod = "PUT"
                    uploadReq.setValue("application/pdf", forHTTPHeaderField: "Content-Type")
                    applyAuth(to: &uploadReq, token: token)

                    let (_, uploadResp) = try await session.upload(for: uploadReq, fromFile: tempURL)
                    try validateHTTPResponse(uploadResp, context: safeName)
                    uploadedCount += 1
                }
            }

            // Step 4: Refresh workspace
            workspaceStore.rescanWorkspace()
            lastSyncAt = Date()
            statusMessage = "同步完成：下载 \(downloadedCount) 份，跳过 \(skippedCount) 份，回传批注 \(uploadedCount) 份"
        } catch {
            errorMessage = "同步失败：\(error.localizedDescription)"
            statusMessage = nil
        }
    }

    // MARK: - Helpers

    private func normalizedBaseURLString(from raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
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
        guard let http = response as? HTTPURLResponse else {
            throw KBSyncError.invalidResponse
        }
        switch http.statusCode {
        case 200...299:
            return
        case 401:
            throw KBSyncError.unauthorized
        case 403:
            throw KBSyncError.forbidden(context)
        default:
            throw KBSyncError.httpStatus(http.statusCode, context)
        }
    }

    private func validateRelativePath(_ rawPath: String) throws -> [String] {
        guard !rawPath.isEmpty,
              !rawPath.hasPrefix("/"),
              !rawPath.hasPrefix("\\"),
              !rawPath.contains("\\"),
              !rawPath.contains(":"),
              !rawPath.contains("\0"),
              !containsControlCharacters(rawPath) else {
            throw KBSyncError.unsafeRelativePath(rawPath)
        }
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty else {
            throw KBSyncError.unsafeRelativePath(rawPath)
        }
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." || containsControlCharacters(seg) {
                throw KBSyncError.unsafeRelativePath(rawPath)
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

    private func sanitizedUploadFilename(from rawName: String) -> String {
        var name = rawName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        name = String(name.unicodeScalars.filter { $0.value >= 32 })
        while name.contains("..") {
            name = name.replacingOccurrences(of: "..", with: "_")
        }
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.isEmpty {
            return "annotated.pdf"
        }
        if !name.lowercased().hasSuffix(".pdf") {
            name += ".pdf"
        }
        return name
    }

    private func collectPDFNodes(from nodes: [DocumentNode]) -> [DocumentNode] {
        var result: [DocumentNode] = []
        for node in nodes {
            if node.isDirectory {
                if let children = node.children {
                    result.append(contentsOf: collectPDFNodes(from: children))
                }
            } else if node.kind == .pdf {
                result.append(node)
            }
        }
        return result
    }

    private func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

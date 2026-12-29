import CryptoKit
import Foundation

struct DriveFileMetadata: Decodable, Sendable {
    let id: String
    let name: String
    let mimeType: String?
    let md5Checksum: String?
    let modifiedTime: String?
    let size: String?
    let parents: [String]?
    let trashed: Bool?
}

struct DriveFileListResponse: Decodable, Sendable {
    let nextPageToken: String?
    let files: [DriveFileMetadata]
}

struct DriveCreateFileBody: Encodable, Sendable {
    let name: String
    let mimeType: String
    let parents: [String]?
}

enum GoogleDriveSyncError: LocalizedError, Sendable {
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

/// Stateless, thread-safe Google Drive v3 API client backed by a single pooled URLSession.
/// Tokens are passed explicitly per request — eliminating shared mutable token races.
final class GoogleDriveAPIClient: Sendable {
    static let folderMimeType = "application/vnd.google-apps.folder"
    static let filesAPIBase = "https://www.googleapis.com/drive/v3/files"
    static let uploadAPIBase = "https://www.googleapis.com/upload/drive/v3/files"
    static let maxRetryAttempts = 2

    static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    let session: URLSession

    init(session: URLSession = GoogleDriveAPIClient.sharedSession) {
        self.session = session
    }

    static func escapeQueryValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    static func isRetryable(_ error: Error) -> Bool {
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

    static func validateResponse(_ response: URLResponse, context: String) throws {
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
        case 409, 412:
            throw GoogleDriveSyncError.conflict(context)
        default:
            throw GoogleDriveSyncError.httpStatus(http.statusCode, context)
        }
    }

    func authorizedData(
        for request: URLRequest,
        context: String,
        accessToken: String,
        refreshToken: (@Sendable () async throws -> String)? = nil
    ) async throws -> Data {
        var authed = request
        authed.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: authed)
        do {
            try Self.validateResponse(response, context: context)
            return data
        } catch GoogleDriveSyncError.unauthorized {
            guard let refreshToken else { throw GoogleDriveSyncError.unauthorized }
            let fresh = try await refreshToken()
            var retry = request
            retry.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
            let (retryData, retryResponse) = try await session.data(for: retry)
            try Self.validateResponse(retryResponse, context: context)
            return retryData
        }
    }

    func listFiles(
        query: String,
        pageSize: Int = 1000,
        accessToken: String,
        refreshToken: (@Sendable () async throws -> String)? = nil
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

            let data = try await authorizedData(
                for: URLRequest(url: url),
                context: "files.list",
                accessToken: accessToken,
                refreshToken: refreshToken
            )
            let decoded = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
            collected.append(contentsOf: decoded.files)
            pageToken = decoded.nextPageToken
        } while pageToken != nil && !(pageToken?.isEmpty ?? true)

        return collected
    }

    func findFolder(
        named name: String,
        parentID: String?,
        accessToken: String,
        refreshToken: (@Sendable () async throws -> String)? = nil
    ) async throws -> DriveFileMetadata? {
        let escapedName = Self.escapeQueryValue(name)
        var clauses = [
            "name = '\(escapedName)'",
            "mimeType = '\(Self.folderMimeType)'",
            "trashed = false"
        ]
        if let parentID {
            clauses.append("'\(Self.escapeQueryValue(parentID))' in parents")
        }
        return try await listFiles(
            query: clauses.joined(separator: " and "),
            pageSize: 20,
            accessToken: accessToken,
            refreshToken: refreshToken
        ).first
    }

    func createFolder(
        named name: String,
        parentID: String?,
        accessToken: String,
        refreshToken: (@Sendable () async throws -> String)? = nil
    ) async throws -> DriveFileMetadata {
        guard let url = URL(string: "\(Self.filesAPIBase)?fields=id,name,mimeType") else {
            throw GoogleDriveSyncError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            DriveCreateFileBody(
                name: name,
                mimeType: Self.folderMimeType,
                parents: parentID.map { [$0] }
            )
        )
        let data = try await authorizedData(
            for: request,
            context: name,
            accessToken: accessToken,
            refreshToken: refreshToken
        )
        let created = try JSONDecoder().decode(DriveFileMetadata.self, from: data)
        guard !created.id.isEmpty else {
            throw GoogleDriveSyncError.folderCreationFailed(name)
        }
        return created
    }

    func ensureSubfolder(
        named name: String,
        parentID: String,
        accessToken: String,
        refreshToken: (@Sendable () async throws -> String)? = nil
    ) async throws -> String {
        if let existing = try await findFolder(
            named: name,
            parentID: parentID,
            accessToken: accessToken,
            refreshToken: refreshToken
        ) {
            return existing.id
        }
        return try await createFolder(
            named: name,
            parentID: parentID,
            accessToken: accessToken,
            refreshToken: refreshToken
        ).id
    }

    func downloadFileDataWithRetry(
        fileID: String,
        expectedSize: Int? = nil,
        context: String? = nil,
        accessToken: String
    ) async throws -> Data {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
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
                try Self.validateResponse(response, context: context ?? fileID)
                if let expectedSize, expectedSize > 0, data.count != expectedSize {
                    throw GoogleDriveSyncError.invalidResponse
                }
                return data
            } catch {
                guard attempt < Self.maxRetryAttempts, Self.isRetryable(error) else {
                    throw error
                }
                let backoffNs: UInt64 = attempt == 0 ? 500_000_000 : 1_200_000_000
                attempt += 1
                try await Task.sleep(nanoseconds: backoffNs)
            }
        }
    }

    func upsertFileWithRetry(
        name: String,
        parentID: String,
        existingFileID: String?,
        data: Data,
        mimeType: String,
        accessToken: String
    ) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                try await upsertFileOnce(
                    name: name,
                    parentID: parentID,
                    existingFileID: existingFileID,
                    data: data,
                    mimeType: mimeType,
                    accessToken: accessToken
                )
                return
            } catch {
                guard attempt < Self.maxRetryAttempts, Self.isRetryable(error) else {
                    throw error
                }
                let backoffNs: UInt64 = attempt == 0 ? 500_000_000 : 1_200_000_000
                attempt += 1
                try await Task.sleep(nanoseconds: backoffNs)
            }
        }
    }

    private func upsertFileOnce(
        name: String,
        parentID: String,
        existingFileID: String?,
        data: Data,
        mimeType: String,
        accessToken: String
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
            let metadataJSON = try JSONEncoder().encode(
                DriveCreateFileBody(name: name, mimeType: mimeType, parents: [parentID])
            )
            var body = Data()
            body.reserveCapacity(data.count + metadataJSON.count + 256)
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
        try Self.validateResponse(response, context: name)
    }
}

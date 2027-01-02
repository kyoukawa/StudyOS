import Foundation
import Network
import SwiftUI

struct StudyQueueItem: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let position: Int
    let title: String
    let subject: String
    let kind: String
    let note: String
    let sourceURL: String
    let drivePath: String
    let driveFileID: String
    let studyMode: String
    let status: String
    let createdAt: String
    let doneAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case position
        case title
        case subject
        case kind
        case note
        case sourceURL = "source_url"
        case drivePath = "drive_path"
        case driveFileID = "drive_file_id"
        case studyMode = "study_mode"
        case status
        case createdAt = "created_at"
        case doneAt = "done_at"
    }

    init(
        id: Int,
        position: Int = 1,
        title: String,
        subject: String = "通用",
        kind: String = "链接",
        note: String = "",
        sourceURL: String = "",
        drivePath: String = "",
        driveFileID: String = "",
        studyMode: String = "blank_page",
        status: String = "pending",
        createdAt: String = "",
        doneAt: String? = nil
    ) {
        self.id = id
        self.position = position
        self.title = title
        self.subject = subject
        self.kind = kind
        self.note = note
        self.sourceURL = sourceURL
        self.drivePath = drivePath
        self.driveFileID = driveFileID
        self.studyMode = studyMode
        self.status = status
        self.createdAt = createdAt
        self.doneAt = doneAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(Int.self, forKey: .id)
        self.position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
        self.title = try c.decode(String.self, forKey: .title)
        self.subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? "通用"
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "链接"
        self.note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL) ?? ""
        self.drivePath = try c.decodeIfPresent(String.self, forKey: .drivePath) ?? ""
        self.driveFileID = try c.decodeIfPresent(String.self, forKey: .driveFileID) ?? ""
        self.studyMode = try c.decodeIfPresent(String.self, forKey: .studyMode) ?? "blank_page"
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        self.createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        self.doneAt = try c.decodeIfPresent(String.self, forKey: .doneAt)
    }

    var resolvedExternalURL: URL? {
        let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return url
        }
        let fileID = driveFileID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fileID.isEmpty {
            return URL(string: "https://drive.google.com/file/d/\(fileID)/view")
        }
        return nil
    }
}

struct StudyQueueHeadResponse: Codable, Equatable, Sendable {
    let item: StudyQueueItem?
    let pendingCount: Int
    let doneCount: Int
    let authRequired: Bool

    enum CodingKeys: String, CodingKey {
        case item
        case pendingCount = "pending_count"
        case doneCount = "done_count"
        case authRequired = "auth_required"
    }

    init(item: StudyQueueItem?, pendingCount: Int, doneCount: Int = 0, authRequired: Bool = false) {
        self.item = item
        self.pendingCount = max(0, pendingCount)
        self.doneCount = max(0, doneCount)
        self.authRequired = authRequired
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.item = try c.decodeIfPresent(StudyQueueItem.self, forKey: .item)
        self.pendingCount = max(0, try c.decodeIfPresent(Int.self, forKey: .pendingCount) ?? 0)
        self.doneCount = max(0, try c.decodeIfPresent(Int.self, forKey: .doneCount) ?? 0)
        self.authRequired = try c.decodeIfPresent(Bool.self, forKey: .authRequired) ?? false
    }
}

struct StudyQueueCreatePayload: Codable, Equatable, Sendable {
    let title: String
    let subject: String
    let kind: String
    let note: String
    let sourceURL: String
    let drivePath: String
    let driveFileID: String
    let studyMode: String

    enum CodingKeys: String, CodingKey {
        case title
        case subject
        case kind
        case note
        case sourceURL = "source_url"
        case drivePath = "drive_path"
        case driveFileID = "drive_file_id"
        case studyMode = "study_mode"
    }

    init(
        title: String,
        subject: String = "通用",
        kind: String = "链接",
        note: String = "",
        sourceURL: String = "",
        drivePath: String = "",
        driveFileID: String = "",
        studyMode: String = "blank_page"
    ) {
        self.title = title
        self.subject = subject
        self.kind = kind
        self.note = note
        self.sourceURL = sourceURL
        self.drivePath = drivePath
        self.driveFileID = driveFileID
        self.studyMode = studyMode
    }
}

struct StudyQueueActionResponse: Codable, Equatable, Sendable {
    let item: StudyQueueItem?
    let nextItem: StudyQueueItem?
    let pendingCount: Int
    let doneCount: Int

    enum CodingKeys: String, CodingKey {
        case item
        case nextItem = "next_item"
        case pendingCount = "pending_count"
        case doneCount = "done_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.item = try c.decodeIfPresent(StudyQueueItem.self, forKey: .item)
        self.nextItem = try c.decodeIfPresent(StudyQueueItem.self, forKey: .nextItem)
        self.pendingCount = max(0, try c.decodeIfPresent(Int.self, forKey: .pendingCount) ?? 0)
        self.doneCount = max(0, try c.decodeIfPresent(Int.self, forKey: .doneCount) ?? 0)
    }
}

enum StudyQueuePendingAction: Codable, Equatable, Sendable {
    case done(itemID: Int)
    case deferToTail(itemID: Int)
    case enqueue(payload: StudyQueueCreatePayload)
}

enum StudyQueueClientError: LocalizedError, Equatable {
    case invalidBaseURL
    case unauthorized
    case serverError(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "队列服务器地址无效，需以 http:// 或 https:// 开头。"
        case .unauthorized:
            return "写入被拒绝（401），请在设置中填写正确的 Access Token。"
        case .serverError(let code, let message):
            return message.isEmpty ? "队列服务返回错误（\(code)）" : message
        }
    }
}

@MainActor
final class StudyQueueService: ObservableObject {
    static let defaultBaseURL = "https://45.32.90.170.sslip.io/queue"
    static let baseURLDefaultsKey = "studyos.queue.baseURL"
    static let cachedHeadDefaultsKey = "studyos.queue.cachedHead.v1"
    static let offlineActionsDefaultsKey = "studyos.queue.offlineActions.v1"

    @Published var baseURLString: String {
        didSet {
            guard persistsState else { return }
            defaults.set(baseURLString.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.baseURLDefaultsKey)
        }
    }
    @Published private(set) var headItem: StudyQueueItem?
    @Published private(set) var pendingCount: Int = 0
    @Published private(set) var doneCount: Int = 0
    @Published private(set) var authRequired: Bool = false
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var offlineQueueCount: Int = 0
    @Published var activeQueueItem: StudyQueueItem?

    private let session: URLSession
    private let defaults: UserDefaults
    private let persistsState: Bool
    private let tokenProvider: () -> String?
    private let syncWidgetSnapshot: Bool
    private var offlineActions: [StudyQueuePendingAction] = []
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.studyos.app.queue-network", qos: .utility)
    private var isFlushingOffline: Bool = false

    init(
        session: URLSession = .shared,
        defaults: UserDefaults = .standard,
        persistsState: Bool = true,
        syncWidgetSnapshot: Bool = true,
        startNetworkMonitor: Bool = true,
        tokenProvider: @escaping () -> String? = { KeychainStore.load(key: KeychainStore.Keys.queueAccessToken) }
    ) {
        self.session = session
        self.defaults = defaults
        self.persistsState = persistsState
        self.syncWidgetSnapshot = syncWidgetSnapshot
        self.tokenProvider = tokenProvider

        let storedBase = persistsState ? (defaults.string(forKey: Self.baseURLDefaultsKey) ?? "") : ""
        self.baseURLString = storedBase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultBaseURL
            : storedBase

        if persistsState {
            loadCachedHead()
            loadOfflineActions()
        }
        if startNetworkMonitor {
            beginNetworkMonitoring()
        }
    }

    deinit {
        pathMonitor?.cancel()
    }

    var hasAccessToken: Bool {
        let token = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !token.isEmpty
    }

    static func normalizeBaseURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    private func endpointURL(path: String) -> URL? {
        guard let base = Self.normalizeBaseURL(baseURLString) else { return nil }
        let suffix = path.hasPrefix("/") ? path : "/\(path)"
        return URL(string: base.absoluteString + suffix)
    }

    private func makeRequest(path: String, method: String, body: Data? = nil) throws -> URLRequest {
        guard let url = endpointURL(path: path) else {
            throw StudyQueueClientError.invalidBaseURL
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Queue-Token")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func beginNetworkMonitoring() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.offlineActions.isEmpty else { return }
                await self.flushOfflineActions()
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    // MARK: - Public API

    @discardableResult
    func refreshHead() async -> StudyQueueItem? {
        if !offlineActions.isEmpty {
            await flushOfflineActions()
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let request = try makeRequest(path: "/api/head", method: "GET")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw StudyQueueClientError.serverError(statusCode: 0, message: "无效响应")
            }
            if http.statusCode == 401 {
                throw StudyQueueClientError.unauthorized
            }
            guard (200..<300).contains(http.statusCode) else {
                throw StudyQueueClientError.serverError(statusCode: http.statusCode, message: Self.parseErrorMessage(from: data))
            }
            let decoded = try JSONDecoder().decode(StudyQueueHeadResponse.self, from: data)
            applyHead(decoded)
            lastError = nil
            lastSyncedAt = Date()
            return decoded.item
        } catch let err as StudyQueueClientError {
            lastError = err.localizedDescription
            return headItem
        } catch {
            lastError = "网络暂不可用，显示本地缓存。"
            return headItem
        }
    }

    @discardableResult
    func enqueueItem(_ payload: StudyQueueCreatePayload) async -> Bool {
        do {
            let body = try JSONEncoder().encode(payload)
            let request = try makeRequest(path: "/api/items", method: "POST", body: body)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw StudyQueueClientError.serverError(statusCode: 0, message: "无效响应")
            }
            if http.statusCode == 401 {
                authRequired = true
                lastError = StudyQueueClientError.unauthorized.localizedDescription
                return false
            }
            guard (200..<300).contains(http.statusCode) else {
                lastError = StudyQueueClientError.serverError(
                    statusCode: http.statusCode,
                    message: Self.parseErrorMessage(from: data)
                ).localizedDescription
                return false
            }
            let decoded = try JSONDecoder().decode(StudyQueueActionResponse.self, from: data)
            if headItem == nil, let created = decoded.item {
                applyHead(
                    StudyQueueHeadResponse(
                        item: created,
                        pendingCount: decoded.pendingCount,
                        doneCount: decoded.doneCount,
                        authRequired: authRequired
                    )
                )
            } else {
                pendingCount = decoded.pendingCount
                doneCount = decoded.doneCount
                persistCachedHead()
                publishWidgetSnapshot()
            }
            lastError = nil
            lastSyncedAt = Date()
            return true
        } catch let err as StudyQueueClientError {
            lastError = err.localizedDescription
            return false
        } catch {
            // Queue offline enqueue for retry when connectivity resumes.
            offlineActions.append(.enqueue(payload: payload))
            persistOfflineActions()
            pendingCount += 1
            publishWidgetSnapshot()
            lastError = "离线已缓存入队，联网后自动补发。"
            return true
        }
    }

    /// Marks the item done and returns the promoted next `#1` item (if any).
    @discardableResult
    func markDone(itemID: Int) async -> StudyQueueItem? {
        do {
            let request = try makeRequest(path: "/api/items/\(itemID)/done", method: "POST")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw StudyQueueClientError.serverError(statusCode: 0, message: "无效响应")
            }
            if http.statusCode == 401 {
                authRequired = true
                lastError = StudyQueueClientError.unauthorized.localizedDescription
                return headItem
            }
            if http.statusCode == 404 {
                return await refreshHead()
            }
            guard (200..<300).contains(http.statusCode) else {
                lastError = StudyQueueClientError.serverError(
                    statusCode: http.statusCode,
                    message: Self.parseErrorMessage(from: data)
                ).localizedDescription
                return headItem
            }
            let decoded = try JSONDecoder().decode(StudyQueueActionResponse.self, from: data)
            applyHead(
                StudyQueueHeadResponse(
                    item: decoded.nextItem,
                    pendingCount: decoded.pendingCount,
                    doneCount: decoded.doneCount,
                    authRequired: authRequired
                )
            )
            if activeQueueItem?.id == itemID {
                activeQueueItem = decoded.nextItem
            }
            lastError = nil
            lastSyncedAt = Date()
            return decoded.nextItem
        } catch let err as StudyQueueClientError {
            lastError = err.localizedDescription
            return headItem
        } catch {
            offlineActions.append(.done(itemID: itemID))
            persistOfflineActions()
            if headItem?.id == itemID {
                headItem = nil
            }
            if activeQueueItem?.id == itemID {
                activeQueueItem = nil
            }
            pendingCount = max(0, pendingCount - 1)
            doneCount += 1
            persistCachedHead()
            publishWidgetSnapshot()
            lastError = "离线已暂存完成状态，联网后自动补发。"
            return nil
        }
    }

    @discardableResult
    func deferItem(itemID: Int) async -> StudyQueueItem? {
        do {
            let request = try makeRequest(path: "/api/items/\(itemID)/defer", method: "POST")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw StudyQueueClientError.serverError(statusCode: 0, message: "无效响应")
            }
            if http.statusCode == 401 {
                authRequired = true
                lastError = StudyQueueClientError.unauthorized.localizedDescription
                return headItem
            }
            if http.statusCode == 404 {
                return await refreshHead()
            }
            guard (200..<300).contains(http.statusCode) else {
                lastError = StudyQueueClientError.serverError(
                    statusCode: http.statusCode,
                    message: Self.parseErrorMessage(from: data)
                ).localizedDescription
                return headItem
            }
            let decoded = try JSONDecoder().decode(StudyQueueActionResponse.self, from: data)
            applyHead(
                StudyQueueHeadResponse(
                    item: decoded.nextItem,
                    pendingCount: decoded.pendingCount,
                    doneCount: decoded.doneCount,
                    authRequired: authRequired
                )
            )
            lastError = nil
            lastSyncedAt = Date()
            return decoded.nextItem
        } catch let err as StudyQueueClientError {
            lastError = err.localizedDescription
            return headItem
        } catch {
            offlineActions.append(.deferToTail(itemID: itemID))
            persistOfflineActions()
            lastError = "离线已暂存移至队尾，联网后自动补发。"
            return headItem
        }
    }

    func flushOfflineActions() async {
        guard !isFlushingOffline, !offlineActions.isEmpty else { return }
        isFlushingOffline = true
        defer { isFlushingOffline = false }

        var remaining: [StudyQueuePendingAction] = []
        var stopDueToNetworkOrAuth = false

        for action in offlineActions {
            if stopDueToNetworkOrAuth {
                remaining.append(action)
                continue
            }
            do {
                let request: URLRequest
                switch action {
                case .done(let itemID):
                    request = try makeRequest(path: "/api/items/\(itemID)/done", method: "POST")
                case .deferToTail(let itemID):
                    request = try makeRequest(path: "/api/items/\(itemID)/defer", method: "POST")
                case .enqueue(let payload):
                    let body = try JSONEncoder().encode(payload)
                    request = try makeRequest(path: "/api/items", method: "POST", body: body)
                }

                let (_, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    remaining.append(action)
                    stopDueToNetworkOrAuth = true
                    continue
                }
                if http.statusCode == 401 {
                    authRequired = true
                    lastError = StudyQueueClientError.unauthorized.localizedDescription
                    remaining.append(action)
                    stopDueToNetworkOrAuth = true
                    continue
                }
                if (200..<300).contains(http.statusCode) || http.statusCode == 404 {
                    continue
                }
                remaining.append(action)
            } catch {
                remaining.append(action)
                stopDueToNetworkOrAuth = true
            }
        }

        offlineActions = remaining
        persistOfflineActions()
        if remaining.isEmpty {
            lastError = nil
        }
    }

    // MARK: - AppIntent Entry Point

    static func enqueueFromIntent(
        title: String,
        subject: String,
        kind: String,
        note: String,
        sourceURL: String,
        drivePath: String
    ) async -> (ok: Bool, message: String) {
        let service = StudyQueueService(startNetworkMonitor: false)
        let payload = StudyQueueCreatePayload(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            subject: subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "通用" : subject,
            kind: kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "链接" : kind,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceURL: sourceURL.trimmingCharacters(in: .whitespacesAndNewlines),
            drivePath: drivePath.trimmingCharacters(in: .whitespacesAndNewlines),
            studyMode: "blank_page"
        )
        let ok = await service.enqueueItem(payload)
        if ok {
            if service.offlineQueueCount > 0 {
                return (true, "已离线加入队列，联网后自动同步：\(payload.title)")
            }
            return (true, "已加入学习队列：\(payload.title)")
        }
        return (false, service.lastError ?? "入队失败")
    }

    // MARK: - Persistence & Widget Bridge

    private func applyHead(_ response: StudyQueueHeadResponse) {
        headItem = response.item
        pendingCount = response.pendingCount
        doneCount = response.doneCount
        authRequired = response.authRequired
        persistCachedHead()
        publishWidgetSnapshot()
        if persistsState, let item = response.item {
            let noteText = [item.title, item.note]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            LocalSearchIndexService.shared.upsertPageAsync(
                documentKey: "queue/item_\(item.id)",
                pageIndex: 0,
                source: .note,
                subject: item.subject,
                title: item.title,
                text: noteText,
                contentFingerprint: item.createdAt
            )
        }
    }

    private func publishWidgetSnapshot() {
        guard syncWidgetSnapshot else { return }
        var snap = StudyWidgetStore.shared.loadSnapshot()
        snap.queueHeadTitle = headItem?.title
        snap.queueHeadSubject = headItem?.subject
        snap.queueHeadKind = headItem?.kind
        snap.queuePendingCount = pendingCount
        snap.updatedAt = Date()
        StudyWidgetStore.shared.saveSnapshot(snap, reloadWidgets: true)
    }

    private func persistCachedHead() {
        guard persistsState else { return }
        let response = StudyQueueHeadResponse(
            item: headItem,
            pendingCount: pendingCount,
            doneCount: doneCount,
            authRequired: authRequired
        )
        if let data = try? JSONEncoder().encode(response) {
            defaults.set(data, forKey: Self.cachedHeadDefaultsKey)
        }
    }

    private func loadCachedHead() {
        guard let data = defaults.data(forKey: Self.cachedHeadDefaultsKey),
              let decoded = try? JSONDecoder().decode(StudyQueueHeadResponse.self, from: data) else {
            return
        }
        headItem = decoded.item
        pendingCount = decoded.pendingCount
        doneCount = decoded.doneCount
        authRequired = decoded.authRequired
    }

    private func persistOfflineActions() {
        offlineQueueCount = offlineActions.count
        guard persistsState else { return }
        if let data = try? JSONEncoder().encode(offlineActions) {
            defaults.set(data, forKey: Self.offlineActionsDefaultsKey)
        }
    }

    private func loadOfflineActions() {
        guard let data = defaults.data(forKey: Self.offlineActionsDefaultsKey),
              let decoded = try? JSONDecoder().decode([StudyQueuePendingAction].self, from: data) else {
            offlineQueueCount = 0
            return
        }
        offlineActions = decoded
        offlineQueueCount = decoded.count
    }

    private static func parseErrorMessage(from data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? String else {
            return ""
        }
        return err
    }
}

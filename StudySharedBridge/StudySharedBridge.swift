import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(AppIntents)
import AppIntents
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Deep Link Router (`studyos://`)

public enum StudyDeepLinkAction: Equatable, Sendable {
    case continueLastReading
    case openDocument(logicalKey: String, pageIndex: Int)
    case openBookmarks
    case openQueueHead
    case focusSession(command: String, durationMinutes: Int)
}

public enum StudyDeepLink {
    public static let scheme = "studyos"

    public static func continueReadingURL() -> URL {
        URL(string: "studyos://continue")!
    }

    public static func bookmarksURL() -> URL {
        URL(string: "studyos://bookmarks")!
    }

    public static func queueHeadURL() -> URL {
        URL(string: "studyos://queue/head")!
    }

    public static func openDocumentURL(logicalKey: String, pageIndex: Int) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "key", value: logicalKey),
            URLQueryItem(name: "page", value: String(max(0, pageIndex)))
        ]
        return components.url ?? continueReadingURL()
    }

    public static func focusURL(command: String = "toggle", durationMinutes: Int = 25) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "focus"
        components.queryItems = [
            URLQueryItem(name: "cmd", value: command),
            URLQueryItem(name: "minutes", value: String(max(1, durationMinutes)))
        ]
        return components.url ?? continueReadingURL()
    }

    public static func parse(_ url: URL) -> StudyDeepLinkAction? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []

        switch host {
        case "continue":
            return .continueLastReading
        case "bookmarks":
            return .openBookmarks
        case "queue":
            let normalizedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if normalizedPath.isEmpty || normalizedPath == "head" {
                return .openQueueHead
            }
            return .openQueueHead
        case "open":
            let key = items.first(where: { $0.name == "key" })?.value ?? ""
            let page = Int(items.first(where: { $0.name == "page" })?.value ?? "0") ?? 0
            guard !key.isEmpty else { return .continueLastReading }
            return .openDocument(logicalKey: key, pageIndex: max(0, page))
        case "focus":
            let cmd = items.first(where: { $0.name == "cmd" })?.value ?? "toggle"
            let mins = Int(items.first(where: { $0.name == "minutes" })?.value ?? "25") ?? 25
            return .focusSession(command: cmd, durationMinutes: max(1, mins))
        default:
            return nil
        }
    }
}

// MARK: - Shared Widget & Live Activity Snapshot Store

public struct StudyWidgetBookmarkEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var documentKey: String
    public var documentTitle: String
    public var subjectShortName: String
    public var pageIndex: Int
    public var note: String

    public init(
        id: String,
        documentKey: String,
        documentTitle: String,
        subjectShortName: String,
        pageIndex: Int,
        note: String
    ) {
        self.id = id
        self.documentKey = documentKey
        self.documentTitle = documentTitle
        self.subjectShortName = subjectShortName
        self.pageIndex = max(0, pageIndex)
        self.note = note
    }

    public var cleanTitle: String {
        if documentTitle.lowercased().hasSuffix(".pdf"), documentTitle.count > 4 {
            return String(documentTitle.dropLast(4))
        }
        return documentTitle
    }
}

public struct StudyWidgetSnapshot: Codable, Equatable, Sendable {
    public var activeDocumentKey: String
    public var activeDocumentTitle: String
    public var activeSubjectShortName: String
    public var currentPage: Int // 1-based
    public var totalPages: Int
    public var totalLibraryCount: Int
    public var bookmarks: [StudyWidgetBookmarkEntry]
    public var isFocusActive: Bool
    public var focusStartedAt: Date?
    public var focusTargetEndAt: Date?
    public var queueHeadTitle: String?
    public var queueHeadSubject: String?
    public var queueHeadKind: String?
    public var queuePendingCount: Int
    public var updatedAt: Date

    public init(
        activeDocumentKey: String = "",
        activeDocumentTitle: String = "暂无最近文稿",
        activeSubjectShortName: String = "资料库",
        currentPage: Int = 1,
        totalPages: Int = 1,
        totalLibraryCount: Int = 0,
        bookmarks: [StudyWidgetBookmarkEntry] = [],
        isFocusActive: Bool = false,
        focusStartedAt: Date? = nil,
        focusTargetEndAt: Date? = nil,
        queueHeadTitle: String? = nil,
        queueHeadSubject: String? = nil,
        queueHeadKind: String? = nil,
        queuePendingCount: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.activeDocumentKey = activeDocumentKey
        self.activeDocumentTitle = activeDocumentTitle
        self.activeSubjectShortName = activeSubjectShortName
        self.currentPage = max(1, currentPage)
        self.totalPages = max(1, totalPages)
        self.totalLibraryCount = max(0, totalLibraryCount)
        self.bookmarks = bookmarks
        self.isFocusActive = isFocusActive
        self.focusStartedAt = focusStartedAt
        self.focusTargetEndAt = focusTargetEndAt
        self.queueHeadTitle = queueHeadTitle
        self.queueHeadSubject = queueHeadSubject
        self.queueHeadKind = queueHeadKind
        self.queuePendingCount = max(0, queuePendingCount)
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case activeDocumentKey
        case activeDocumentTitle
        case activeSubjectShortName
        case currentPage
        case totalPages
        case totalLibraryCount
        case bookmarks
        case isFocusActive
        case focusStartedAt
        case focusTargetEndAt
        case queueHeadTitle
        case queueHeadSubject
        case queueHeadKind
        case queuePendingCount
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeDocumentKey = try c.decodeIfPresent(String.self, forKey: .activeDocumentKey) ?? ""
        self.activeDocumentTitle = try c.decodeIfPresent(String.self, forKey: .activeDocumentTitle) ?? "暂无最近文稿"
        self.activeSubjectShortName = try c.decodeIfPresent(String.self, forKey: .activeSubjectShortName) ?? "资料库"
        self.currentPage = max(1, try c.decodeIfPresent(Int.self, forKey: .currentPage) ?? 1)
        self.totalPages = max(1, try c.decodeIfPresent(Int.self, forKey: .totalPages) ?? 1)
        self.totalLibraryCount = max(0, try c.decodeIfPresent(Int.self, forKey: .totalLibraryCount) ?? 0)
        self.bookmarks = try c.decodeIfPresent([StudyWidgetBookmarkEntry].self, forKey: .bookmarks) ?? []
        self.isFocusActive = try c.decodeIfPresent(Bool.self, forKey: .isFocusActive) ?? false
        self.focusStartedAt = try c.decodeIfPresent(Date.self, forKey: .focusStartedAt)
        self.focusTargetEndAt = try c.decodeIfPresent(Date.self, forKey: .focusTargetEndAt)
        self.queueHeadTitle = try c.decodeIfPresent(String.self, forKey: .queueHeadTitle)
        self.queueHeadSubject = try c.decodeIfPresent(String.self, forKey: .queueHeadSubject)
        self.queueHeadKind = try c.decodeIfPresent(String.self, forKey: .queueHeadKind)
        self.queuePendingCount = max(0, try c.decodeIfPresent(Int.self, forKey: .queuePendingCount) ?? 0)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var cleanActiveTitle: String {
        if activeDocumentTitle.lowercased().hasSuffix(".pdf"), activeDocumentTitle.count > 4 {
            return String(activeDocumentTitle.dropLast(4))
        }
        return activeDocumentTitle
    }

    public var readingProgress: Double {
        guard totalPages > 0 else { return 0 }
        return min(1.0, max(0.0, Double(currentPage) / Double(totalPages)))
    }
}

public final class StudyWidgetStore: @unchecked Sendable {
    public static let shared = StudyWidgetStore()
    public static let appGroupIdentifier = "group.com.studyos.app"
    private static let snapshotKey = "studyos.widget.snapshot.v1"
    private static let pendingCommandKey = "studyos.widget.pendingCommand.v1"

    private let lock = NSLock()

    private init() {}

    private var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: Self.appGroupIdentifier)
    }

    public func loadSnapshot() -> StudyWidgetSnapshot {
        lock.lock()
        defer { lock.unlock() }

        if let groupData = sharedDefaults?.data(forKey: Self.snapshotKey),
           let decoded = try? JSONDecoder().decode(StudyWidgetSnapshot.self, from: groupData) {
            return decoded
        }
        if let localData = UserDefaults.standard.data(forKey: Self.snapshotKey),
           let decoded = try? JSONDecoder().decode(StudyWidgetSnapshot.self, from: localData) {
            return decoded
        }
        return StudyWidgetSnapshot()
    }

    public func saveSnapshot(_ snapshot: StudyWidgetSnapshot, reloadWidgets: Bool = true) {
        lock.lock()
        if let encoded = try? JSONEncoder().encode(snapshot) {
            sharedDefaults?.set(encoded, forKey: Self.snapshotKey)
            UserDefaults.standard.set(encoded, forKey: Self.snapshotKey)
        }
        lock.unlock()

        if reloadWidgets {
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    public func enqueuePendingURLCommand(_ urlString: String) {
        lock.lock()
        sharedDefaults?.set(urlString, forKey: Self.pendingCommandKey)
        UserDefaults.standard.set(urlString, forKey: Self.pendingCommandKey)
        lock.unlock()
    }

    public func consumePendingURLCommand() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        let raw = sharedDefaults?.string(forKey: Self.pendingCommandKey)
            ?? UserDefaults.standard.string(forKey: Self.pendingCommandKey)
        sharedDefaults?.removeObject(forKey: Self.pendingCommandKey)
        UserDefaults.standard.removeObject(forKey: Self.pendingCommandKey)
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }
}

// MARK: - ActivityKit Attributes for Dynamic Island & Lock Screen Live Activity

#if canImport(ActivityKit)
public struct StudyFocusActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var documentTitle: String
        public var documentKey: String
        public var subjectShortName: String
        public var currentPage: Int
        public var totalPages: Int
        public var startedAt: Date
        public var targetEndAt: Date?

        public init(
            documentTitle: String,
            documentKey: String,
            subjectShortName: String,
            currentPage: Int,
            totalPages: Int,
            startedAt: Date,
            targetEndAt: Date?
        ) {
            self.documentTitle = documentTitle
            self.documentKey = documentKey
            self.subjectShortName = subjectShortName
            self.currentPage = max(1, currentPage)
            self.totalPages = max(1, totalPages)
            self.startedAt = startedAt
            self.targetEndAt = targetEndAt
        }

        public var cleanTitle: String {
            if documentTitle.lowercased().hasSuffix(".pdf"), documentTitle.count > 4 {
                return String(documentTitle.dropLast(4))
            }
            return documentTitle
        }

        public var pageProgress: Double {
            guard totalPages > 0 else { return 0 }
            return min(1.0, max(0.0, Double(currentPage) / Double(totalPages)))
        }
    }

    public var sessionModeTitle: String

    public init(sessionModeTitle: String = "专注刷题") {
        self.sessionModeTitle = sessionModeTitle
    }
}
#endif

// MARK: - Interactive Live Activity & Widget Intents (Shared)

#if canImport(AppIntents) && canImport(ActivityKit)
public struct StopStudyFocusLiveActivityIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "结束专注计时"
    public static var description = IntentDescription("结束当前在灵动岛和锁屏运行的 StudyOS 专注刷题计时。")

    public init() {}

    public func perform() async throws -> some IntentResult {
        for activity in Activity<StudyFocusActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        var snap = StudyWidgetStore.shared.loadSnapshot()
        snap.isFocusActive = false
        snap.focusStartedAt = nil
        snap.focusTargetEndAt = nil
        snap.updatedAt = Date()
        StudyWidgetStore.shared.saveSnapshot(snap, reloadWidgets: true)
        return .result()
    }
}
#endif

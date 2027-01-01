import AppIntents
import CoreSpotlight
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Notification Bus for System Intents, Quick Actions & Deep Links

extension Notification.Name {
    static let studyOSHandleDeepLink = Notification.Name("studyos.handleDeepLinkURL")
}

// MARK: - 1. Dynamic Island & Live Activity Focus Session Controller

@MainActor
final class StudyLiveActivityController: ObservableObject {
    static let shared = StudyLiveActivityController()

    @Published private(set) var isFocusActive: Bool = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var targetEndAt: Date?
    @Published private(set) var modeTitle: String = "专注刷题"

    #if canImport(ActivityKit)
    private var currentActivity: Activity<StudyFocusActivityAttributes>?
    #endif

    private init() {
        reconcileExistingActivities()
    }

    func reconcileExistingActivities() {
        #if canImport(ActivityKit)
        if let existing = Activity<StudyFocusActivityAttributes>.activities.first {
            currentActivity = existing
            isFocusActive = true
            startedAt = existing.content.state.startedAt
            targetEndAt = existing.content.state.targetEndAt
            modeTitle = existing.attributes.sessionModeTitle
        }
        #endif
    }

    @discardableResult
    func startFocusSession(
        documentTitle: String,
        documentKey: String,
        subjectShortName: String,
        currentPage: Int,
        totalPages: Int,
        durationMinutes: Int?
    ) -> String {
        let now = Date()
        let endDate = durationMinutes.map { now.addingTimeInterval(TimeInterval(max(1, $0) * 60)) }
        let titleLabel: String = {
            if let mins = durationMinutes {
                return mins >= 40 ? "套卷限时 (\(mins)m)" : "番茄专注 (\(mins)m)"
            }
            return "正计时专注"
        }()

        isFocusActive = true
        startedAt = now
        targetEndAt = endDate
        modeTitle = titleLabel

        var snap = StudyWidgetStore.shared.loadSnapshot()
        snap.isFocusActive = true
        snap.focusStartedAt = now
        snap.focusTargetEndAt = endDate
        if !documentKey.isEmpty {
            snap.activeDocumentKey = documentKey
            snap.activeDocumentTitle = documentTitle
            snap.activeSubjectShortName = subjectShortName
            snap.currentPage = max(1, currentPage)
            snap.totalPages = max(1, totalPages)
        }
        snap.updatedAt = now
        StudyWidgetStore.shared.saveSnapshot(snap, reloadWidgets: true)

        #if canImport(ActivityKit)
        Task { @MainActor in
            for old in Activity<StudyFocusActivityAttributes>.activities {
                await old.end(nil, dismissalPolicy: .immediate)
            }
        }

        if ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = StudyFocusActivityAttributes(sessionModeTitle: titleLabel)
            let state = StudyFocusActivityAttributes.ContentState(
                documentTitle: documentTitle.isEmpty ? "StudyOS 自习" : documentTitle,
                documentKey: documentKey,
                subjectShortName: subjectShortName.isEmpty ? "自习" : subjectShortName,
                currentPage: max(1, currentPage),
                totalPages: max(1, totalPages),
                startedAt: now,
                targetEndAt: endDate
            )
            let content = ActivityContent(state: state, staleDate: endDate?.addingTimeInterval(300))
            do {
                currentActivity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                return "已开启灵动岛与锁屏专注：\(titleLabel)"
            } catch {
                return "已开启应用内专注计时：\(titleLabel)"
            }
        }
        #endif

        return "已开启专注计时：\(titleLabel)"
    }

    func updateLiveDocumentProgress(
        documentTitle: String,
        documentKey: String,
        subjectShortName: String,
        currentPage: Int,
        totalPages: Int
    ) {
        guard isFocusActive, let start = startedAt else { return }
        #if canImport(ActivityKit)
        let updatedState = StudyFocusActivityAttributes.ContentState(
            documentTitle: documentTitle,
            documentKey: documentKey,
            subjectShortName: subjectShortName,
            currentPage: max(1, currentPage),
            totalPages: max(1, totalPages),
            startedAt: start,
            targetEndAt: targetEndAt
        )
        let content = ActivityContent(state: updatedState, staleDate: targetEndAt?.addingTimeInterval(300))
        Task {
            if let activity = currentActivity {
                await activity.update(content)
            } else {
                for activity in Activity<StudyFocusActivityAttributes>.activities {
                    await activity.update(content)
                }
            }
        }
        #endif
    }

    func stopFocusSession() {
        isFocusActive = false
        startedAt = nil
        targetEndAt = nil

        var snap = StudyWidgetStore.shared.loadSnapshot()
        snap.isFocusActive = false
        snap.focusStartedAt = nil
        snap.focusTargetEndAt = nil
        snap.updatedAt = Date()
        StudyWidgetStore.shared.saveSnapshot(snap, reloadWidgets: true)

        #if canImport(ActivityKit)
        let active = currentActivity
        currentActivity = nil
        Task {
            if let active {
                await active.end(nil, dismissalPolicy: .immediate)
            }
            for item in Activity<StudyFocusActivityAttributes>.activities {
                await item.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }
}

// MARK: - 2. CoreSpotlight System Search Indexing

enum StudySpotlightIndexer {
    static let libraryDomain = "com.studyos.spotlight.library"
    static let bookmarkDomain = "com.studyos.spotlight.bookmarks"

    static func spotlightIdentifier(logicalKey: String, pageIndex: Int) -> String {
        "studyos-doc|\(max(0, pageIndex))|\(logicalKey)"
    }

    static func parseSpotlightIdentifier(_ identifier: String) -> (logicalKey: String, pageIndex: Int)? {
        guard identifier.hasPrefix("studyos-doc|") else { return nil }
        let rest = String(identifier.dropFirst("studyos-doc|".count))
        guard let bar = rest.firstIndex(of: "|") else { return nil }
        let pageStr = String(rest[..<bar])
        let key = String(rest[rest.index(after: bar)...])
        guard !key.isEmpty else { return nil }
        return (key, max(0, Int(pageStr) ?? 0))
    }

    static func indexLibraryAndBookmarks(
        documents: [DocumentNode],
        bookmarks: [BookmarkItem],
        recents: [RecentEntry]
    ) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }

        let savedPagesByKey: [String: Int] = Dictionary(
            recents.map { ($0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath), max(0, $0.lastPageIndex)) },
            uniquingKeysWith: { first, _ in first }
        )

        var searchableItems: [CSSearchableItem] = []
        searchableItems.reserveCapacity(min(120, documents.count + bookmarks.count))

        for doc in documents.prefix(90) {
            let pageIdx = savedPagesByKey[doc.logicalKey] ?? 0
            let attrs = CSSearchableItemAttributeSet(contentType: doc.kind == .pdf ? .pdf : .plainText)
            attrs.title = doc.name
            var description = "\(doc.subject.shortName) · \(doc.relativePath)（上次读到第 \(pageIdx + 1) 页）"
            if let ocrText = StudyOCRIndexService.shared.cachedPageText(documentKey: doc.logicalKey, pageIndex: pageIdx) {
                let condensed = ocrText
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !condensed.isEmpty {
                    description += " · \(String(condensed.prefix(120)))"
                }
            }
            attrs.contentDescription = description
            attrs.keywords = [doc.subject.shortName, doc.subject.rawValue, "StudyOS", "讲义"]
            let item = CSSearchableItem(
                uniqueIdentifier: spotlightIdentifier(logicalKey: doc.logicalKey, pageIndex: pageIdx),
                domainIdentifier: libraryDomain,
                attributeSet: attrs
            )
            searchableItems.append(item)
        }

        for bm in bookmarks.prefix(30) {
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = "收藏 · \(bm.documentTitle) (\(bm.pageBadge))"
            attrs.contentDescription = bm.note.isEmpty ? bm.anchorLabel : bm.note
            attrs.keywords = [bm.subject.shortName, "错题", "书签", "StudyOS"]
            let item = CSSearchableItem(
                uniqueIdentifier: spotlightIdentifier(logicalKey: bm.stableKey, pageIndex: bm.pageIndex),
                domainIdentifier: bookmarkDomain,
                attributeSet: attrs
            )
            searchableItems.append(item)
        }

        CSSearchableIndex.default().indexSearchableItems(searchableItems, completionHandler: nil)
    }

    static func indexRecognizedPage(
        documentKey: String,
        documentTitle: String,
        subject: String,
        pageIndex: Int,
        recognizedText: String
    ) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let condensed = recognizedText
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !condensed.isEmpty else { return }

        let attrs = CSSearchableItemAttributeSet(contentType: .text)
        attrs.title = "\(documentTitle) · 第 \(pageIndex + 1) 页"
        attrs.contentDescription = String(condensed.prefix(300))
        var keywords = ["StudyOS", "搜题"]
        let trimmedSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSubject.isEmpty {
            keywords.append(trimmedSubject)
        }
        attrs.keywords = keywords

        let item = CSSearchableItem(
            uniqueIdentifier: spotlightIdentifier(logicalKey: documentKey, pageIndex: pageIndex),
            domainIdentifier: libraryDomain,
            attributeSet: attrs
        )
        CSSearchableIndex.default().indexSearchableItems([item], completionHandler: nil)
    }
}

// MARK: - 3. Dynamic Home Screen Quick Actions (`UIApplicationShortcutItem`)

enum StudyQuickActionType: String {
    case continueReading = "com.studyos.app.quick.continue"
    case focus25 = "com.studyos.app.quick.focus25"
    case bookmarks = "com.studyos.app.quick.bookmarks"
}

@MainActor
enum StudyQuickActionManager {
    static func refreshShortcutItems(recents: [RecentEntry], bookmarkCount: Int) {
        var items: [UIApplicationShortcutItem] = []

        let continueSubtitle: String? = recents.first.map {
            "\($0.name) · 第 \($0.lastPageIndex + 1) 页"
        }
        items.append(
            UIApplicationShortcutItem(
                type: StudyQuickActionType.continueReading.rawValue,
                localizedTitle: "继续上次学习",
                localizedSubtitle: continueSubtitle,
                icon: UIApplicationShortcutIcon(systemImageName: "book.pages"),
                userInfo: nil
            )
        )

        items.append(
            UIApplicationShortcutItem(
                type: StudyQuickActionType.focus25.rawValue,
                localizedTitle: "开启 25 分钟专注",
                localizedSubtitle: "灵动岛与锁屏实时倒计时",
                icon: UIApplicationShortcutIcon(systemImageName: "timer"),
                userInfo: nil
            )
        )

        items.append(
            UIApplicationShortcutItem(
                type: StudyQuickActionType.bookmarks.rawValue,
                localizedTitle: "收藏错题书签",
                localizedSubtitle: bookmarkCount > 0 ? "已收藏 \(bookmarkCount) 页重点题" : nil,
                icon: UIApplicationShortcutIcon(systemImageName: "bookmark"),
                userInfo: nil
            )
        )

        UIApplication.shared.shortcutItems = items
    }

    static func deepLinkURL(for shortcutItem: UIApplicationShortcutItem) -> URL? {
        guard let kind = StudyQuickActionType(rawValue: shortcutItem.type) else { return nil }
        switch kind {
        case .continueReading:
            return StudyDeepLink.continueReadingURL()
        case .focus25:
            return StudyDeepLink.focusURL(command: "start", durationMinutes: 25)
        case .bookmarks:
            return StudyDeepLink.bookmarksURL()
        }
    }
}

final class StudyOSSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcut = connectionOptions.shortcutItem,
           let url = StudyQuickActionManager.deepLinkURL(for: shortcut) {
            StudyWidgetStore.shared.enqueuePendingURLCommand(url.absoluteString)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let url = StudyQuickActionManager.deepLinkURL(for: shortcutItem) else {
            completionHandler(false)
            return
        }
        NotificationCenter.default.post(name: .studyOSHandleDeepLink, object: url)
        completionHandler(true)
    }
}

final class StudyOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = StudyOSSceneDelegate.self
        return config
    }
}

// MARK: - 4. App Intents, Siri, Apple Shortcuts & iPhone Action Button (`AppIntents`)

struct ContinueLastStudyAppIntent: AppIntent {
    static var title: LocalizedStringResource = "继续上次学习"
    static var description = IntentDescription("打开 StudyOS 并直接跳转到上次阅读的讲义与页码，可绑定至 iPhone 操作按钮或快捷指令。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        let url = StudyDeepLink.continueReadingURL()
        StudyWidgetStore.shared.enqueuePendingURLCommand(url.absoluteString)
        await MainActor.run {
            NotificationCenter.default.post(name: .studyOSHandleDeepLink, object: url)
        }
        return .result()
    }
}

struct StartFocusSessionAppIntent: AppIntent {
    static var title: LocalizedStringResource = "开启灵动岛刷题专注"
    static var description = IntentDescription("在灵动岛与锁屏开启 25 分钟 StudyOS 专注刷题倒计时。")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "专注时长（分钟）", default: 25)
    var durationMinutes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("开启 \(\.$durationMinutes) 分钟专注刷题")
    }

    func perform() async throws -> some IntentResult {
        let mins = min(180, max(5, durationMinutes))
        let url = StudyDeepLink.focusURL(command: "start", durationMinutes: mins)
        StudyWidgetStore.shared.enqueuePendingURLCommand(url.absoluteString)
        await MainActor.run {
            NotificationCenter.default.post(name: .studyOSHandleDeepLink, object: url)
        }
        return .result()
    }
}

struct OpenStudyBookmarksAppIntent: AppIntent {
    static var title: LocalizedStringResource = "打开收藏错题书签"
    static var description = IntentDescription("打开 StudyOS 并展开已收藏的重点错题与复盘页列表。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        let url = StudyDeepLink.bookmarksURL()
        StudyWidgetStore.shared.enqueuePendingURLCommand(url.absoluteString)
        await MainActor.run {
            NotificationCenter.default.post(name: .studyOSHandleDeepLink, object: url)
        }
        return .result()
    }
}

struct OpenQueueHeadAppIntent: AppIntent {
    static var title: LocalizedStringResource = "打开学习队列第一项"
    static var description = IntentDescription("打开 StudyOS 并进入当前学习队列 #1 的左原件右白纸双窗工作台。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        let url = StudyDeepLink.queueHeadURL()
        StudyWidgetStore.shared.enqueuePendingURLCommand(url.absoluteString)
        await MainActor.run {
            NotificationCenter.default.post(name: .studyOSHandleDeepLink, object: url)
        }
        return .result()
    }
}

struct EnqueueStudyItemAppIntent: AppIntent {
    static var title: LocalizedStringResource = "加入学习队列"
    static var description = IntentDescription("将一条学习资料或网页链接添加到 VPS 先进先出学习队列队尾。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "标题")
    var itemTitle: String

    @Parameter(title: "学科", default: "通用")
    var subject: String

    @Parameter(title: "类型", default: "链接")
    var kind: String

    @Parameter(title: "链接（可选）", default: "")
    var sourceURL: String

    @Parameter(title: "Drive 相对路径（可选）", default: "")
    var drivePath: String

    @Parameter(title: "一句话备注（可选）", default: "")
    var note: String

    static var parameterSummary: some ParameterSummary {
        Summary("将 \(\.$itemTitle) 加入学习队列")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await StudyQueueService.enqueueFromIntent(
            title: itemTitle,
            subject: subject,
            kind: kind,
            note: note,
            sourceURL: sourceURL,
            drivePath: drivePath
        )
        return .result(dialog: IntentDialog(stringLiteral: result.message))
    }
}

struct StudyShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenQueueHeadAppIntent(),
            phrases: [
                "用 \(.applicationName) 打开学习队列",
                "在 \(.applicationName) 从白纸开始"
            ],
            shortTitle: "学习队列 #1",
            systemImageName: "rectangle.split.2x1"
        )
        AppShortcut(
            intent: EnqueueStudyItemAppIntent(),
            phrases: [
                "用 \(.applicationName) 加入学习队列"
            ],
            shortTitle: "加入学习队列",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: ContinueLastStudyAppIntent(),
            phrases: [
                "用 \(.applicationName) 继续上次学习",
                "在 \(.applicationName) 继续刷题"
            ],
            shortTitle: "继续上次学习",
            systemImageName: "book.pages"
        )
        AppShortcut(
            intent: StartFocusSessionAppIntent(),
            phrases: [
                "用 \(.applicationName) 开启专注计时",
                "打开 \(.applicationName) 灵动岛专注"
            ],
            shortTitle: "灵动岛专注",
            systemImageName: "timer"
        )
        AppShortcut(
            intent: OpenStudyBookmarksAppIntent(),
            phrases: [
                "打开 \(.applicationName) 收藏错题",
                "查看 \(.applicationName) 书签"
            ],
            shortTitle: "收藏错题",
            systemImageName: "bookmark"
        )
    }
}

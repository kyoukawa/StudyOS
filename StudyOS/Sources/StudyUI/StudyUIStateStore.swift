import Foundation
import Observation
import SwiftUI

extension Notification.Name {
    static let studyUICardsDidUpdate = Notification.Name("studyos.studyUICardsDidUpdate")
}

// MARK: - Per-Document Page State Store (@Observable + Debounced UserDefaults)

@Observable
@MainActor
final class StudyUIPageStateStore {
    var values: [String: StudyUIValue]
    let docID: String

    @ObservationIgnored private var defaults: [String: StudyUIValue]
    @ObservationIgnored private var storageKey: String { "studyui.state.\(docID)" }
    @ObservationIgnored private var persistWorkItem: DispatchWorkItem?

    init(docID: String, defaults: [String: StudyUIValue] = [:]) {
        self.docID = docID
        self.defaults = defaults
        var merged = defaults
        if let raw = UserDefaults.standard.data(forKey: "studyui.state.\(docID)"),
           let decoded = try? JSONDecoder().decode([String: StudyUIValue].self, from: raw) {
            for (k, v) in decoded {
                merged[k] = v
            }
        }
        self.values = merged
    }

    func set(_ key: String, value: StudyUIValue) {
        values[key] = value
        schedulePersist()
    }

    func toggle(_ key: String) {
        let next = !(values[key]?.asBool ?? false)
        set(key, value: .bool(next))
    }

    /// Merges newly introduced default keys during hot-updates without overwriting
    /// existing user-modified state (checked checklist items, flashcard mastery, scores, tabs, etc.).
    func mergeDefaults(_ newDefaults: [String: StudyUIValue]) {
        for (key, value) in newDefaults {
            if defaults[key] == nil {
                defaults[key] = value
            }
            if values[key] == nil {
                values[key] = value
            }
        }
    }

    func reset(key: String? = nil) {
        if let key {
            values[key] = defaults[key]
        } else {
            values = defaults
        }
        schedulePersist()
    }

    func flushPersist() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func schedulePersist() {
        persistWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushPersist()
        }
        persistWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }
}

// MARK: - Hot-Update Card Store (Background Index + Parsed Node Cache + Normalized Matching)

enum StudyUICardStoreError: LocalizedError {
    case invalidJSON
    case invalidFileName

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "StudyUI JSON 校验失败，请检查格式"
        case .invalidFileName:
            return "卡片文件名无效"
        }
    }
}

struct StudyUICardDescriptor: Identifiable, Sendable, Equatable {
    enum Source: String, Sendable {
        case driveCache = "云盘热更"
        case localFolder = "本地目录"
        case bundled = "内置保底"
    }

    let id: String
    let title: String
    let fileName: String
    let url: URL
    let source: Source
    let modifiedAt: Date
}

@MainActor
final class StudyUICardStore: ObservableObject {
    static let shared = StudyUICardStore()
    static let cardsDirectoryName = "StudyOS_Cards"

    @Published private(set) var cards: [StudyUICardDescriptor] = []
    @Published private(set) var isRefreshing: Bool = false
    @Published var lastRefreshMessage: String?

    private var parsedNodeCache: [URL: (modifiedAt: Date, node: StudyUINode)] = [:]
    private var lastScannedRootURL: URL?

    private static let pageSuffixRegex = try? NSRegularExpression(
        pattern: #"^(.+?)[_-](?:p|page)(\d+)$"#,
        options: [.caseInsensitive]
    )

    private init() {
        reloadLocalCatalog(mountedRootURL: nil)
    }

    static var cacheDirectoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent(cardsDirectoryName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func reloadLocalCatalog(mountedRootURL: URL?) {
        let scan = Self.scanCatalogWorker(
            resourceURL: Bundle.main.resourceURL,
            cacheURL: Self.cacheDirectoryURL,
            mountedRootURL: mountedRootURL
        )
        applyScanResult(scan, rootURL: mountedRootURL)
    }

    func reloadLocalCatalogAsync(mountedRootURL: URL?) async {
        let resourceURL = Bundle.main.resourceURL
        let cacheURL = Self.cacheDirectoryURL
        let scan = await Task.detached(priority: .userInitiated) {
            Self.scanCatalogWorker(
                resourceURL: resourceURL,
                cacheURL: cacheURL,
                mountedRootURL: mountedRootURL
            )
        }.value
        applyScanResult(scan, rootURL: mountedRootURL)
    }

    private func applyScanResult(
        _ result: (cards: [StudyUICardDescriptor], parsed: [URL: (modifiedAt: Date, node: StudyUINode)]),
        rootURL: URL?
    ) {
        cards = result.cards
        parsedNodeCache = result.parsed
        lastScannedRootURL = rootURL
    }

    private nonisolated static func sortCards(_ descriptors: [StudyUICardDescriptor]) -> [StudyUICardDescriptor] {
        descriptors.sorted { lhs, rhs in
            if lhs.source != rhs.source {
                let rank: (StudyUICardDescriptor.Source) -> Int = { src in
                    switch src {
                    case .driveCache: return 0
                    case .localFolder: return 1
                    case .bundled: return 2
                    }
                }
                return rank(lhs.source) < rank(rhs.source)
            }
            return lhs.modifiedAt > rhs.modifiedAt
        }
    }

    private nonisolated static func scanCatalogWorker(
        resourceURL: URL?,
        cacheURL: URL,
        mountedRootURL: URL?
    ) -> (cards: [StudyUICardDescriptor], parsed: [URL: (modifiedAt: Date, node: StudyUINode)]) {
        var byID: [String: StudyUICardDescriptor] = [:]
        var parsed: [URL: (modifiedAt: Date, node: StudyUINode)] = [:]
        let fm = FileManager.default

        func ingest(url: URL, source: StudyUICardDescriptor.Source) {
            let name = url.lastPathComponent
            guard name.lowercased().hasSuffix(".studyui.json") else { return }
            guard let data = try? Data(contentsOf: url),
                  let node = StudyUIParser.validate(data: data) else {
                return
            }
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let modified = (attrs?[.modificationDate] as? Date) ?? Date.distantPast
            parsed[url] = (modified, node)

            let displayTitle = node.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (displayTitle?.isEmpty == false
                ? displayTitle!
                : name.replacingOccurrences(of: ".studyui.json", with: "", options: .caseInsensitive))
            let descriptor = StudyUICardDescriptor(
                id: node.id,
                title: resolvedTitle,
                fileName: name,
                url: url,
                source: source,
                modifiedAt: modified
            )
            if let existing = byID[node.id] {
                if modified >= existing.modifiedAt {
                    byID[node.id] = descriptor
                }
            } else {
                byID[node.id] = descriptor
            }
        }

        if let resURL = resourceURL,
           let items = try? fm.contentsOfDirectory(at: resURL, includingPropertiesForKeys: nil) {
            for url in items { ingest(url: url, source: .bundled) }
        }

        if let items = try? fm.contentsOfDirectory(at: cacheURL, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in items { ingest(url: url, source: .driveCache) }
        }

        if let root = mountedRootURL {
            let accessed = root.startAccessingSecurityScopedResource()
            defer { if accessed { root.stopAccessingSecurityScopedResource() } }
            if let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    ingest(url: url, source: .localFolder)
                }
            }
        }

        return (sortCards(Array(byID.values)), parsed)
    }

    // MARK: - Normalized Matching Helpers

    private func normalizedKey(_ raw: String) -> String {
        StableKeyBuilder.normalizeTitle(raw)
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedLogicalPath(_ raw: String) -> String {
        let components = raw
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0) }
        guard let last = components.last else { return "" }
        let lastNoExt = (last as NSString).deletingPathExtension
        let normLast = normalizedKey(lastNoExt)
        if components.count == 1 {
            return normLast
        }
        let dir = components.dropLast()
            .map { $0.precomposedStringWithCanonicalMapping.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "/")
        return "\(dir)/\(normLast)"
    }

    private func cardStem(of descriptor: StudyUICardDescriptor) -> String {
        descriptor.url.lastPathComponent
            .replacingOccurrences(of: ".studyui.json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".json", with: "", options: .caseInsensitive)
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func splitPageSuffix(from raw: String) -> (base: String, page: Int?) {
        let trimmed = raw.precomposedStringWithCanonicalMapping
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let regex = Self.pageSuffixRegex {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = regex.firstMatch(in: trimmed, range: range),
               match.numberOfRanges == 3,
               let baseRange = Range(match.range(at: 1), in: trimmed),
               let pageRange = Range(match.range(at: 2), in: trimmed),
               let pageNum = Int(trimmed[pageRange]) {
                return (normalizedKey(String(trimmed[baseRange])), pageNum)
            }
        }
        return (normalizedKey(trimmed), nil)
    }

    private func matchesTargetFields(
        node: StudyUINode,
        normBase: String,
        normLogicalKey: String
    ) -> Bool {
        if let targetKey = node.targetDocumentKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !targetKey.isEmpty {
            let normTargetPath = normalizedLogicalPath(targetKey)
            let targetLeaf = (targetKey.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            let targetLeafNoExt = (targetLeaf as NSString).deletingPathExtension
            if (!normLogicalKey.isEmpty && normTargetPath == normLogicalKey) ||
               normalizedKey(targetLeafNoExt) == normBase {
                return true
            }
        }

        if let targetDoc = node.targetDocument?.trimmingCharacters(in: .whitespacesAndNewlines),
           !targetDoc.isEmpty {
            let normTargetPath = normalizedLogicalPath(targetDoc)
            let targetLeaf = (targetDoc.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            let targetNoExt = (targetLeaf as NSString).deletingPathExtension
            if (!normLogicalKey.isEmpty && normTargetPath == normLogicalKey) ||
               normalizedKey(targetNoExt) == normBase {
                return true
            }
        }

        return false
    }

    private func matchesPage(
        descriptor: StudyUICardDescriptor,
        node: StudyUINode,
        normBase: String,
        normLogicalKey: String,
        oneBasedPage: Int
    ) -> Bool {
        if let targetPage = node.targetPage, targetPage == oneBasedPage {
            if matchesTargetFields(node: node, normBase: normBase, normLogicalKey: normLogicalKey) {
                return true
            }
            let stemSplit = splitPageSuffix(from: cardStem(of: descriptor))
            if stemSplit.base == normBase {
                return true
            }
        }

        let stemSplit = splitPageSuffix(from: cardStem(of: descriptor))
        if stemSplit.page == oneBasedPage && stemSplit.base == normBase {
            return true
        }
        let idSplit = splitPageSuffix(from: descriptor.id)
        if idSplit.page == oneBasedPage && idSplit.base == normBase {
            return true
        }
        return false
    }

    private func matchesDocument(
        descriptor: StudyUICardDescriptor,
        node: StudyUINode,
        normBase: String,
        normLogicalKey: String,
        allowPageScoped: Bool = false
    ) -> Bool {
        if !allowPageScoped {
            let stemSplit = splitPageSuffix(from: cardStem(of: descriptor))
            let idSplit = splitPageSuffix(from: descriptor.id)
            if stemSplit.page != nil || idSplit.page != nil || node.targetPage != nil {
                return false
            }
        }

        if matchesTargetFields(node: node, normBase: normBase, normLogicalKey: normLogicalKey) {
            return true
        }

        let stemSplit = splitPageSuffix(from: cardStem(of: descriptor))
        let cardID = normalizedKey(descriptor.id)
        let cardTitle = normalizedKey(descriptor.title)
        if stemSplit.base == normBase || cardID == normBase || cardTitle == normBase {
            return true
        }

        if !allowPageScoped && (stemSplit.base.hasPrefix(normBase + "_") || stemSplit.base.hasPrefix(normBase + "-")) {
            return true
        }
        return false
    }

    // MARK: - Public Matching & Hot-Update API

    /// Resolves the companion card and active node for a document and 0-based `pageIndex`.
    /// Priority:
    /// 1. Exact page-level file (`normBase_p2.studyui.json`) or v2 `targetPage == pageIndex + 1`
    /// 2. Multi-page routed node inside `rootNode.pages?["\(pageIndex + 1)"]` (`isPageSpecific: true`)
    /// 3. Document-level card matched by normalized `targetDocumentKey` / `targetDocument` / `id` / `stem` / `title` (`isPageSpecific: false`)
    /// Returns `nil` when no companion card exists (never falls back to demo cards).
    func resolvedCompanion(
        for documentNode: DocumentNode,
        pageIndex: Int
    ) -> (descriptor: StudyUICardDescriptor, node: StudyUINode, isPageSpecific: Bool)? {
        let rawBase = documentNode.url.deletingPathExtension().lastPathComponent
        let normBase = normalizedKey(rawBase)
        let normLogical = normalizedLogicalPath(documentNode.logicalKey)
        guard !normBase.isEmpty else { return nil }

        let oneBased = pageIndex + 1
        let pageKey = "\(oneBased)"

        // 1. Exact page-level file or v2 targetPage match
        for descriptor in cards {
            let loaded = loadNode(for: descriptor)
            if matchesPage(
                descriptor: descriptor,
                node: loaded,
                normBase: normBase,
                normLogicalKey: normLogical,
                oneBasedPage: oneBased
            ) {
                return (descriptor: descriptor, node: loaded, isPageSpecific: true)
            }
        }

        // Gather document-level candidates
        var docMatches: [(descriptor: StudyUICardDescriptor, node: StudyUINode)] = []
        for descriptor in cards {
            let loaded = loadNode(for: descriptor)
            if matchesDocument(
                descriptor: descriptor,
                node: loaded,
                normBase: normBase,
                normLogicalKey: normLogical
            ) {
                docMatches.append((descriptor, loaded))
            }
        }

        // 2. Multi-page routed node inside `rootNode.pages`
        for match in docMatches {
            if let pageNode = match.node.pages?[pageKey] {
                return (descriptor: match.descriptor, node: pageNode, isPageSpecific: true)
            }
        }

        // 3. Document-level fallback card
        if let first = docMatches.first {
            return (descriptor: first.descriptor, node: first.node, isPageSpecific: false)
        }

        return nil
    }

    /// Returns true if any companion card (page-specific or document-wide) matches the document.
    func hasCompanionCard(for documentNode: DocumentNode) -> Bool {
        let rawBase = documentNode.url.deletingPathExtension().lastPathComponent
        let normBase = normalizedKey(rawBase)
        let normLogical = normalizedLogicalPath(documentNode.logicalKey)
        guard !normBase.isEmpty else { return false }

        return cards.contains { descriptor in
            let node = loadNode(for: descriptor)
            return matchesDocument(
                descriptor: descriptor,
                node: node,
                normBase: normBase,
                normLogicalKey: normLogical,
                allowPageScoped: true
            )
        }
    }

    /// Backward-compatible descriptor lookup using `StableKeyBuilder.normalizeTitle`.
    /// Returns `nil` when no companion card exists (never falls back to demo cards).
    func matchingDescriptor(for documentNode: DocumentNode, pageIndex: Int? = nil) -> StudyUICardDescriptor? {
        if let pageIndex {
            return resolvedCompanion(for: documentNode, pageIndex: pageIndex)?.descriptor
        }

        let rawBase = documentNode.url.deletingPathExtension().lastPathComponent
        let normBase = normalizedKey(rawBase)
        let normLogical = normalizedLogicalPath(documentNode.logicalKey)
        guard !normBase.isEmpty else { return nil }

        return cards.first { descriptor in
            let node = loadNode(for: descriptor)
            return matchesDocument(
                descriptor: descriptor,
                node: node,
                normBase: normBase,
                normLogicalKey: normLogical
            )
        }
    }

    /// Validates, atomically writes, and immediately registers a `.studyui.json` card in local cache
    /// without clearing any `StudyUIPageStateStore` persisted state (lossless hot-update).
    @discardableResult
    func saveOrUpdateCard(jsonData: Data, fileName: String) throws -> StudyUICardDescriptor {
        guard let node = StudyUIParser.validate(data: jsonData) else {
            throw StudyUICardStoreError.invalidJSON
        }

        let rawBase = fileName
            .replacingOccurrences(of: ".studyui.json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".json", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBase.isEmpty else {
            throw StudyUICardStoreError.invalidFileName
        }

        var sanitizedStem = SyncPathSanitizer.sanitizedUploadFilename(from: rawBase, defaultExtension: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if sanitizedStem.isEmpty {
            sanitizedStem = "card"
        }
        let safeName = "\(sanitizedStem).studyui.json"
        let targetURL = Self.cacheDirectoryURL.appendingPathComponent(safeName)

        try SyncPathSanitizer.atomicWriteViaPartFile(data: jsonData, to: targetURL)

        let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path)
        let modifiedAt = (attrs?[.modificationDate] as? Date) ?? Date()
        let displayTitle = node.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (displayTitle?.isEmpty == false ? displayTitle! : sanitizedStem)

        let descriptor = StudyUICardDescriptor(
            id: node.id,
            title: resolvedTitle,
            fileName: safeName,
            url: targetURL,
            source: .driveCache,
            modifiedAt: modifiedAt
        )

        parsedNodeCache[targetURL] = (modifiedAt, node)
        var updated = cards.filter { $0.id != descriptor.id && $0.url != targetURL }
        updated.append(descriptor)
        cards = Self.sortCards(updated)
        NotificationCenter.default.post(name: .studyUICardsDidUpdate, object: nil)
        return descriptor
    }

    func loadNode(for descriptor: StudyUICardDescriptor) -> StudyUINode {
        if let cached = parsedNodeCache[descriptor.url], cached.modifiedAt >= descriptor.modifiedAt {
            return cached.node
        }
        guard let data = try? Data(contentsOf: descriptor.url) else {
            return StudyUIParser.parse(json: "{\"id\":\"err\",\"type\":\"text\",\"text\":\"无法读取卡片文件\"}")
        }
        let parsed = StudyUIParser.parse(data: data)
        parsedNodeCache[descriptor.url] = (descriptor.modifiedAt, parsed)
        return parsed
    }

    func hotRefresh(
        authService: GoogleDriveAuthService,
        syncService: GoogleDriveSyncService,
        mountedRootURL: URL?
    ) async -> String {
        guard !isRefreshing else { return "正在刷新…" }
        isRefreshing = true
        defer { isRefreshing = false }

        let message: String
        if authService.isSignedIn {
            do {
                let updated = try await syncService.refreshStudyUICards(authService: authService)
                await reloadLocalCatalogAsync(mountedRootURL: mountedRootURL)
                message = updated > 0 ? "已热更新 \(updated) 张卡片" : "卡片已是最新"
                if updated > 0 {
                    NotificationCenter.default.post(name: .studyUICardsDidUpdate, object: nil)
                }
            } catch {
                await reloadLocalCatalogAsync(mountedRootURL: mountedRootURL)
                message = "云盘刷新失败，已重载本地缓存"
            }
        } else {
            await reloadLocalCatalogAsync(mountedRootURL: mountedRootURL)
            message = "已重载本地卡片（登录云盘可自动热更）"
        }
        lastRefreshMessage = message
        return message
    }
}

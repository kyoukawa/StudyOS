import Foundation
import Observation
import SwiftUI

// MARK: - Per-Document Page State Store (@Observable + Debounced UserDefaults)

@Observable
@MainActor
final class StudyUIPageStateStore {
    var values: [String: StudyUIValue]
    let docID: String

    @ObservationIgnored private let defaults: [String: StudyUIValue]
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

// MARK: - Hot-Update Card Store (Background Index + Parsed Node Cache + Strict Matching)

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

        let sorted = byID.values.sorted { lhs, rhs in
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
        return (sorted, parsed)
    }

    /// Strictly matches a `.studyui.json` descriptor to the active PDF document and optional 0-based pageIndex.
    /// Priority: page-scoped card (`stem_p2`, `stem-p2`) -> document-scoped exact match (`stem`, `id`, `title`).
    /// Returns `nil` when no companion card exists (never falls back to demo cards).
    func matchingDescriptor(for documentNode: DocumentNode, pageIndex: Int? = nil) -> StudyUICardDescriptor? {
        let baseName = documentNode.url.deletingPathExtension().lastPathComponent
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseName.isEmpty else { return nil }

        func stem(of descriptor: StudyUICardDescriptor) -> String {
            descriptor.url.lastPathComponent
                .replacingOccurrences(of: ".studyui.json", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: ".json", with: "", options: .caseInsensitive)
                .precomposedStringWithCanonicalMapping
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let pageIndex {
            let oneBased = pageIndex + 1
            let pageCandidates: Set<String> = [
                "\(baseName)_p\(oneBased)",
                "\(baseName)-p\(oneBased)",
                "\(baseName)_page\(oneBased)",
                "\(baseName)-page\(oneBased)"
            ]
            if let pageMatch = cards.first(where: { descriptor in
                let s = stem(of: descriptor)
                let id = descriptor.id.precomposedStringWithCanonicalMapping.lowercased()
                return pageCandidates.contains(s) || pageCandidates.contains(id)
            }) {
                return pageMatch
            }
        }

        return cards.first { descriptor in
            let cardStem = stem(of: descriptor)
            let cardID = descriptor.id.precomposedStringWithCanonicalMapping.lowercased()
            let cardTitle = descriptor.title.precomposedStringWithCanonicalMapping.lowercased()
            if cardStem == baseName || cardID == baseName || cardTitle == baseName {
                return true
            }
            // Reject page-specific cards for other pages when matching document-wide
            if cardStem.hasPrefix(baseName + "_") || cardStem.hasPrefix(baseName + "-") {
                let suffix = String(cardStem.dropFirst(baseName.count + 1))
                let isOtherPageSuffix = suffix.range(of: #"^(?:p|page)\d+$"#, options: .regularExpression) != nil
                return !isOtherPageSuffix
            }
            return false
        }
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

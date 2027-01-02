import Foundation
import SwiftUI

enum WorkspaceImportError: LocalizedError {
    case notFileURL
    case unsupportedFileType(String)
    case documentsDirectoryUnavailable
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .notFileURL:
            return "不是有效的本地文件地址。"
        case .unsupportedFileType(let ext):
            let display = ext.isEmpty ? "无扩展名" : ".\(ext)"
            return "不支持的文件类型（\(display)），仅支持 PDF、HTML、Markdown 和 LaTeX。"
        case .documentsDirectoryUnavailable:
            return "无法访问应用本地文档目录。"
        case .copyFailed(let message):
            return message
        }
    }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published var mountedFolderURL: URL?
    @Published var mountedFolderName: String = "未挂载资料库"
    @Published var rootNodes: [DocumentNode] = []
    @Published var selectedDocument: DocumentNode?
    @Published var openTabs: [DocumentNode] = []
    @Published var searchQuery: String = ""
    @Published var selectedSubjectFilter: SubjectTag?
    @Published var recents: [RecentEntry] = []
    @Published var bookmarks: [BookmarkItem] = []
    @Published var activeContext = DocumentContextSnapshot(
        documentTitle: "未打开文档",
        documentKey: "",
        pageIndex: 0,
        totalPages: 0,
        selectedText: "",
        pageTextSnippet: "",
        activeTeXSnippet: ""
    )
    @Published var errorBanner: String?
    @Published var isScanning: Bool = false
    @Published var lastSyncTimestamp: Date?
    @Published var favoriteItemKeys: Set<String> = []
    @Published var customFolderColors: [String: String] = [:]
    @Published var customFolderIcons: [String: String] = [:]
    @Published var libraryLayoutMode: LibraryLayoutMode = .grid
    @Published var librarySortField: LibrarySortField = .modifiedAt
    @Published var librarySortOrder: LibrarySortOrder = .descending

    private let bookmarkKey = "studyos.mountedFolderBookmark"
    private let recentsKey = "studyos.recentEntries"
    private let savedBookmarksKey = "studyos.savedBookmarks"
    private let seenDatesKey = "studyos.lastSeenModifiedDates"
    private let favoriteItemKeysStorageKey = "studyos.favoriteItemKeys.v1"
    private let customFolderColorsStorageKey = "studyos.folderColors.v1"
    private let customFolderIconsStorageKey = "studyos.folderIcons.v1"
    private let libraryLayoutModeStorageKey = "studyos.libraryLayoutMode.v1"
    private let librarySortFieldStorageKey = "studyos.librarySortField.v1"
    private let librarySortOrderStorageKey = "studyos.librarySortOrder.v1"
    private let userDefaults: UserDefaults
    private var hasSecurityScopeAccess = false
    private var libraryWatcher: LibraryWatcher?
    private var scanTask: Task<Void, Never>?
    private var recentsPersistWorkItem: DispatchWorkItem?
    private var lastSeenDates: [String: TimeInterval] = [:]
    private let supportedExtensions: Set<String> = ["pdf", "html", "htm", "md", "markdown", "tex"]

    init(userDefaults: UserDefaults = .standard, restoreWorkspace: Bool = true) {
        self.userDefaults = userDefaults
        loadLibraryPreferences()
        loadRecents()
        loadBookmarks()
        loadSeenDates()
        if restoreWorkspace {
            restoreMountedFolderBookmark()
            if mountedFolderURL == nil {
                ensureLocalSandboxFallback()
            }
        }
    }

    // MARK: - Folder Mounting & Live File Provider Watcher

    func unmountFolder() {
        scanTask?.cancel()
        scanTask = nil
        libraryWatcher?.stop()
        libraryWatcher = nil
        if hasSecurityScopeAccess, let oldURL = mountedFolderURL {
            oldURL.stopAccessingSecurityScopedResource()
            hasSecurityScopeAccess = false
        }
        mountedFolderURL = nil
        mountedFolderName = "未挂载资料库"
        rootNodes = []
        selectedDocument = nil
        openTabs = []
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        DrawingStore.shared.configureMountedFolder(nil)
    }

    func mountFolder(url: URL) {
        libraryWatcher?.stop()
        libraryWatcher = nil
        if hasSecurityScopeAccess, let oldURL = mountedFolderURL {
            oldURL.stopAccessingSecurityScopedResource()
            hasSecurityScopeAccess = false
        }

        let accessed = url.startAccessingSecurityScopedResource()
        hasSecurityScopeAccess = accessed
        if !accessed {
            errorBanner = "系统未授予该文件夹持续访问权限，若列表为空请重新选择。"
        }

        do {
            let bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            mountedFolderURL = url
            mountedFolderName = url.lastPathComponent
            if accessed { errorBanner = nil }
            DrawingStore.shared.configureMountedFolder(url)
            DrawingStore.shared.syncBookmarks(bookmarks)
            startWatcher(for: url)
            rescanWorkspace()
        } catch {
            errorBanner = "无法保存文件夹访问书签：\(error.localizedDescription)"
            if accessed {
                url.stopAccessingSecurityScopedResource()
                hasSecurityScopeAccess = false
            }
        }
    }

    func restoreMountedFolderBookmark() {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        var isStale = false
        var accessedURL: URL?
        do {
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            hasSecurityScopeAccess = url.startAccessingSecurityScopedResource()
            if hasSecurityScopeAccess {
                accessedURL = url
            }
            if isStale {
                let refreshed = try url.bookmarkData(
                    options: [.minimalBookmark],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                UserDefaults.standard.set(refreshed, forKey: bookmarkKey)
            }
            mountedFolderURL = url
            mountedFolderName = url.lastPathComponent
            DrawingStore.shared.configureMountedFolder(url)
            DrawingStore.shared.syncBookmarks(bookmarks)
            startWatcher(for: url)
            rescanWorkspace()
        } catch {
            if hasSecurityScopeAccess, let accessedURL {
                accessedURL.stopAccessingSecurityScopedResource()
                hasSecurityScopeAccess = false
            }
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            errorBanner = "上次挂载的资料库已失效，请重新选择文件夹。"
        }
    }

    private func startWatcher(for url: URL) {
        let watcher = LibraryWatcher(folderURL: url) { [weak self] _ in
            Task { @MainActor in
                self?.rescanWorkspace()
            }
        }
        watcher.start()
        libraryWatcher = watcher
    }

    func ensureLocalSandboxFallback() {
        let fm = FileManager.default
        guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        for name in ["01_语文", "02_数学", "03_英语", "04_物理", "05_化学", "06_地理"] {
            let dir = docsURL.appendingPathComponent(name, isDirectory: true)
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }

        let welcomeURL = docsURL.appendingPathComponent("StudyOS_使用指南.md")
        if !fm.fileExists(atPath: welcomeURL.path) {
            let sampleText = """
            # 欢迎使用 StudyOS v5

            - 极简沉浸界面：正文占满 **96–97%** 屏幕，顶部单行微胶囊 + 右下角折叠工具笔。
            - **批注永不丢失**：按逻辑文档名持久化，PDF 更新后自动重新对齐页码。
            - **`.pdf` + `.tex` 自动配对**：同目录同名讲义合并显示，一键切换源码并支持 **复制当前章节 `.tex` 源码** 给右侧 Gemini。
            - **Google Drive 实时同步**：切回前台自动刷新目录，更新讲义标记 **新更新** 圆点。
            """
            try? sampleText.write(to: welcomeURL, atomically: true, encoding: .utf8)
        }

        mountedFolderURL = docsURL
        mountedFolderName = "本地沙盒资料库"
        rescanWorkspace()
    }

    // MARK: - File Import ("Open in StudyOS" / Files Picker)

    func importDocument(from url: URL) async throws -> DocumentNode? {
        guard url.isFileURL else {
            throw WorkspaceImportError.notFileURL
        }
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw WorkspaceImportError.unsupportedFileType(ext)
        }

        let imported = try await Task.detached(priority: .userInitiated) { () -> (node: DocumentNode, folderURL: URL) in
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let fm = FileManager.default
            guard let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw WorkspaceImportError.documentsDirectoryUnavailable
            }

            let importedDir = docsURL.appendingPathComponent("Imported", isDirectory: true)
            do {
                try fm.createDirectory(at: importedDir, withIntermediateDirectories: true)
            } catch {
                throw WorkspaceImportError.copyFailed("无法创建导入目录：\(error.localizedDescription)")
            }

            var coordError: NSError?
            var copyError: Error?
            var copiedURL: URL?
            let originalName = url.lastPathComponent.isEmpty ? "Imported.\(ext)" : url.lastPathComponent
            let coordinator = NSFileCoordinator()

            coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { coordinatedURL in
                let destURL = Self.uniqueDestinationURL(for: originalName, in: importedDir, fileManager: fm)
                do {
                    try fm.copyItem(at: coordinatedURL, to: destURL)
                    copiedURL = destURL
                } catch {
                    copyError = error
                }
            }

            if let err = copyError ?? coordError {
                throw WorkspaceImportError.copyFailed(err.localizedDescription)
            }
            guard let destinationURL = copiedURL else {
                throw WorkspaceImportError.copyFailed("未能完成文件复制。")
            }

            let values = try? destinationURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let relPath = "Imported/\(destinationURL.lastPathComponent)"
            let logicalKey = StableKeyBuilder.logicalKey(for: relPath)
            let kind = DocumentKind.from(url: destinationURL, isDirectory: false)
            let subject = SubjectTag.infer(from: relPath)

            let node = DocumentNode(
                id: relPath,
                name: destinationURL.lastPathComponent,
                url: destinationURL,
                relativePath: relPath,
                logicalKey: logicalKey,
                kind: kind,
                subject: subject,
                fileSize: Int64(values?.fileSize ?? 0),
                modifiedAt: values?.contentModificationDate ?? Date(),
                isRecentlyUpdated: true
            )
            return (node, importedDir)
        }.value

        errorBanner = nil
        upsertImportedNode(imported.node, importedDirURL: imported.folderURL)
        rescanWorkspace()
        return imported.node
    }

    private func upsertImportedNode(_ node: DocumentNode, importedDirURL: URL) {
        if let idx = rootNodes.firstIndex(where: { $0.isDirectory && $0.name == "Imported" }) {
            var children = rootNodes[idx].children ?? []
            if let existingIdx = children.firstIndex(where: { $0.id == node.id }) {
                children[existingIdx] = node
            } else {
                children.append(node)
            }
            children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            rootNodes[idx].children = children
        } else {
            let folder = DocumentNode(
                id: "Imported",
                name: "Imported",
                url: importedDirURL,
                relativePath: "Imported",
                logicalKey: StableKeyBuilder.logicalKey(for: "Imported"),
                kind: .folder,
                subject: .other,
                fileSize: 0,
                modifiedAt: Date(),
                children: [node]
            )
            rootNodes.append(folder)
        }
    }

    nonisolated private static func uniqueDestinationURL(
        for fileName: String,
        in directory: URL,
        fileManager: FileManager
    ) -> URL {
        let nsName = fileName as NSString
        let rawBase = nsName.deletingPathExtension
        let base = rawBase.isEmpty ? "Imported" : rawBase
        let fileExt = nsName.pathExtension
        var candidate = directory.appendingPathComponent(fileName)
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let nextName = fileExt.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(fileExt)"
            candidate = directory.appendingPathComponent(nextName)
            counter += 1
        }
        return candidate
    }

    nonisolated private static func scanImportedFolderIfNeeded(
        docsURL: URL,
        importedDir: URL,
        supportedExtensions: Set<String>,
        lastSeenDates: [String: TimeInterval],
        maxDepth: Int
    ) -> DocumentNode? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: importedDir.path) else { return nil }
        let result = scanDirectory(
            at: importedDir,
            relativeTo: docsURL,
            filePresenter: nil,
            supportedExtensions: supportedExtensions,
            lastSeenDates: lastSeenDates,
            depth: 1,
            maxDepth: maxDepth
        )
        guard !result.nodes.isEmpty else { return nil }
        let values = try? importedDir.resourceValues(forKeys: [.contentModificationDateKey])
        return DocumentNode(
            id: "Imported",
            name: "Imported",
            url: importedDir,
            relativePath: "Imported",
            logicalKey: StableKeyBuilder.logicalKey(for: "Imported"),
            kind: .folder,
            subject: .other,
            fileSize: 0,
            modifiedAt: values?.contentModificationDate,
            children: result.nodes
        )
    }

    // MARK: - Directory Scanning with Smart .pdf + .tex Pairing

    func rescanWorkspace() {
        scanTask?.cancel()
        scanTask = nil
        let rootURL = mountedFolderURL
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let importedDir = docsURL?.appendingPathComponent("Imported", isDirectory: true)
        let hasImportedDir = importedDir.map { FileManager.default.fileExists(atPath: $0.path) } ?? false

        if rootURL == nil && !hasImportedDir {
            rootNodes = []
            isScanning = false
            return
        }

        isScanning = true
        let filePresenter = libraryWatcher
        let extensions = supportedExtensions
        let seenDates = lastSeenDates
        let maxDepth = 4
        let hadScanError = errorBanner?.hasPrefix("扫描资料库失败：") == true

        scanTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (nodes: [DocumentNode], firstError: String?) in
                var scanned: (nodes: [DocumentNode], firstError: String?) = ([], nil)
                if let rootURL {
                    scanned = Self.scanDirectory(
                        at: rootURL,
                        relativeTo: rootURL,
                        filePresenter: filePresenter,
                        supportedExtensions: extensions,
                        lastSeenDates: seenDates,
                        depth: 0,
                        maxDepth: maxDepth
                    )
                }

                if let docsURL, let importedDir {
                    let importedAlreadyInsideRoot: Bool
                    if let rootURL {
                        let rootPath = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
                        let importedPath = importedDir.resolvingSymlinksInPath().standardizedFileURL.path
                        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                        importedAlreadyInsideRoot = importedPath == rootPath || importedPath.hasPrefix(rootPrefix)
                    } else {
                        importedAlreadyInsideRoot = false
                    }

                    if !importedAlreadyInsideRoot,
                       !scanned.nodes.contains(where: { $0.isDirectory && $0.name == "Imported" }),
                       let importedFolder = Self.scanImportedFolderIfNeeded(
                           docsURL: docsURL,
                           importedDir: importedDir,
                           supportedExtensions: extensions,
                           lastSeenDates: seenDates,
                           maxDepth: maxDepth
                       ) {
                        scanned.nodes.append(importedFolder)
                    }
                }
                return scanned
            }.value

            guard let self, !Task.isCancelled else { return }
            self.rootNodes = result.nodes
            self.lastSyncTimestamp = Date()

            // If any open document was updated on disk, refresh its reference smoothly
            if !self.openTabs.isEmpty {
                self.openTabs = self.openTabs.map { tab in
                    self.findNode(logicalKey: tab.logicalKey, in: result.nodes) ?? tab
                }
            }
            if let active = self.selectedDocument,
               let updated = self.findNode(logicalKey: active.logicalKey, in: result.nodes) {
                self.selectedDocument = updated
            }
            if let scanError = result.firstError {
                self.errorBanner = "扫描资料库失败：\(scanError)"
            } else if hadScanError && self.errorBanner?.hasPrefix("扫描资料库失败：") == true {
                self.errorBanner = nil
            }
            self.isScanning = false
        }
    }

    nonisolated private static func scanDirectory(
        at dirURL: URL,
        relativeTo rootURL: URL,
        filePresenter: LibraryWatcher?,
        supportedExtensions: Set<String>,
        lastSeenDates: [String: TimeInterval],
        depth: Int,
        maxDepth: Int
    ) -> (nodes: [DocumentNode], firstError: String?) {
        guard depth <= maxDepth, !Task.isCancelled else { return ([], nil) }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey, .isHiddenKey]

        var coordError: NSError?
        var readError: Error?
        var contents: [URL] = []
        let coordinator = NSFileCoordinator(filePresenter: filePresenter)
        coordinator.coordinate(readingItemAt: dirURL, options: [], error: &coordError) { coordDirURL in
            do {
                contents = try fm.contentsOfDirectory(
                    at: coordDirURL,
                    includingPropertiesForKeys: keys,
                    options: []
                )
            } catch {
                readError = error
            }
        }

        var firstError: String?
        if let err = readError ?? coordError {
            firstError = err.localizedDescription
            return ([], firstError)
        }

        var folders: [DocumentNode] = []
        var rawFiles: [(url: URL, relPath: String, logicalKey: String, kind: DocumentKind, subject: SubjectTag, size: Int64, mtime: Date?, ctime: Date?)] = []
        var materializedNames = Set<String>()

        for url in contents {
            let name = url.lastPathComponent
            if !name.hasPrefix(".") {
                materializedNames.insert(name)
            }
        }

        for url in contents {
            if Task.isCancelled { return ([], firstError) }
            let name = url.lastPathComponent
            if name == "99_待清理旧版" { continue }

            // Recognize unmaterialized cloud placeholder entries (e.g. `.notes.pdf.icloud`)
            if name.hasPrefix(".") {
                if name.lowercased().hasSuffix(".icloud") && name.count > 8 {
                    let stripped = String(name.dropFirst().dropLast(7))
                    guard !stripped.isEmpty, !materializedNames.contains(stripped) else { continue }
                    let logicalURL = dirURL.appendingPathComponent(stripped)
                    let ext = logicalURL.pathExtension.lowercased()
                    guard supportedExtensions.contains(ext) else { continue }
                    let values = try? url.resourceValues(forKeys: Set(keys))
                    let relPath = relativePath(of: logicalURL, root: rootURL)
                    let logicalKey = StableKeyBuilder.logicalKey(for: relPath)
                    let subject = SubjectTag.infer(from: relPath)
                    let kind = DocumentKind.from(url: logicalURL, isDirectory: false)
                    rawFiles.append((logicalURL, relPath, logicalKey, kind, subject, Int64(values?.fileSize ?? 0), values?.contentModificationDate, values?.creationDate))
                }
                continue
            }

            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            let relPath = relativePath(of: url, root: rootURL)
            let logicalKey = StableKeyBuilder.logicalKey(for: relPath)
            let subject = SubjectTag.infer(from: relPath)
            let kind = DocumentKind.from(url: url, isDirectory: isDir)

            if isDir {
                let childResult = scanDirectory(
                    at: url,
                    relativeTo: rootURL,
                    filePresenter: filePresenter,
                    supportedExtensions: supportedExtensions,
                    lastSeenDates: lastSeenDates,
                    depth: depth + 1,
                    maxDepth: maxDepth
                )
                if firstError == nil {
                    firstError = childResult.firstError
                }
                let isSubjectFolder = name.hasPrefix("0") && name.contains("_")
                if !childResult.nodes.isEmpty || isSubjectFolder {
                    folders.append(
                        DocumentNode(
                            id: relPath,
                            name: name,
                            url: url,
                            relativePath: relPath,
                            logicalKey: logicalKey,
                            kind: .folder,
                            subject: subject,
                            fileSize: 0,
                            modifiedAt: values?.contentModificationDate,
                            children: childResult.nodes,
                            createdAt: values?.creationDate
                        )
                    )
                }
            } else {
                let ext = url.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }
                rawFiles.append((url, relPath, logicalKey, kind, subject, Int64(values?.fileSize ?? 0), values?.contentModificationDate, values?.creationDate))
            }
        }

        // Smart pairing: pair `.tex` files with same-folder `.pdf` files sharing logicalKey
        var texByKey: [String: URL] = [:]
        var pdfKeys = Set<String>()
        for f in rawFiles {
            if f.kind == .pdf { pdfKeys.insert(f.logicalKey) }
            if f.kind == .latex { texByKey[f.logicalKey] = f.url }
        }

        var fileNodes: [DocumentNode] = []
        let recentThreshold = Date().addingTimeInterval(-86400).timeIntervalSince1970
        for f in rawFiles {
            // Hide standalone `.tex` when paired with a `.pdf` in the same folder
            if f.kind == .latex && pdfKeys.contains(f.logicalKey) { continue }

            let pairedTeX = (f.kind == .pdf) ? texByKey[f.logicalKey] : nil
            let mtimeSec = f.mtime?.timeIntervalSince1970 ?? 0
            let seenSec = lastSeenDates[f.logicalKey]
            let isUpdated = (seenSec != nil && mtimeSec > seenSec! + 2) || (seenSec == nil && mtimeSec > recentThreshold)

            fileNodes.append(
                DocumentNode(
                    id: f.relPath,
                    name: f.url.lastPathComponent,
                    url: f.url,
                    relativePath: f.relPath,
                    logicalKey: f.logicalKey,
                    kind: f.kind,
                    subject: f.subject,
                    fileSize: f.size,
                    modifiedAt: f.mtime,
                    pairedTeXURL: pairedTeX,
                    isRecentlyUpdated: isUpdated,
                    children: nil,
                    createdAt: f.ctime
                )
            )
        }

        let sortedFolders = folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let sortedFiles = fileNodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (sortedFolders + sortedFiles, firstError)
    }

    nonisolated private static func relativePath(of url: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let itemPath = url.standardizedFileURL.path
        if itemPath.hasPrefix(rootPath) {
            var rel = String(itemPath.dropFirst(rootPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            return rel
        }
        return url.lastPathComponent
    }

    // MARK: - Selection, Filtering & Updates

    var filteredNodes: [DocumentNode] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return filterNodes(rootNodes, query: query, subject: selectedSubjectFilter)
    }

    var filteredBookmarks: [BookmarkItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return bookmarks.filter { item in
            let matchesSubject = selectedSubjectFilter == nil || item.subject == selectedSubjectFilter
            let matchesQuery = query.isEmpty
                || item.documentTitle.lowercased().contains(query)
                || item.note.lowercased().contains(query)
                || item.anchorLabel.lowercased().contains(query)
            return matchesSubject && matchesQuery
        }
    }

    // MARK: - Library Favorites, Folder Colors & View/Sort Preferences

    var filteredFavoriteNodes: [DocumentNode] {
        let rawFavs = LibraryBrowserLogic.favoriteNodes(in: rootNodes, favoriteKeys: favoriteItemKeys)
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = rawFavs.filter { node in
            let matchesSubject = selectedSubjectFilter == nil || node.subject == selectedSubjectFilter
            let matchesQuery = query.isEmpty
                || node.name.lowercased().contains(query)
                || node.relativePath.lowercased().contains(query)
            return matchesSubject && matchesQuery
        }
        return LibraryBrowserLogic.sortedNodes(filtered, by: librarySortField, order: librarySortOrder)
    }

    func sortedLibraryNodes(_ nodes: [DocumentNode]) -> [DocumentNode] {
        LibraryBrowserLogic.sortedNodes(nodes, by: librarySortField, order: librarySortOrder)
    }

    func isFavorite(_ node: DocumentNode) -> Bool {
        favoriteItemKeys.contains(node.logicalKey)
    }

    @discardableResult
    func toggleFavorite(_ node: DocumentNode) -> Bool {
        let isNowFavorite: Bool
        if favoriteItemKeys.contains(node.logicalKey) {
            favoriteItemKeys.remove(node.logicalKey)
            isNowFavorite = false
        } else {
            favoriteItemKeys.insert(node.logicalKey)
            isNowFavorite = true
        }
        persistFavoriteItemKeys()
        return isNowFavorite
    }

    func setFavorite(_ favorite: Bool, for logicalKeys: Set<String>) {
        if favorite {
            favoriteItemKeys.formUnion(logicalKeys)
        } else {
            favoriteItemKeys.subtract(logicalKeys)
        }
        persistFavoriteItemKeys()
    }

    // MARK: - Folder & Document Appearance Persistence (Color + SF Symbol)

    func itemColorPreset(for node: DocumentNode) -> LibraryFolderColorPreset {
        if let raw = customFolderColors[node.logicalKey],
           let custom = LibraryFolderColorPreset(rawValue: raw) {
            return custom
        }
        return LibraryFolderColorPreset.defaultPreset(for: node.subject)
    }

    func setItemColor(_ preset: LibraryFolderColorPreset?, for node: DocumentNode) {
        if let preset {
            customFolderColors[node.logicalKey] = preset.rawValue
        } else {
            customFolderColors.removeValue(forKey: node.logicalKey)
        }
        persistCustomFolderColors()
    }

    func defaultIconSymbol(for node: DocumentNode) -> String {
        node.isDirectory
            ? LibraryFolderColorPreset.categoryGlyph(for: node.subject, folderName: node.name)
            : node.kind.iconName
    }

    func customIconSymbol(for node: DocumentNode) -> String? {
        guard let raw = customFolderIcons[node.logicalKey] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, LibraryIconCatalog.isSymbolAvailable(trimmed) else {
            return nil
        }
        return trimmed
    }

    func itemIconSymbol(for node: DocumentNode) -> String {
        LibraryIconCatalog.resolvedSymbol(
            customFolderIcons[node.logicalKey],
            fallback: defaultIconSymbol(for: node)
        )
    }

    @discardableResult
    func setItemIconSymbol(_ symbolName: String?, for node: DocumentNode) -> Bool {
        guard let symbolName else {
            customFolderIcons.removeValue(forKey: node.logicalKey)
            persistCustomFolderIcons()
            return true
        }
        let trimmed = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            customFolderIcons.removeValue(forKey: node.logicalKey)
            persistCustomFolderIcons()
            return true
        }
        guard LibraryIconCatalog.isSymbolAvailable(trimmed) else {
            return false
        }
        customFolderIcons[node.logicalKey] = trimmed
        persistCustomFolderIcons()
        return true
    }

    func hasCustomAppearance(for node: DocumentNode) -> Bool {
        customFolderColors[node.logicalKey] != nil || customIconSymbol(for: node) != nil
    }

    func resetItemAppearance(for node: DocumentNode) {
        customFolderColors.removeValue(forKey: node.logicalKey)
        customFolderIcons.removeValue(forKey: node.logicalKey)
        persistCustomFolderColors()
        persistCustomFolderIcons()
    }

    func folderColorPreset(for node: DocumentNode) -> LibraryFolderColorPreset {
        itemColorPreset(for: node)
    }

    func setFolderColor(_ preset: LibraryFolderColorPreset, for node: DocumentNode) {
        setItemColor(preset, for: node)
    }

    func folderIconSymbol(for node: DocumentNode) -> String {
        itemIconSymbol(for: node)
    }

    func customFolderIconPreset(for node: DocumentNode) -> LibraryFolderIconPreset? {
        customIconSymbol(for: node).flatMap { LibraryFolderIconPreset(rawValue: $0) }
    }

    func setFolderIcon(_ preset: LibraryFolderIconPreset?, for node: DocumentNode) {
        _ = setItemIconSymbol(preset?.rawValue, for: node)
    }

    func resetFolderAppearance(for node: DocumentNode) {
        resetItemAppearance(for: node)
    }

    func setLibraryLayoutMode(_ mode: LibraryLayoutMode) {
        guard libraryLayoutMode != mode else { return }
        libraryLayoutMode = mode
        userDefaults.set(mode.rawValue, forKey: libraryLayoutModeStorageKey)
    }

    func selectLibrarySortField(_ field: LibrarySortField) {
        if librarySortField == field {
            librarySortOrder = librarySortOrder.toggled
        } else {
            librarySortField = field
            librarySortOrder = field.defaultOrder
        }
        userDefaults.set(librarySortField.rawValue, forKey: librarySortFieldStorageKey)
        userDefaults.set(librarySortOrder.rawValue, forKey: librarySortOrderStorageKey)
    }

    private func loadLibraryPreferences() {
        if let savedFavs = userDefaults.array(forKey: favoriteItemKeysStorageKey) as? [String] {
            favoriteItemKeys = Set(savedFavs)
        }
        if let savedColors = userDefaults.dictionary(forKey: customFolderColorsStorageKey) as? [String: String] {
            customFolderColors = savedColors
        }
        if let savedIcons = userDefaults.dictionary(forKey: customFolderIconsStorageKey) as? [String: String] {
            customFolderIcons = savedIcons
        }
        if let rawMode = userDefaults.string(forKey: libraryLayoutModeStorageKey),
           let mode = LibraryLayoutMode(rawValue: rawMode) {
            libraryLayoutMode = mode
        } else {
            libraryLayoutMode = .grid
        }
        if let rawField = userDefaults.string(forKey: librarySortFieldStorageKey),
           let field = LibrarySortField(rawValue: rawField) {
            librarySortField = field
        } else {
            librarySortField = .modifiedAt
        }
        if let rawOrder = userDefaults.string(forKey: librarySortOrderStorageKey),
           let order = LibrarySortOrder(rawValue: rawOrder) {
            librarySortOrder = order
        } else {
            librarySortOrder = librarySortField.defaultOrder
        }
    }

    private func persistFavoriteItemKeys() {
        userDefaults.set(Array(favoriteItemKeys).sorted(), forKey: favoriteItemKeysStorageKey)
    }

    private func persistCustomFolderColors() {
        userDefaults.set(customFolderColors, forKey: customFolderColorsStorageKey)
    }

    private func persistCustomFolderIcons() {
        userDefaults.set(customFolderIcons, forKey: customFolderIconsStorageKey)
    }

    private func filterNodes(_ nodes: [DocumentNode], query: String, subject: SubjectTag?) -> [DocumentNode] {
        var result: [DocumentNode] = []
        for node in nodes {
            if node.isDirectory {
                let filteredChildren = filterNodes(node.children ?? [], query: query, subject: subject)
                let matchesSubject = subject == nil || node.subject == subject
                let matchesQuery = query.isEmpty || node.name.lowercased().contains(query)
                if !filteredChildren.isEmpty || (query.isEmpty && matchesSubject && subject != nil) {
                    var copy = node
                    copy.children = filteredChildren
                    result.append(copy)
                } else if !query.isEmpty && matchesQuery && matchesSubject {
                    result.append(node)
                }
            } else {
                let matchesSubject = subject == nil || node.subject == subject
                let matchesQuery = query.isEmpty || node.name.lowercased().contains(query) || node.relativePath.lowercased().contains(query)
                if matchesSubject && matchesQuery {
                    result.append(node)
                }
            }
        }
        return result
    }

    func openDocument(_ node: DocumentNode, atPage initialPage: Int? = nil) {
        guard !node.isDirectory else { return }
        LibraryWatcher.ensureLocalDownload(for: node.url)
        if let texURL = node.pairedTeXURL {
            LibraryWatcher.ensureLocalDownload(for: texURL)
        }
        selectedDocument = node
        if let tabIdx = openTabs.firstIndex(where: { $0.logicalKey == node.logicalKey }) {
            openTabs[tabIdx] = node
        } else {
            openTabs.append(node)
        }
        DrawingStore.shared.registerDocumentContext(documentKey: node.logicalKey, relativePath: node.relativePath, subject: node.subject.rawValue)

        // Mark seen timestamp to clear "新更新" badge
        if let mtime = node.modifiedAt {
            lastSeenDates[node.logicalKey] = mtime.timeIntervalSince1970
            persistSeenDates()
        }

        let savedPage = initialPage
            ?? recents.first(where: { ($0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath)) == node.logicalKey })?.lastPageIndex
            ?? 0

        activeContext = DocumentContextSnapshot(
            documentTitle: node.name,
            documentKey: node.logicalKey,
            pageIndex: savedPage,
            totalPages: 0,
            selectedText: "",
            pageTextSnippet: "",
            activeTeXSnippet: ""
        )

        var updated = recents.filter { ($0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath)) != node.logicalKey }
        updated.insert(
            RecentEntry(
                relativePath: node.relativePath,
                documentKey: node.logicalKey,
                name: node.name,
                kindRaw: node.kind.rawValue,
                subjectRaw: node.subject.rawValue,
                lastOpenedAt: Date(),
                lastPageIndex: savedPage
            ),
            at: 0
        )
        recents = Array(updated.prefix(12))
        persistRecents()
    }

    func selectTab(_ node: DocumentNode) {
        if selectedDocument?.logicalKey == node.logicalKey { return }
        openDocument(node)
    }

    func closeTab(_ node: DocumentNode) {
        guard let idx = openTabs.firstIndex(where: { $0.logicalKey == node.logicalKey }) else { return }
        let wasActive = selectedDocument?.logicalKey == node.logicalKey
        openTabs.remove(at: idx)
        if wasActive {
            if openTabs.isEmpty {
                selectedDocument = nil
            } else {
                let nextIdx = min(idx, openTabs.count - 1)
                openDocument(openTabs[nextIdx])
            }
        }
    }

    func openRecent(_ entry: RecentEntry) {
        let key = entry.documentKey ?? StableKeyBuilder.logicalKey(for: entry.relativePath)
        if let found = findNode(logicalKey: key, in: rootNodes) {
            openDocument(found, atPage: entry.lastPageIndex)
        }
    }

    // MARK: - Bookmarks (Stable logicalKey)

    func isBookmarked(documentKey: String, pageIndex: Int) -> Bool {
        bookmarks.contains { $0.stableKey == documentKey && $0.pageIndex == pageIndex }
    }

    @discardableResult
    func toggleBookmark(for node: DocumentNode, pageIndex: Int, anchorLabel: String = "", note: String = "") -> Bool {
        if let idx = bookmarks.firstIndex(where: { $0.stableKey == node.logicalKey && $0.pageIndex == pageIndex }) {
            bookmarks.remove(at: idx)
            persistBookmarks()
            return false
        }

        let item = BookmarkItem(
            documentKey: node.logicalKey,
            documentHash: "",
            relativePath: node.relativePath,
            documentTitle: node.name,
            kindRaw: node.kind.rawValue,
            subjectRaw: node.subject.rawValue,
            pageIndex: pageIndex,
            anchorLabel: anchorLabel,
            note: note
        )
        bookmarks.insert(item, at: 0)
        persistBookmarks()
        return true
    }

    func updateBookmarkNote(id: UUID, note: String) {
        guard let idx = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        persistBookmarks()
    }

    func deleteBookmark(id: UUID) {
        bookmarks.removeAll { $0.id == id }
        persistBookmarks()
    }

    func openBookmark(_ item: BookmarkItem) {
        if let found = findNode(logicalKey: item.stableKey, in: rootNodes) {
            openDocument(found, atPage: item.pageIndex)
        } else {
            errorBanner = "未在当前挂载目录中找到「\(item.documentTitle)」，请确认已挂载对应资料库。"
        }
    }

    func updateContext(
        pageIndex: Int,
        totalPages: Int,
        selectedText: String? = nil,
        pageTextSnippet: String? = nil,
        activeTeXSnippet: String? = nil
    ) {
        activeContext.pageIndex = pageIndex
        activeContext.totalPages = totalPages
        if let selectedText { activeContext.selectedText = selectedText }
        if let pageTextSnippet { activeContext.pageTextSnippet = pageTextSnippet }
        if let activeTeXSnippet { activeContext.activeTeXSnippet = activeTeXSnippet }

        if let doc = selectedDocument,
           let idx = recents.firstIndex(where: { ($0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath)) == doc.logicalKey }) {
            recents[idx].lastPageIndex = pageIndex
            schedulePersistRecents()
        }
    }

    private func schedulePersistRecents() {
        recentsPersistWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.persistRecents()
        }
        recentsPersistWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    func findDocumentNode(logicalKey: String) -> DocumentNode? {
        if let openHit = openTabs.first(where: { $0.logicalKey == logicalKey }) {
            return openHit
        }
        return findNode(logicalKey: logicalKey, in: rootNodes)
    }

    func allLibraryDocuments(ofKind kind: DocumentKind? = nil) -> [DocumentNode] {
        var collected: [DocumentNode] = []
        var seenKeys = Set<String>()
        func walk(_ nodes: [DocumentNode]) {
            for node in nodes {
                if node.isDirectory {
                    if let children = node.children { walk(children) }
                } else {
                    if let kind, node.kind != kind { continue }
                    if seenKeys.insert(node.logicalKey).inserted {
                        collected.append(node)
                    }
                }
            }
        }
        walk(rootNodes)
        return collected
    }

    func savedPageIndex(for logicalKey: String) -> Int {
        recents.first(where: {
            ($0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath)) == logicalKey
        })?.lastPageIndex ?? 0
    }

    func registerOpenedDocument(_ node: DocumentNode, pageIndex: Int) {
        guard !node.isDirectory else { return }
        LibraryWatcher.ensureLocalDownload(for: node.url)
        if let texURL = node.pairedTeXURL {
            LibraryWatcher.ensureLocalDownload(for: texURL)
        }
        if let tabIdx = openTabs.firstIndex(where: { $0.logicalKey == node.logicalKey }) {
            openTabs[tabIdx] = node
        } else {
            openTabs.append(node)
        }
        DrawingStore.shared.registerDocumentContext(
            documentKey: node.logicalKey,
            relativePath: node.relativePath,
            subject: node.subject.rawValue
        )
        if let mtime = node.modifiedAt {
            lastSeenDates[node.logicalKey] = mtime.timeIntervalSince1970
            persistSeenDates()
        }
        var updated = recents.filter {
            ($0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath)) != node.logicalKey
        }
        updated.insert(
            RecentEntry(
                relativePath: node.relativePath,
                documentKey: node.logicalKey,
                name: node.name,
                kindRaw: node.kind.rawValue,
                subjectRaw: node.subject.rawValue,
                lastOpenedAt: Date(),
                lastPageIndex: max(0, pageIndex)
            ),
            at: 0
        )
        recents = Array(updated.prefix(12))
        schedulePersistRecents()
    }

    func recordRecentPage(for node: DocumentNode, pageIndex: Int) {
        if let idx = recents.firstIndex(where: {
            ($0.documentKey ?? StableKeyBuilder.logicalKey(for: $0.relativePath)) == node.logicalKey
        }) {
            if recents[idx].lastPageIndex != pageIndex {
                recents[idx].lastPageIndex = max(0, pageIndex)
                schedulePersistRecents()
            }
        }
    }

    private func findNode(logicalKey: String, in nodes: [DocumentNode]) -> DocumentNode? {
        for node in nodes {
            if !node.isDirectory && node.logicalKey == logicalKey { return node }
            if let children = node.children, let match = findNode(logicalKey: logicalKey, in: children) {
                return match
            }
        }
        return nil
    }

    private func loadRecents() {
        guard let data = UserDefaults.standard.data(forKey: recentsKey),
              let decoded = try? JSONDecoder().decode([RecentEntry].self, from: data) else {
            return
        }
        recents = decoded
    }

    private func persistRecents() {
        recentsPersistWorkItem?.cancel()
        recentsPersistWorkItem = nil
        guard let data = try? JSONEncoder().encode(recents) else { return }
        UserDefaults.standard.set(data, forKey: recentsKey)
    }

    private func loadBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: savedBookmarksKey),
              let decoded = try? JSONDecoder().decode([BookmarkItem].self, from: data) else {
            return
        }
        bookmarks = decoded
    }

    private func persistBookmarks() {
        guard let data = try? JSONEncoder().encode(bookmarks) else { return }
        UserDefaults.standard.set(data, forKey: savedBookmarksKey)
        DrawingStore.shared.syncBookmarks(bookmarks)
    }

    private func loadSeenDates() {
        if let dict = UserDefaults.standard.dictionary(forKey: seenDatesKey) as? [String: TimeInterval] {
            lastSeenDates = dict
        }
    }

    private func persistSeenDates() {
        UserDefaults.standard.set(lastSeenDates, forKey: seenDatesKey)
    }
}

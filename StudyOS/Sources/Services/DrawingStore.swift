import CryptoKit
import Foundation
import PDFKit
@preconcurrency import PencilKit
import UIKit

struct ScratchPageMeta: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let documentKey: String
    var anchorPageIndex: Int
    var title: String
    let createdAt: Date
}

struct GeminiNotesIndex: Codable, Sendable {
    struct AnnotatedPageEntry: Codable, Sendable {
        let pageIndex: Int
        let anchorText: String
        let strokeCount: Int
        let hasDualPaneScratch: Bool
        let pngFileName: String?
        let scratchPngFileName: String?
    }

    let documentKey: String
    let relativePDFPath: String
    let subject: String
    let lastUpdated: String
    let annotatedPages: [AnnotatedPageEntry]
    let bookmarks: [BookmarkSummary]

    struct BookmarkSummary: Codable, Sendable {
        let pageIndex: Int
        let note: String
        let anchorLabel: String
    }
}

struct LayeredInkMetadata: Codable, Sendable {
    let schemaVersion: Int
    let docId: String
    let documentKey: String
    let originalFilename: String
    let relativePath: String
    let sourcePDFSHA256: String
    let pageCount: Int
    let annotatedPageIndices: [Int]
    let updatedAt: String
}

struct LayeredInkFile: Sendable {
    let fileName: String
    let mimeType: String
    let data: Data
}

struct UploadedInkRecord: Codable, Equatable, Sendable {
    let sha256: String
    let byteCount: Int
    let updatedAt: String
    var sourceModifiedAt: TimeInterval? = nil
    var lastUploadedMD5: String? = nil
    var remoteFileID: String? = nil
}

struct LayeredInkPackage: Sendable {
    let docId: String
    let docBaseName: String
    let metadata: LayeredInkMetadata
    let files: [LayeredInkFile]
    var metaSignatureHash: String = ""
    var metaSignatureByteCount: Int = 0
}

private final class StudyInkDocumentCacheBox: NSObject {
    let document: StudyInkDocument
    init(_ document: StudyInkDocument) {
        self.document = document
    }
}

private struct DirtyMetaFlags: OptionSet {
    let rawValue: Int
    static let annotations  = DirtyMetaFlags(rawValue: 1 << 0)
    static let fingerprints = DirtyMetaFlags(rawValue: 1 << 1)
    static let scratch      = DirtyMetaFlags(rawValue: 1 << 2)
    static let notebook     = DirtyMetaFlags(rawValue: 1 << 3)
    static let uploadedInk  = DirtyMetaFlags(rawValue: 1 << 4)
    static let all: DirtyMetaFlags = [.annotations, .fingerprints, .scratch, .notebook, .uploadedInk]
}

extension Notification.Name {
    static let studyOSPageInkDidChange = Notification.Name("studyos.pageInkDidChange")
}

enum StudyOSPageInkNotificationKey {
    static let documentKey = "documentKey"
    static let pageIndex = "pageIndex"
    static let editorID = "editorID"
    static let mergedDocument = "mergedDocument"
    static let isExplicitClear = "isExplicitClear"
}

@MainActor
final class DrawingStore {
    static let shared = DrawingStore()

    private let fileManager = FileManager.default
    private let fallbackRootDirectory: URL
    private(set) var rootDirectory: URL
    private(set) var isUsingDriveSidecar: Bool = false

    private var metadataFileURL: URL { rootDirectory.appendingPathComponent("annotations_index.json") }
    private var docFingerprintsFileURL: URL { rootDirectory.appendingPathComponent("fingerprints.json") }
    private var scratchIndexFileURL: URL { rootDirectory.appendingPathComponent("scratch_index.json") }
    private var notebookPageCountsFileURL: URL { rootDirectory.appendingPathComponent("notebook_page_counts.json") }
    private var uploadedInkStateFileURL: URL { rootDirectory.appendingPathComponent("uploaded_ink_state.json") }

    private var metadataCache: [String: PageAnnotationMeta] = [:]
    private var docFingerprints: [String: String] = [:]
    private var scratchIndex: [String: [ScratchPageMeta]] = [:]
    private var notebookPageCounts: [String: Int] = [:]
    private var uploadedInkState: [String: UploadedInkRecord] = [:]
    private var cachedPDFHashes: [String: (size: Int64, mtime: TimeInterval, sha256: String)] = [:]
    private var bookmarksByKey: [String: [GeminiNotesIndex.BookmarkSummary]] = [:]
    private var docInfoByKey: [String: (relativePath: String, subject: String)] = [:]
    private var migratedNotebookKeys: Set<String> = []

    /// 64-item in-memory LRU cache eliminating repeated main-thread disk reads on page flips.
    private let inkMemoryCache: NSCache<NSString, StudyInkDocumentCacheBox> = {
        let cache = NSCache<NSString, StudyInkDocumentCacheBox>()
        cache.countLimit = 64
        return cache
    }()

    private var dirtyMetaFlags: DirtyMetaFlags = []
    private var pendingMetaPersistItem: DispatchWorkItem?
    private var trashSequence: UInt64 = 0
    private var memoryWarningObserver: NSObjectProtocol?
    private let saveQueue = DispatchQueue(label: "com.studyos.app.ink-save", qos: .userInitiated)
    private let exportQueue = DispatchQueue(label: "com.studyos.app.notes-export", qos: .utility)
    private var pendingExports: [String: DispatchWorkItem] = [:]

    private nonisolated static let sharedDecoder = JSONDecoder()
    private nonisolated static let compactEncoder = JSONEncoder()
    private nonisolated static let prettyEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()

    private nonisolated static let sectionMarkerRegexes: [NSRegularExpression] = [
        #"第\s*\d+\s*[题章节讲课页例]"#,
        #"(?:例题|例|习题|练习|专题|单元|section|chapter|question|q)\s*[\.\-:：]?\s*\d+"#,
        #"(?:^|[\s\(（])(\d{1,2})[\.、．]\s*"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private init() {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        fallbackRootDirectory = appSupport.appendingPathComponent(".studyos-ink", isDirectory: true)
        rootDirectory = fallbackRootDirectory
        try? fileManager.createDirectory(at: fallbackRootDirectory, withIntermediateDirectories: true)
        StudyOCRIndexService.shared.updateRootDirectory(rootDirectory)
        loadMetadata()

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
    }

    private func handleMemoryWarning() {
        inkMemoryCache.removeAllObjects()
        cachedPDFHashes.removeAll()
        StudyOCRIndexService.shared.resetMemoryCache()
    }

    // MARK: - Storage Root Configuration

    /// Configures `.studyos-ink/` directly inside the mounted Google Drive folder when writable,
    /// falling back transparently to Application Support when unmounted or read-only.
    func configureMountedFolder(_ folderURL: URL?) {
        if let folderURL {
            let candidate = folderURL.appendingPathComponent(".studyos-ink", isDirectory: true)
            if isUsingDriveSidecar,
               candidate.standardizedFileURL.path == rootDirectory.standardizedFileURL.path,
               fileManager.fileExists(atPath: candidate.path) {
                return
            }
        } else if !isUsingDriveSidecar,
                  rootDirectory.standardizedFileURL.path == fallbackRootDirectory.standardizedFileURL.path {
            return
        }

        flushMetadataImmediately()
        inkMemoryCache.removeAllObjects()
        migratedNotebookKeys.removeAll()
        cachedPDFHashes.removeAll()

        guard let folderURL else {
            rootDirectory = fallbackRootDirectory
            isUsingDriveSidecar = false
            StudyOCRIndexService.shared.updateRootDirectory(rootDirectory)
            loadMetadata()
            return
        }

        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }

        let candidate = folderURL.appendingPathComponent(".studyos-ink", isDirectory: true)
        let fm = fileManager
        var coordError: NSError?
        var innerError: Error?
        var didSucceed = false
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: candidate, options: [], error: &coordError) { coordDir in
            do {
                try fm.createDirectory(at: coordDir, withIntermediateDirectories: true)
                let probe = coordDir.appendingPathComponent(".write_probe")
                try Data("ok".utf8).write(to: probe, options: [.atomic])
                try? fm.removeItem(at: probe)
                didSucceed = true
            } catch {
                innerError = error
            }
        }

        if didSucceed && coordError == nil && innerError == nil {
            rootDirectory = candidate
            isUsingDriveSidecar = true
        } else {
            rootDirectory = fallbackRootDirectory
            isUsingDriveSidecar = false
        }
        StudyOCRIndexService.shared.updateRootDirectory(rootDirectory)
        loadMetadata()
    }

    func registerDocumentContext(documentKey: String, relativePath: String, subject: String) {
        docInfoByKey[documentKey] = (relativePath, subject)
    }

    func syncBookmarks(_ bookmarks: [BookmarkItem]) {
        var grouped: [String: [GeminiNotesIndex.BookmarkSummary]] = [:]
        for bm in bookmarks {
            grouped[bm.stableKey, default: []].append(
                GeminiNotesIndex.BookmarkSummary(
                    pageIndex: bm.pageIndex,
                    note: bm.note,
                    anchorLabel: bm.anchorLabel
                )
            )
        }
        bookmarksByKey = grouped
        for key in grouped.keys {
            scheduleGeminiExport(documentKey: key, pageIndex: nil, pdfURL: nil)
        }
    }

    private func documentDirectory(for documentKey: String) -> URL {
        let safeDir = StableKeyBuilder.safeDirectoryName(for: documentKey)
        let docDir = rootDirectory.appendingPathComponent(safeDir, isDirectory: true)
        if !fileManager.fileExists(atPath: docDir.path) {
            try? fileManager.createDirectory(at: docDir, withIntermediateDirectories: true)
        }
        return docDir
    }

    private func cacheKey(kind: String, documentKey: String, suffix: String) -> NSString {
        "\(kind)|\(documentKey)|\(suffix)" as NSString
    }

    // MARK: - Main PDF Page Ink (Native StudyInkDocument + Legacy PKDrawing)

    func drawingFileURL(documentKey: String, pageIndex: Int) -> URL {
        documentDirectory(for: documentKey).appendingPathComponent("page_\(pageIndex).pkdrawing")
    }

    func loadInkDocument(documentKey: String, pageIndex: Int) -> StudyInkDocument {
        let memKey = cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(pageIndex)")
        if let hit = inkMemoryCache.object(forKey: memKey) {
            return hit.document
        }
        let url = drawingFileURL(documentKey: documentKey, pageIndex: pageIndex)
        guard fileManager.fileExists(atPath: url.path),
              let data = Self.coordinatedRead(url: url),
              !data.isEmpty else {
            return StudyInkDocument()
        }
        let doc = StudyInkCodec.decode(data)
        inkMemoryCache.setObject(StudyInkDocumentCacheBox(doc), forKey: memKey)
        return doc
    }

    /// Synchronously merges a live stroke/eraser/lasso mutation into the in-memory cache
    /// and broadcasts `.studyOSPageInkDidChange` so sibling windows/panes editing the same
    /// PDF page update within <1ms without waiting for disk I/O.
    @discardableResult
    func publishLiveInkUpdate(
        _ incoming: StudyInkDocument,
        documentKey: String,
        pageIndex: Int,
        editorID: UUID
    ) -> StudyInkDocument {
        guard !documentKey.isEmpty else { return incoming }
        let memKey = cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(pageIndex)")
        let existing = loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
        let merged = StudyInkMerger.merge(local: existing, remote: incoming)
        if merged.strokes.isEmpty && merged.deletedStrokeIDs.isEmpty {
            inkMemoryCache.removeObject(forKey: memKey)
        } else {
            inkMemoryCache.setObject(StudyInkDocumentCacheBox(merged), forKey: memKey)
        }
        postPageInkDidChange(
            documentKey: documentKey,
            pageIndex: pageIndex,
            editorID: editorID,
            mergedDocument: merged,
            isExplicitClear: false
        )
        return merged
    }

    private func postPageInkDidChange(
        documentKey: String,
        pageIndex: Int,
        editorID: UUID?,
        mergedDocument: StudyInkDocument,
        isExplicitClear: Bool
    ) {
        var info: [String: Any] = [
            StudyOSPageInkNotificationKey.documentKey: documentKey,
            StudyOSPageInkNotificationKey.pageIndex: pageIndex,
            StudyOSPageInkNotificationKey.mergedDocument: mergedDocument,
            StudyOSPageInkNotificationKey.isExplicitClear: isExplicitClear
        ]
        if let editorID {
            info[StudyOSPageInkNotificationKey.editorID] = editorID
        }
        NotificationCenter.default.post(name: .studyOSPageInkDidChange, object: self, userInfo: info)
    }

    func saveInkDocument(
        _ doc: StudyInkDocument,
        documentKey: String,
        pageIndex: Int,
        anchorText: String = "",
        contentFingerprint: String = "",
        pdfURL: URL? = nil,
        editorID: UUID? = nil,
        mergeWithExisting: Bool = false
    ) {
        let memKey = cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(pageIndex)")
        let url = drawingFileURL(documentKey: documentKey, pageIndex: pageIndex)
        let metaKey = "\(documentKey)_p\(pageIndex)"

        let resolvedDoc: StudyInkDocument
        if mergeWithExisting {
            let existing = loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
            resolvedDoc = StudyInkMerger.merge(local: existing, remote: doc)
        } else {
            resolvedDoc = doc
        }

        if resolvedDoc.strokes.isEmpty {
            if resolvedDoc.deletedStrokeIDs.isEmpty {
                inkMemoryCache.removeObject(forKey: memKey)
            } else {
                inkMemoryCache.setObject(StudyInkDocumentCacheBox(resolvedDoc), forKey: memKey)
            }
            let pngURL = documentDirectory(for: documentKey).appendingPathComponent("page-\(pageIndex + 1).png")
            saveQueue.async {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: pngURL)
            }
            metadataCache.removeValue(forKey: metaKey)
            schedulePersistMetadata(.annotations)
            scheduleGeminiExport(documentKey: documentKey, pageIndex: nil, pdfURL: pdfURL)
            if let editorID {
                postPageInkDidChange(
                    documentKey: documentKey,
                    pageIndex: pageIndex,
                    editorID: editorID,
                    mergedDocument: resolvedDoc,
                    isExplicitClear: false
                )
            }
            return
        }

        inkMemoryCache.setObject(StudyInkDocumentCacheBox(resolvedDoc), forKey: memKey)
        let strokeCount = resolvedDoc.strokes.count
        let docSnapshot = resolvedDoc
        saveQueue.async {
            let data = StudyInkCodec.encode(docSnapshot)
            Self.coordinatedAtomicWrite(data: data, to: url)
        }
        let normalizedAnchor = Self.normalizeAnchorText(anchorText)
        metadataCache[metaKey] = PageAnnotationMeta(
            documentKey: documentKey,
            pageIndex: pageIndex,
            normalizedAnchorText: normalizedAnchor.isEmpty ? (metadataCache[metaKey]?.normalizedAnchorText ?? "") : normalizedAnchor,
            contentFingerprint: contentFingerprint,
            updatedAt: Date(),
            strokeCount: strokeCount
        )
        var flags: DirtyMetaFlags = .annotations
        if !contentFingerprint.isEmpty {
            docFingerprints[documentKey] = contentFingerprint
            flags.insert(.fingerprints)
        }
        schedulePersistMetadata(flags)
        scheduleGeminiExport(documentKey: documentKey, pageIndex: pageIndex, pdfURL: pdfURL)
        StudyOCRIndexService.shared.scheduleHandwritingIndex(
            documentKey: documentKey,
            pageIndex: pageIndex,
            inkDocument: docSnapshot,
            contentFingerprint: contentFingerprint
        )
        if let editorID {
            postPageInkDidChange(
                documentKey: documentKey,
                pageIndex: pageIndex,
                editorID: editorID,
                mergedDocument: resolvedDoc,
                isExplicitClear: false
            )
        }
    }

    func loadDrawing(documentKey: String, pageIndex: Int) -> PKDrawing {
        StudyInkCodec.toPKDrawing(loadInkDocument(documentKey: documentKey, pageIndex: pageIndex))
    }

    func saveDrawing(
        _ drawing: PKDrawing,
        documentKey: String,
        pageIndex: Int,
        anchorText: String = "",
        contentFingerprint: String = "",
        pdfURL: URL? = nil
    ) {
        saveInkDocument(
            StudyInkCodec.fromPKDrawing(drawing),
            documentKey: documentKey,
            pageIndex: pageIndex,
            anchorText: anchorText,
            contentFingerprint: contentFingerprint,
            pdfURL: pdfURL
        )
    }

    // MARK: - Soft-Delete Trash (`.trash/`)

    private func trashDirectory(for documentKey: String) -> URL {
        let dir = documentDirectory(for: documentKey).appendingPathComponent(".trash", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func trashSnapshots(documentKey: String, pageIndex: Int) -> [URL] {
        let safePage = max(0, pageIndex)
        let dir = documentDirectory(for: documentKey).appendingPathComponent(".trash", isDirectory: true)
        guard fileManager.fileExists(atPath: dir.path),
              let contents = try? fileManager.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: [.fileSizeKey],
                  options: []
              ) else {
            return []
        }

        let prefix = "page_\(safePage)_"
        let suffix = ".pkdrawing"
        let matches = contents.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix(prefix) && name.hasSuffix(suffix)
        }

        return matches.sorted { lhs, rhs in
            lhs.lastPathComponent > rhs.lastPathComponent
        }
    }

    private func archiveClearedPageToTrash(documentKey: String, pageIndex: Int, document: StudyInkDocument) {
        guard !document.strokes.isEmpty else { return }
        let safePage = max(0, pageIndex)
        let dir = trashDirectory(for: documentKey)
        let millis = Int64(max(0, Date().timeIntervalSince1970 * 1000.0))
        trashSequence &+= 1
        let fileName = String(format: "page_%lld_%013lld_%06llu.pkdrawing", Int64(safePage), millis, trashSequence)
        let snapshotURL = dir.appendingPathComponent(fileName)
        let data = StudyInkCodec.encode(document)
        Self.coordinatedAtomicWrite(data: data, to: snapshotURL)

        let existing = trashSnapshots(documentKey: documentKey, pageIndex: safePage)
        if existing.count > 10 {
            for obsolete in existing.dropFirst(10) {
                try? fileManager.removeItem(at: obsolete)
            }
        }
    }

    func canRestoreClearedPage(documentKey: String, pageIndex: Int) -> Bool {
        !trashSnapshots(documentKey: documentKey, pageIndex: pageIndex).isEmpty
    }

    @discardableResult
    func restoreLastClearedPage(
        documentKey: String,
        pageIndex: Int,
        editorID: UUID? = nil
    ) -> StudyInkDocument? {
        guard let latestURL = trashSnapshots(documentKey: documentKey, pageIndex: pageIndex).first,
              let data = Self.coordinatedRead(url: latestURL),
              var restored = StudyInkCodec.decodeStrict(data),
              !restored.strokes.isEmpty else {
            return nil
        }

        let now = Date().timeIntervalSince1970
        let restoredIDs = Set(restored.strokes.map(\.id))
        for idx in restored.strokes.indices {
            restored.strokes[idx].updatedAt = max(now, restored.strokes[idx].updatedAt + 0.001)
            restored.deletedStrokeIDs.removeValue(forKey: restored.strokes[idx].id)
        }
        restored.rebuildIndex()

        // Clear any stale tombstones on the currently loaded page doc so merge always restores these strokes.
        let memKey = cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(pageIndex)")
        var current = loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
        var clearedCurrentTombstones = false
        for id in restoredIDs where current.deletedStrokeIDs.removeValue(forKey: id) != nil {
            clearedCurrentTombstones = true
        }
        if clearedCurrentTombstones {
            inkMemoryCache.setObject(StudyInkDocumentCacheBox(current), forKey: memKey)
        }

        saveInkDocument(
            restored,
            documentKey: documentKey,
            pageIndex: pageIndex,
            editorID: editorID,
            mergeWithExisting: true
        )
        try? fileManager.removeItem(at: latestURL)

        let merged = loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
        if editorID == nil {
            postPageInkDidChange(
                documentKey: documentKey,
                pageIndex: pageIndex,
                editorID: nil,
                mergedDocument: merged,
                isExplicitClear: false
            )
        }
        return merged
    }

    func clearPage(documentKey: String, pageIndex: Int, editorID: UUID? = nil) {
        let existing = loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
        if !existing.strokes.isEmpty {
            archiveClearedPageToTrash(documentKey: documentKey, pageIndex: pageIndex, document: existing)
        }
        let memKey = cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(pageIndex)")
        inkMemoryCache.removeObject(forKey: memKey)
        saveInkDocument(StudyInkDocument(), documentKey: documentKey, pageIndex: pageIndex)
        postPageInkDidChange(
            documentKey: documentKey,
            pageIndex: pageIndex,
            editorID: editorID,
            mergedDocument: StudyInkDocument(),
            isExplicitClear: true
        )
    }

    func annotatedPageIndices(for documentKey: String) -> Set<Int> {
        var indices = Set<Int>()
        for meta in metadataCache.values where meta.documentKey == documentKey && meta.strokeCount > 0 {
            indices.insert(meta.pageIndex)
        }
        let safeDir = StableKeyBuilder.safeDirectoryName(for: documentKey)
        let docDir = rootDirectory.appendingPathComponent(safeDir, isDirectory: true)
        if fileManager.fileExists(atPath: docDir.path),
           let contents = try? fileManager.contentsOfDirectory(
               at: docDir,
               includingPropertiesForKeys: [.fileSizeKey],
               options: [.skipsHiddenFiles]
           ) {
            for url in contents {
                let name = url.lastPathComponent
                guard name.hasPrefix("page_") && name.hasSuffix(".pkdrawing") else { continue }
                let raw = name.dropFirst("page_".count).dropLast(".pkdrawing".count)
                guard let idx = Int(raw), idx >= 0 else { continue }
                if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                   (values.fileSize ?? 0) > 0 {
                    indices.insert(idx)
                }
            }
        }
        return indices
    }

    // MARK: - Annotated PDF Flattening (Sync + Async Background)

    func hasAnnotatedInk(documentKey: String) -> Bool {
        !annotatedPageIndices(for: documentKey).isEmpty
    }

    func flattenAnnotatedPDFIfPresent(documentKey: String, sourcePDFURL: URL) -> URL? {
        guard hasAnnotatedInk(documentKey: documentKey) else { return nil }
        let docDir = documentDirectory(for: documentKey)
        return Self.flattenAnnotatedPDFWorker(docDir: docDir, sourcePDFURL: sourcePDFURL)
    }

    func flattenAnnotatedPDFAsync(documentKey: String, sourcePDFURL: URL) async -> URL? {
        guard hasAnnotatedInk(documentKey: documentKey) else { return nil }
        let docDir = documentDirectory(for: documentKey)
        return await Task.detached(priority: .utility) {
            Self.flattenAnnotatedPDFWorker(docDir: docDir, sourcePDFURL: sourcePDFURL)
        }.value
    }

    func exportSingleAnnotatedPageVectorPDF(
        documentKey: String,
        sourcePDFURL: URL,
        pageIndex: Int,
        liveInk: StudyInkDocument? = nil,
        suggestedTitle: String? = nil
    ) -> URL? {
        let inkDoc = liveInk ?? loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
        return StudyVectorPDFExporter.exportSinglePagePDF(
            sourcePDFURL: sourcePDFURL,
            pageIndex: pageIndex,
            inkDocument: inkDoc,
            suggestedTitle: suggestedTitle
        )
    }

    private nonisolated static func flattenAnnotatedPDFWorker(docDir: URL, sourcePDFURL: URL) -> URL? {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: docDir.path)) ?? []
        let hasDrawingFiles = names.contains { name in
            guard name.hasPrefix("page_") && name.hasSuffix(".pkdrawing") else { return false }
            let url = docDir.appendingPathComponent(name)
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return ((attrs?[.size] as? NSNumber)?.int64Value ?? 0) > 0
        }
        guard hasDrawingFiles else { return nil }

        var foundAnyInk = false
        let exportedURL = StudyVectorPDFExporter.exportAnnotatedPDF(sourcePDFURL: sourcePDFURL) { idx in
            let url = docDir.appendingPathComponent("page_\(idx).pkdrawing")
            guard fm.fileExists(atPath: url.path),
                  let data = coordinatedRead(url: url),
                  let inkDoc = StudyInkCodec.decodeStrict(data),
                  !inkDoc.strokes.isEmpty else {
                return nil
            }
            foundAnyInk = true
            return inkDoc
        }

        if !foundAnyInk {
            if let exportedURL {
                try? fm.removeItem(at: exportedURL)
            }
            return nil
        }
        return exportedURL
    }

    // MARK: - Layered Ink Export & Base-MD5 Registry

    nonisolated static func sanitizedLayeredDocId(from rawName: String) -> String {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".pdf") {
            name = String(name.dropLast(4))
        }
        name = name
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
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " .").union(.whitespacesAndNewlines))
        return name.isEmpty ? "document" : name
    }

    nonisolated static func renderTransparentInkPNG(
        document: StudyInkDocument,
        pageBounds: CGRect?,
        maxDimension: CGFloat = 1600
    ) -> Data? {
        guard !document.strokes.isEmpty else { return nil }
        let inkBounds = document.combinedBounds
        guard !inkBounds.isEmpty, inkBounds.width > 0, inkBounds.height > 0 else { return nil }

        if let pageBounds, pageBounds.width > 1, pageBounds.height > 1 {
            let longest = max(pageBounds.width, pageBounds.height)
            let scale = min(2.0, maxDimension / longest)
            let renderBounds = CGRect(origin: .zero, size: pageBounds.size)
            return StudyInkRenderer.renderImage(
                document,
                bounds: renderBounds,
                scale: scale,
                opaqueWhite: false
            )?.pngData()
        }

        let padded = inkBounds.insetBy(dx: -24, dy: -24)
        guard padded.width > 1, padded.height > 1 else { return nil }
        let scale = min(2.0, maxDimension / max(padded.width, padded.height))
        return StudyInkRenderer.renderImage(
            document,
            bounds: padded,
            scale: scale,
            opaqueWhite: false
        )?.pngData()
    }

    nonisolated static func renderTransparentInkPNG(
        drawing: PKDrawing,
        pageBounds: CGRect?,
        maxDimension: CGFloat = 1600
    ) -> Data? {
        renderTransparentInkPNG(
            document: StudyInkCodec.fromPKDrawing(drawing),
            pageBounds: pageBounds,
            maxDimension: maxDimension
        )
    }

    nonisolated static func sha256Hex(of data: Data) -> String {
        SyncPathSanitizer.sha256Hex(of: data)
    }

    private func uploadedInkKey(documentKey: String, fileName: String) -> String {
        "\(documentKey)|\(fileName.precomposedStringWithCanonicalMapping)"
    }

    func uploadedInkRecord(documentKey: String, fileName: String) -> UploadedInkRecord? {
        uploadedInkState[uploadedInkKey(documentKey: documentKey, fileName: fileName)]
    }

    func hasUploadedInkMatch(documentKey: String, fileName: String, sha256: String, byteCount: Int) -> Bool {
        guard let record = uploadedInkState[uploadedInkKey(documentKey: documentKey, fileName: fileName)] else {
            return false
        }
        return record.sha256 == sha256 && record.byteCount == byteCount
    }

    func hasUploadedInkFastMatch(documentKey: String, fileName: String, byteCount: Int, mtime: TimeInterval) -> Bool {
        guard let record = uploadedInkState[uploadedInkKey(documentKey: documentKey, fileName: fileName)],
              let recordedMtime = record.sourceModifiedAt else {
            return false
        }
        return record.byteCount == byteCount && abs(recordedMtime - mtime) < 0.001
    }

    func markInkFileUploaded(
        documentKey: String,
        fileName: String,
        sha256: String,
        byteCount: Int,
        sourceModifiedAt: TimeInterval? = nil,
        lastUploadedMD5: String? = nil,
        remoteFileID: String? = nil
    ) {
        let key = uploadedInkKey(documentKey: documentKey, fileName: fileName)
        let formatter = ISO8601DateFormatter()
        uploadedInkState[key] = UploadedInkRecord(
            sha256: sha256,
            byteCount: byteCount,
            updatedAt: formatter.string(from: Date()),
            sourceModifiedAt: sourceModifiedAt,
            lastUploadedMD5: lastUploadedMD5,
            remoteFileID: remoteFileID
        )
        schedulePersistMetadata(.uploadedInk)
    }

    func clearUploadedInkRecord(documentKey: String, fileName: String) {
        let key = uploadedInkKey(documentKey: documentKey, fileName: fileName)
        if uploadedInkState.removeValue(forKey: key) != nil {
            schedulePersistMetadata(.uploadedInk)
        }
    }

    func hasNotebookInk(documentKey: String) -> Bool {
        migrateLegacyMarginDrawingsIfNeeded(documentKey: documentKey)
        let docDir = documentDirectory(for: documentKey)
        guard fileManager.fileExists(atPath: docDir.path),
              let contents = try? fileManager.contentsOfDirectory(
                  at: docDir,
                  includingPropertiesForKeys: [.fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return false
        }
        for url in contents {
            let name = url.lastPathComponent
            guard name.hasPrefix("notebook_p") && name.hasSuffix(".pkdrawing") else { continue }
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               (values.fileSize ?? 0) > 0 {
                return true
            }
        }
        return false
    }

    func exportLayeredInkPackageAsync(
        documentKey: String,
        sourcePDFURL: URL,
        relativePath: String,
        docBaseName: String? = nil,
        onlyChangedSinceLastUpload: Bool = false,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil,
        includePreviewPDF: Bool = false
    ) async -> LayeredInkPackage? {
        let hasPDFInk = hasAnnotatedInk(documentKey: documentKey)
        let hasDraftInk = hasNotebookInk(documentKey: documentKey)
        guard hasPDFInk || hasDraftInk else { return nil }

        let docDir = documentDirectory(for: documentKey)
        let cachedHash = cachedPDFHashes[documentKey]
        let uploadedSnapshot = uploadedInkState
        let notebookCount = hasDraftInk ? notebookPageCount(documentKey: documentKey) : 0

        let result = await Task.detached(priority: .utility) { () -> (LayeredInkPackage?, (size: Int64, mtime: TimeInterval, sha256: String)?) in
            Self.exportLayeredInkPackageWorker(
                documentKey: documentKey,
                docDir: docDir,
                sourcePDFURL: sourcePDFURL,
                relativePath: relativePath,
                docBaseName: docBaseName,
                hasPDFInk: hasPDFInk,
                hasDraftInk: hasDraftInk,
                notebookCount: notebookCount,
                cachedPDFHash: cachedHash,
                uploadedSnapshot: uploadedSnapshot,
                onlyChangedSinceLastUpload: onlyChangedSinceLastUpload,
                targetPageIndices: targetPageIndices,
                targetNotebookIndices: targetNotebookIndices,
                includePreviewPDF: includePreviewPDF
            )
        }.value

        if let newHash = result.1 {
            cachedPDFHashes[documentKey] = newHash
        }
        return result.0
    }

    func exportLayeredInkPackageIfPresent(
        documentKey: String,
        sourcePDFURL: URL,
        relativePath: String,
        docBaseName: String? = nil,
        onlyChangedSinceLastUpload: Bool = false,
        targetPageIndices: Set<Int>? = nil,
        targetNotebookIndices: Set<Int>? = nil,
        includePreviewPDF: Bool = false
    ) -> LayeredInkPackage? {
        let hasPDFInk = hasAnnotatedInk(documentKey: documentKey)
        let hasDraftInk = hasNotebookInk(documentKey: documentKey)
        guard hasPDFInk || hasDraftInk else { return nil }

        let result = Self.exportLayeredInkPackageWorker(
            documentKey: documentKey,
            docDir: documentDirectory(for: documentKey),
            sourcePDFURL: sourcePDFURL,
            relativePath: relativePath,
            docBaseName: docBaseName,
            hasPDFInk: hasPDFInk,
            hasDraftInk: hasDraftInk,
            notebookCount: hasDraftInk ? notebookPageCount(documentKey: documentKey) : 0,
            cachedPDFHash: cachedPDFHashes[documentKey],
            uploadedSnapshot: uploadedInkState,
            onlyChangedSinceLastUpload: onlyChangedSinceLastUpload,
            targetPageIndices: targetPageIndices,
            targetNotebookIndices: targetNotebookIndices,
            includePreviewPDF: includePreviewPDF
        )
        if let newHash = result.1 {
            cachedPDFHashes[documentKey] = newHash
        }
        return result.0
    }

    private nonisolated static func exportLayeredInkPackageWorker(
        documentKey: String,
        docDir: URL,
        sourcePDFURL: URL,
        relativePath: String,
        docBaseName: String?,
        hasPDFInk: Bool,
        hasDraftInk: Bool,
        notebookCount: Int,
        cachedPDFHash: (size: Int64, mtime: TimeInterval, sha256: String)?,
        uploadedSnapshot: [String: UploadedInkRecord],
        onlyChangedSinceLastUpload: Bool,
        targetPageIndices: Set<Int>?,
        targetNotebookIndices: Set<Int>?,
        includePreviewPDF: Bool
    ) -> (LayeredInkPackage?, (size: Int64, mtime: TimeInterval, sha256: String)?) {
        let fm = FileManager.default

        func fileStat(at url: URL) -> (size: Int64, mtime: TimeInterval)? {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 else {
                return nil
            }
            return (size, mtime)
        }

        func inkKey(_ fileName: String) -> String {
            "\(documentKey)|\(fileName.precomposedStringWithCanonicalMapping)"
        }

        func matchesUploaded(fileName: String, sha256: String, byteCount: Int) -> Bool {
            guard let rec = uploadedSnapshot[inkKey(fileName)] else { return false }
            return rec.sha256 == sha256 && rec.byteCount == byteCount
        }

        func fastMatchesUploaded(fileName: String, byteCount: Int, mtime: TimeInterval) -> Bool {
            guard let rec = uploadedSnapshot[inkKey(fileName)], let recMtime = rec.sourceModifiedAt else { return false }
            return rec.byteCount == byteCount && abs(recMtime - mtime) < 0.001
        }

        func isSINKBinary(_ data: Data) -> Bool {
            data.count >= 5 && Array(data.prefix(4)) == StudyInkCodec.magic
        }

        var updatedHashCache: (size: Int64, mtime: TimeInterval, sha256: String)?
        var loadedPDFData: Data?
        var loadedPDFDoc: PDFDocument?
        let pdfStat = fileStat(at: sourcePDFURL)
        let sourcePDFSHA256: String

        if let pdfStat, let cachedPDFHash,
           cachedPDFHash.size == pdfStat.size,
           abs(cachedPDFHash.mtime - pdfStat.mtime) < 0.001 {
            sourcePDFSHA256 = cachedPDFHash.sha256
        } else {
            guard let pdfData = LibraryWatcher.coordinatedReadData(from: sourcePDFURL) else {
                return (nil, nil)
            }
            let hash = SyncPathSanitizer.sha256Hex(of: pdfData)
            sourcePDFSHA256 = hash
            loadedPDFData = pdfData
            if let pdfStat {
                updatedHashCache = (pdfStat.size, pdfStat.mtime, hash)
            }
        }

        func ensurePDFDocument() -> PDFDocument? {
            if let loadedPDFDoc { return loadedPDFDoc }
            if let loadedPDFData, let doc = PDFDocument(data: loadedPDFData) {
                loadedPDFDoc = doc
                return doc
            }
            if let pdfData = LibraryWatcher.coordinatedReadData(from: sourcePDFURL),
               let doc = PDFDocument(data: pdfData) {
                loadedPDFData = pdfData
                loadedPDFDoc = doc
                return doc
            }
            return nil
        }

        let resolvedBaseName = sanitizedLayeredDocId(from: docBaseName ?? sourcePDFURL.lastPathComponent)
        var annotatedPageIndices: [Int] = []
        var pageFiles: [LayeredInkFile] = []

        if hasPDFInk {
            let pageNames = (try? fm.contentsOfDirectory(atPath: docDir.path)) ?? []
            let pageIndices = pageNames.compactMap { name -> Int? in
                guard name.hasPrefix("page_") && name.hasSuffix(".pkdrawing") else { return nil }
                return Int(name.dropFirst("page_".count).dropLast(".pkdrawing".count))
            }.sorted()

            for idx in pageIndices {
                let rawURL = docDir.appendingPathComponent("page_\(idx).pkdrawing")
                guard let stat = fileStat(at: rawURL), stat.size > 0 else { continue }
                let drawingFileName = "\(resolvedBaseName)_p\(idx).drawing"
                let pngFileName = "\(resolvedBaseName)_p\(idx)_ink.png"
                annotatedPageIndices.append(idx)

                if let targetPageIndices, !targetPageIndices.contains(idx) { continue }
                if onlyChangedSinceLastUpload,
                   fastMatchesUploaded(fileName: drawingFileName, byteCount: Int(stat.size), mtime: stat.mtime) {
                    continue
                }
                guard let rawData = coordinatedRead(url: rawURL), !rawData.isEmpty else { continue }
                guard let inkDoc = StudyInkCodec.decodeStrict(rawData), !inkDoc.strokes.isEmpty else { continue }

                let alreadySINK = isSINKBinary(rawData)
                let exportData = alreadySINK ? rawData : StudyInkCodec.encode(inkDoc)
                let exportHash = SyncPathSanitizer.sha256Hex(of: exportData)
                if onlyChangedSinceLastUpload,
                   matchesUploaded(fileName: drawingFileName, sha256: exportHash, byteCount: exportData.count) {
                    continue
                }

                pageFiles.append(LayeredInkFile(fileName: drawingFileName, mimeType: "application/octet-stream", data: exportData))
                let pageBounds = ensurePDFDocument()?.page(at: idx)?.bounds(for: .cropBox)
                if let pngData = renderTransparentInkPNG(document: inkDoc, pageBounds: pageBounds, maxDimension: 1600) {
                    pageFiles.append(LayeredInkFile(fileName: pngFileName, mimeType: "image/png", data: pngData))
                }
            }
        }

        var notebookIndices: [Int] = []
        if hasDraftInk {
            for idx in 0..<notebookCount {
                let rawURL = docDir.appendingPathComponent("notebook_p\(idx).pkdrawing")
                guard let stat = fileStat(at: rawURL), stat.size > 0 else { continue }
                let nbDrawingName = "\(resolvedBaseName)_notebook_p\(idx).drawing"
                let nbPNGName = "\(resolvedBaseName)_notebook_p\(idx)_ink.png"
                notebookIndices.append(idx)

                if let targetNotebookIndices, !targetNotebookIndices.contains(idx) { continue }
                if onlyChangedSinceLastUpload,
                   fastMatchesUploaded(fileName: nbDrawingName, byteCount: Int(stat.size), mtime: stat.mtime) {
                    continue
                }
                guard let rawData = coordinatedRead(url: rawURL), !rawData.isEmpty else { continue }
                guard let inkDoc = StudyInkCodec.decodeStrict(rawData), !inkDoc.strokes.isEmpty else { continue }

                let alreadySINK = isSINKBinary(rawData)
                let exportData = alreadySINK ? rawData : StudyInkCodec.encode(inkDoc)
                let exportHash = SyncPathSanitizer.sha256Hex(of: exportData)
                if onlyChangedSinceLastUpload,
                   matchesUploaded(fileName: nbDrawingName, sha256: exportHash, byteCount: exportData.count) {
                    continue
                }

                pageFiles.append(LayeredInkFile(fileName: nbDrawingName, mimeType: "application/octet-stream", data: exportData))
                if let pngData = renderScratchpadPNG(document: inkDoc, maxDimension: 1600) {
                    pageFiles.append(LayeredInkFile(fileName: nbPNGName, mimeType: "image/png", data: pngData))
                }
            }
        }

        if includePreviewPDF && hasPDFInk {
            if let previewURL = flattenAnnotatedPDFWorker(docDir: docDir, sourcePDFURL: sourcePDFURL) {
                defer { try? fm.removeItem(at: previewURL) }
                if let previewData = try? Data(contentsOf: previewURL), !previewData.isEmpty {
                    let previewFileName = "\(resolvedBaseName)_preview.pdf"
                    let previewHash = SyncPathSanitizer.sha256Hex(of: previewData)
                    if !onlyChangedSinceLastUpload || !matchesUploaded(fileName: previewFileName, sha256: previewHash, byteCount: previewData.count) {
                        pageFiles.append(LayeredInkFile(fileName: previewFileName, mimeType: "application/pdf", data: previewData))
                    }
                }
            }
        }

        guard !annotatedPageIndices.isEmpty || !notebookIndices.isEmpty else {
            return (nil, updatedHashCache)
        }

        let metaFileName = "\(resolvedBaseName).meta.json"
        let metaSignatureRaw = "\(sourcePDFSHA256)|pages:\(annotatedPageIndices)|notebook:\(notebookIndices)|\(relativePath)"
        let metaSignatureHash = SyncPathSanitizer.sha256Hex(of: Data(metaSignatureRaw.utf8))
        let metaChanged = !onlyChangedSinceLastUpload || !matchesUploaded(
            fileName: "\(metaFileName).sig",
            sha256: metaSignatureHash,
            byteCount: metaSignatureRaw.utf8.count
        )

        if onlyChangedSinceLastUpload && pageFiles.isEmpty && !metaChanged {
            return (nil, updatedHashCache)
        }

        let totalPageCount = ensurePDFDocument()?.pageCount ?? (annotatedPageIndices.max().map { $0 + 1 } ?? 0)
        let metadata = LayeredInkMetadata(
            schemaVersion: 2,
            docId: resolvedBaseName,
            documentKey: documentKey,
            originalFilename: sourcePDFURL.lastPathComponent,
            relativePath: relativePath,
            sourcePDFSHA256: sourcePDFSHA256,
            pageCount: totalPageCount,
            annotatedPageIndices: annotatedPageIndices,
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )

        var files: [LayeredInkFile] = []
        if (metaChanged || !pageFiles.isEmpty), let metaData = try? prettyEncoder.encode(metadata) {
            files.append(LayeredInkFile(fileName: metaFileName, mimeType: "application/json", data: metaData))
        }
        files.append(contentsOf: pageFiles)
        guard !files.isEmpty else { return (nil, updatedHashCache) }

        return (
            LayeredInkPackage(
                docId: resolvedBaseName,
                docBaseName: resolvedBaseName,
                metadata: metadata,
                files: files,
                metaSignatureHash: metaSignatureHash,
                metaSignatureByteCount: metaSignatureRaw.utf8.count
            ),
            updatedHashCache
        )
    }

    // MARK: - Per-Page Margin Ink

    func marginFileURL(documentKey: String, pageIndex: Int, subpageIndex: Int = 0) -> URL {
        let safePage = max(0, pageIndex)
        let safeSub = max(0, subpageIndex)
        let name = safeSub == 0 ? "margin_p\(safePage).pkdrawing" : "margin_p\(safePage)_s\(safeSub).pkdrawing"
        return documentDirectory(for: documentKey).appendingPathComponent(name)
    }

    func loadMarginInkDocument(documentKey: String, pageIndex: Int, subpageIndex: Int = 0) -> StudyInkDocument {
        let safePage = max(0, pageIndex)
        let safeSub = max(0, subpageIndex)
        let memKey = cacheKey(kind: "mg", documentKey: documentKey, suffix: "\(safePage)_\(safeSub)")
        if let hit = inkMemoryCache.object(forKey: memKey) {
            return hit.document
        }
        let url = marginFileURL(documentKey: documentKey, pageIndex: safePage, subpageIndex: safeSub)
        guard fileManager.fileExists(atPath: url.path),
              let data = Self.coordinatedRead(url: url),
              !data.isEmpty else {
            return StudyInkDocument()
        }
        let doc = StudyInkCodec.decode(data)
        inkMemoryCache.setObject(StudyInkDocumentCacheBox(doc), forKey: memKey)
        return doc
    }

    func saveMarginInkDocument(_ doc: StudyInkDocument, documentKey: String, pageIndex: Int, subpageIndex: Int = 0) {
        let safePage = max(0, pageIndex)
        let safeSub = max(0, subpageIndex)
        let memKey = cacheKey(kind: "mg", documentKey: documentKey, suffix: "\(safePage)_\(safeSub)")
        let url = marginFileURL(documentKey: documentKey, pageIndex: safePage, subpageIndex: safeSub)
        if doc.strokes.isEmpty {
            inkMemoryCache.removeObject(forKey: memKey)
            saveQueue.async {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        inkMemoryCache.setObject(StudyInkDocumentCacheBox(doc), forKey: memKey)
        let docSnapshot = doc
        saveQueue.async {
            let data = StudyInkCodec.encode(docSnapshot)
            Self.coordinatedAtomicWrite(data: data, to: url)
        }
    }

    func loadMarginDrawing(documentKey: String, pageIndex: Int, subpageIndex: Int = 0) -> PKDrawing {
        StudyInkCodec.toPKDrawing(loadMarginInkDocument(documentKey: documentKey, pageIndex: pageIndex, subpageIndex: subpageIndex))
    }

    func saveMarginDrawing(_ drawing: PKDrawing, documentKey: String, pageIndex: Int, subpageIndex: Int = 0) {
        saveMarginInkDocument(StudyInkCodec.fromPKDrawing(drawing), documentKey: documentKey, pageIndex: pageIndex, subpageIndex: subpageIndex)
    }

    // MARK: - Per-Document Independent Scratchpad Notebook

    func notebookFileURL(documentKey: String, pageIndex: Int) -> URL {
        documentDirectory(for: documentKey).appendingPathComponent("notebook_p\(max(0, pageIndex)).pkdrawing")
    }

    /// One-time migration from legacy `margin_p*.pkdrawing` sidecar files into `notebook_p*.pkdrawing`.
    private func migrateLegacyMarginDrawingsIfNeeded(documentKey: String) {
        guard !migratedNotebookKeys.contains(documentKey) else { return }
        migratedNotebookKeys.insert(documentKey)

        let docDir = documentDirectory(for: documentKey)
        guard let contents = try? fileManager.contentsOfDirectory(atPath: docDir.path) else { return }

        let hasNotebookFile = contents.contains { $0.hasPrefix("notebook_p") && $0.hasSuffix(".pkdrawing") }
        guard !hasNotebookFile else { return }

        var legacyItems: [(page: Int, sub: Int, fileName: String)] = []
        for name in contents where name.hasPrefix("margin_p") && name.hasSuffix(".pkdrawing") {
            let body = name.dropFirst("margin_p".count).dropLast(".pkdrawing".count)
            let parts = body.components(separatedBy: "_s")
            guard let page = Int(parts[0]) else { continue }
            let sub = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
            legacyItems.append((page, sub, name))
        }
        guard !legacyItems.isEmpty else { return }

        legacyItems.sort { $0.page != $1.page ? $0.page < $1.page : $0.sub < $1.sub }
        var migratedCount = 0
        for item in legacyItems {
            let src = docDir.appendingPathComponent(item.fileName)
            let dst = docDir.appendingPathComponent("notebook_p\(migratedCount).pkdrawing")
            if (try? fileManager.copyItem(at: src, to: dst)) != nil {
                migratedCount += 1
            }
        }
        if migratedCount > 0 {
            notebookPageCounts[documentKey] = max(notebookPageCounts[documentKey] ?? 1, migratedCount)
            schedulePersistMetadata(.notebook)
        }
    }

    func notebookPageCount(documentKey: String) -> Int {
        migrateLegacyMarginDrawingsIfNeeded(documentKey: documentKey)
        var maxCount = max(1, notebookPageCounts[documentKey] ?? 1)
        let docDir = documentDirectory(for: documentKey)
        if let contents = try? fileManager.contentsOfDirectory(atPath: docDir.path) {
            for name in contents where name.hasPrefix("notebook_p") && name.hasSuffix(".pkdrawing") {
                let raw = name.dropFirst("notebook_p".count).dropLast(".pkdrawing".count)
                if let idx = Int(raw), idx + 1 > maxCount {
                    maxCount = idx + 1
                }
            }
        }
        return maxCount
    }

    @discardableResult
    func addNotebookPage(documentKey: String) -> Int {
        let current = notebookPageCount(documentKey: documentKey)
        notebookPageCounts[documentKey] = current + 1
        schedulePersistMetadata(.notebook)
        return current
    }

    func loadNotebookInkDocument(documentKey: String, pageIndex: Int) -> StudyInkDocument {
        migrateLegacyMarginDrawingsIfNeeded(documentKey: documentKey)
        let safeIndex = max(0, pageIndex)
        let memKey = cacheKey(kind: "nb", documentKey: documentKey, suffix: "\(safeIndex)")
        if let hit = inkMemoryCache.object(forKey: memKey) {
            return hit.document
        }
        let url = notebookFileURL(documentKey: documentKey, pageIndex: safeIndex)
        guard fileManager.fileExists(atPath: url.path),
              let data = Self.coordinatedRead(url: url),
              !data.isEmpty else {
            return StudyInkDocument()
        }
        let doc = StudyInkCodec.decode(data)
        inkMemoryCache.setObject(StudyInkDocumentCacheBox(doc), forKey: memKey)
        return doc
    }

    func saveNotebookInkDocument(_ doc: StudyInkDocument, documentKey: String, pageIndex: Int) {
        let safeIndex = max(0, pageIndex)
        let memKey = cacheKey(kind: "nb", documentKey: documentKey, suffix: "\(safeIndex)")
        let url = notebookFileURL(documentKey: documentKey, pageIndex: safeIndex)
        if doc.strokes.isEmpty {
            inkMemoryCache.removeObject(forKey: memKey)
            saveQueue.async {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        inkMemoryCache.setObject(StudyInkDocumentCacheBox(doc), forKey: memKey)
        let docSnapshot = doc
        saveQueue.async {
            let data = StudyInkCodec.encode(docSnapshot)
            Self.coordinatedAtomicWrite(data: data, to: url)
        }
        if (notebookPageCounts[documentKey] ?? 1) < safeIndex + 1 {
            notebookPageCounts[documentKey] = safeIndex + 1
            schedulePersistMetadata(.notebook)
        }
    }

    func loadNotebookDrawing(documentKey: String, pageIndex: Int) -> PKDrawing {
        StudyInkCodec.toPKDrawing(loadNotebookInkDocument(documentKey: documentKey, pageIndex: pageIndex))
    }

    func saveNotebookDrawing(_ drawing: PKDrawing, documentKey: String, pageIndex: Int) {
        saveNotebookInkDocument(StudyInkCodec.fromPKDrawing(drawing), documentKey: documentKey, pageIndex: pageIndex)
    }

    // MARK: - Standalone Scratch Pages & Paper Templates

    func scratchFileURL(documentKey: String, scratchID: String) -> URL {
        documentDirectory(for: documentKey).appendingPathComponent("scratch_\(scratchID).pkdrawing")
    }

    private func scratchTemplateDefaultsKey(for documentKey: String) -> String {
        "studyos.scratchTemplate.\(StableKeyBuilder.safeDirectoryName(for: documentKey))"
    }

    func scratchTemplateRaw(for documentKey: String) -> String {
        let key = scratchTemplateDefaultsKey(for: documentKey)
        guard let value = UserDefaults.standard.string(forKey: key), !value.isEmpty else {
            return "dot"
        }
        return value
    }

    func setScratchTemplateRaw(_ raw: String, for documentKey: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = scratchTemplateDefaultsKey(for: documentKey)
        UserDefaults.standard.set(trimmed.isEmpty ? "dot" : trimmed, forKey: key)
    }

    func allScratchPages(for documentKey: String) -> [ScratchPageMeta] {
        (scratchIndex[documentKey] ?? []).sorted { $0.anchorPageIndex < $1.anchorPageIndex }
    }

    func scratchPages(for documentKey: String, anchorPageIndex: Int) -> [ScratchPageMeta] {
        allScratchPages(for: documentKey).filter { $0.anchorPageIndex == anchorPageIndex }
    }

    @discardableResult
    func addScratchPage(documentKey: String, anchorPageIndex: Int) -> ScratchPageMeta {
        let existingCount = scratchPages(for: documentKey, anchorPageIndex: anchorPageIndex).count
        let id = String(UUID().uuidString.prefix(8).lowercased())
        let meta = ScratchPageMeta(
            id: id,
            documentKey: documentKey,
            anchorPageIndex: anchorPageIndex,
            title: "P.\(anchorPageIndex + 1) 草稿 \(existingCount + 1)",
            createdAt: Date()
        )
        scratchIndex[documentKey, default: []].append(meta)
        schedulePersistMetadata(.scratch)
        return meta
    }

    func deleteScratchPage(id: String, documentKey: String) {
        inkMemoryCache.removeObject(forKey: cacheKey(kind: "sc", documentKey: documentKey, suffix: id))
        let url = scratchFileURL(documentKey: documentKey, scratchID: id)
        saveQueue.async { try? FileManager.default.removeItem(at: url) }
        scratchIndex[documentKey]?.removeAll { $0.id == id }
        schedulePersistMetadata(.scratch)
    }

    func loadScratchInkDocument(documentKey: String, scratchID: String) -> StudyInkDocument {
        let memKey = cacheKey(kind: "sc", documentKey: documentKey, suffix: scratchID)
        if let hit = inkMemoryCache.object(forKey: memKey) {
            return hit.document
        }
        let url = scratchFileURL(documentKey: documentKey, scratchID: scratchID)
        guard fileManager.fileExists(atPath: url.path),
              let data = Self.coordinatedRead(url: url),
              !data.isEmpty else {
            return StudyInkDocument()
        }
        let doc = StudyInkCodec.decode(data)
        inkMemoryCache.setObject(StudyInkDocumentCacheBox(doc), forKey: memKey)
        return doc
    }

    func saveScratchInkDocument(_ doc: StudyInkDocument, documentKey: String, scratchID: String) {
        let memKey = cacheKey(kind: "sc", documentKey: documentKey, suffix: scratchID)
        let url = scratchFileURL(documentKey: documentKey, scratchID: scratchID)
        if doc.strokes.isEmpty {
            inkMemoryCache.removeObject(forKey: memKey)
            saveQueue.async { try? FileManager.default.removeItem(at: url) }
            return
        }
        inkMemoryCache.setObject(StudyInkDocumentCacheBox(doc), forKey: memKey)
        let docSnapshot = doc
        saveQueue.async {
            let data = StudyInkCodec.encode(docSnapshot)
            Self.coordinatedAtomicWrite(data: data, to: url)
        }
    }

    func loadScratchDrawing(documentKey: String, scratchID: String) -> PKDrawing {
        StudyInkCodec.toPKDrawing(loadScratchInkDocument(documentKey: documentKey, scratchID: scratchID))
    }

    func saveScratchDrawing(_ drawing: PKDrawing, documentKey: String, scratchID: String) {
        saveScratchInkDocument(StudyInkCodec.fromPKDrawing(drawing), documentKey: documentKey, scratchID: scratchID)
    }

    // MARK: - Lasso-Extracted Snippet Images

    private func snippetsDirectory(for documentKey: String) -> URL {
        let dir = documentDirectory(for: documentKey).appendingPathComponent("snippets", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private nonisolated static func sanitizedSnippetFileName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              !trimmed.contains("\0") else {
            return nil
        }
        let cleaned = String(trimmed.unicodeScalars.filter { $0.value >= 32 })
        guard !cleaned.isEmpty,
              cleaned != ".",
              cleaned != "..",
              cleaned.lowercased().hasSuffix(".png") else {
            return nil
        }
        return cleaned
    }

    @discardableResult
    func saveSnippetImage(_ image: UIImage, documentKey: String, sourcePageIndex: Int) -> String? {
        guard let pngData = image.pngData(), !pngData.isEmpty else { return nil }
        let safePage = max(0, sourcePageIndex)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let shortID = String(UUID().uuidString.prefix(8).lowercased())
        let fileName = "snippet_p\(safePage)_\(stamp)_\(shortID).png"
        let url = snippetsDirectory(for: documentKey).appendingPathComponent(fileName)
        Self.coordinatedAtomicWrite(data: pngData, to: url)
        return fileName
    }

    func loadSnippetImages(for documentKey: String) -> [(fileName: String, image: UIImage)] {
        let dir = documentDirectory(for: documentKey).appendingPathComponent("snippets", isDirectory: true)
        guard fileManager.fileExists(atPath: dir.path),
              let names = try? fileManager.contentsOfDirectory(atPath: dir.path) else {
            return []
        }
        let pngNames = names
            .compactMap { Self.sanitizedSnippetFileName($0) }
            .sorted()
        var results: [(fileName: String, image: UIImage)] = []
        for name in pngNames {
            let url = dir.appendingPathComponent(name)
            if let data = Self.coordinatedRead(url: url),
               let image = UIImage(data: data) {
                results.append((fileName: name, image: image))
            }
        }
        return results
    }

    func deleteSnippetImage(documentKey: String, fileName: String) {
        guard let safeName = Self.sanitizedSnippetFileName(fileName) else { return }
        let url = documentDirectory(for: documentKey)
            .appendingPathComponent("snippets", isDirectory: true)
            .appendingPathComponent(safeName)
        saveQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Debounced Gemini-Readable Export (notes-index.json + ~1600px PNGs)

    private func scheduleGeminiExport(
        documentKey: String,
        pageIndex: Int?,
        pdfURL: URL?
    ) {
        let taskKey = "\(documentKey)_\(pageIndex.map(String.init) ?? "idx")"
        pendingExports[taskKey]?.cancel()

        let docDir = documentDirectory(for: documentKey)
        let info = docInfoByKey[documentKey] ?? (documentKey, SubjectTag.infer(from: documentKey).rawValue)
        let metaSnapshot = metadataCache.values
            .filter { $0.documentKey == documentKey && $0.strokeCount > 0 }
            .sorted { $0.pageIndex < $1.pageIndex }
        let bookmarksSnapshot = bookmarksByKey[documentKey] ?? []

        let workItem = DispatchWorkItem { [weak self] in
            guard self != nil else { return }
            autoreleasepool {
                if let pageIndex {
                    let drawingURL = docDir.appendingPathComponent("page_\(pageIndex).pkdrawing")
                    if let data = Self.coordinatedRead(url: drawingURL),
                       let inkDoc = StudyInkCodec.decodeStrict(data),
                       !inkDoc.strokes.isEmpty {
                        let pngURL = docDir.appendingPathComponent("page-\(pageIndex + 1).png")
                        if let pngData = Self.renderReadablePagePNG(pdfURL: pdfURL, pageIndex: pageIndex, document: inkDoc, maxDimension: 1600) {
                            Self.coordinatedAtomicWrite(data: pngData, to: pngURL)
                        }
                    }
                }

                let entries = metaSnapshot.map { meta in
                    GeminiNotesIndex.AnnotatedPageEntry(
                        pageIndex: meta.pageIndex,
                        anchorText: meta.normalizedAnchorText,
                        strokeCount: meta.strokeCount,
                        hasDualPaneScratch: false,
                        pngFileName: "page-\(meta.pageIndex + 1).png",
                        scratchPngFileName: nil
                    )
                }

                let index = GeminiNotesIndex(
                    documentKey: documentKey,
                    relativePDFPath: info.relativePath,
                    subject: info.subject,
                    lastUpdated: ISO8601DateFormatter().string(from: Date()),
                    annotatedPages: entries,
                    bookmarks: bookmarksSnapshot
                )

                if let jsonData = try? Self.prettyEncoder.encode(index) {
                    let indexURL = docDir.appendingPathComponent("notes-index.json")
                    Self.coordinatedAtomicWrite(data: jsonData, to: indexURL)
                }
            }
        }

        pendingExports[taskKey] = workItem
        exportQueue.asyncAfter(deadline: .now() + 2.0, execute: workItem)
    }

    private nonisolated static func renderReadablePagePNG(
        pdfURL: URL?,
        pageIndex: Int,
        document: StudyInkDocument,
        maxDimension: CGFloat
    ) -> Data? {
        if let pdfURL,
           let pdfData = LibraryWatcher.coordinatedReadData(from: pdfURL),
           let doc = PDFDocument(data: pdfData),
           let page = doc.page(at: pageIndex) {
            let cropBounds = page.bounds(for: .cropBox)
            let longest = max(cropBounds.width, cropBounds.height)
            guard longest > 1 else { return nil }
            let scale = min(2.0, maxDimension / longest)
            let size = CGSize(
                width: max(1, (cropBounds.width * scale).rounded()),
                height: max(1, (cropBounds.height * scale).rounded())
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                let cg = ctx.cgContext
                cg.saveGState()
                cg.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
                cg.fill(CGRect(origin: .zero, size: size))
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: scale, y: -scale)
                cg.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
                page.draw(with: .cropBox, to: cg)
                cg.restoreGState()

                let pageOriginBounds = CGRect(origin: .zero, size: cropBounds.size)
                if !document.combinedBounds.isEmpty,
                   let inkImg = StudyInkRenderer.renderImage(document, bounds: pageOriginBounds, scale: scale, opaqueWhite: false) {
                    inkImg.draw(in: CGRect(origin: .zero, size: size))
                }
            }
            return img.pngData()
        }
        return renderScratchpadPNG(document: document, maxDimension: maxDimension)
    }

    private nonisolated static func renderScratchpadPNG(document: StudyInkDocument, maxDimension: CGFloat) -> Data? {
        guard !document.strokes.isEmpty else { return nil }
        let inkBounds = document.combinedBounds
        guard !inkBounds.isEmpty else { return nil }
        let padded = inkBounds.insetBy(dx: -24, dy: -24)
        guard padded.width > 1, padded.height > 1 else { return nil }
        let scale = min(2.0, maxDimension / max(padded.width, padded.height))
        return StudyInkRenderer.renderImage(
            document,
            bounds: padded,
            scale: scale,
            opaqueWhite: true
        )?.pngData()
    }

    // MARK: - 3-Gram Similarity & Anchor-Aware PDF Update Realignment

    private nonisolated static func compactTextForTrigrams(_ raw: String) -> String {
        let scalars = raw.lowercased().unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) &&
            !CharacterSet.controlCharacters.contains($0)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private nonisolated static func characterTrigrams(_ text: String) -> Set<String> {
        let chars = Array(text)
        guard chars.count >= 3 else { return [] }
        var set = Set<String>(minimumCapacity: chars.count - 2)
        for i in 0...(chars.count - 3) {
            set.insert(String(chars[i..<(i + 3)]))
        }
        return set
    }

    /// Computes character 3-gram Jaccard similarity in `[0.0, 1.0]`.
    nonisolated static func trigramSimilarity(_ a: String, _ b: String) -> Double {
        let normA = compactTextForTrigrams(a)
        let normB = compactTextForTrigrams(b)
        guard !normA.isEmpty, !normB.isEmpty else { return 0.0 }
        if normA == normB { return 1.0 }

        let charsA = Array(normA)
        let charsB = Array(normB)
        if charsA.count < 3 || charsB.count < 3 {
            if charsA.count >= 2 && charsB.count >= 2 {
                let biA = Set((0...(charsA.count - 2)).map { String(charsA[$0..<($0 + 2)]) })
                let biB = Set((0...(charsB.count - 2)).map { String(charsB[$0..<($0 + 2)]) })
                let inter = biA.intersection(biB).count
                let union = biA.count + biB.count - inter
                return union > 0 ? Double(inter) / Double(union) : 0.0
            }
            let setA = Set(charsA)
            let setB = Set(charsB)
            let inter = setA.intersection(setB).count
            let union = setA.count + setB.count - inter
            return union > 0 ? Double(inter) / Double(union) : 0.0
        }

        let gramsA = characterTrigrams(normA)
        let gramsB = characterTrigrams(normB)
        let intersectionCount = gramsA.intersection(gramsB).count
        let unionCount = gramsA.count + gramsB.count - intersectionCount
        guard unionCount > 0 else { return 0.0 }
        return Double(intersectionCount) / Double(unionCount)
    }

    private nonisolated static func extractSectionMarkers(_ raw: String) -> Set<String> {
        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        var markers = Set<String>()
        for regex in sectionMarkerRegexes {
            let matches = regex.matches(in: raw, options: [], range: nsRange)
            for match in matches {
                if let range = Range(match.range, in: raw) {
                    let token = compactTextForTrigrams(String(raw[range]))
                    if !token.isEmpty {
                        markers.insert(token)
                    }
                }
            }
        }
        return markers
    }

    /// Combines character 3-gram Jaccard similarity, anchor containment, exact prefix match,
    /// and question-number/section heading regex boost to realign PDF pages robustly.
    nonisolated static func anchorMatchScore(anchor: String, candidate: String) -> Double {
        let compactAnchor = compactTextForTrigrams(anchor)
        let compactCandidate = compactTextForTrigrams(candidate)
        guard !compactAnchor.isEmpty, !compactCandidate.isEmpty else { return 0.0 }

        let fullSim = trigramSimilarity(compactAnchor, compactCandidate)
        let prefixWindow = max(compactAnchor.count + 24, 120)
        let candidatePrefix = String(compactCandidate.prefix(prefixWindow))
        let prefixSim = trigramSimilarity(compactAnchor, candidatePrefix)

        let containment: Double
        if compactAnchor.count >= 3 && compactCandidate.count >= 3 {
            let gramsA = characterTrigrams(compactAnchor)
            let gramsB = characterTrigrams(compactCandidate)
            containment = gramsA.isEmpty ? 0.0 : Double(gramsA.intersection(gramsB).count) / Double(gramsA.count)
        } else {
            containment = fullSim
        }

        var score = 0.50 * containment + 0.35 * prefixSim + 0.15 * fullSim

        if compactAnchor.count >= 8 {
            let probe = String(compactAnchor.prefix(24))
            if compactCandidate.contains(probe) {
                score += 0.25
            }
        }

        let anchorMarkers = extractSectionMarkers(anchor)
        if !anchorMarkers.isEmpty {
            let candidateMarkers = extractSectionMarkers(candidate)
            let shared = anchorMarkers.intersection(candidateMarkers).count
            if shared > 0 {
                let boost = 0.18 * (Double(shared) / Double(anchorMarkers.count))
                score += min(0.20, boost)
            }
        }

        return min(1.0, score)
    }

    @discardableResult
    func realignAnnotationsIfNeeded(
        documentKey: String,
        pdfDocument: PDFDocument,
        newFingerprint: String
    ) -> (realignedCount: Int, didUpdatePDF: Bool) {
        let existingPages = metadataCache.values
            .filter { $0.documentKey == documentKey && $0.strokeCount > 0 }
            .sorted { $0.pageIndex < $1.pageIndex }

        let oldFingerprint = docFingerprints[documentKey]
        docFingerprints[documentKey] = newFingerprint
        defer { schedulePersistMetadata([.annotations, .fingerprints, .scratch]) }

        guard let oldFingerprint, oldFingerprint != newFingerprint else {
            return (0, false)
        }
        guard !existingPages.isEmpty, pdfDocument.pageCount > 0 else {
            return (0, true)
        }

        let fullPageTexts: [String] = (0..<pdfDocument.pageCount).map { idx in
            (pdfDocument.page(at: idx)?.string ?? "")
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .lowercased()
        }
        let pageAnchors: [String] = fullPageTexts.map { Self.normalizeAnchorText($0) }

        var snapshots: [(oldMeta: PageAnnotationMeta, doc: StudyInkDocument)] = []
        for meta in existingPages {
            let doc = loadInkDocument(documentKey: documentKey, pageIndex: meta.pageIndex)
            if !doc.strokes.isEmpty {
                snapshots.append((meta, doc))
            }
        }
        guard !snapshots.isEmpty else {
            return (0, true)
        }

        // Global best-first 1-to-1 matching via 3-gram Jaccard + containment + section regex boost.
        struct MatchCandidate {
            let snapIndex: Int
            let targetPage: Int
            let score: Double
            let distance: Int
        }

        let minMatchThreshold = 0.20
        var candidates: [MatchCandidate] = []
        for (sIdx, snap) in snapshots.enumerated() {
            let anchor = snap.oldMeta.normalizedAnchorText
            guard anchor.count >= 2 else { continue }
            for targetPage in 0..<pdfDocument.pageCount {
                let score = Self.anchorMatchScore(anchor: anchor, candidate: fullPageTexts[targetPage])
                if score >= minMatchThreshold {
                    candidates.append(
                        MatchCandidate(
                            snapIndex: sIdx,
                            targetPage: targetPage,
                            score: score,
                            distance: abs(targetPage - snap.oldMeta.pageIndex)
                        )
                    )
                }
            }
        }
        candidates.sort {
            if abs($0.score - $1.score) > 0.001 {
                return $0.score > $1.score
            }
            return $0.distance < $1.distance
        }

        var assignedTargetBySnap: [Int: Int] = [:]
        var usedTargets = Set<Int>()
        for cand in candidates {
            guard assignedTargetBySnap[cand.snapIndex] == nil,
                  !usedTargets.contains(cand.targetPage) else { continue }
            assignedTargetBySnap[cand.snapIndex] = cand.targetPage
            usedTargets.insert(cand.targetPage)
        }

        var payloads: [(oldMeta: PageAnnotationMeta, doc: StudyInkDocument, targetIndex: Int)] = []
        var remapMap: [Int: Int] = [:]
        for (sIdx, snap) in snapshots.enumerated() {
            let targetIdx: Int
            if let matched = assignedTargetBySnap[sIdx] {
                targetIdx = matched
            } else {
                let preferred = min(max(0, snap.oldMeta.pageIndex), pdfDocument.pageCount - 1)
                if !usedTargets.contains(preferred) {
                    targetIdx = preferred
                } else if let nearest = (0..<pdfDocument.pageCount)
                    .filter({ !usedTargets.contains($0) })
                    .min(by: { abs($0 - preferred) < abs($1 - preferred) }) {
                    targetIdx = nearest
                } else {
                    targetIdx = preferred
                }
                usedTargets.insert(targetIdx)
            }
            payloads.append((snap.oldMeta, snap.doc, targetIdx))
            remapMap[snap.oldMeta.pageIndex] = targetIdx
        }

        let docDir = documentDirectory(for: documentKey)
        for meta in existingPages {
            inkMemoryCache.removeObject(forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(meta.pageIndex)"))
            try? fileManager.removeItem(at: drawingFileURL(documentKey: documentKey, pageIndex: meta.pageIndex))
            try? fileManager.removeItem(at: docDir.appendingPathComponent("page-\(meta.pageIndex + 1).png"))
            metadataCache.removeValue(forKey: meta.id)
        }

        var remappedCount = 0
        for item in payloads {
            let url = drawingFileURL(documentKey: documentKey, pageIndex: item.targetIndex)
            let encoded = StudyInkCodec.encode(item.doc)
            Self.coordinatedAtomicWrite(data: encoded, to: url)
            inkMemoryCache.setObject(
                StudyInkDocumentCacheBox(item.doc),
                forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(item.targetIndex)")
            )
            let newMeta = PageAnnotationMeta(
                documentKey: documentKey,
                pageIndex: item.targetIndex,
                normalizedAnchorText: pageAnchors[item.targetIndex].isEmpty ? item.oldMeta.normalizedAnchorText : pageAnchors[item.targetIndex],
                contentFingerprint: newFingerprint,
                updatedAt: item.oldMeta.updatedAt,
                strokeCount: item.doc.strokes.count
            )
            metadataCache[newMeta.id] = newMeta
            remappedCount += 1
        }

        if var scratches = scratchIndex[documentKey], !scratches.isEmpty {
            for i in scratches.indices {
                if let mapped = remapMap[scratches[i].anchorPageIndex] {
                    scratches[i].anchorPageIndex = mapped
                } else {
                    scratches[i].anchorPageIndex = min(max(0, scratches[i].anchorPageIndex), pdfDocument.pageCount - 1)
                }
            }
            scratchIndex[documentKey] = scratches
        }

        scheduleGeminiExport(documentKey: documentKey, pageIndex: nil, pdfURL: nil)
        return (remappedCount, true)
    }

    func shiftAllPages(documentKey: String, delta: Int, pageCount: Int) {
        guard delta != 0, pageCount > 0 else { return }
        let existingPages = metadataCache.values
            .filter { $0.documentKey == documentKey && $0.strokeCount > 0 }
            .sorted { delta > 0 ? $0.pageIndex > $1.pageIndex : $0.pageIndex < $1.pageIndex }

        var snapshots: [(meta: PageAnnotationMeta, doc: StudyInkDocument, newIndex: Int)] = []
        for meta in existingPages {
            let newIdx = min(max(0, meta.pageIndex + delta), pageCount - 1)
            let doc = loadInkDocument(documentKey: documentKey, pageIndex: meta.pageIndex)
            if !doc.strokes.isEmpty {
                snapshots.append((meta, doc, newIdx))
            }
        }

        let docDir = documentDirectory(for: documentKey)
        for meta in existingPages {
            inkMemoryCache.removeObject(forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(meta.pageIndex)"))
            try? fileManager.removeItem(at: drawingFileURL(documentKey: documentKey, pageIndex: meta.pageIndex))
            try? fileManager.removeItem(at: docDir.appendingPathComponent("page-\(meta.pageIndex + 1).png"))
            metadataCache.removeValue(forKey: meta.id)
        }

        for snap in snapshots {
            let url = drawingFileURL(documentKey: documentKey, pageIndex: snap.newIndex)
            let encoded = StudyInkCodec.encode(snap.doc)
            Self.coordinatedAtomicWrite(data: encoded, to: url)
            inkMemoryCache.setObject(
                StudyInkDocumentCacheBox(snap.doc),
                forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(snap.newIndex)")
            )
            var updated = snap.meta
            updated.pageIndex = snap.newIndex
            metadataCache[updated.id] = updated
        }

        var flags: DirtyMetaFlags = .annotations
        if var scratches = scratchIndex[documentKey] {
            for i in scratches.indices {
                scratches[i].anchorPageIndex = min(max(0, scratches[i].anchorPageIndex + delta), pageCount - 1)
            }
            scratchIndex[documentKey] = scratches
            flags.insert(.scratch)
        }
        schedulePersistMetadata(flags)
        scheduleGeminiExport(documentKey: documentKey, pageIndex: nil, pdfURL: nil)
    }

    // MARK: - Cache Maintenance

    func totalCacheSizeBytes() -> Int64 {
        Self.directorySizeBytes(at: rootDirectory)
    }

    func totalCacheSizeBytesAsync() async -> Int64 {
        let dir = rootDirectory
        return await Task.detached(priority: .utility) {
            Self.directorySizeBytes(at: dir)
        }.value
    }

    private nonisolated static func directorySizeBytes(at directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func exportArchiveDirectory() -> URL {
        flushMetadataImmediately()
        return rootDirectory
    }

    func clearAllCache() {
        pendingMetaPersistItem?.cancel()
        pendingMetaPersistItem = nil
        dirtyMetaFlags = []
        pendingExports.values.forEach { $0.cancel() }
        pendingExports.removeAll()
        inkMemoryCache.removeAllObjects()
        cachedPDFHashes.removeAll()
        migratedNotebookKeys.removeAll()

        try? fileManager.removeItem(at: rootDirectory)
        try? fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        StudyOCRIndexService.shared.resetMemoryCache()
        metadataCache.removeAll()
        docFingerprints.removeAll()
        scratchIndex.removeAll()
        notebookPageCounts.removeAll()
        uploadedInkState.removeAll()
        schedulePersistMetadata(.all)
        flushMetadataImmediately()
    }

    nonisolated static func normalizeAnchorText(_ raw: String) -> String {
        let condensed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(condensed.prefix(240)).lowercased()
    }

    // MARK: - Dirty-Flagged Async Metadata Persistence

    private func loadMetadata() {
        metadataCache = [:]
        docFingerprints = [:]
        scratchIndex = [:]
        notebookPageCounts = [:]
        uploadedInkState = [:]
        if let data = Self.coordinatedRead(url: metadataFileURL),
           let decoded = try? Self.sharedDecoder.decode([String: PageAnnotationMeta].self, from: data) {
            metadataCache = decoded
        }
        if let fpData = Self.coordinatedRead(url: docFingerprintsFileURL),
           let decodedFP = try? Self.sharedDecoder.decode([String: String].self, from: fpData) {
            docFingerprints = decodedFP
        }
        if let sData = Self.coordinatedRead(url: scratchIndexFileURL),
           let decodedScratch = try? Self.sharedDecoder.decode([String: [ScratchPageMeta]].self, from: sData) {
            scratchIndex = decodedScratch
        }
        if let nData = Self.coordinatedRead(url: notebookPageCountsFileURL),
           let decodedNotebook = try? Self.sharedDecoder.decode([String: Int].self, from: nData) {
            notebookPageCounts = decodedNotebook
        }
        if let uData = Self.coordinatedRead(url: uploadedInkStateFileURL),
           let decodedUploaded = try? Self.sharedDecoder.decode([String: UploadedInkRecord].self, from: uData) {
            uploadedInkState = decodedUploaded
        }
    }

    private func schedulePersistMetadata(_ flags: DirtyMetaFlags) {
        dirtyMetaFlags.formUnion(flags)
        pendingMetaPersistItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushMetadataAsync()
        }
        pendingMetaPersistItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func flushMetadataAsync() {
        pendingMetaPersistItem = nil
        let flags = dirtyMetaFlags
        guard !flags.isEmpty else { return }
        dirtyMetaFlags = []

        let metaSnap = flags.contains(.annotations) ? metadataCache : nil
        let fpSnap = flags.contains(.fingerprints) ? docFingerprints : nil
        let scratchSnap = flags.contains(.scratch) ? scratchIndex : nil
        let nbSnap = flags.contains(.notebook) ? notebookPageCounts : nil
        let upSnap = flags.contains(.uploadedInk) ? uploadedInkState : nil

        let metaURL = metadataFileURL
        let fpURL = docFingerprintsFileURL
        let scratchURL = scratchIndexFileURL
        let nbURL = notebookPageCountsFileURL
        let upURL = uploadedInkStateFileURL

        saveQueue.async {
            if let metaSnap, let data = try? Self.compactEncoder.encode(metaSnap) {
                Self.coordinatedAtomicWrite(data: data, to: metaURL)
            }
            if let fpSnap, let data = try? Self.compactEncoder.encode(fpSnap) {
                Self.coordinatedAtomicWrite(data: data, to: fpURL)
            }
            if let scratchSnap, let data = try? Self.compactEncoder.encode(scratchSnap) {
                Self.coordinatedAtomicWrite(data: data, to: scratchURL)
            }
            if let nbSnap, let data = try? Self.compactEncoder.encode(nbSnap) {
                Self.coordinatedAtomicWrite(data: data, to: nbURL)
            }
            if let upSnap, let data = try? Self.compactEncoder.encode(upSnap) {
                Self.coordinatedAtomicWrite(data: data, to: upURL)
            }
        }
    }

    func flushMetadataImmediately() {
        pendingMetaPersistItem?.cancel()
        pendingMetaPersistItem = nil
        let flags = dirtyMetaFlags
        guard !flags.isEmpty else { return }
        dirtyMetaFlags = []

        if flags.contains(.annotations), let data = try? Self.compactEncoder.encode(metadataCache) {
            Self.coordinatedAtomicWrite(data: data, to: metadataFileURL)
        }
        if flags.contains(.fingerprints), let data = try? Self.compactEncoder.encode(docFingerprints) {
            Self.coordinatedAtomicWrite(data: data, to: docFingerprintsFileURL)
        }
        if flags.contains(.scratch), let data = try? Self.compactEncoder.encode(scratchIndex) {
            Self.coordinatedAtomicWrite(data: data, to: scratchIndexFileURL)
        }
        if flags.contains(.notebook), let data = try? Self.compactEncoder.encode(notebookPageCounts) {
            Self.coordinatedAtomicWrite(data: data, to: notebookPageCountsFileURL)
        }
        if flags.contains(.uploadedInk), let data = try? Self.compactEncoder.encode(uploadedInkState) {
            Self.coordinatedAtomicWrite(data: data, to: uploadedInkStateFileURL)
        }
    }

    private nonisolated static func coordinatedRead(url: URL) -> Data? {
        var result: Data?
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordURL in
            result = try? Data(contentsOf: coordURL)
        }
        return result
    }

    private nonisolated static func coordinatedAtomicWrite(data: Data, to destination: URL) {
        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: destination, options: .forReplacing, error: &error) { coordURL in
            let tempURL = dir.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
            do {
                try data.write(to: tempURL, options: [.atomic])
                if fm.fileExists(atPath: coordURL.path) {
                    _ = try fm.replaceItemAt(coordURL, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: coordURL)
                }
            } catch {
                try? fm.removeItem(at: tempURL)
            }
        }
    }
}

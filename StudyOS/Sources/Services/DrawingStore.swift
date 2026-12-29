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
}

struct LayeredInkPackage: Sendable {
    let docId: String
    let docBaseName: String
    let metadata: LayeredInkMetadata
    let files: [LayeredInkFile]
    var metaSignatureHash: String = ""
    var metaSignatureByteCount: Int = 0
}

private final class PKDrawingCacheBox: NSObject {
    let drawing: PKDrawing
    init(_ drawing: PKDrawing) {
        self.drawing = drawing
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

    /// In-memory LRU cache eliminating repeated main-thread disk reads on page flips.
    private let drawingMemoryCache: NSCache<NSString, PKDrawingCacheBox> = {
        let cache = NSCache<NSString, PKDrawingCacheBox>()
        cache.countLimit = 48
        return cache
    }()

    private var dirtyMetaFlags: DirtyMetaFlags = []
    private var pendingMetaPersistItem: DispatchWorkItem?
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

    private init() {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        fallbackRootDirectory = appSupport.appendingPathComponent(".studyos-ink", isDirectory: true)
        rootDirectory = fallbackRootDirectory
        try? fileManager.createDirectory(at: fallbackRootDirectory, withIntermediateDirectories: true)
        loadMetadata()
    }

    // MARK: - Storage Root Configuration

    /// Configures `.studyos-ink/` directly inside the mounted Google Drive folder when writable,
    /// falling back transparently to Application Support when unmounted or read-only.
    func configureMountedFolder(_ folderURL: URL?) {
        flushMetadataImmediately()
        drawingMemoryCache.removeAllObjects()
        migratedNotebookKeys.removeAll()
        cachedPDFHashes.removeAll()

        guard let folderURL else {
            rootDirectory = fallbackRootDirectory
            isUsingDriveSidecar = false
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

    // MARK: - Main PDF Page Ink

    func drawingFileURL(documentKey: String, pageIndex: Int) -> URL {
        documentDirectory(for: documentKey).appendingPathComponent("page_\(pageIndex).pkdrawing")
    }

    func loadDrawing(documentKey: String, pageIndex: Int) -> PKDrawing {
        let memKey = cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(pageIndex)")
        if let hit = drawingMemoryCache.object(forKey: memKey) {
            return hit.drawing
        }
        let url = drawingFileURL(documentKey: documentKey, pageIndex: pageIndex)
        guard fileManager.fileExists(atPath: url.path),
              let data = Self.coordinatedRead(url: url),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        drawingMemoryCache.setObject(PKDrawingCacheBox(drawing), forKey: memKey)
        return drawing
    }

    func saveDrawing(
        _ drawing: PKDrawing,
        documentKey: String,
        pageIndex: Int,
        anchorText: String = "",
        contentFingerprint: String = "",
        pdfURL: URL? = nil
    ) {
        let memKey = cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(pageIndex)")
        let url = drawingFileURL(documentKey: documentKey, pageIndex: pageIndex)
        let metaKey = "\(documentKey)_p\(pageIndex)"

        if drawing.strokes.isEmpty {
            drawingMemoryCache.removeObject(forKey: memKey)
            let pngURL = documentDirectory(for: documentKey).appendingPathComponent("page-\(pageIndex + 1).png")
            saveQueue.async {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: pngURL)
            }
            metadataCache.removeValue(forKey: metaKey)
            schedulePersistMetadata(.annotations)
            scheduleGeminiExport(documentKey: documentKey, pageIndex: nil, pdfURL: pdfURL)
            return
        }

        drawingMemoryCache.setObject(PKDrawingCacheBox(drawing), forKey: memKey)
        let strokeCount = drawing.strokes.count
        let drawingSnapshot = drawing
        saveQueue.async {
            let data = drawingSnapshot.dataRepresentation()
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
    }

    func clearPage(documentKey: String, pageIndex: Int) {
        saveDrawing(PKDrawing(), documentKey: documentKey, pageIndex: pageIndex)
    }

    // MARK: - Annotated PDF Flattening (Sync + Async Background)

    func hasAnnotatedInk(documentKey: String) -> Bool {
        if metadataCache.values.contains(where: { $0.documentKey == documentKey && $0.strokeCount > 0 }) {
            return true
        }
        let safeDir = StableKeyBuilder.safeDirectoryName(for: documentKey)
        let docDir = rootDirectory.appendingPathComponent(safeDir, isDirectory: true)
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
            guard name.hasPrefix("page_") && name.hasSuffix(".pkdrawing") else { continue }
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               (values.fileSize ?? 0) > 0 {
                return true
            }
        }
        return false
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

    private nonisolated static func flattenAnnotatedPDFWorker(docDir: URL, sourcePDFURL: URL) -> URL? {
        guard let pdfData = LibraryWatcher.coordinatedReadData(from: sourcePDFURL),
              let doc = PDFDocument(data: pdfData),
              doc.pageCount > 0 else {
            return nil
        }

        var drawingsByPage: [Int: PKDrawing] = [:]
        for idx in 0..<doc.pageCount {
            let url = docDir.appendingPathComponent("page_\(idx).pkdrawing")
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = coordinatedRead(url: url),
                  let drawing = try? PKDrawing(data: data),
                  !drawing.strokes.isEmpty else {
                continue
            }
            drawingsByPage[idx] = drawing
        }
        guard !drawingsByPage.isEmpty else { return nil }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("studyos-annotated-\(UUID().uuidString).pdf")
        let firstBounds = doc.page(at: 0)?.bounds(for: .cropBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: firstBounds.size))

        do {
            let outputData = renderer.pdfData { ctx in
                for idx in 0..<doc.pageCount {
                    guard let page = doc.page(at: idx) else { continue }
                    let cropBounds = page.bounds(for: .cropBox)
                    guard cropBounds.width > 0, cropBounds.height > 0 else { continue }
                    ctx.beginPage(withBounds: CGRect(origin: .zero, size: cropBounds.size), pageInfo: [:])
                    let cg = ctx.cgContext
                    cg.saveGState()
                    cg.translateBy(x: 0, y: cropBounds.height)
                    cg.scaleBy(x: 1, y: -1)
                    cg.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
                    page.draw(with: .cropBox, to: cg)
                    cg.restoreGState()

                    if let drawing = drawingsByPage[idx], !drawing.bounds.isEmpty {
                        let inkImage = drawing.image(from: drawing.bounds, scale: 2.0)
                        inkImage.draw(in: drawing.bounds)
                    }
                }
            }
            try outputData.write(to: tempURL, options: [.atomic])
            return tempURL
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
    }

    // MARK: - Layered PencilKit Ink Export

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
        drawing: PKDrawing,
        pageBounds: CGRect?,
        maxDimension: CGFloat = 1600
    ) -> Data? {
        guard !drawing.strokes.isEmpty else { return nil }
        let inkBounds = drawing.bounds
        guard !inkBounds.isEmpty, inkBounds.width > 0, inkBounds.height > 0 else { return nil }

        if let pageBounds, pageBounds.width > 1, pageBounds.height > 1 {
            let longest = max(pageBounds.width, pageBounds.height)
            let scale = min(2.0, maxDimension / longest)
            let size = CGSize(
                width: max(1, (pageBounds.width * scale).rounded()),
                height: max(1, (pageBounds.height * scale).rounded())
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = false
            let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                let inkImg = drawing.image(from: inkBounds, scale: scale)
                let scaledRect = CGRect(
                    x: inkBounds.origin.x * scale,
                    y: inkBounds.origin.y * scale,
                    width: inkBounds.width * scale,
                    height: inkBounds.height * scale
                )
                inkImg.draw(in: scaledRect)
            }
            return img.pngData()
        }

        let padded = inkBounds.insetBy(dx: -24, dy: -24)
        guard padded.width > 1, padded.height > 1 else { return nil }
        let scale = min(2.0, maxDimension / max(padded.width, padded.height))
        let size = CGSize(
            width: max(1, (padded.width * scale).rounded()),
            height: max(1, (padded.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let inkImg = drawing.image(from: padded, scale: scale)
            inkImg.draw(in: CGRect(origin: .zero, size: size))
        }
        return img.pngData()
    }

    nonisolated static func sha256Hex(of data: Data) -> String {
        SyncPathSanitizer.sha256Hex(of: data)
    }

    private func uploadedInkKey(documentKey: String, fileName: String) -> String {
        "\(documentKey)|\(fileName.precomposedStringWithCanonicalMapping)"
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
        sourceModifiedAt: TimeInterval? = nil
    ) {
        let key = uploadedInkKey(documentKey: documentKey, fileName: fileName)
        let formatter = ISO8601DateFormatter()
        uploadedInkState[key] = UploadedInkRecord(
            sha256: sha256,
            byteCount: byteCount,
            updatedAt: formatter.string(from: Date()),
            sourceModifiedAt: sourceModifiedAt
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
        targetNotebookIndices: Set<Int>? = nil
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
                targetNotebookIndices: targetNotebookIndices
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
        targetNotebookIndices: Set<Int>? = nil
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
            targetNotebookIndices: targetNotebookIndices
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
        targetNotebookIndices: Set<Int>?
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
                let rawHash = SyncPathSanitizer.sha256Hex(of: rawData)
                if onlyChangedSinceLastUpload,
                   matchesUploaded(fileName: drawingFileName, sha256: rawHash, byteCount: rawData.count) {
                    continue
                }
                guard let drawing = try? PKDrawing(data: rawData), !drawing.strokes.isEmpty else { continue }

                pageFiles.append(LayeredInkFile(fileName: drawingFileName, mimeType: "application/octet-stream", data: rawData))
                let pageBounds = ensurePDFDocument()?.page(at: idx)?.bounds(for: .cropBox)
                if let pngData = renderTransparentInkPNG(drawing: drawing, pageBounds: pageBounds, maxDimension: 1600) {
                    pageFiles.append(LayeredInkFile(fileName: pngFileName, mimeType: "image/png", data: pngData))
                }
            }
        }

        var notebookIndices: [Int] = []
        if hasDraftInk {
            for idx in 0..<notebookCount {
                let rawURL = docDir.appendingPathComponent("notebook_p\(idx).pkdrawing")
                guard fm.fileExists(atPath: rawURL.path),
                      let rawData = coordinatedRead(url: rawURL),
                      !rawData.isEmpty else { continue }
                let nbDrawingName = "\(resolvedBaseName)_notebook_p\(idx).drawing"
                let nbPNGName = "\(resolvedBaseName)_notebook_p\(idx)_ink.png"
                let nbHash = SyncPathSanitizer.sha256Hex(of: rawData)
                notebookIndices.append(idx)

                if let targetNotebookIndices, !targetNotebookIndices.contains(idx) { continue }
                if onlyChangedSinceLastUpload,
                   matchesUploaded(fileName: nbDrawingName, sha256: nbHash, byteCount: rawData.count) {
                    continue
                }
                guard let drawing = try? PKDrawing(data: rawData), !drawing.strokes.isEmpty else { continue }

                pageFiles.append(LayeredInkFile(fileName: nbDrawingName, mimeType: "application/octet-stream", data: rawData))
                if let pngData = renderScratchpadPNG(drawing: drawing, maxDimension: 1600) {
                    pageFiles.append(LayeredInkFile(fileName: nbPNGName, mimeType: "image/png", data: pngData))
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
            schemaVersion: 1,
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

    func loadNotebookDrawing(documentKey: String, pageIndex: Int) -> PKDrawing {
        migrateLegacyMarginDrawingsIfNeeded(documentKey: documentKey)
        let safeIndex = max(0, pageIndex)
        let memKey = cacheKey(kind: "nb", documentKey: documentKey, suffix: "\(safeIndex)")
        if let hit = drawingMemoryCache.object(forKey: memKey) {
            return hit.drawing
        }
        let url = notebookFileURL(documentKey: documentKey, pageIndex: safeIndex)
        guard fileManager.fileExists(atPath: url.path),
              let data = Self.coordinatedRead(url: url),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        drawingMemoryCache.setObject(PKDrawingCacheBox(drawing), forKey: memKey)
        return drawing
    }

    func saveNotebookDrawing(_ drawing: PKDrawing, documentKey: String, pageIndex: Int) {
        let safeIndex = max(0, pageIndex)
        let memKey = cacheKey(kind: "nb", documentKey: documentKey, suffix: "\(safeIndex)")
        let url = notebookFileURL(documentKey: documentKey, pageIndex: safeIndex)
        if drawing.strokes.isEmpty {
            drawingMemoryCache.removeObject(forKey: memKey)
            saveQueue.async {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        drawingMemoryCache.setObject(PKDrawingCacheBox(drawing), forKey: memKey)
        let snapshot = drawing
        saveQueue.async {
            Self.coordinatedAtomicWrite(data: snapshot.dataRepresentation(), to: url)
        }
        if (notebookPageCounts[documentKey] ?? 1) < safeIndex + 1 {
            notebookPageCounts[documentKey] = safeIndex + 1
            schedulePersistMetadata(.notebook)
        }
    }

    // MARK: - Standalone Dot-Grid Scratch Pages

    func scratchFileURL(documentKey: String, scratchID: String) -> URL {
        documentDirectory(for: documentKey).appendingPathComponent("scratch_\(scratchID).pkdrawing")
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
        drawingMemoryCache.removeObject(forKey: cacheKey(kind: "sc", documentKey: documentKey, suffix: id))
        let url = scratchFileURL(documentKey: documentKey, scratchID: id)
        saveQueue.async { try? FileManager.default.removeItem(at: url) }
        scratchIndex[documentKey]?.removeAll { $0.id == id }
        schedulePersistMetadata(.scratch)
    }

    func loadScratchDrawing(documentKey: String, scratchID: String) -> PKDrawing {
        let memKey = cacheKey(kind: "sc", documentKey: documentKey, suffix: scratchID)
        if let hit = drawingMemoryCache.object(forKey: memKey) {
            return hit.drawing
        }
        let url = scratchFileURL(documentKey: documentKey, scratchID: scratchID)
        guard fileManager.fileExists(atPath: url.path),
              let data = Self.coordinatedRead(url: url),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        drawingMemoryCache.setObject(PKDrawingCacheBox(drawing), forKey: memKey)
        return drawing
    }

    func saveScratchDrawing(_ drawing: PKDrawing, documentKey: String, scratchID: String) {
        let memKey = cacheKey(kind: "sc", documentKey: documentKey, suffix: scratchID)
        let url = scratchFileURL(documentKey: documentKey, scratchID: scratchID)
        if drawing.strokes.isEmpty {
            drawingMemoryCache.removeObject(forKey: memKey)
            saveQueue.async { try? FileManager.default.removeItem(at: url) }
            return
        }
        drawingMemoryCache.setObject(PKDrawingCacheBox(drawing), forKey: memKey)
        let snapshot = drawing
        saveQueue.async {
            Self.coordinatedAtomicWrite(data: snapshot.dataRepresentation(), to: url)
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
                       let drawing = try? PKDrawing(data: data),
                       !drawing.strokes.isEmpty {
                        let pngURL = docDir.appendingPathComponent("page-\(pageIndex + 1).png")
                        if let pngData = Self.renderReadablePagePNG(pdfURL: pdfURL, pageIndex: pageIndex, drawing: drawing, maxDimension: 1600) {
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
        drawing: PKDrawing,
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
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))
                cg.saveGState()
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: scale, y: -scale)
                cg.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
                page.draw(with: .cropBox, to: cg)
                cg.restoreGState()

                let inkBounds = drawing.bounds
                if !inkBounds.isEmpty {
                    let inkImg = drawing.image(from: inkBounds, scale: scale)
                    let scaledRect = CGRect(
                        x: inkBounds.origin.x * scale,
                        y: inkBounds.origin.y * scale,
                        width: inkBounds.width * scale,
                        height: inkBounds.height * scale
                    )
                    inkImg.draw(in: scaledRect)
                }
            }
            return img.pngData()
        }
        return renderScratchpadPNG(drawing: drawing, maxDimension: maxDimension)
    }

    private nonisolated static func renderScratchpadPNG(drawing: PKDrawing, maxDimension: CGFloat) -> Data? {
        let padded = drawing.bounds.insetBy(dx: -24, dy: -24)
        guard padded.width > 1, padded.height > 1 else { return nil }
        let scale = min(2.0, maxDimension / max(padded.width, padded.height))
        let size = CGSize(
            width: max(1, (padded.width * scale).rounded()),
            height: max(1, (padded.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let ink = drawing.image(from: padded, scale: scale)
            ink.draw(in: CGRect(origin: .zero, size: size))
        }
        return img.pngData()
    }

    // MARK: - Anchor-Aware PDF Update Realignment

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
        defer { schedulePersistMetadata([.annotations, .fingerprints]) }

        guard let oldFingerprint, oldFingerprint != newFingerprint else {
            return (0, false)
        }
        guard !existingPages.isEmpty, pdfDocument.pageCount > 0 else {
            return (0, true)
        }

        let pageAnchors: [String] = (0..<pdfDocument.pageCount).map { idx in
            Self.normalizeAnchorText(pdfDocument.page(at: idx)?.string ?? "")
        }

        var payloads: [(oldMeta: PageAnnotationMeta, drawing: PKDrawing, targetIndex: Int)] = []
        var usedTargets = Set<Int>()

        for meta in existingPages {
            let drawing = loadDrawing(documentKey: documentKey, pageIndex: meta.pageIndex)
            guard !drawing.strokes.isEmpty else { continue }

            var targetIdx = min(max(0, meta.pageIndex), pdfDocument.pageCount - 1)
            let anchor = meta.normalizedAnchorText
            if anchor.count >= 4 {
                let needle = String(anchor.prefix(24))
                if let matched = pageAnchors.enumerated().first(where: { !usedTargets.contains($0.offset) && $0.element.contains(needle) }) {
                    targetIdx = matched.offset
                }
            }
            if usedTargets.contains(targetIdx),
               let free = (0..<pdfDocument.pageCount).first(where: { !usedTargets.contains($0) }) {
                targetIdx = free
            }
            usedTargets.insert(targetIdx)
            payloads.append((meta, drawing, targetIdx))
        }

        for meta in existingPages {
            drawingMemoryCache.removeObject(forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(meta.pageIndex)"))
            try? fileManager.removeItem(at: drawingFileURL(documentKey: documentKey, pageIndex: meta.pageIndex))
            metadataCache.removeValue(forKey: meta.id)
        }

        var remappedCount = 0
        for item in payloads {
            let url = drawingFileURL(documentKey: documentKey, pageIndex: item.targetIndex)
            Self.coordinatedAtomicWrite(data: item.drawing.dataRepresentation(), to: url)
            drawingMemoryCache.setObject(PKDrawingCacheBox(item.drawing), forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(item.targetIndex)"))
            let newMeta = PageAnnotationMeta(
                documentKey: documentKey,
                pageIndex: item.targetIndex,
                normalizedAnchorText: pageAnchors[item.targetIndex].isEmpty ? item.oldMeta.normalizedAnchorText : pageAnchors[item.targetIndex],
                contentFingerprint: newFingerprint,
                updatedAt: item.oldMeta.updatedAt,
                strokeCount: item.oldMeta.strokeCount
            )
            metadataCache[newMeta.id] = newMeta
            remappedCount += 1
        }
        return (remappedCount, true)
    }

    func shiftAllPages(documentKey: String, delta: Int, pageCount: Int) {
        guard delta != 0, pageCount > 0 else { return }
        let existingPages = metadataCache.values
            .filter { $0.documentKey == documentKey && $0.strokeCount > 0 }
            .sorted { delta > 0 ? $0.pageIndex > $1.pageIndex : $0.pageIndex < $1.pageIndex }

        var snapshots: [(meta: PageAnnotationMeta, drawing: PKDrawing, newIndex: Int)] = []
        for meta in existingPages {
            let newIdx = min(max(0, meta.pageIndex + delta), pageCount - 1)
            let drawing = loadDrawing(documentKey: documentKey, pageIndex: meta.pageIndex)
            if !drawing.strokes.isEmpty {
                snapshots.append((meta, drawing, newIdx))
            }
        }

        for meta in existingPages {
            drawingMemoryCache.removeObject(forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(meta.pageIndex)"))
            try? fileManager.removeItem(at: drawingFileURL(documentKey: documentKey, pageIndex: meta.pageIndex))
            metadataCache.removeValue(forKey: meta.id)
        }

        for snap in snapshots {
            let url = drawingFileURL(documentKey: documentKey, pageIndex: snap.newIndex)
            Self.coordinatedAtomicWrite(data: snap.drawing.dataRepresentation(), to: url)
            drawingMemoryCache.setObject(PKDrawingCacheBox(snap.drawing), forKey: cacheKey(kind: "pdf", documentKey: documentKey, suffix: "\(snap.newIndex)"))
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
        drawingMemoryCache.removeAllObjects()
        cachedPDFHashes.removeAll()
        migratedNotebookKeys.removeAll()

        try? fileManager.removeItem(at: rootDirectory)
        try? fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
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
        return String(condensed.prefix(80)).lowercased()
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

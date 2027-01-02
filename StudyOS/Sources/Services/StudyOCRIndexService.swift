import CoreGraphics
import Foundation
import PDFKit
import UIKit
import Vision

struct StudyOCRWordBox: Codable, Equatable, Sendable {
    let text: String
    /// Normalized bounding box in top-left origin `[0, 1]` coordinates relative to page cropBox.
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var normalizedRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(text: String, normalizedRect rect: CGRect) {
        let clampedX = max(0.0, min(1.0, Double(rect.origin.x.isFinite ? rect.origin.x : 0)))
        let clampedY = max(0.0, min(1.0, Double(rect.origin.y.isFinite ? rect.origin.y : 0)))
        let rawW = Double(rect.size.width.isFinite ? rect.size.width : 0)
        let rawH = Double(rect.size.height.isFinite ? rect.size.height : 0)
        self.text = text
        self.x = clampedX
        self.y = clampedY
        self.width = max(0.0, min(1.0 - clampedX, rawW))
        self.height = max(0.0, min(1.0 - clampedY, rawH))
    }
}

struct StudyOCRSearchHit: Identifiable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case pdf
        case ocr
        case ink
    }

    let id: String
    let pageIndex: Int
    let snippet: String
    let source: Source
    let wordBox: StudyOCRWordBox?
}

/// Hybrid PDF text-layer + on-device Vision OCR indexing service.
/// Runs all Vision work serially on a dedicated utility queue inside `autoreleasepool`
/// to avoid starving Swift's cooperative thread pool or spiking memory.
final class StudyOCRIndexService: @unchecked Sendable {
    static let shared = StudyOCRIndexService()

    private struct PageEntry: Codable, Sendable {
        var pageIndex: Int
        var source: String
        var pdfText: String
        var pdfWords: [StudyOCRWordBox]
        var inkText: String
        var inkWords: [StudyOCRWordBox]
        var updatedAt: TimeInterval
    }

    private struct DocumentIndex: Codable, Sendable {
        var schemaVersion: Int = 1
        var documentKey: String
        var contentFingerprint: String
        var recognizerID: String
        var pages: [String: PageEntry]
    }

    private static let defaultLanguages: [String] = ["zh-Hans", "en-US"]
    private static let maxRenderedPixels: Int = 40_000_000
    private static let maxPDFRenderDimension: CGFloat = 1800.0
    private static let maxInkRenderDimension: CGFloat = 1600.0
    private static let minNativeTextLength: Int = 8
    private static let maxWordBoxesPerPage: Int = 600
    private static let handwritingDebounceSeconds: TimeInterval = 4.0

    private let workerQueue = DispatchQueue(label: "com.studyos.app.ocr-index", qos: .utility)
    private let stateLock = NSLock()
    private var rootDirectoryOverride: URL?
    private var loadedIndices: [String: DocumentIndex] = [:]
    private var pendingInkWorkItems: [String: DispatchWorkItem] = [:]

    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    private init() {}

    // MARK: - Root Directory & Lifecycle

    func updateRootDirectory(_ url: URL) {
        stateLock.lock()
        let changed = rootDirectoryOverride?.standardizedFileURL.path != url.standardizedFileURL.path
        rootDirectoryOverride = url
        if changed {
            loadedIndices.removeAll()
        }
        stateLock.unlock()
    }

    func resetMemoryCache() {
        stateLock.lock()
        loadedIndices.removeAll()
        stateLock.unlock()
    }

    func clearIndex(documentKey: String) {
        let url = indexFileURL(for: documentKey)
        stateLock.lock()
        loadedIndices.removeValue(forKey: documentKey)
        let prefix = "\(documentKey)|"
        for (k, item) in pendingInkWorkItems where k.hasPrefix(prefix) {
            item.cancel()
            pendingInkWorkItems.removeValue(forKey: k)
        }
        stateLock.unlock()
        workerQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
        LocalSearchIndexService.shared.removeDocumentAsync(documentKey: documentKey)
    }

    private func resolvedRootDirectory() -> URL {
        stateLock.lock()
        let override = rootDirectoryOverride
        stateLock.unlock()
        if let override {
            return override
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent(".studyos-ink", isDirectory: true)
    }

    private func indexFileURL(for documentKey: String) -> URL {
        let safeDir = StableKeyBuilder.safeDirectoryName(for: documentKey)
        return resolvedRootDirectory()
            .appendingPathComponent(safeDir, isDirectory: true)
            .appendingPathComponent("ocr_index.json")
    }

    static func currentRecognizerID(languages: [String] = defaultLanguages) -> String {
        let req = VNRecognizeTextRequest()
        return "vision.\(req.revision).\(languages.joined(separator: ","))"
    }

    // MARK: - Cache Lookup & Search

    func cachedPageText(documentKey: String, pageIndex: Int) -> String? {
        guard let index = loadIndex(documentKey: documentKey),
              let entry = index.pages[String(max(0, pageIndex))] else {
            return nil
        }
        let parts = [entry.pdfText, entry.inkText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "\n")
    }

    func search(
        query: String,
        documentKey: String,
        contentFingerprint: String
    ) -> [StudyOCRSearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty,
              let index = loadIndex(documentKey: documentKey) else {
            return []
        }

        let pdfFingerprintValid = contentFingerprint.isEmpty
            || index.contentFingerprint.isEmpty
            || index.contentFingerprint == contentFingerprint

        let loweredNeedle = needle.lowercased()
        var hits: [StudyOCRSearchHit] = []

        let sortedEntries = index.pages.values.sorted { $0.pageIndex < $1.pageIndex }
        for entry in sortedEntries {
            if pdfFingerprintValid,
               !entry.pdfText.isEmpty,
               let range = entry.pdfText.range(of: needle, options: [.caseInsensitive]) {
                let snippet = makeSnippet(in: entry.pdfText, matchRange: range)
                let box = firstMatchingWordBox(in: entry.pdfWords, loweredNeedle: loweredNeedle)
                let src: StudyOCRSearchHit.Source = entry.source == "pdf" ? .pdf : .ocr
                hits.append(
                    StudyOCRSearchHit(
                        id: "\(documentKey)|\(entry.pageIndex)|\(src.rawValue)",
                        pageIndex: entry.pageIndex,
                        snippet: snippet,
                        source: src,
                        wordBox: box
                    )
                )
            }

            if !entry.inkText.isEmpty,
               let range = entry.inkText.range(of: needle, options: [.caseInsensitive]) {
                let snippet = makeSnippet(in: entry.inkText, matchRange: range)
                let box = firstMatchingWordBox(in: entry.inkWords, loweredNeedle: loweredNeedle)
                hits.append(
                    StudyOCRSearchHit(
                        id: "\(documentKey)|\(entry.pageIndex)|ink",
                        pageIndex: entry.pageIndex,
                        snippet: snippet,
                        source: .ink,
                        wordBox: box
                    )
                )
            }
        }

        return hits.sorted { lhs, rhs in
            if lhs.pageIndex != rhs.pageIndex {
                return lhs.pageIndex < rhs.pageIndex
            }
            return lhs.source.rawValue < rhs.source.rawValue
        }
    }

    /// Returns reading-order OCR/PDF text intersecting `normalizedRect` (top-left `[0, 1]`), capped to 600 chars.
    func textSnippet(
        documentKey: String,
        pageIndex: Int,
        intersecting normalizedRect: CGRect
    ) -> String? {
        guard !documentKey.isEmpty,
              let index = loadIndex(documentKey: documentKey),
              let entry = index.pages[String(max(0, pageIndex))] else {
            return nil
        }

        let target = normalizedRect.insetBy(dx: -0.015, dy: -0.015)
        let matchingBoxes = (entry.pdfWords + entry.inkWords).filter { box in
            box.normalizedRect.intersects(target)
        }
        guard !matchingBoxes.isEmpty else { return nil }

        let ordered = matchingBoxes.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) > 0.025 {
                return lhs.y < rhs.y
            }
            return lhs.x < rhs.x
        }
        let joined = ordered
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !joined.isEmpty else { return nil }
        return joined.count > 600 ? String(joined.prefix(600)) : joined
    }

    /// Synchronously recognizes text from an in-memory `StudyInkDocument` (for scratchpad/Feynman recall OCR).
    func recognizeHandwritingText(from inkDocument: StudyInkDocument) -> String {
        guard !inkDocument.strokes.isEmpty else { return "" }
        var indexedDoc = inkDocument
        let inkBounds = indexedDoc.combinedBounds
        guard !inkBounds.isNull, !inkBounds.isEmpty, inkBounds.width > 1, inkBounds.height > 1 else {
            return ""
        }
        let padded = inkBounds.insetBy(dx: -20.0, dy: -20.0)
        guard padded.width > 1, padded.height > 1 else { return "" }
        let longest = max(padded.width, padded.height)
        let scale = min(2.0, Self.maxInkRenderDimension / longest)
        let pixelW = Int((padded.width * scale).rounded())
        let pixelH = Int((padded.height * scale).rounded())
        guard pixelW > 0, pixelH > 0, pixelW * pixelH <= Self.maxRenderedPixels else {
            return ""
        }

        indexedDoc.rebuildIndex()
        guard let image = StudyInkRenderer.renderImage(indexedDoc, bounds: padded, scale: scale, opaqueWhite: true),
              let cgImage = image.cgImage else {
            return ""
        }
        return recognizeText(cgImage: cgImage).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Collects rebuild entries from all `ocr_index.json` files under `rootURL` (for FTS index reconstruction).
    func collectRebuildPages(from rootURL: URL? = nil) -> [LocalSearchRebuildPage] {
        let baseURL = rootURL ?? resolvedRootDirectory()
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: baseURL, includingPropertiesForKeys: nil) else {
            return []
        }

        var pages: [LocalSearchRebuildPage] = []
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "ocr_index.json" {
            guard let data = try? Data(contentsOf: fileURL),
                  let docIndex = try? decoder.decode(DocumentIndex.self, from: data) else {
                continue
            }
            let subject = SubjectTag.infer(from: docIndex.documentKey).shortName
            let title = StableKeyBuilder.normalizeTitle((docIndex.documentKey as NSString).lastPathComponent)
            for entry in docIndex.pages.values {
                let pdfText = entry.pdfText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !pdfText.isEmpty {
                    let src: LocalIndexSource = entry.source == "pdf" ? .pdf : .ocr
                    pages.append(
                        LocalSearchRebuildPage(
                            documentKey: docIndex.documentKey,
                            pageIndex: entry.pageIndex,
                            source: src,
                            subject: subject,
                            title: title,
                            text: pdfText,
                            contentFingerprint: docIndex.contentFingerprint,
                            updatedAt: entry.updatedAt
                        )
                    )
                }
                let inkText = entry.inkText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !inkText.isEmpty {
                    pages.append(
                        LocalSearchRebuildPage(
                            documentKey: docIndex.documentKey,
                            pageIndex: entry.pageIndex,
                            source: .ink,
                            subject: subject,
                            title: title,
                            text: inkText,
                            contentFingerprint: docIndex.contentFingerprint,
                            updatedAt: entry.updatedAt
                        )
                    )
                }
            }
        }
        return pages
    }

    // MARK: - Handwriting Indexing (4.0s Debounced)

    func scheduleHandwritingIndex(
        documentKey: String,
        pageIndex: Int,
        inkDocument: StudyInkDocument,
        contentFingerprint: String = ""
    ) {
        let safePage = max(0, pageIndex)
        let key = "\(documentKey)|\(safePage)"
        guard !inkDocument.strokes.isEmpty else { return }

        stateLock.lock()
        pendingInkWorkItems[key]?.cancel()
        let snapshot = inkDocument
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            self.pendingInkWorkItems.removeValue(forKey: key)
            self.stateLock.unlock()

            autoreleasepool {
                self.runHandwritingOCR(
                    documentKey: documentKey,
                    pageIndex: safePage,
                    inkDocument: snapshot,
                    contentFingerprint: contentFingerprint
                )
            }
        }
        pendingInkWorkItems[key] = workItem
        stateLock.unlock()

        workerQueue.asyncAfter(deadline: .now() + Self.handwritingDebounceSeconds, execute: workItem)
    }

    private func runHandwritingOCR(
        documentKey: String,
        pageIndex: Int,
        inkDocument: StudyInkDocument,
        contentFingerprint: String
    ) {
        guard !inkDocument.strokes.isEmpty else { return }
        var indexedDoc = inkDocument
        let inkBounds = indexedDoc.combinedBounds
        guard !inkBounds.isNull, !inkBounds.isEmpty, inkBounds.width > 1, inkBounds.height > 1 else {
            return
        }

        let padded = inkBounds.insetBy(dx: -20.0, dy: -20.0)
        guard padded.width > 1, padded.height > 1 else { return }
        let longest = max(padded.width, padded.height)
        let scale = min(2.0, Self.maxInkRenderDimension / longest)
        let pixelW = Int((padded.width * scale).rounded())
        let pixelH = Int((padded.height * scale).rounded())
        guard pixelW > 0, pixelH > 0, pixelW * pixelH <= Self.maxRenderedPixels else {
            return
        }

        indexedDoc.rebuildIndex()
        guard let image = StudyInkRenderer.renderImage(indexedDoc, bounds: padded, scale: scale, opaqueWhite: true),
              let cgImage = image.cgImage else {
            return
        }

        let recognized = recognizeText(cgImage: cgImage)
        let now = Date().timeIntervalSince1970
        let recID = Self.currentRecognizerID()

        var docIndex = loadIndex(documentKey: documentKey) ?? DocumentIndex(
            documentKey: documentKey,
            contentFingerprint: contentFingerprint,
            recognizerID: recID,
            pages: [:]
        )
        if !contentFingerprint.isEmpty && docIndex.contentFingerprint.isEmpty {
            docIndex.contentFingerprint = contentFingerprint
        }

        let pageKey = String(pageIndex)
        var entry = docIndex.pages[pageKey] ?? PageEntry(
            pageIndex: pageIndex,
            source: "ocr",
            pdfText: "",
            pdfWords: [],
            inkText: "",
            inkWords: [],
            updatedAt: now
        )
        // Preserve existing PDF/OCR text layer; only update handwriting layer.
        entry.inkText = recognized.text
        entry.inkWords = recognized.words
        entry.updatedAt = now
        docIndex.pages[pageKey] = entry
        saveIndex(docIndex)
        LocalSearchIndexService.shared.upsertPageAsync(
            documentKey: documentKey,
            pageIndex: pageIndex,
            source: .ink,
            subject: SubjectTag.infer(from: documentKey).shortName,
            title: StableKeyBuilder.normalizeTitle((documentKey as NSString).lastPathComponent),
            text: recognized.text,
            contentFingerprint: contentFingerprint,
            updatedAt: now
        )
    }

    // MARK: - PDF / Hybrid Page Indexing

    @discardableResult
    func indexPage(
        sourcePDFURL: URL,
        documentKey: String,
        pageIndex: Int,
        contentFingerprint: String,
        documentTitle: String? = nil,
        subject: String? = nil
    ) async -> String? {
        await withCheckedContinuation { continuation in
            workerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                let text = autoreleasepool {
                    self.indexSinglePageSync(
                        sourcePDFURL: sourcePDFURL,
                        documentKey: documentKey,
                        pageIndex: max(0, pageIndex),
                        contentFingerprint: contentFingerprint,
                        documentTitle: documentTitle,
                        subject: subject
                    )
                }
                continuation.resume(returning: text)
            }
        }
    }

    func indexAllPages(
        sourcePDFURL: URL,
        documentKey: String,
        contentFingerprint: String,
        priorityPageIndex: Int = 0,
        documentTitle: String? = nil,
        subject: String? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async {
        let totalPages = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            workerQueue.async {
                let count = autoreleasepool {
                    Self.readPageCount(from: sourcePDFURL)
                }
                continuation.resume(returning: count)
            }
        }
        guard totalPages > 0 else { return }

        let safePriority = max(0, min(totalPages - 1, priorityPageIndex))
        let order = (0..<totalPages).sorted { a, b in
            let da = abs(a - safePriority)
            let db = abs(b - safePriority)
            return da != db ? da < db : a < b
        }

        let currentRecID = Self.currentRecognizerID()
        let existingIndex = loadIndex(documentKey: documentKey)
        let fingerprintMatches = existingIndex?.contentFingerprint == contentFingerprint
            && existingIndex?.recognizerID == currentRecID

        var completed = 0
        for pageIdx in order {
            if Task.isCancelled { break }
            if fingerprintMatches, existingIndex?.pages[String(pageIdx)] != nil {
                completed += 1
                onProgress?(completed, totalPages)
                continue
            }

            _ = await indexPage(
                sourcePDFURL: sourcePDFURL,
                documentKey: documentKey,
                pageIndex: pageIdx,
                contentFingerprint: contentFingerprint,
                documentTitle: documentTitle,
                subject: subject
            )
            completed += 1
            onProgress?(completed, totalPages)
        }
    }

    private func indexSinglePageSync(
        sourcePDFURL: URL,
        documentKey: String,
        pageIndex: Int,
        contentFingerprint: String,
        documentTitle: String?,
        subject: String?
    ) -> String? {
        let accessed = sourcePDFURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourcePDFURL.stopAccessingSecurityScopedResource() }
        }

        var coordError: NSError?
        var extractedText: String?
        let coordinator = NSFileCoordinator(filePresenter: nil)

        coordinator.coordinate(readingItemAt: sourcePDFURL, options: [], error: &coordError) { coordURL in
            let pdfDoc = PDFDocument(url: coordURL) ?? ((try? Data(contentsOf: coordURL)).flatMap { PDFDocument(data: $0) })
            guard let doc = pdfDoc,
                  pageIndex >= 0,
                  pageIndex < doc.pageCount,
                  let page = doc.page(at: pageIndex) else {
                return
            }

            let rawString = page.string ?? ""
            let nonWhitespaceCount = rawString.unicodeScalars.filter {
                !CharacterSet.whitespacesAndNewlines.contains($0)
            }.count

            let sourceTag: String
            let text: String
            let words: [StudyOCRWordBox]

            if nonWhitespaceCount >= Self.minNativeTextLength {
                sourceTag = "pdf"
                text = rawString
                words = Self.extractPDFWordBoxes(from: page, text: rawString)
            } else if let cgImage = Self.renderPDFPageToCGImage(page, maxDimension: Self.maxPDFRenderDimension) {
                sourceTag = "ocr"
                let ocrResult = self.recognizeText(cgImage: cgImage)
                text = ocrResult.text
                words = ocrResult.words
            } else {
                return
            }

            let recID = Self.currentRecognizerID()
            let now = Date().timeIntervalSince1970
            var docIndex = self.loadIndex(documentKey: documentKey) ?? DocumentIndex(
                documentKey: documentKey,
                contentFingerprint: contentFingerprint,
                recognizerID: recID,
                pages: [:]
            )

            // Reset stale PDF/OCR pages if fingerprint or recognizer changed, preserving handwriting layer.
            if docIndex.contentFingerprint != contentFingerprint || docIndex.recognizerID != recID {
                var preservedInk: [String: PageEntry] = [:]
                for (k, existing) in docIndex.pages where !existing.inkText.isEmpty {
                    preservedInk[k] = PageEntry(
                        pageIndex: existing.pageIndex,
                        source: "ocr",
                        pdfText: "",
                        pdfWords: [],
                        inkText: existing.inkText,
                        inkWords: existing.inkWords,
                        updatedAt: existing.updatedAt
                    )
                }
                docIndex.pages = preservedInk
                docIndex.contentFingerprint = contentFingerprint
                docIndex.recognizerID = recID
            }

            let pageKey = String(pageIndex)
            let existingInkText = docIndex.pages[pageKey]?.inkText ?? ""
            let existingInkWords = docIndex.pages[pageKey]?.inkWords ?? []

            docIndex.pages[pageKey] = PageEntry(
                pageIndex: pageIndex,
                source: sourceTag,
                pdfText: text,
                pdfWords: words,
                inkText: existingInkText,
                inkWords: existingInkWords,
                updatedAt: now
            )
            self.saveIndex(docIndex)
            extractedText = text

            LocalSearchIndexService.shared.upsertPageAsync(
                documentKey: documentKey,
                pageIndex: pageIndex,
                source: sourceTag == "pdf" ? .pdf : .ocr,
                subject: subject ?? SubjectTag.infer(from: documentKey).shortName,
                title: documentTitle ?? StableKeyBuilder.normalizeTitle((documentKey as NSString).lastPathComponent),
                text: text,
                contentFingerprint: contentFingerprint,
                updatedAt: now
            )

            if let documentTitle, !documentTitle.isEmpty {
                let combined = [text, existingInkText]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                if !combined.isEmpty {
                    StudySpotlightIndexer.indexRecognizedPage(
                        documentKey: documentKey,
                        documentTitle: documentTitle,
                        subject: subject ?? "",
                        pageIndex: pageIndex,
                        recognizedText: combined
                    )
                }
            }
        }

        return coordError == nil ? extractedText : nil
    }

    // MARK: - PDF Rendering & Word-Box Extraction

    private static func readPageCount(from url: URL) -> Int {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        var count = 0
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordURL in
            if let doc = PDFDocument(url: coordURL) {
                count = doc.pageCount
            }
        }
        return error == nil ? count : 0
    }

    private static func extractPDFWordBoxes(from page: PDFPage, text: String) -> [StudyOCRWordBox] {
        let cropBounds = page.bounds(for: .cropBox)
        guard cropBounds.width > 0, cropBounds.height > 0 else { return [] }

        let rot = ((page.rotation % 360) + 360) % 360
        let isSwapped = (rot == 90 || rot == 270)
        let displaySize = isSwapped
            ? CGSize(width: cropBounds.height, height: cropBounds.width)
            : cropBounds.size
        guard displaySize.width > 0, displaySize.height > 0 else { return [] }

        let pageTransform = page.transform(for: .cropBox)
        var boxes: [StudyOCRWordBox] = []
        boxes.reserveCapacity(min(128, text.count / 6))

        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords]) { substring, range, _, stop in
            guard let word = substring?.trimmingCharacters(in: .whitespacesAndNewlines), !word.isEmpty else {
                return
            }
            let nsRange = NSRange(range, in: text)
            if let selection = page.selection(for: nsRange) {
                let rawBounds = selection.bounds(for: page)
                if !rawBounds.isNull, !rawBounds.isEmpty {
                    let displayRect = rawBounds.applying(pageTransform)
                    let nx = displayRect.origin.x / displaySize.width
                    let ny = 1.0 - (displayRect.maxY / displaySize.height)
                    let nw = displayRect.size.width / displaySize.width
                    let nh = displayRect.size.height / displaySize.height
                    boxes.append(StudyOCRWordBox(text: word, normalizedRect: CGRect(x: nx, y: ny, width: nw, height: nh)))
                }
            }
            if boxes.count >= Self.maxWordBoxesPerPage {
                stop = true
            }
        }
        return boxes
    }

    private static func renderPDFPageToCGImage(_ page: PDFPage, maxDimension: CGFloat) -> CGImage? {
        let cropBounds = page.bounds(for: .cropBox)
        guard cropBounds.width > 1, cropBounds.height > 1 else { return nil }

        let rot = ((page.rotation % 360) + 360) % 360
        let isSwapped = (rot == 90 || rot == 270)
        let logicalW = isSwapped ? cropBounds.height : cropBounds.width
        let logicalH = isSwapped ? cropBounds.width : cropBounds.height
        let longest = max(logicalW, logicalH)
        guard longest > 1 else { return nil }

        let scale = min(2.0, maxDimension / longest)
        let pixelW = max(1, Int((logicalW * scale).rounded()))
        let pixelH = max(1, Int((logicalH * scale).rounded()))
        guard pixelW * pixelH <= Self.maxRenderedPixels else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let targetRect = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fill(targetRect)

        // Newly created CGContext bitmap already uses PDF bottom-left origin.
        if let cgPage = page.pageRef {
            ctx.saveGState()
            let transform = cgPage.getDrawingTransform(
                .cropBox,
                rect: targetRect,
                rotate: 0,
                preserveAspectRatio: true
            )
            ctx.concatenate(transform)
            ctx.drawPDFPage(cgPage)
            ctx.restoreGState()
        } else {
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)
            if rot == 0 {
                ctx.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
            } else {
                ctx.concatenate(page.transform(for: .cropBox))
            }
            page.draw(with: .cropBox, to: ctx)
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    // MARK: - On-Device Vision OCR

    private func recognizeText(cgImage: CGImage) -> (text: String, words: [StudyOCRWordBox]) {
        if let primary = performVisionOCR(cgImage: cgImage, languages: Self.defaultLanguages, autoDetect: false) {
            return primary
        }
        // Automatic fallback if Chinese language pack fails or throws on simulator/OS.
        if let fallback = performVisionOCR(cgImage: cgImage, languages: ["en-US"], autoDetect: true) {
            return fallback
        }
        return ("", [])
    }

    private func performVisionOCR(
        cgImage: CGImage,
        languages: [String],
        autoDetect: Bool
    ) -> (text: String, words: [StudyOCRWordBox])? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        request.automaticallyDetectsLanguage = autoDetect

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results, !observations.isEmpty else {
            return ("", [])
        }

        var lines: [String] = []
        var words: [StudyOCRWordBox] = []
        lines.reserveCapacity(observations.count)

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let fullLine = top.string
            let lineText = fullLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lineText.isEmpty else { continue }
            lines.append(lineText)

            guard words.count < Self.maxWordBoxesPerPage else { continue }
            let lineTopLeft = Self.visionToTopLeftRect(obs.boundingBox)
            var foundSubword = false
            fullLine.enumerateSubstrings(in: fullLine.startIndex..<fullLine.endIndex, options: [.byWords]) { sub, range, _, stop in
                guard let token = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
                    return
                }
                foundSubword = true
                let rect: CGRect
                if let boxObs = try? top.boundingBox(for: range) {
                    rect = Self.visionToTopLeftRect(boxObs.boundingBox)
                } else {
                    rect = lineTopLeft
                }
                words.append(StudyOCRWordBox(text: token, normalizedRect: rect))
                if words.count >= Self.maxWordBoxesPerPage {
                    stop = true
                }
            }
            if !foundSubword && words.count < Self.maxWordBoxesPerPage {
                words.append(StudyOCRWordBox(text: lineText, normalizedRect: lineTopLeft))
            }
        }

        return (lines.joined(separator: "\n"), words)
    }

    private static func visionToTopLeftRect(_ box: CGRect) -> CGRect {
        CGRect(
            x: box.origin.x,
            y: 1.0 - box.maxY,
            width: box.size.width,
            height: box.size.height
        )
    }

    // MARK: - Snippet & Persistence Helpers

    private func makeSnippet(in text: String, matchRange: Range<String.Index>) -> String {
        let contextRadius = 18
        let startIdx = text.index(matchRange.lowerBound, offsetBy: -contextRadius, limitedBy: text.startIndex) ?? text.startIndex
        let endIdx = text.index(matchRange.upperBound, offsetBy: contextRadius, limitedBy: text.endIndex) ?? text.endIndex
        let raw = text[startIdx..<endIdx]
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let prefix = startIdx > text.startIndex ? "…" : ""
        let suffix = endIdx < text.endIndex ? "…" : ""
        return "\(prefix)\(raw)\(suffix)"
    }

    private func firstMatchingWordBox(in words: [StudyOCRWordBox], loweredNeedle: String) -> StudyOCRWordBox? {
        if let exact = words.first(where: { $0.text.lowercased().contains(loweredNeedle) }) {
            return exact
        }
        let tokens = loweredNeedle.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let firstToken = tokens.first, !firstToken.isEmpty else { return nil }
        return words.first(where: { $0.text.lowercased().contains(firstToken) })
    }

    private func loadIndex(documentKey: String) -> DocumentIndex? {
        stateLock.lock()
        if let hit = loadedIndices[documentKey] {
            stateLock.unlock()
            return hit
        }
        stateLock.unlock()

        let url = indexFileURL(for: documentKey)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        var loadedData: Data?
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordURL in
            loadedData = try? Data(contentsOf: coordURL)
        }

        guard error == nil,
              let data = loadedData,
              let decoded = try? decoder.decode(DocumentIndex.self, from: data) else {
            return nil
        }

        stateLock.lock()
        loadedIndices[documentKey] = decoded
        stateLock.unlock()
        return decoded
    }

    private func saveIndex(_ index: DocumentIndex) {
        stateLock.lock()
        loadedIndices[index.documentKey] = index
        stateLock.unlock()

        let destination = indexFileURL(for: index.documentKey)
        guard let data = try? encoder.encode(index) else { return }

        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: destination, options: .forReplacing, error: &error) { coordURL in
            let tempURL = dir.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
            do {
                try data.write(to: tempURL, options: [.atomic])
                var finalURL: URL
                if fm.fileExists(atPath: coordURL.path) {
                    finalURL = try fm.replaceItemAt(coordURL, withItemAt: tempURL) ?? coordURL
                } else {
                    try fm.moveItem(at: tempURL, to: coordURL)
                    finalURL = coordURL
                }
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? finalURL.setResourceValues(values)
            } catch {
                try? fm.removeItem(at: tempURL)
            }
        }
    }
}

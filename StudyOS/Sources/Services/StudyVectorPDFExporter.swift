import CoreGraphics
import Foundation
import PDFKit
import UIKit

/// Streaming pure-vector PDF exporter that preserves original PDF text/vectors and
/// composites `StudyInkDocument` strokes directly as CoreGraphics vector paths
/// with `.multiply` marker transparency layers.
enum StudyVectorPDFExporter {
    private static let whiteSRGB = CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

    nonisolated static func exportAnnotatedPDF(
        sourcePDFURL: URL,
        outputURL: URL? = nil,
        pageIndices: [Int]? = nil,
        inkProvider: (Int) -> StudyInkDocument?
    ) -> URL? {
        let fm = FileManager.default
        let accessed = sourcePDFURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourcePDFURL.stopAccessingSecurityScopedResource() }
        }

        let tempURL = fm.temporaryDirectory
            .appendingPathComponent("studyos-vector-\(UUID().uuidString).pdf")

        var coordError: NSError?
        var exportedSuccessfully = false
        let coordinator = NSFileCoordinator(filePresenter: nil)

        coordinator.coordinate(readingItemAt: sourcePDFURL, options: [], error: &coordError) { coordURL in
            StudyEInkRenderState.withExportBypass {
                let pdfDocument: PDFDocument?
                if let direct = PDFDocument(url: coordURL) {
                    pdfDocument = direct
                } else if let data = try? Data(contentsOf: coordURL) {
                    pdfDocument = PDFDocument(data: data)
                } else {
                    pdfDocument = nil
                }

                guard let doc = pdfDocument, doc.pageCount > 0 else {
                    return
                }

                let targetIndices: [Int]
                if let requested = pageIndices {
                    var seen = Set<Int>()
                    var filtered: [Int] = []
                    filtered.reserveCapacity(requested.count)
                    for idx in requested where idx >= 0 && idx < doc.pageCount {
                        if seen.insert(idx).inserted {
                            filtered.append(idx)
                        }
                    }
                    targetIndices = filtered
                } else {
                    targetIndices = Array(0..<doc.pageCount)
                }

                guard let firstIndex = targetIndices.first,
                      let firstPage = doc.page(at: firstIndex),
                      let firstRect = logicalPageRect(for: firstPage) else {
                    return
                }

                let renderer = UIGraphicsPDFRenderer(bounds: firstRect)
                do {
                    try renderer.writePDF(to: tempURL) { ctx in
                        for idx in targetIndices {
                            autoreleasepool {
                                guard let page = doc.page(at: idx),
                                      let pageRect = logicalPageRect(for: page) else {
                                    return
                                }

                                ctx.beginPage(withBounds: pageRect, pageInfo: [:])
                                let cg = ctx.cgContext

                                // Opaque white paper backing (pure white, never tinted or grained on export).
                                cg.saveGState()
                                cg.setFillColor(whiteSRGB)
                                cg.fill(pageRect)
                                cg.restoreGState()

                                // Draw original PDF page in pure vector form (PDF bottom-left origin).
                                drawPDFPageVector(page, into: cg, pageRect: pageRect)

                                // Composite vector ink directly in UIKit top-left origin space.
                                if var inkDoc = inkProvider(idx), !inkDoc.strokes.isEmpty {
                                    let queryRect = pageRect.insetBy(dx: -24.0, dy: -24.0)
                                    if inkDoc.spatialGrid.query(rect: queryRect).isEmpty {
                                        inkDoc.rebuildIndex()
                                    }
                                    StudyInkRenderer.draw(
                                        inkDoc,
                                        in: cg,
                                        clipRect: pageRect,
                                        scale: 3.0,
                                        markerBlendMode: .multiply
                                    )
                                }
                            }
                        }
                    }
                    exportedSuccessfully = true
                } catch {
                    exportedSuccessfully = false
                }
            }
        }

        guard coordError == nil,
              exportedSuccessfully,
              let attrs = try? fm.attributesOfItem(atPath: tempURL.path),
              ((attrs[.size] as? NSNumber)?.int64Value ?? 0) > 0 else {
            try? fm.removeItem(at: tempURL)
            return nil
        }

        guard let outputURL else {
            return tempURL
        }

        do {
            let parentDir = outputURL.deletingLastPathComponent()
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: outputURL.path) {
                _ = try fm.replaceItemAt(outputURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: outputURL)
            }
            return outputURL
        } catch {
            try? fm.removeItem(at: tempURL)
            return nil
        }
    }

    nonisolated static func exportSinglePagePDF(
        sourcePDFURL: URL,
        pageIndex: Int,
        inkDocument: StudyInkDocument,
        suggestedTitle: String? = nil
    ) -> URL? {
        guard pageIndex >= 0 else { return nil }

        let rawTitle = (suggestedTitle ?? sourcePDFURL.deletingPathExtension().lastPathComponent)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var baseName = SyncPathSanitizer.sanitizedUploadFilename(from: rawTitle, defaultExtension: "")
        if baseName.lowercased().hasSuffix(".pdf") {
            baseName = String(baseName.dropLast(4))
        }
        baseName = baseName.trimmingCharacters(in: CharacterSet(charactersIn: " ._").union(.whitespacesAndNewlines))
        if baseName.isEmpty || baseName == "annotated" {
            baseName = "page"
        }

        let shortUUID = String(UUID().uuidString.prefix(8).lowercased())
        let fileName = "\(baseName)-P\(pageIndex + 1)-\(shortUUID).pdf"
        let targetURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        return exportAnnotatedPDF(
            sourcePDFURL: sourcePDFURL,
            outputURL: targetURL,
            pageIndices: [pageIndex]
        ) { idx in
            idx == pageIndex ? inkDocument : nil
        }
    }

    // MARK: - Coordinate & Rotation Helpers

    private nonisolated static func normalizedRotation(for page: PDFPage) -> Int {
        ((page.rotation % 360) + 360) % 360
    }

    private nonisolated static func logicalPageRect(for page: PDFPage) -> CGRect? {
        let cropBounds = page.bounds(for: .cropBox)
        guard cropBounds.width > 0, cropBounds.height > 0,
              cropBounds.width.isFinite, cropBounds.height.isFinite else {
            return nil
        }
        let rot = normalizedRotation(for: page)
        let isSwapped = (rot == 90 || rot == 270)
        return CGRect(
            origin: .zero,
            size: isSwapped
                ? CGSize(width: cropBounds.height, height: cropBounds.width)
                : cropBounds.size
        )
    }

    private nonisolated static func drawPDFPageVector(
        _ page: PDFPage,
        into cg: CGContext,
        pageRect: CGRect
    ) {
        cg.saveGState()
        defer { cg.restoreGState() }

        // Flip from UIGraphicsPDFRenderer top-left origin to PDF bottom-left origin.
        cg.translateBy(x: 0, y: pageRect.height)
        cg.scaleBy(x: 1, y: -1)
        cg.clip(to: pageRect)

        if let cgPage = page.pageRef {
            // CoreGraphics getDrawingTransform handles cropBox origin and intrinsic /Rotate cleanly.
            let transform = cgPage.getDrawingTransform(
                .cropBox,
                rect: pageRect,
                rotate: 0,
                preserveAspectRatio: true
            )
            cg.concatenate(transform)
            cg.drawPDFPage(cgPage)
        } else {
            let cropBounds = page.bounds(for: .cropBox)
            let rot = normalizedRotation(for: page)
            if rot == 0 {
                cg.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
            } else {
                cg.concatenate(page.transform(for: .cropBox))
            }
            page.draw(with: .cropBox, to: cg)
        }
    }
}

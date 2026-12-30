#if DEBUG
import CoreGraphics
import Foundation
import PDFKit
@preconcurrency import PencilKit
import UIKit

enum DebugLaunchScenario: String {
    case openSidebar = "--debug-open-sidebar"
    case openSamplePDF = "--debug-open-sample-pdf"
    case openClassroom = "--debug-open-classroom"
    case openDualSamePDF = "--debug-open-dual-pdf"

    static var active: DebugLaunchScenario? {
        let args = Set(ProcessInfo.processInfo.arguments)
        for scenario in [openDualSamePDF, openClassroom, openSamplePDF, openSidebar] {
            if args.contains(scenario.rawValue) {
                return scenario
            }
        }
        return nil
    }

    static var showTopToolbar: Bool {
        ProcessInfo.processInfo.arguments.contains("--debug-show-toolbar")
    }
}

enum StudyOSDebugFixtures {
    static let sampleFileName = "StudyOS_Demo_Handout.pdf"

    static func samplePDFURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("DebugSamples", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent(sampleFileName)
    }

    /// Generates a crisp vector multi-page test PDF with clear black text and a dot-grid writing zone.
    @discardableResult
    static func ensureSamplePDF(at url: URL? = nil) -> URL {
        let targetURL = url ?? samplePDFURL()
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842) // A4 points
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)

        let data = renderer.pdfData { ctx in
            // Page 1: Handout with crisp vector black text + dot grid
            ctx.beginPage()
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(pageRect)

            // Header bar accent
            cg.setFillColor(UIColor(red: 0.12, green: 0.28, blue: 0.54, alpha: 1.0).cgColor)
            cg.fill(CGRect(x: 36, y: 36, width: 523, height: 4))

            drawText("StudyOS · 极简测试讲义", at: CGPoint(x: 36, y: 50), size: 22, weight: .bold, color: .black)
            drawText("高三数学专题：导数单调性与极值点偏移 · 第 1 页 / 共 2 页", at: CGPoint(x: 36, y: 80), size: 12, weight: .regular, color: UIColor(white: 0.35, alpha: 1.0))

            // Subtle divider
            cg.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor)
            cg.setLineWidth(0.75)
            cg.move(to: CGPoint(x: 36, y: 104))
            cg.addLine(to: CGPoint(x: 559, y: 104))
            cg.strokePath()

            // Crisp body text lines (vector fonts)
            drawText("例题 1：已知函数 f(x) = ln x - ax + 1 (a > 0)。", at: CGPoint(x: 36, y: 120), size: 14, weight: .semibold, color: .black)
            drawText("(1) 讨论函数 f(x) 的单调区间与极值；", at: CGPoint(x: 48, y: 148), size: 13, weight: .regular, color: .black)
            drawText("(2) 若 f(x) 有两个不同的零点 x₁, x₂，证明：x₁ · x₂ > e² / a²。", at: CGPoint(x: 48, y: 174), size: 13, weight: .regular, color: .black)

            drawText("关键结论：Highlight Behind Ink 渲染验证区", at: CGPoint(x: 36, y: 214), size: 13, weight: .semibold, color: UIColor(red: 0.12, green: 0.28, blue: 0.54, alpha: 1.0))
            drawText("求导得 f'(x) = 1/x - a = (1 - ax) / x，驻点 x₀ = 1/a。", at: CGPoint(x: 36, y: 242), size: 13, weight: .regular, color: .black)
            drawText("当 0 < x < 1/a 时，f'(x) > 0；当 x > 1/a 时，f'(x) < 0。", at: CGPoint(x: 36, y: 268), size: 13, weight: .regular, color: .black)
            drawText("因此 f(x) 在 (0, 1/a) 单调递增，在 (1/a, +∞) 单调递减。", at: CGPoint(x: 36, y: 294), size: 13, weight: .regular, color: .black)

            // Vector dot-grid handwriting area
            let gridRect = CGRect(x: 36, y: 340, width: 523, height: 456)
            cg.setFillColor(UIColor(white: 0.985, alpha: 1.0).cgColor)
            cg.fill(gridRect)
            cg.setStrokeColor(UIColor(white: 0.86, alpha: 1.0).cgColor)
            cg.setLineWidth(0.75)
            cg.stroke(gridRect)

            drawText("手写演算点阵区（CATiledLayer 矢量笔迹层 · 2x/4x 缩放刀锋清晰）", at: CGPoint(x: 48, y: 350), size: 10, weight: .medium, color: UIColor(white: 0.52, alpha: 1.0))

            cg.setFillColor(UIColor(white: 0.78, alpha: 1.0).cgColor)
            let spacing: CGFloat = 18
            var y = gridRect.minY + 36
            while y < gridRect.maxY - 12 {
                var x = gridRect.minX + 18
                while x < gridRect.maxX - 12 {
                    cg.fillEllipse(in: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8))
                    x += spacing
                }
                y += spacing
            }

            // Page 2: Reading / Question Answering page for same-PDF dual-window verification
            ctx.beginPage()
            let cg2 = ctx.cgContext
            cg2.setFillColor(UIColor.white.cgColor)
            cg2.fill(pageRect)
            cg2.setFillColor(UIColor(red: 0.12, green: 0.28, blue: 0.54, alpha: 1.0).cgColor)
            cg2.fill(CGRect(x: 36, y: 36, width: 523, height: 4))
            drawText("StudyOS · 第 2 页：同卷双窗阅读与答题区", at: CGPoint(x: 36, y: 50), size: 20, weight: .bold, color: .black)
            drawText("左窗锁定第 1 页题干原文 · 右窗独立翻至第 2 页手写做题（双窗 CRDT 实时同步）", at: CGPoint(x: 36, y: 82), size: 12, weight: .regular, color: UIColor(white: 0.35, alpha: 1.0))
            drawText("解答题作答区：请结合左窗例题 1 的单调性结论，写出极值点偏移的对称构造过程。", at: CGPoint(x: 36, y: 122), size: 13, weight: .semibold, color: .black)
            let ansRect = CGRect(x: 36, y: 158, width: 523, height: 638)
            cg2.setFillColor(UIColor(white: 0.985, alpha: 1.0).cgColor)
            cg2.fill(ansRect)
            cg2.setStrokeColor(UIColor(white: 0.86, alpha: 1.0).cgColor)
            cg2.setLineWidth(0.75)
            cg2.stroke(ansRect)
        }

        try? data.write(to: targetURL, options: .atomic)
        return targetURL
    }

    /// Builds a native vector `StudyStroke` from sample points (12 ms sampling cadence).
    /// When `holdEndSeconds > 0`, appends a stationary tail so Draw-and-Hold detection fires.
    static func makeSampleStroke(
        points: [CGPoint],
        color: StudyColorRGBA,
        brush: StudyBrushKind = .fountain,
        width: CGFloat = 2.4,
        holdEndSeconds: TimeInterval = 0.0,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> StudyStroke {
        var studyPoints: [StudyStrokePoint] = points.enumerated().map { index, pt in
            StudyStrokePoint(
                x: Float(pt.x),
                y: Float(pt.y),
                timestamp: TimeInterval(index) * 0.012,
                force: 1.0,
                altitude: Float.pi * 0.5,
                azimuth: 0.0,
                width: Float(width)
            )
        }
        if holdEndSeconds > 0, let last = points.last {
            let baseTime = TimeInterval(points.count) * 0.012
            for step in 1...6 {
                studyPoints.append(
                    StudyStrokePoint(
                        x: Float(last.x + CGFloat(step % 2) * 0.4),
                        y: Float(last.y),
                        timestamp: baseTime + holdEndSeconds * Double(step) / 6.0,
                        force: 1.0,
                        altitude: Float.pi * 0.5,
                        azimuth: 0.0,
                        width: Float(width)
                    )
                )
            }
        }
        return StudyStroke(
            brush: brush,
            color: color,
            baseWidth: Float(width),
            points: studyPoints,
            updatedAt: updatedAt
        )
    }

    /// Creates a rich demonstration `StudyInkDocument` for page 0 of the sample PDF.
    /// Deliberately appends the yellow highlighter AFTER the black pen stroke to prove Highlight Behind Ink.
    static func makeSampleOverlayDocument() -> StudyInkDocument {
        var doc = StudyInkDocument()

        // Crisp black pen note over the conclusion line
        let blackTextLine: [CGPoint] = (0...24).map { i in
            let t = CGFloat(i) / 24.0
            return CGPoint(x: 42 + t * 280, y: 250 + sin(t * .pi * 6) * 2.5)
        }
        doc.append(makeSampleStroke(points: blackTextLine, color: .black, brush: .fountain, width: 2.6))

        // Red underline under x₀ = 1/a
        let redLine = [CGPoint(x: 280, y: 262), CGPoint(x: 342, y: 262)]
        doc.append(makeSampleStroke(points: redLine, color: .red, brush: .ballpoint, width: 2.4))

        // Blue snapped rectangle in dot-grid area
        let rectPts: [CGPoint] = [
            CGPoint(x: 68, y: 400),
            CGPoint(x: 220, y: 400),
            CGPoint(x: 220, y: 490),
            CGPoint(x: 68, y: 490),
            CGPoint(x: 68, y: 400)
        ]
        doc.append(makeSampleStroke(points: rectPts, color: .blue, brush: .ballpoint, width: 2.5))

        // Yellow highlighter stroke appended LAST -> still rendered BELOW black/red/blue ink!
        let highlightPts = [CGPoint(x: 38, y: 248), CGPoint(x: 350, y: 248)]
        doc.append(makeSampleStroke(points: highlightPts, color: .yellowMarker, brush: .marker, width: 18))

        // Black diagonal arrow in dot-grid area
        let shaft = [CGPoint(x: 260, y: 470), CGPoint(x: 390, y: 420)]
        doc.append(makeSampleStroke(points: shaft, color: .black, brush: .fountain, width: 2.5))
        let head = [CGPoint(x: 374, y: 416), CGPoint(x: 390, y: 420), CGPoint(x: 380, y: 433)]
        doc.append(makeSampleStroke(points: head, color: .black, brush: .fountain, width: 2.5))

        return doc
    }

    /// Legacy `PKDrawing` bridge kept for callers that still persist through `DrawingStore.saveDrawing`.
    static func makeSampleOverlayDrawing() -> PKDrawing {
        StudyInkCodec.toPKDrawing(makeSampleOverlayDocument())
    }

    private static func drawText(
        _ text: String,
        at point: CGPoint,
        size: CGFloat,
        weight: UIFont.Weight,
        color: UIColor
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color
        ]
        (text as NSString).draw(at: point, withAttributes: attrs)
    }
}
#endif

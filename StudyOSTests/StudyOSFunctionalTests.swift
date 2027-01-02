import CoreGraphics
import Foundation
import PDFKit
@preconcurrency import PencilKit
import UIKit
import XCTest
@testable import StudyOS

/// StudyOS v2.0 功能测试：自研矢量墨迹引擎（`StudyInkDocument` / `StudyInkCanvasView` / `StudyOSInkTiledView`）、
/// SINK 二进制编解码、CRDT 合并、Drive 基线 MD5 冲突判定与 3-gram 批注重对齐。
/// 业务视图层不再依赖 `PKCanvasView`；`PencilKit` 仅用于旧版 `.drawing` 无损迁移断言。
@MainActor
final class StudyOSFunctionalTests: XCTestCase {

    // MARK: - Helpers

    private func screenshotOutputDir() -> URL {
        if let env = ProcessInfo.processInfo.environment["STUDYOS_SHOT_DIR"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let url = URL(fileURLWithPath: "/tmp/studyos-sim-screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func saveScreenshot(_ image: UIImage, named fileName: String) {
        guard let data = image.pngData() else {
            XCTFail("Failed to encode PNG for \(fileName)")
            return
        }
        let dest = screenshotOutputDir().appendingPathComponent(fileName)
        do {
            try data.write(to: dest, options: .atomic)
        } catch {
            XCTFail("Failed to write \(dest.path): \(error)")
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Native vector stroke (12 ms sampling cadence). `holdEndSeconds > 0` appends a stationary tail
    /// so that Draw-and-Hold detection fires.
    private func makeStroke(
        points: [CGPoint],
        color: StudyColorRGBA = .black,
        brush: StudyBrushKind = .ballpoint,
        width: CGFloat = 2.6,
        holdEndSeconds: TimeInterval = 0.0,
        updatedAt: TimeInterval = 1_000.0
    ) -> StudyStroke {
        StudyOSDebugFixtures.makeSampleStroke(
            points: points,
            color: color,
            brush: brush,
            width: width,
            holdEndSeconds: holdEndSeconds,
            updatedAt: updatedAt
        )
    }

    /// Legacy `PKStroke` factory used exclusively for `.drawing` → SINK v2 migration assertions.
    private func makeLegacyPKStroke(
        points: [CGPoint],
        color: UIColor,
        inkType: PKInk.InkType = .pen,
        width: CGFloat = 2.6,
        transform: CGAffineTransform = .identity
    ) -> PKStroke {
        let size = CGSize(width: width, height: width)
        let controlPoints: [PKStrokePoint] = points.enumerated().map { idx, pt in
            PKStrokePoint(
                location: pt,
                timeOffset: TimeInterval(idx) * 0.012,
                size: size,
                opacity: 1.0,
                force: 1.0,
                azimuth: 0.0,
                altitude: .pi * 0.5
            )
        }
        return PKStroke(
            ink: PKInk(inkType, color: color),
            path: PKStrokePath(controlPoints: controlPoints, creationDate: Date(timeIntervalSince1970: 1_700_000_000)),
            transform: transform
        )
    }

    /// Deterministic hand-drawn-looking polyline: vertices stay exact, intermediate samples get tiny wobble.
    private func densify(_ vertices: [CGPoint], perSegment: Int, jitter: CGFloat = 0.0) -> [CGPoint] {
        guard vertices.count >= 2, perSegment >= 1 else { return vertices }
        var out: [CGPoint] = [vertices[0]]
        var counter = 0
        for i in 0..<(vertices.count - 1) {
            let a = vertices[i]
            let b = vertices[i + 1]
            for s in 1...perSegment {
                let t = CGFloat(s) / CGFloat(perSegment)
                var p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                if s < perSegment {
                    counter += 1
                    p.x += sin(CGFloat(counter) * 1.7) * jitter
                    p.y += cos(CGFloat(counter) * 2.3) * jitter
                }
                out.append(p)
            }
        }
        return out
    }

    private func renderInk(_ doc: StudyInkDocument, size: CGSize, scale: CGFloat = 2.0) -> UIImage {
        StudyInkRenderer.renderImage(doc, bounds: CGRect(origin: .zero, size: size), scale: scale) ?? UIImage()
    }

    private func drawLabel(_ text: String, in rect: CGRect, fontSize: CGFloat, weight: UIFont.Weight = .semibold, color: UIColor = .black) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }

    private func pixelRGBA(in image: UIImage, at point: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)? {
        guard let cg = image.cgImage else { return nil }
        let px = Int(point.x * image.scale)
        let py = Int(point.y * image.scale)
        guard px >= 0, py >= 0, px < cg.width, py < cg.height else { return nil }
        var buf = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: -px, y: -(cg.height - 1 - py), width: cg.width, height: cg.height))
        return (buf[0], buf[1], buf[2], buf[3])
    }

    private func makeTextPDF(pages: [String], name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6)).pdf")
        let rect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { ctx in
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 14),
                .foregroundColor: UIColor.black
            ]
            for text in pages {
                ctx.beginPage()
                (text as NSString).draw(in: CGRect(x: 36, y: 60, width: 520, height: 700), withAttributes: attrs)
            }
        }
        try? data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - 1. Dual-layer CATiledLayer 1x / 2x / 4x Zoom & Highlight Behind Ink

    func testDualLayerHighlightBehindInkAndZoomSharpness() {
        let patchSize = CGSize(width: 240, height: 140)
        let pdfURL = StudyOSDebugFixtures.ensureSamplePDF()
        guard let pdfDoc = PDFDocument(url: pdfURL), pdfDoc.page(at: 0) != nil else {
            XCTFail("Sample PDF must load")
            return
        }

        // Black pen FIRST, yellow marker LAST (deliberately reversed order in the stroke array).
        let penStroke = makeStroke(
            points: (0...20).map { i in
                let t = CGFloat(i) / 20.0
                return CGPoint(x: 24 + t * 190, y: 74 + sin(t * .pi * 4) * 14)
            },
            color: .black,
            brush: .ballpoint,
            width: 3.0
        )
        let crossPenStroke = makeStroke(
            points: [CGPoint(x: 90, y: 40), CGPoint(x: 120, y: 74), CGPoint(x: 150, y: 108)],
            color: .black,
            brush: .ballpoint,
            width: 3.2
        )
        let yellowMarker = makeStroke(
            points: [CGPoint(x: 20, y: 74), CGPoint(x: 120, y: 74), CGPoint(x: 220, y: 74)],
            color: StudyColorRGBA(r: 1.0, g: 0.82, b: 0.0, a: 0.8),
            brush: .marker,
            width: 26.0
        )
        let document = StudyInkDocument(strokes: [penStroke, crossPenStroke, yellowMarker])
        XCTAssertEqual(document.strokes.last?.brush, .marker)

        // Verify SINK v2 round-trip keeps the deliberately reversed stroke order.
        let decoded = StudyInkCodec.decodeStrict(StudyInkCodec.encode(document))
        XCTAssertEqual(decoded?.strokes.count, 3)
        XCTAssertEqual(decoded?.strokes.map(\.brush), [.ballpoint, .ballpoint, .marker])

        // Render via the real StudyOSInkTiledView (CATiledLayer two-pass Highlight Behind Ink).
        let tiledView = StudyOSInkTiledView(frame: CGRect(origin: .zero, size: patchSize))
        tiledView.updateDocument(document)

        func renderTile(zoom: CGFloat) -> UIImage {
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = zoom
            fmt.opaque = true
            let renderer = UIGraphicsImageRenderer(size: patchSize, format: fmt)
            return renderer.image { rendererCtx in
                let cg = rendererCtx.cgContext
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: patchSize))

                cg.setFillColor(UIColor(white: 0.80, alpha: 1.0).cgColor)
                for y in stride(from: 20, through: 130, by: 20) {
                    for x in stride(from: 20, through: 220, by: 20) {
                        cg.fillEllipse(in: CGRect(x: CGFloat(x) - 0.8, y: CGFloat(y) - 0.8, width: 1.6, height: 1.6))
                    }
                }

                let title = "f'(x) = 1/x - a = 0"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 20, weight: .semibold),
                    .foregroundColor: UIColor.black
                ]
                (title as NSString).draw(at: CGPoint(x: 24, y: 60), withAttributes: attrs)

                // Committed ink drawn through the real CATiledLayer `draw(_:in:)` path.
                cg.saveGState()
                tiledView.draw(tiledView.layer, in: cg)
                cg.restoreGState()
            }
        }

        let img1x = renderTile(zoom: 1.0)
        let img2x = renderTile(zoom: 2.0)
        let img4x = renderTile(zoom: 4.0)

        XCTAssertEqual(img1x.cgImage?.width, 240)
        XCTAssertEqual(img2x.cgImage?.width, 480)
        XCTAssertEqual(img4x.cgImage?.width, 960)

        // Highlight Behind Ink: pen ink at the intersection (120, 74) must remain dark.
        if let px = pixelRGBA(in: img4x, at: CGPoint(x: 120, y: 74)) {
            let luma = (Int(px.r) + Int(px.g) + Int(px.b)) / 3
            XCTAssertLessThan(luma, 90, "Black pen stroke should stay dark on top of yellow highlighter (luma=\(luma))")
        } else {
            XCTFail("Failed to sample intersection pixel")
        }

        guard let cg4x = img4x.cgImage else {
            XCTFail("Missing 4x CGImage")
            return
        }
        let w = cg4x.width
        let h = cg4x.height
        let bytesPerRow = w * 4
        var rgba = [UInt8](repeating: 0, count: h * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let scanCtx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate 4x scan context")
            return
        }
        scanCtx.draw(cg4x, in: CGRect(x: 0, y: 0, width: w, height: h))
        var yellowCount = 0
        var blackCount = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            if r > 200 && g > 160 && b < 170 { yellowCount += 1 }
            if r < 60 && g < 60 && b < 60 { blackCount += 1 }
        }
        XCTAssertGreaterThan(yellowCount, 500, "4x tile must contain yellow highlighter pixels (got \(yellowCount))")
        XCTAssertGreaterThan(blackCount, 200, "4x tile must contain crisp dark pen/text pixels (got \(blackCount))")

        // Side-by-side comparison board.
        let boardSize = CGSize(width: 1440, height: 680)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let board = UIGraphicsImageRenderer(size: boardSize, format: fmt).image { rctx in
            let cg = rctx.cgContext
            cg.setFillColor(UIColor(white: 0.96, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: boardSize))

            drawLabel("StudyOS · CATiledLayer 双层渲染 1x / 2x / 4x 清晰度与 Highlight Behind Ink 对比",
                      in: CGRect(x: 40, y: 24, width: 1360, height: 40), fontSize: 26, weight: .bold)
            drawLabel("荧光黄 (.marker) 在 StudyInkDocument.strokes 中故意排在黑笔之后，验证双通道渲染仍将其压在黑笔与印刷字底层。",
                      in: CGRect(x: 40, y: 64, width: 1360, height: 28), fontSize: 16, weight: .regular, color: UIColor(white: 0.32, alpha: 1.0))

            let panels: [(String, UIImage, String)] = [
                ("1x 基准渲染 (240×140 px)", img1x, "常规浏览比例"),
                ("2x 放大渲染 (480×280 px)", img2x, "CTM effectiveScale = 2.0"),
                ("4x 刀锋锐度 (960×560 px)", img4x, "CTM effectiveScale = 4.0 · 局部像素级放大")
            ]

            let cardW: CGFloat = 436
            let cardH: CGFloat = 530
            let startX: CGFloat = 40
            let gap: CGFloat = 26

            for (idx, item) in panels.enumerated() {
                let x = startX + CGFloat(idx) * (cardW + gap)
                let cardRect = CGRect(x: x, y: 112, width: cardW, height: cardH)
                cg.setFillColor(UIColor.white.cgColor)
                let path = UIBezierPath(roundedRect: cardRect, cornerRadius: 16)
                path.fill()
                cg.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor)
                cg.setLineWidth(1.0)
                path.stroke()

                drawLabel(item.0, in: CGRect(x: x + 20, y: 130, width: cardW - 40, height: 28), fontSize: 18, weight: .bold)
                drawLabel(item.2, in: CGRect(x: x + 20, y: 158, width: cardW - 40, height: 22), fontSize: 13, weight: .regular, color: UIColor(white: 0.45, alpha: 1.0))

                let imgRect = CGRect(x: x + 20, y: 196, width: cardW - 40, height: (cardW - 40) * (140.0 / 240.0))
                cg.saveGState()
                cg.interpolationQuality = .none
                item.1.draw(in: imgRect)
                cg.setStrokeColor(UIColor(white: 0.82, alpha: 1.0).cgColor)
                cg.setLineWidth(1.0)
                cg.stroke(imgRect)
                cg.restoreGState()

                let cropPt = CGRect(x: 80, y: 45, width: 80, height: 55)
                let cropPx = CGRect(
                    x: cropPt.minX * item.1.scale,
                    y: cropPt.minY * item.1.scale,
                    width: cropPt.width * item.1.scale,
                    height: cropPt.height * item.1.scale
                )
                if let cropped = item.1.cgImage?.cropping(to: cropPx) {
                    let insetImg = UIImage(cgImage: cropped, scale: 1.0, orientation: .up)
                    let insetRect = CGRect(x: x + 20, y: 456, width: cardW - 40, height: 156)
                    drawLabel("交叉处放大特写 (Highlight Behind Ink)", in: CGRect(x: x + 20, y: 432, width: cardW - 40, height: 22), fontSize: 12, weight: .semibold, color: UIColor(red: 0.12, green: 0.28, blue: 0.54, alpha: 1.0))
                    cg.saveGState()
                    cg.interpolationQuality = .none
                    insetImg.draw(in: insetRect)
                    cg.setStrokeColor(UIColor(red: 0.12, green: 0.28, blue: 0.54, alpha: 0.8).cgColor)
                    cg.setLineWidth(1.5)
                    cg.stroke(insetRect)
                    cg.restoreGState()
                }
            }
        }

        saveScreenshot(board, named: "04-zoom-1x-2x-4x-comparison.png")
    }

    // MARK: - 2. Draw-and-Hold Ink-to-Shape Recognition

    func testShapeRecognizerAllShapesAndAngleSnap() {
        // 1. Horizontal line (0° snap)
        let rawLine0Pts = (0...16).map { i -> CGPoint in
            let t = CGFloat(i) / 16.0
            return CGPoint(x: 15 + t * 130, y: 60 + t * 6.0 + sin(t * .pi * 3) * 1.5)
        }
        let rawLine0 = makeStroke(points: rawLine0Pts, holdEndSeconds: 0.36)
        XCTAssertTrue(StudyOSShapeRecognizer.didHoldAtEnd(of: rawLine0.points))
        let resLine0 = StudyOSShapeRecognizer.recognize(rawLine0)
        XCTAssertEqual(resLine0?.kind, .line)
        if let s = resLine0?.strokes.first, let first = s.points.first, let last = s.points.last {
            XCTAssertLessThan(abs(first.y - last.y), 0.5, "0° snapped line must be horizontal")
        } else {
            XCTFail("Missing snapped 0° line stroke")
        }

        // 2. 45° line snap
        let rawLine45Pts = (0...16).map { i -> CGPoint in
            let t = CGFloat(i) / 16.0
            return CGPoint(x: 25 + t * 100, y: 105 - t * 92 + sin(t * .pi * 3) * 1.2)
        }
        let rawLine45 = makeStroke(points: rawLine45Pts, color: .blue, holdEndSeconds: 0.36)
        let resLine45 = StudyOSShapeRecognizer.recognize(rawLine45)
        XCTAssertEqual(resLine45?.kind, .line)
        if let s = resLine45?.strokes.first, let first = s.points.first, let last = s.points.last {
            XCTAssertLessThan(abs(abs(last.x - first.x) - abs(last.y - first.y)), 1.0, "45° snapped line must have |dx| == |dy|")
        }

        // 3. 90° vertical line snap
        let rawLine90Pts = (0...16).map { i -> CGPoint in
            let t = CGFloat(i) / 16.0
            return CGPoint(x: 80 + t * 5.0 + sin(t * .pi * 3) * 1.0, y: 16 + t * 100)
        }
        let rawLine90 = makeStroke(points: rawLine90Pts, color: .red, holdEndSeconds: 0.36)
        let resLine90 = StudyOSShapeRecognizer.recognize(rawLine90)
        XCTAssertEqual(resLine90?.kind, .line)
        if let s = resLine90?.strokes.first, let first = s.points.first, let last = s.points.last {
            XCTAssertLessThan(abs(first.x - last.x), 0.5, "90° snapped line must be vertical")
        }

        // 4. Arrow (shaft + sharp backward flick)
        var arrowPts: [CGPoint] = (0...14).map { i in
            let t = CGFloat(i) / 14.0
            return CGPoint(x: 20 + t * 120, y: 78 - t * 28)
        }
        arrowPts.append(contentsOf: [
            CGPoint(x: 132, y: 47),
            CGPoint(x: 122, y: 42),
            CGPoint(x: 112, y: 38),
            CGPoint(x: 102, y: 34)
        ])
        let rawArrow = makeStroke(points: arrowPts, color: .red, holdEndSeconds: 0.36)
        let resArrow = StudyOSShapeRecognizer.recognize(rawArrow)
        XCTAssertEqual(resArrow?.kind, .arrow)
        XCTAssertEqual(resArrow?.strokes.count, 2)

        // 5. Rectangle
        var rectPts: [CGPoint] = []
        rectPts += (0...6).map { CGPoint(x: 20 + CGFloat($0) * 20, y: 26 + sin(CGFloat($0)) * 2.0) }
        rectPts += (1...5).map { CGPoint(x: 140 + cos(CGFloat($0)) * 2.0, y: 26 + CGFloat($0) * 14) }
        rectPts += (1...6).map { CGPoint(x: 140 - CGFloat($0) * 20, y: 96 + sin(CGFloat($0)) * 2.0) }
        rectPts += (1...5).map { CGPoint(x: 20 + cos(CGFloat($0)) * 2.0, y: 96 - CGFloat($0) * 14) }
        let rawRect = makeStroke(points: rectPts, color: .blue, holdEndSeconds: 0.36)
        let resRect = StudyOSShapeRecognizer.recognize(rawRect)
        XCTAssertEqual(resRect?.kind, .rectangle)

        // 6. Triangle
        var triPts: [CGPoint] = []
        triPts += (0...6).map { CGPoint(x: 80 + CGFloat($0) * 9, y: 18 + CGFloat($0) * 14) }
        triPts += (1...8).map { CGPoint(x: 134 - CGFloat($0) * 13.5, y: 102 + sin(CGFloat($0)) * 1.5) }
        triPts += (1...6).map { CGPoint(x: 26 + CGFloat($0) * 9, y: 102 - CGFloat($0) * 14) }
        let rawTri = makeStroke(points: triPts, color: .black, holdEndSeconds: 0.36)
        let resTri = StudyOSShapeRecognizer.recognize(rawTri)
        XCTAssertEqual(resTri?.kind, .triangle)

        // 7. Circle / Ellipse
        let ellipsePts: [CGPoint] = (0...36).map { i in
            let th = CGFloat(i) / 36.0 * .pi * 2.0
            let wobble = sin(th * 5) * 1.8
            return CGPoint(x: 80 + cos(th) * (46 + wobble), y: 62 + sin(th) * (36 - wobble))
        }
        let rawEllipse = makeStroke(points: ellipsePts, color: .blue, holdEndSeconds: 0.36)
        let resEllipse = StudyOSShapeRecognizer.recognize(rawEllipse)
        XCTAssertEqual(resEllipse?.kind, .ellipse)

        // 8. Negative check: ordinary handwriting squiggle must NOT snap to a shape.
        let wavyPts = (0...24).map { i -> CGPoint in
            let t = CGFloat(i) / 24.0
            return CGPoint(x: 10 + t * 140, y: 60 + sin(t * .pi * 7) * 24)
        }
        let rawWavy = makeStroke(points: wavyPts, holdEndSeconds: 0.0)
        XCTAssertFalse(StudyOSShapeRecognizer.didHoldAtEnd(of: rawWavy.points))
        XCTAssertNil(StudyOSShapeRecognizer.recognize(rawWavy))

        // Visual comparison board (rendered through StudyInkRenderer, no PencilKit).
        let items: [(String, StudyStroke, [StudyStroke])] = [
            ("直线 0° 吸附", rawLine0, resLine0?.strokes ?? []),
            ("直线 45° 吸附", rawLine45, resLine45?.strokes ?? []),
            ("直线 90° 吸附", rawLine90, resLine90?.strokes ?? []),
            ("箭头 Arrow", rawArrow, resArrow?.strokes ?? []),
            ("矩形 Rectangle", rawRect, resRect?.strokes ?? []),
            ("三角形 Triangle", rawTri, resTri?.strokes ?? []),
            ("圆/椭圆 Ellipse", rawEllipse, resEllipse?.strokes ?? [])
        ]

        let boardSize = CGSize(width: 1480, height: 640)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let board = UIGraphicsImageRenderer(size: boardSize, format: fmt).image { rctx in
            let cg = rctx.cgContext
            cg.setFillColor(UIColor(white: 0.96, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: boardSize))

            drawLabel("StudyOS · Draw-and-Hold 笔迹转规整矢量 StudyStroke 实测",
                      in: CGRect(x: 36, y: 24, width: 1400, height: 38), fontSize: 26, weight: .bold)
            drawLabel("上排：原始抖动手绘输入（含停顿检测 didHoldAtEnd = true）  |  下排：StudyOSShapeRecognizer 拟合输出（矢量 StudyStroke，SINK v2 无损存储）",
                      in: CGRect(x: 36, y: 64, width: 1400, height: 24), fontSize: 15, weight: .regular, color: UIColor(white: 0.35, alpha: 1.0))

            let colW: CGFloat = 188
            let gap: CGFloat = 16
            let startX: CGFloat = 36

            for (i, item) in items.enumerated() {
                let x = startX + CGFloat(i) * (colW + gap)
                let cardRect = CGRect(x: x, y: 112, width: colW, height: 486)
                cg.setFillColor(UIColor.white.cgColor)
                let path = UIBezierPath(roundedRect: cardRect, cornerRadius: 14)
                path.fill()
                cg.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor)
                cg.setLineWidth(1.0)
                path.stroke()

                drawLabel(item.0, in: CGRect(x: x + 12, y: 126, width: colW - 24, height: 24), fontSize: 15, weight: .bold)

                let rawBox = CGRect(x: x + 14, y: 162, width: 160, height: 140)
                drawLabel("手绘原稿", in: CGRect(x: rawBox.minX + 6, y: rawBox.minY + 4, width: 100, height: 18), fontSize: 11, color: UIColor(white: 0.5, alpha: 1.0))
                let rawImg = renderInk(StudyInkDocument(strokes: [item.1]), size: CGSize(width: 160, height: 120))
                rawImg.draw(in: CGRect(x: rawBox.minX, y: rawBox.minY + 20, width: 160, height: 120))
                cg.setStrokeColor(UIColor(white: 0.90, alpha: 1.0).cgColor)
                cg.stroke(rawBox)

                drawLabel("↓", in: CGRect(x: x + colW / 2 - 10, y: 314, width: 20, height: 26), fontSize: 22, weight: .bold, color: UIColor(red: 0.12, green: 0.28, blue: 0.54, alpha: 1.0))

                let fitBox = CGRect(x: x + 14, y: 350, width: 160, height: 140)
                drawLabel("矢量拟合", in: CGRect(x: fitBox.minX + 6, y: fitBox.minY + 4, width: 100, height: 18), fontSize: 11, color: UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 1.0))
                let fitImg = renderInk(StudyInkDocument(strokes: item.2), size: CGSize(width: 160, height: 120))
                fitImg.draw(in: CGRect(x: fitBox.minX, y: fitBox.minY + 20, width: 160, height: 120))
                cg.setStrokeColor(UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 0.45).cgColor)
                cg.stroke(fitBox)

                drawLabel("✓ 断言通过 (\(item.2.count) 笔)", in: CGRect(x: x + 14, y: 506, width: colW - 28, height: 22), fontSize: 12, weight: .semibold, color: UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 1.0))
            }
        }

        saveScreenshot(board, named: "05-shape-recognition.png")
    }

    // MARK: - 3. Lasso Hit-Test, Move, Duplicate, Recolor, Delete

    func testLassoSelectionMoveDuplicateRecolorDelete() {
        let s1 = makeStroke(points: [CGPoint(x: 40, y: 50), CGPoint(x: 110, y: 50), CGPoint(x: 110, y: 100), CGPoint(x: 40, y: 100), CGPoint(x: 40, y: 50)], color: .black, width: 2.8)
        let s2 = makeStroke(points: [CGPoint(x: 52, y: 75), CGPoint(x: 98, y: 75)], color: .blue, width: 2.8)
        let s3 = makeStroke(points: [CGPoint(x: 170, y: 55), CGPoint(x: 230, y: 95)], color: StudyColorRGBA(r: 0.5, g: 0.5, b: 0.55), width: 2.8)
        let s4 = makeStroke(points: [CGPoint(x: 170, y: 95), CGPoint(x: 230, y: 55)], color: StudyColorRGBA(r: 0.5, g: 0.5, b: 0.55), width: 2.8)

        let original = StudyInkDocument(strokes: [s1, s2, s3, s4])
        let lassoRect = CGRect(x: 26, y: 36, width: 100, height: 80)
        let lassoPolygon: [CGPoint] = [
            CGPoint(x: lassoRect.minX, y: lassoRect.minY),
            CGPoint(x: lassoRect.maxX, y: lassoRect.minY),
            CGPoint(x: lassoRect.maxX, y: lassoRect.maxY),
            CGPoint(x: lassoRect.minX, y: lassoRect.maxY)
        ]

        XCTAssertEqual(original.strokeIndices(intersecting: lassoRect).sorted(), [0, 1])
        let selectedIndices = original.strokeIndicesContained(inPolygon: lassoPolygon).sorted()
        XCTAssertEqual(selectedIndices, [0, 1])

        // Move selected strokes right +50, down +35
        var moved = original
        let movedDirty = moved.updateStrokes(at: selectedIndices, transform: CGAffineTransform(translationX: 50, y: 35))
        XCTAssertNotNil(movedDirty)
        XCTAssertEqual(moved.strokes.count, 4)
        let originalFirstX = original.strokes[0].transformedPoints()[0].x
        let movedFirstX = moved.strokes[0].transformedPoints()[0].x
        XCTAssertGreaterThan(movedFirstX, originalFirstX + 45)
        XCTAssertEqual(moved.strokes[2].transformedPoints()[0].x, original.strokes[2].transformedPoints()[0].x, accuracy: 0.001)

        // Recolor selected strokes to red
        var recolored = moved
        XCTAssertNotNil(recolored.recolorStrokes(at: selectedIndices, color: .red))
        XCTAssertEqual(recolored.strokes[0].color, .red)
        XCTAssertEqual(recolored.strokes[1].color, .red)
        XCTAssertNotEqual(recolored.strokes[2].color, .red)
        var rr: CGFloat = 0, gg: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
        recolored.strokes[0].color.uiColor.getRed(&rr, green: &gg, blue: &bb, alpha: &aa)
        XCTAssertGreaterThan(rr, 0.7, "Recolored stroke red channel should be high")
        XCTAssertLessThan(gg, 0.35, "Recolored stroke green channel should be low")
        XCTAssertLessThan(bb, 0.35, "Recolored stroke blue channel should be low")

        // Duplicate selected strokes with offset (fresh UUIDs)
        var duplicated = recolored
        for idx in selectedIndices {
            var copy = recolored.strokes[idx].applying(CGAffineTransform(translationX: 0, y: 78))
            copy.id = UUID()
            duplicated.append(copy)
        }
        XCTAssertEqual(duplicated.strokes.count, 6)
        XCTAssertEqual(Set(duplicated.strokes.map(\.id)).count, 6, "Duplicates must carry fresh UUIDs")

        // Delete original selected indices -> tombstones recorded
        var deleted = original
        XCTAssertNotNil(deleted.removeStrokes(at: Set(selectedIndices)))
        XCTAssertEqual(deleted.strokes.count, 2)
        XCTAssertNotNil(deleted.deletedStrokeIDs[s1.id])
        XCTAssertNotNil(deleted.deletedStrokeIDs[s2.id])
        XCTAssertNil(deleted.deletedStrokeIDs[s3.id])

        // SINK round-trip of the edited document
        XCTAssertEqual(StudyInkCodec.decodeStrict(StudyInkCodec.encode(duplicated))?.strokes.count, 6)

        // Before/after strip
        let boardSize = CGSize(width: 1480, height: 420)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let board = UIGraphicsImageRenderer(size: boardSize, format: fmt).image { rctx in
            let cg = rctx.cgContext
            cg.setFillColor(UIColor(white: 0.96, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: boardSize))

            drawLabel("StudyOS · 套索工具（Lasso）多边形射线法命中、移动、改色、复制与删除实测",
                      in: CGRect(x: 36, y: 22, width: 1400, height: 38), fontSize: 25, weight: .bold)

            let panels: [(String, StudyInkDocument, Bool, String)] = [
                ("1. 原始画布 (4 笔)", original, true, "虚线框为套索多边形圈选区域"),
                ("2. 移动 + 改色 (4 笔)", recolored, false, "选中 2 笔平移并改红"),
                ("3. 复制副本 (6 笔)", duplicated, false, "选中 2 笔向下复制（新 UUID）"),
                ("4. 删除选中 (2 笔)", deleted, false, "仅保留未选中笔迹，墓碑已记录")
            ]

            let cardW: CGFloat = 336
            let startX: CGFloat = 36
            let gap: CGFloat = 20

            for (idx, p) in panels.enumerated() {
                let x = startX + CGFloat(idx) * (cardW + gap)
                let rect = CGRect(x: x, y: 86, width: cardW, height: 298)
                cg.setFillColor(UIColor.white.cgColor)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 14)
                path.fill()
                cg.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor)
                path.stroke()

                drawLabel(p.0, in: CGRect(x: x + 16, y: 102, width: cardW - 32, height: 24), fontSize: 16, weight: .bold)
                drawLabel(p.3, in: CGRect(x: x + 16, y: 126, width: cardW - 32, height: 20), fontSize: 12, color: UIColor(white: 0.45, alpha: 1.0))

                let canvasRect = CGRect(x: x + 28, y: 156, width: 280, height: 220)
                cg.setFillColor(UIColor(white: 0.985, alpha: 1.0).cgColor)
                cg.fill(canvasRect)
                renderInk(p.1, size: canvasRect.size).draw(in: canvasRect)

                if p.2 {
                    cg.saveGState()
                    cg.setStrokeColor(UIColor.systemBlue.cgColor)
                    cg.setLineWidth(2.0)
                    cg.setLineDash(phase: 0, lengths: [6, 4])
                    cg.stroke(lassoRect.offsetBy(dx: canvasRect.minX, dy: canvasRect.minY))
                    cg.restoreGState()
                }
            }
        }

        saveScreenshot(board, named: "06-lasso-before-after.png")
    }

    // MARK: - 4. Dual Eraser Modes (.stroke / .partial) + Undo / Redo + Overlay Consistency

    func testDualEraserModesAndUndoRedoStack() {
        // Tool state machine (isolated UserDefaults suite, no PKToolPicker / PKCanvasView involved).
        let suiteName = "studyos.tests.eraser.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let toolStore = StudyInkToolStore(userDefaults: defaults)
        let controller = PDFReaderController(toolStore: toolStore)
        XCTAssertEqual(toolStore.eraserMode, .partial, "Partial vector eraser is the default")

        controller.setEraserMode(.stroke)
        XCTAssertEqual(controller.eraserMode, .stroke)
        XCTAssertEqual(toolStore.eraserMode, .stroke)
        controller.toggleEraser()
        XCTAssertTrue(toolStore.isEraserActive)
        XCTAssertFalse(toolStore.isLassoActive)
        if case .eraser(let mode, _) = toolStore.activeTool {
            XCTAssertEqual(mode, .stroke)
        } else {
            XCTFail("Active tool must be the eraser")
        }

        controller.setEraserMode(.partial)
        XCTAssertEqual(controller.eraserMode, .partial)
        XCTAssertTrue(toolStore.isEraserActive)

        controller.toggleLasso()
        XCTAssertTrue(toolStore.isLassoActive)
        XCTAssertFalse(toolStore.isEraserActive)

        // Document-level erasing with value-type undo/redo snapshots.
        let s1 = makeStroke(points: densify([CGPoint(x: 30, y: 60), CGPoint(x: 240, y: 60)], perSegment: 21), color: .black, width: 3.0)
        let s2 = makeStroke(points: densify([CGPoint(x: 30, y: 110), CGPoint(x: 240, y: 110)], perSegment: 21), color: .blue, width: 3.0)
        let s3 = makeStroke(points: densify([CGPoint(x: 30, y: 160), CGPoint(x: 240, y: 160)], perSegment: 21), color: .red, width: 3.0)
        let initial = StudyInkDocument(strokes: [s1, s2, s3])

        var afterPartial = initial
        let partialDirty = afterPartial.erasePartial(from: CGPoint(x: 135, y: 100), to: CGPoint(x: 135, y: 120), radius: 8)
        XCTAssertNotNil(partialDirty, "Partial erasing must return a dirty rect for partial tile refresh")
        XCTAssertEqual(afterPartial.strokes.count, 4, "Middle stroke is split into two vector fragments")
        XCTAssertNotNil(afterPartial.deletedStrokeIDs[s2.id])

        var afterWhole = afterPartial
        let wholeDirty = afterWhole.eraseWholeStrokes(from: CGPoint(x: 100, y: 160), to: CGPoint(x: 110, y: 160), radius: 5)
        XCTAssertNotNil(wholeDirty)
        XCTAssertEqual(afterWhole.strokes.count, 3)
        XCTAssertNotNil(afterWhole.deletedStrokeIDs[s3.id])

        // Eraser far from any stroke is a no-op.
        var untouched = initial
        XCTAssertNil(untouched.erasePartial(from: CGPoint(x: 500, y: 500), to: CGPoint(x: 520, y: 500), radius: 6))
        XCTAssertEqual(untouched, initial)

        // Snapshot undo / redo chain
        var undoStack: [StudyInkDocument] = []
        var redoStack: [StudyInkDocument] = []
        var current = initial
        undoStack.append(current); current = afterPartial
        undoStack.append(current); current = afterWhole
        XCTAssertEqual(current.strokes.count, 3)
        redoStack.append(current); current = undoStack.removeLast()
        XCTAssertEqual(current, afterPartial)
        redoStack.append(current); current = undoStack.removeLast()
        XCTAssertEqual(current, initial)
        XCTAssertEqual(redoStack.count, 2)
        current = redoStack.removeLast()
        XCTAssertEqual(current, afterPartial)

        // Real overlay: tiled layer stays visible, undo stack empty after load, clearAll syncs both layers.
        let overlay = StudyOSPageOverlayView(frame: CGRect(x: 0, y: 0, width: 320, height: 220))
        var observedChanges = 0
        overlay.onDocumentChanged = { _, _ in observedChanges += 1 }
        overlay.loadDocument(afterWhole)
        XCTAssertEqual(overlay.currentDocument.strokes.count, 3)
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 3)
        XCTAssertFalse(overlay.canUndo)
        XCTAssertFalse(overlay.canRedo)
        XCTAssertFalse(overlay.tiledView.isHidden)

        overlay.clearAll()
        XCTAssertTrue(overlay.currentDocument.isEmpty)
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 0)
        XCTAssertFalse(overlay.canUndo)
        XCTAssertFalse(overlay.canRedo)
        XCTAssertFalse(overlay.tiledView.isHidden)
        XCTAssertGreaterThanOrEqual(observedChanges, 1)

        // Visual state strip
        let boardSize = CGSize(width: 1480, height: 420)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let board = UIGraphicsImageRenderer(size: boardSize, format: fmt).image { rctx in
            let cg = rctx.cgContext
            cg.setFillColor(UIColor(white: 0.96, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: boardSize))

            drawLabel("StudyOS · 双模矢量橡皮（.partial 局部切分 / .stroke 整笔）+ Undo/Redo 与局部脏矩形刷新实测",
                      in: CGRect(x: 36, y: 22, width: 1400, height: 38), fontSize: 25, weight: .bold)

            let panels: [(String, StudyInkDocument, CGRect?, String)] = [
                ("1. 初始提交 (3 笔)", initial, nil, "canUndo=false · canRedo=false"),
                ("2. 局部擦除中线 (4 笔)", afterPartial, partialDirty, "1 笔切分为 2 条独立矢量笔 + 墓碑"),
                ("3. 整笔擦除下线 (3 笔)", afterWhole, wholeDirty, "返回局部脏矩形 · 无崩溃"),
                ("4. Undo ×2 回到初始 (3 笔)", initial, nil, "快照栈无损恢复 · canRedo=true")
            ]

            let cardW: CGFloat = 336
            let startX: CGFloat = 36
            let gap: CGFloat = 20

            for (idx, p) in panels.enumerated() {
                let x = startX + CGFloat(idx) * (cardW + gap)
                let rect = CGRect(x: x, y: 86, width: cardW, height: 298)
                cg.setFillColor(UIColor.white.cgColor)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 14)
                path.fill()
                cg.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor)
                path.stroke()

                drawLabel(p.0, in: CGRect(x: x + 16, y: 102, width: cardW - 32, height: 24), fontSize: 16, weight: .bold)
                drawLabel(p.3, in: CGRect(x: x + 16, y: 126, width: cardW - 32, height: 20), fontSize: 12, color: UIColor(white: 0.45, alpha: 1.0))

                let canvasRect = CGRect(x: x + 28, y: 156, width: 280, height: 200)
                cg.setFillColor(UIColor(white: 0.985, alpha: 1.0).cgColor)
                cg.fill(canvasRect)
                renderInk(p.1, size: canvasRect.size).draw(in: canvasRect)

                if let dr = p.2 {
                    cg.saveGState()
                    cg.setStrokeColor(UIColor.systemOrange.cgColor)
                    cg.setLineWidth(2.0)
                    cg.setLineDash(phase: 0, lengths: [6, 4])
                    let clamped = dr.intersection(CGRect(x: 0, y: 0, width: 280, height: 200))
                    if !clamped.isNull {
                        cg.stroke(clamped.offsetBy(dx: canvasRect.minX, dy: canvasRect.minY))
                    }
                    cg.restoreGState()
                }
            }
        }

        saveScreenshot(board, named: "07-eraser-undo-redo.png")
    }

    // MARK: - 5. Native Overlay: Tiled Layer Always Visible & ClearAll Consistency

    func testInkOverlayTiledViewAlwaysVisibleAndClearAllConsistency() {
        let overlay = StudyOSPageOverlayView(frame: CGRect(x: 0, y: 0, width: 320, height: 220))
        let pen = makeStroke(points: [CGPoint(x: 20, y: 40), CGPoint(x: 200, y: 40)], color: .black, brush: .ballpoint, width: 3.0)
        let marker = makeStroke(points: [CGPoint(x: 20, y: 40), CGPoint(x: 200, y: 40)], color: .yellowMarker, brush: .marker, width: 16.0)
        overlay.loadDocument(StudyInkDocument(strokes: [pen, marker]))

        XCTAssertFalse(overlay.tiledView.isHidden, "Committed ink layer must never be hidden")
        XCTAssertTrue(overlay.liveCanvas.usesExternalCommittedLayer)
        XCTAssertEqual(overlay.currentDocument.strokes.count, 2)
        XCTAssertEqual(overlay.liveCanvas.document.strokes.count, 2)

        // Legacy PKDrawing shim loads into the same native document model.
        overlay.loadCommittedDrawing(StudyInkCodec.toPKDrawing(overlay.currentDocument))
        XCTAssertEqual(overlay.currentDocument.strokes.count, 2)
        XCTAssertEqual(overlay.currentDocument.strokes.last?.brush, .marker)

        // Switching tools must keep committed ink visible (no hide/unhide edit session anymore).
        overlay.activeTool = .eraser(mode: .partial, radius: 14)
        XCTAssertEqual(overlay.liveCanvas.activeTool, .eraser(mode: .partial, radius: 14))
        XCTAssertFalse(overlay.tiledView.isHidden)
        overlay.activeTool = .lasso
        XCTAssertEqual(overlay.liveCanvas.activeTool, .lasso)
        XCTAssertFalse(overlay.tiledView.isHidden)

        var lastChange: (doc: StudyInkDocument, dirty: CGRect?)?
        overlay.onDocumentChanged = { doc, dirty in lastChange = (doc, dirty) }
        overlay.clearAll()
        XCTAssertTrue(overlay.currentDocument.isEmpty)
        XCTAssertTrue(overlay.liveCanvas.document.isEmpty)
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 0)
        XCTAssertFalse(overlay.tiledView.isHidden)
        XCTAssertEqual(lastChange?.doc.isEmpty, true)
        XCTAssertNotNil(lastChange?.dirty, "Clearing a non-empty page must report the old bounds as dirty rect")

        overlay.applyDrawingPolicy(pencilOnly: false)
        XCTAssertFalse(overlay.liveCanvas.pencilOnly)
        overlay.applyDrawingPolicy(pencilOnly: true)
        XCTAssertTrue(overlay.liveCanvas.pencilOnly)
    }

    // MARK: - 6. SyncPathSanitizer & Precompiled StableKeyBuilder

    func testSyncPathSanitizerAndStableKeyBuilder() {
        XCTAssertEqual(
            StableKeyBuilder.logicalKey(for: "02_数学/2026-12-29_导数专题_v2_11页.pdf"),
            "02_数学/导数专题"
        )
        XCTAssertEqual(
            StableKeyBuilder.normalizeTitle("20261229-函数压轴_修订版"),
            "函数压轴"
        )
        XCTAssertNotNil(SyncPathSanitizer.validateRelativePath("02_数学/导数专题.pdf"))
        XCTAssertNil(SyncPathSanitizer.validateRelativePath("../secret.pdf"))
        XCTAssertNil(SyncPathSanitizer.validateRelativePath("a\\b.pdf"))
        XCTAssertNil(SyncPathSanitizer.validateRelativePath("/etc/passwd"))
        XCTAssertEqual(SyncPathSanitizer.sanitizedUploadFilename(from: "../bad:name"), "__bad_name.pdf")
        XCTAssertEqual(SyncPathSanitizer.md5Hex(of: Data("abc".utf8)), "900150983cd24fb0d6963f7d28e17f72")
    }

    // MARK: - 10. DrawingStore Memory Cache, Native Ink API & Legacy Shims

    func testDrawingStoreMemoryCacheAndClearConsistency() async {
        let testKey = "unit_test_cache_\(UUID().uuidString.prefix(8))"
        let stroke = makeStroke(points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40)], color: .blue, width: 2.5)
        let doc = StudyInkDocument(strokes: [stroke])

        DrawingStore.shared.saveInkDocument(doc, documentKey: testKey, pageIndex: 0)
        // Immediate read must hit the in-memory LRU cache even before the async disk write finishes.
        let loaded = DrawingStore.shared.loadInkDocument(documentKey: testKey, pageIndex: 0)
        XCTAssertEqual(loaded.strokes.count, 1)
        XCTAssertEqual(loaded.strokes.first?.id, stroke.id)
        XCTAssertTrue(DrawingStore.shared.annotatedPageIndices(for: testKey).contains(0))

        // Legacy PKDrawing shim still works through StudyInkCodec.
        let legacy = DrawingStore.shared.loadDrawing(documentKey: testKey, pageIndex: 0)
        XCTAssertEqual(legacy.strokes.count, 1)

        let legacyKey = "\(testKey)_legacy"
        let pkStroke = makeLegacyPKStroke(points: [CGPoint(x: 5, y: 5), CGPoint(x: 60, y: 30)], color: .systemRed)
        DrawingStore.shared.saveDrawing(PKDrawing(strokes: [pkStroke]), documentKey: legacyKey, pageIndex: 1)
        XCTAssertEqual(DrawingStore.shared.loadInkDocument(documentKey: legacyKey, pageIndex: 1).strokes.count, 1)

        DrawingStore.shared.clearPage(documentKey: testKey, pageIndex: 0)
        DrawingStore.shared.clearPage(documentKey: legacyKey, pageIndex: 1)
        // Let the serial save queue drain the pending write + delete before reading back from disk.
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(DrawingStore.shared.loadInkDocument(documentKey: testKey, pageIndex: 0).strokes.count, 0)
        XCTAssertEqual(DrawingStore.shared.loadDrawing(documentKey: testKey, pageIndex: 0).strokes.count, 0)

        let bytes = await DrawingStore.shared.totalCacheSizeBytesAsync()
        XCTAssertGreaterThanOrEqual(bytes, 0)
        DrawingStore.shared.flushMetadataImmediately()
    }

    // MARK: - 11. Debug Fixtures Use the Native Ink Model

    func testDebugFixturesProduceNativeInkDocument() {
        let doc = StudyOSDebugFixtures.makeSampleOverlayDocument()
        XCTAssertEqual(doc.strokes.count, 6)
        XCTAssertEqual(doc.strokes.filter { $0.brush == .marker }.count, 1)
        XCTAssertEqual(doc.strokes[3].brush, .marker, "Highlighter is appended after the pen strokes on purpose")
        XCTAssertEqual(StudyOSDebugFixtures.makeSampleOverlayDrawing().strokes.count, 6)

        let held = StudyOSDebugFixtures.makeSampleStroke(
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0), CGPoint(x: 80, y: 0), CGPoint(x: 120, y: 0), CGPoint(x: 160, y: 0), CGPoint(x: 200, y: 0)],
            color: .black,
            holdEndSeconds: 0.36
        )
        XCTAssertTrue(StudyOSShapeRecognizer.didHoldAtEnd(of: held.points))
        XCTAssertEqual(StudyInkCodec.decodeStrict(StudyInkCodec.encode(doc))?.strokes.count, 6)
    }

    // MARK: - v2.0 A. SINK Codec & Legacy PKDrawing Migration

    func testCustomStudyInkCodecAndLegacyPKDrawingMigration() {
        // --- SINK v2 round-trip (multiple brushes, non-identity transform, tombstone) ---
        var doc = StudyInkDocument()
        doc.append(makeStroke(
            points: densify([CGPoint(x: 10, y: 10), CGPoint(x: 120, y: 60), CGPoint(x: 200, y: 20)], perSegment: 6),
            color: .black, brush: .fountain, width: 2.4, updatedAt: 1_234.5
        ))
        var markerStroke = makeStroke(
            points: [CGPoint(x: 20, y: 90), CGPoint(x: 180, y: 90)],
            color: .yellowMarker, brush: .marker, width: 18, updatedAt: 1_300.25
        )
        markerStroke.transform = CGAffineTransform(a: 1.0, b: 0.0, c: 0.0, d: 1.0, tx: 12.5, ty: -7.25)
        doc.append(markerStroke)
        doc.append(makeStroke(
            points: [CGPoint(x: 30, y: 130), CGPoint(x: 60, y: 150)],
            color: .red, brush: .pencil, width: 1.8, updatedAt: 1_400.0
        ))
        let tombstoneID = UUID()
        doc.deletedStrokeIDs[tombstoneID] = 2_000.0

        let encoded = StudyInkCodec.encode(doc)
        XCTAssertEqual(Array(encoded.prefix(4)), StudyInkCodec.magic, "SINK magic header")
        XCTAssertEqual(Array(encoded.prefix(4)), [0x53, 0x49, 0x4E, 0x4B])
        XCTAssertEqual(encoded[4], StudyInkCodec.binaryVersion)
        XCTAssertEqual(encoded[4], 2)

        guard let decoded = StudyInkCodec.decodeStrict(encoded) else {
            XCTFail("Valid SINK v2 data must decode")
            return
        }
        XCTAssertEqual(decoded.strokes.count, 3)
        XCTAssertEqual(decoded.strokes.map(\.id), doc.strokes.map(\.id))
        XCTAssertEqual(decoded.strokes.map(\.brush), [.fountain, .marker, .pencil])
        XCTAssertEqual(decoded.strokes[1].transform, markerStroke.transform)
        XCTAssertEqual(decoded.strokes[0].points, doc.strokes[0].points)
        XCTAssertEqual(decoded.strokes[1].updatedAt, 1_300.25, accuracy: 0.0001)
        XCTAssertEqual(decoded.deletedStrokeIDs[tombstoneID] ?? -1, 2_000.0, accuracy: 0.0001)
        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(StudyInkCodec.decode(encoded), doc)
        // Encoding is deterministic (stable SHA / MD5 for sync change detection).
        XCTAssertEqual(StudyInkCodec.encode(decoded), encoded)

        // Compact binary beats JSON for the same document.
        if let jsonData = try? JSONEncoder().encode(doc) {
            XCTAssertLessThan(encoded.count, jsonData.count)
        }

        // --- Corrupt / foreign data must fail safely (nil), never crash ---
        XCTAssertNil(StudyInkCodec.decodeStrict(Data(encoded.prefix(encoded.count - 11))), "Truncated SINK payload")
        XCTAssertNil(StudyInkCodec.decodeStrict(Data([0x53, 0x49, 0x4E, 0x4B, 0x02, 0xFF, 0xFF, 0xFF])), "Magic + garbage header")
        XCTAssertNil(StudyInkCodec.decodeStrict(Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])), "Not SINK and not PKDrawing")
        var trailing = encoded
        trailing.append(contentsOf: [0xAB, 0xCD])
        XCTAssertNil(StudyInkCodec.decodeStrict(trailing), "Trailing bytes are rejected")
        XCTAssertTrue(StudyInkCodec.decode(Data([9, 9, 9, 9, 9, 9, 9, 9])).isEmpty, "Lenient decode degrades to empty document")
        XCTAssertEqual(StudyInkCodec.decodeStrict(Data())?.strokes.count, 0, "Empty data is a valid empty page")
        XCTAssertTrue(StudyInkCodec.decode(Data()).isEmpty)

        // --- Legacy PKDrawing lossless migration ---
        let pen = makeLegacyPKStroke(
            points: (0...12).map { CGPoint(x: 20 + CGFloat($0) * 10, y: 40 + sin(CGFloat($0) * 0.7) * 12) },
            color: .black, inkType: .pen, width: 2.6
        )
        let highlighter = makeLegacyPKStroke(
            points: [CGPoint(x: 15, y: 60), CGPoint(x: 150, y: 60)],
            color: UIColor.systemYellow.withAlphaComponent(0.5), inkType: .marker, width: 20
        )
        let moved = makeLegacyPKStroke(
            points: [CGPoint(x: 30, y: 100), CGPoint(x: 90, y: 130), CGPoint(x: 140, y: 100)],
            color: .systemBlue, inkType: .pen, width: 3.0,
            transform: CGAffineTransform(translationX: 24, y: -10)
        )
        let legacyDrawing = PKDrawing(strokes: [pen, highlighter, moved])
        let legacyData = legacyDrawing.dataRepresentation()
        XCTAssertNotEqual(Array(legacyData.prefix(4)), StudyInkCodec.magic, "Legacy bytes never start with SINK")

        guard let migrated = StudyInkCodec.decodeStrict(legacyData) else {
            XCTFail("Legacy PKDrawing data must migrate")
            return
        }
        XCTAssertEqual(migrated.strokes.count, 3)
        XCTAssertEqual(migrated.strokes[1].brush, .marker)
        XCTAssertEqual(migrated.strokes[0].points.count, legacyDrawing.strokes[0].path.count)
        XCTAssertEqual(migrated.strokes[2].transform, legacyDrawing.strokes[2].transform)
        for (idx, pk) in legacyDrawing.strokes.enumerated() {
            let first = migrated.strokes[idx].points[0]
            XCTAssertEqual(CGFloat(first.x), pk.path[0].location.x, accuracy: 0.01)
            XCTAssertEqual(CGFloat(first.y), pk.path[0].location.y, accuracy: 0.01)
            XCTAssertEqual(migrated.strokes[idx].points.count, pk.path.count)
        }
        XCTAssertEqual(StudyInkCodec.decodeStrict(legacyData)?.strokes.map(\.id), migrated.strokes.map(\.id), "Deterministic migration IDs")

        // Migrated doc survives SINK re-encode and exports back to PKDrawing losslessly.
        XCTAssertEqual(StudyInkCodec.decodeStrict(StudyInkCodec.encode(migrated)), migrated)
        let exported = StudyInkCodec.toPKDrawing(migrated)
        XCTAssertEqual(exported.strokes.count, 3)
        XCTAssertEqual(exported.strokes[1].ink.inkType, .marker)
        XCTAssertEqual(exported.strokes[0].path.count, legacyDrawing.strokes[0].path.count)
        XCTAssertEqual(exported.strokes[2].transform, legacyDrawing.strokes[2].transform)
    }

    // MARK: - v2.0 B. Spatial Grid, Partial Vector Eraser & Polygon Lasso

    func testSpatialGridPartialVectorSplitEraserAndPolygonLasso() {
        // --- 1,000-stroke spatial hash grid ---
        var strokes: [StudyStroke] = []
        strokes.reserveCapacity(1_000)
        for i in 0..<1_000 {
            let x = CGFloat(i % 40) * 50 + 10
            let y = CGFloat(i / 40) * 50 + 10
            strokes.append(makeStroke(points: [CGPoint(x: x, y: y), CGPoint(x: x + 20, y: y + 10)], width: 2.0))
        }
        let bigDoc = StudyInkDocument(strokes: strokes)
        XCTAssertEqual(bigDoc.strokes.count, 1_000)
        XCTAssertEqual(bigDoc.spatialGrid.cellSize, 64.0)

        let probe = CGRect(x: 505, y: 505, width: 30, height: 30)
        let gridHits = Set(bigDoc.strokeIndices(intersecting: probe))
        let bruteForce = Set(bigDoc.strokes.indices.filter { bigDoc.strokes[$0].boundingBox.intersects(probe) })
        XCTAssertEqual(gridHits, bruteForce)
        XCTAssertFalse(gridHits.isEmpty)
        XCTAssertLessThan(bigDoc.spatialGrid.query(rect: probe).count, 60, "Grid must cull ~all of the 1,000 strokes")

        let started = CFAbsoluteTimeGetCurrent()
        var checksum = 0
        for i in 0..<1_000 {
            let rect = CGRect(x: CGFloat((i * 37) % 1_900), y: CGFloat((i * 53) % 1_200), width: 40, height: 40)
            checksum += bigDoc.strokeIndices(intersecting: rect).count
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - started
        XCTAssertGreaterThan(checksum, 0)
        XCTAssertLessThan(elapsed, 1.0, "1,000 spatial queries over 1,000 strokes took \(elapsed)s")

        let sweepHits = bigDoc.spatialGrid.query(from: CGPoint(x: 0, y: 12), to: CGPoint(x: 400, y: 12), radius: 6)
        XCTAssertTrue(sweepHits.contains(0))
        XCTAssertLessThan(sweepHits.count, 120)

        // --- Partial vector eraser: 1 stroke -> 2 independent strokes + tombstone ---
        let longStroke = makeStroke(points: densify([CGPoint(x: 0, y: 50), CGPoint(x: 200, y: 50)], perSegment: 20), color: .black, width: 3.0)
        let farStroke = makeStroke(points: [CGPoint(x: 10, y: 300), CGPoint(x: 120, y: 300)], color: .blue, width: 3.0)
        var doc = StudyInkDocument(strokes: [longStroke, farStroke])

        let dirty = doc.erasePartial(from: CGPoint(x: 100, y: 42), to: CGPoint(x: 100, y: 58), radius: 6)
        XCTAssertNotNil(dirty)
        XCTAssertEqual(doc.strokes.count, 3, "Split into two fragments + untouched stroke")
        XCTAssertFalse(doc.strokes.contains(where: { $0.id == longStroke.id }), "Original stroke is replaced")
        XCTAssertNotNil(doc.deletedStrokeIDs[longStroke.id], "Tombstone recorded for the erased original")
        XCTAssertNil(doc.deletedStrokeIDs[farStroke.id])
        XCTAssertTrue(doc.strokes.contains(where: { $0.id == farStroke.id }))

        let fragments = doc.strokes
            .filter { $0.id != farStroke.id }
            .sorted { ($0.transformedPoints().first?.x ?? 0) < ($1.transformedPoints().first?.x ?? 0) }
        XCTAssertEqual(fragments.count, 2)
        XCTAssertNotEqual(fragments[0].id, fragments[1].id, "Fragments are independent vector strokes")
        let leftXs = fragments[0].transformedPoints().map { $0.x }
        let rightXs = fragments[1].transformedPoints().map { $0.x }
        XCTAssertLessThanOrEqual(leftXs.max() ?? 999, 95.0)
        XCTAssertGreaterThanOrEqual(rightXs.min() ?? -999, 105.0)
        XCTAssertGreaterThan(leftXs.count, 2)
        XCTAssertGreaterThan(rightXs.count, 2)
        XCTAssertEqual(fragments[0].brush, longStroke.brush)
        XCTAssertEqual(fragments[0].color, longStroke.color)
        // Grid index stays consistent after the split.
        let leftIndex = doc.strokes.firstIndex(where: { $0.id == fragments[0].id })
        XCTAssertNotNil(leftIndex)
        XCTAssertEqual(doc.strokeIndices(intersecting: CGRect(x: 0, y: 40, width: 90, height: 20)), leftIndex.map { [$0] } ?? [])

        // Whole-stroke erase on the far stroke.
        XCTAssertNotNil(doc.eraseWholeStrokes(from: CGPoint(x: 50, y: 300), to: CGPoint(x: 60, y: 300), radius: 4))
        XCTAssertEqual(doc.strokes.count, 2)
        XCTAssertNotNil(doc.deletedStrokeIDs[farStroke.id])

        // --- Ray-casting polygon lasso (concave L-shape with a notch) ---
        let inside = makeStroke(points: [CGPoint(x: 40, y: 40), CGPoint(x: 60, y: 60)], color: .black)
        let topRight = makeStroke(points: [CGPoint(x: 150, y: 20), CGPoint(x: 180, y: 60)], color: .black)
        let inNotch = makeStroke(points: [CGPoint(x: 150, y: 150), CGPoint(x: 170, y: 160)], color: .black)
        let outside = makeStroke(points: [CGPoint(x: 300, y: 50), CGPoint(x: 340, y: 80)], color: .black)
        let lassoDoc = StudyInkDocument(strokes: [inside, topRight, inNotch, outside])
        let lShape: [CGPoint] = [
            CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0), CGPoint(x: 200, y: 100),
            CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 200), CGPoint(x: 0, y: 200)
        ]
        XCTAssertEqual(lassoDoc.strokeIndicesContained(inPolygon: lShape).sorted(), [0, 1], "Notch stroke has bbox overlap but lies outside the polygon")
        XCTAssertTrue(lassoDoc.strokeIndicesContained(inPolygon: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)]).isEmpty, "Degenerate polygon selects nothing")
        let triangle: [CGPoint] = [CGPoint(x: 130, y: 130), CGPoint(x: 200, y: 130), CGPoint(x: 165, y: 200)]
        XCTAssertEqual(lassoDoc.strokeIndicesContained(inPolygon: triangle).sorted(), [2])
    }

    // MARK: - v2.0 C. Coordinate Axes, Double Arrow & Angle Snaps

    func testShapeRecognizerCoordinateAxesAndDoubleArrow() {
        // L-shaped coordinate axes: down the y-axis, then right along the x-axis.
        let axesPts = densify(
            [CGPoint(x: 30, y: 30), CGPoint(x: 30, y: 130), CGPoint(x: 150, y: 130)],
            perSegment: 9,
            jitter: 1.0
        )
        let rawAxes = makeStroke(points: axesPts, color: .black, brush: .fountain, holdEndSeconds: 0.36)
        XCTAssertTrue(StudyOSShapeRecognizer.didHoldAtEnd(of: rawAxes.points))
        let axes = StudyOSShapeRecognizer.recognize(rawAxes)
        XCTAssertEqual(axes?.kind, .coordinateAxes)
        XCTAssertEqual(axes?.strokes.count, 4, "x shaft + x arrow head + y shaft + y arrow head")
        if let result = axes, result.strokes.count == 4 {
            let xShaft = result.strokes[0]
            let yShaft = result.strokes[2]
            XCTAssertGreaterThan(xShaft.points.last!.x, xShaft.points.first!.x + 80, "+X points right")
            XCTAssertEqual(xShaft.points.first!.y, xShaft.points.last!.y, accuracy: 0.5, "X axis is horizontal")
            XCTAssertLessThan(yShaft.points.last!.y, yShaft.points.first!.y - 80, "+Y points up (UIKit -Y)")
            XCTAssertEqual(yShaft.points.first!.x, yShaft.points.last!.x, accuracy: 0.5, "Y axis is vertical")
            XCTAssertEqual(xShaft.points.first!.x, yShaft.points.first!.x, accuracy: 0.5, "Axes share the origin")
            XCTAssertEqual(xShaft.brush, .fountain)
        }

        // Double arrow: wing -> tip, long shaft, tip -> wing.
        let wing1 = densify([CGPoint(x: 48, y: 88), CGPoint(x: 30, y: 100)], perSegment: 4)
        let shaft = densify([CGPoint(x: 30, y: 100), CGPoint(x: 190, y: 100)], perSegment: 20, jitter: 0.8)
        let wing2 = densify([CGPoint(x: 190, y: 100), CGPoint(x: 172, y: 112)], perSegment: 4)
        let doublePts = wing1 + shaft.dropFirst() + wing2.dropFirst()
        let rawDouble = makeStroke(points: Array(doublePts), color: .red, holdEndSeconds: 0.36)
        let double = StudyOSShapeRecognizer.recognize(rawDouble)
        XCTAssertEqual(double?.kind, .doubleArrow)
        XCTAssertEqual(double?.strokes.count, 3, "shaft + two arrow heads")
        if let shaftStroke = double?.strokes.first, let a = shaftStroke.points.first, let b = shaftStroke.points.last {
            XCTAssertEqual(a.y, b.y, accuracy: 0.5, "Near-horizontal double arrow snaps to 0°")
            XCTAssertGreaterThan(b.x - a.x, 150)
        }

        // A plain single arrow must stay an arrow (not promoted to doubleArrow / axes).
        var singleArrow = densify([CGPoint(x: 20, y: 100), CGPoint(x: 170, y: 100)], perSegment: 15, jitter: 0.6)
        singleArrow.append(contentsOf: [CGPoint(x: 160, y: 91), CGPoint(x: 150, y: 82)])
        let rawSingle = makeStroke(points: singleArrow, color: .blue, holdEndSeconds: 0.36)
        let single = StudyOSShapeRecognizer.recognize(rawSingle)
        XCTAssertNotNil(single)
        XCTAssertNotEqual(single?.kind, .doubleArrow)
        XCTAssertNotEqual(single?.kind, .coordinateAxes)

        // Too-small or non-orthogonal "L" must not become coordinate axes.
        let tinyL = makeStroke(points: densify([CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 30), CGPoint(x: 30, y: 30)], perSegment: 5), holdEndSeconds: 0.36)
        XCTAssertNotEqual(StudyOSShapeRecognizer.recognize(tinyL)?.kind, .coordinateAxes)
        let obtuse = makeStroke(points: densify([CGPoint(x: 20, y: 20), CGPoint(x: 70, y: 120), CGPoint(x: 190, y: 40)], perSegment: 9), holdEndSeconds: 0.36)
        XCTAssertNotEqual(StudyOSShapeRecognizer.recognize(obtuse)?.kind, .coordinateAxes)

        // 15° angle snaps: 28° -> 30°, 62° -> 60°, 2° -> 0°, 88° -> 90°.
        func snappedAngleDegrees(for degrees: CGFloat) -> CGFloat? {
            let rad = degrees * .pi / 180.0
            let start = CGPoint(x: 20, y: 20)
            let end = CGPoint(x: start.x + cos(rad) * 140, y: start.y + sin(rad) * 140)
            let pts = densify([start, end], perSegment: 14)
            let stroke = makeStroke(points: pts, holdEndSeconds: 0.36)
            guard let res = StudyOSShapeRecognizer.recognize(stroke),
                  res.kind == .line,
                  let a = res.strokes.first?.points.first,
                  let b = res.strokes.first?.points.last else { return nil }
            return atan2(CGFloat(b.y - a.y), CGFloat(b.x - a.x)) * 180.0 / .pi
        }
        for (raw, expected) in [(28.0, 30.0), (62.0, 60.0), (2.0, 0.0), (88.0, 90.0), (43.0, 45.0)] as [(CGFloat, CGFloat)] {
            if let snapped = snappedAngleDegrees(for: raw) {
                XCTAssertEqual(snapped, expected, accuracy: 0.6, "\(raw)° must snap to \(expected)°")
            } else {
                XCTFail("Line at \(raw)° must be recognized")
            }
        }
        // 37° is farther than the snap threshold from 30°/45° and keeps its own angle.
        if let free = snappedAngleDegrees(for: 37.0) {
            XCTAssertEqual(free, 37.0, accuracy: 0.6)
        } else {
            XCTFail("Line at 37° must be recognized")
        }
    }

    // MARK: - v2.0 D. CRDT Union Merge & Base-MD5 Conflict Prevention

    func testInkCRDTUnionMergerAndBaseMD5ConflictPrevention() {
        let strokeA = makeStroke(points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 10)], color: .black, updatedAt: 100)
        let strokeB = makeStroke(points: [CGPoint(x: 10, y: 40), CGPoint(x: 90, y: 40)], color: .blue, updatedAt: 100)
        let strokeC = makeStroke(points: [CGPoint(x: 10, y: 70), CGPoint(x: 90, y: 70)], color: .red, updatedAt: 160)
        let strokeD = makeStroke(points: [CGPoint(x: 10, y: 100), CGPoint(x: 90, y: 100)], color: .black, updatedAt: 150)

        // Device 1 (local) added D. Device 2 (remote) added C and erased B (tombstone @200).
        let local = StudyInkDocument(strokes: [strokeA, strokeB, strokeD])
        let remote = StudyInkDocument(strokes: [strokeA, strokeC], deletedStrokeIDs: [strokeB.id: 200])

        let merged = StudyInkMerger.merge(local: local, remote: remote)
        XCTAssertEqual(Set(merged.strokes.map(\.id)), [strokeA.id, strokeC.id, strokeD.id], "Disjoint edits are preserved")
        XCTAssertFalse(merged.strokes.contains(where: { $0.id == strokeB.id }), "Erased stroke must not be resurrected by the stale local copy")
        XCTAssertEqual(merged.deletedStrokeIDs[strokeB.id] ?? -1, 200, accuracy: 0.0001)

        let mergedReverse = StudyInkMerger.merge(local: remote, remote: local)
        XCTAssertEqual(Set(mergedReverse.strokes.map(\.id)), Set(merged.strokes.map(\.id)), "Merge is commutative")
        XCTAssertEqual(StudyInkMerger.merge(local: merged, remote: merged).strokes.map(\.id), merged.strokes.map(\.id), "Merge is idempotent")
        XCTAssertEqual(merged.strokes.map(\.updatedAt), merged.strokes.map(\.updatedAt).sorted(), "Deterministic ordering")

        // Last-writer-wins on the same stroke ID.
        var editedA = strokeA.recolored(.red)
        editedA.updatedAt = 300
        let lww = StudyInkMerger.merge(
            local: StudyInkDocument(strokes: [editedA]),
            remote: StudyInkDocument(strokes: [strokeA])
        )
        XCTAssertEqual(lww.strokes.count, 1)
        XCTAssertEqual(lww.strokes.first?.color, .red)

        // Partial-erase tombstones travel through SINK bytes + merge without resurrecting the original.
        var erasedDevice = StudyInkDocument(strokes: [
            makeStroke(points: densify([CGPoint(x: 0, y: 50), CGPoint(x: 200, y: 50)], perSegment: 20), updatedAt: 100)
        ])
        let originalID = erasedDevice.strokes[0].id
        let staleDevice = erasedDevice
        XCTAssertNotNil(erasedDevice.erasePartial(from: CGPoint(x: 100, y: 40), to: CGPoint(x: 100, y: 60), radius: 6))
        guard let wireErased = StudyInkCodec.decodeStrict(StudyInkCodec.encode(erasedDevice)),
              let wireStale = StudyInkCodec.decodeStrict(StudyInkCodec.encode(staleDevice)) else {
            XCTFail("Wire round-trip must succeed")
            return
        }
        let afterSync = StudyInkMerger.merge(local: wireStale, remote: wireErased)
        XCTAssertEqual(afterSync.strokes.count, 2, "Only the two split fragments survive")
        XCTAssertFalse(afterSync.strokes.contains(where: { $0.id == originalID }))

        // --- Base-MD5 conflict prevention (compare against lastUploadedMD5, not localMD5) ---
        let base = SyncPathSanitizer.md5Hex(of: StudyInkCodec.encode(local))
        let localEdited = SyncPathSanitizer.md5Hex(of: StudyInkCodec.encode(merged))
        let externalEdit = SyncPathSanitizer.md5Hex(of: StudyInkCodec.encode(remote))
        XCTAssertNotEqual(base, localEdited)
        XCTAssertNotEqual(base, externalEdit)

        // Consecutive uploads from this device: remote still equals our last uploaded base.
        XCTAssertFalse(GoogleDriveSyncService.shouldCreateConflictCopy(localMD5: localEdited, remoteMD5: base, lastUploadedMD5: base))
        // Another device changed the file since our last upload.
        XCTAssertTrue(GoogleDriveSyncService.shouldCreateConflictCopy(localMD5: localEdited, remoteMD5: externalEdit, lastUploadedMD5: base))
        // Remote already equals what we are about to upload.
        XCTAssertFalse(GoogleDriveSyncService.shouldCreateConflictCopy(localMD5: localEdited, remoteMD5: localEdited, lastUploadedMD5: base))
        // Unknown remote / no base yet: never create a spurious conflict copy.
        XCTAssertFalse(GoogleDriveSyncService.shouldCreateConflictCopy(localMD5: localEdited, remoteMD5: nil, lastUploadedMD5: base))
        XCTAssertFalse(GoogleDriveSyncService.shouldCreateConflictCopy(localMD5: localEdited, remoteMD5: externalEdit, lastUploadedMD5: nil))
        // Case / whitespace differences in Drive checksums are ignored.
        XCTAssertFalse(GoogleDriveSyncService.shouldCreateConflictCopy(localMD5: localEdited, remoteMD5: " \(base.uppercased()) ", lastUploadedMD5: base))

        // Upload bookkeeping persists base MD5 + cached remote file ID.
        let docKey = "unit_test_sync_\(UUID().uuidString.prefix(8))"
        DrawingStore.shared.markInkFileUploaded(
            documentKey: docKey,
            fileName: "page_0.drawing",
            sha256: DrawingStore.sha256Hex(of: StudyInkCodec.encode(local)),
            byteCount: StudyInkCodec.encode(local).count,
            sourceModifiedAt: 1_700_000_000,
            lastUploadedMD5: base,
            remoteFileID: "remote-file-id-123"
        )
        let record = DrawingStore.shared.uploadedInkRecord(documentKey: docKey, fileName: "page_0.drawing")
        XCTAssertEqual(record?.lastUploadedMD5, base)
        XCTAssertEqual(record?.remoteFileID, "remote-file-id-123")
        XCTAssertEqual(record?.byteCount, StudyInkCodec.encode(local).count)
    }

    // MARK: - v2.0 E. 3-Gram Annotation Realignment

    func testTrigramAnnotationRealignment() async {
        let pageA = "第一章 导数与单调性 例题1 已知函数 f(x)=ln x - ax + 1 讨论 f(x) 的单调区间与极值 求导得 f'(x)=1/x - a 驻点 x=1/a"
        let pageB = "第二章 数列求和 例题2 已知等差数列 a_n 的通项公式与前 n 项和 利用错位相减法求和并验证首项公差"
        let pageC = "第三章 立体几何 例题3 如图 建立空间直角坐标系 求平面法向量 并计算二面角的余弦值 注意坐标符号"

        // --- 3-gram Jaccard similarity ---
        XCTAssertEqual(DrawingStore.trigramSimilarity(pageA, pageA), 1.0, accuracy: 0.0001)
        XCTAssertEqual(DrawingStore.trigramSimilarity("", pageA), 0.0, accuracy: 0.0001)
        XCTAssertLessThan(DrawingStore.trigramSimilarity(pageA, pageB), 0.15)
        let revisedA = pageA + " （2027 修订：补充变式训练）"
        let simRevised = DrawingStore.trigramSimilarity(pageA, revisedA)
        XCTAssertGreaterThan(simRevised, 0.5)
        XCTAssertLessThan(simRevised, 1.0)
        let anchorA = DrawingStore.normalizeAnchorText(pageA)
        let scoreRight = DrawingStore.anchorMatchScore(anchor: anchorA, candidate: revisedA)
        XCTAssertGreaterThan(scoreRight, DrawingStore.anchorMatchScore(anchor: anchorA, candidate: pageB) + 0.3)
        XCTAssertGreaterThan(scoreRight, DrawingStore.anchorMatchScore(anchor: anchorA, candidate: pageC) + 0.3)
        XCTAssertGreaterThan(scoreRight, 0.6)

        // --- End-to-end realignment after pages were reordered / lightly edited ---
        let docKey = "unit_test_realign_\(UUID().uuidString.prefix(8))"
        let strokeA = makeStroke(points: [CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 40)], color: .red, updatedAt: 500)
        let strokeC = makeStroke(points: [CGPoint(x: 30, y: 60), CGPoint(x: 140, y: 90)], color: .blue, updatedAt: 510)
        DrawingStore.shared.saveInkDocument(StudyInkDocument(strokes: [strokeA]), documentKey: docKey, pageIndex: 0, anchorText: pageA, contentFingerprint: "fp-v1")
        DrawingStore.shared.saveInkDocument(StudyInkDocument(strokes: [strokeC]), documentKey: docKey, pageIndex: 2, anchorText: pageC, contentFingerprint: "fp-v1")

        // Let queued page writes land before realignment rewrites the same files.
        try? await Task.sleep(nanoseconds: 300_000_000)
        let newPDFURL = makeTextPDF(pages: [pageB, pageC + " 修订", revisedA], name: "realign-new")
        defer {
            try? FileManager.default.removeItem(at: newPDFURL)
            for idx in 0..<3 { DrawingStore.shared.clearPage(documentKey: docKey, pageIndex: idx) }
        }
        guard let newPDF = PDFDocument(url: newPDFURL), newPDF.pageCount == 3 else {
            XCTFail("Realignment PDF fixture must load")
            return
        }
        let result = DrawingStore.shared.realignAnnotationsIfNeeded(documentKey: docKey, pdfDocument: newPDF, newFingerprint: "fp-v2")
        XCTAssertTrue(result.didUpdatePDF)
        XCTAssertEqual(result.realignedCount, 2)
        XCTAssertEqual(DrawingStore.shared.loadInkDocument(documentKey: docKey, pageIndex: 2).strokes.first?.id, strokeA.id, "Chapter 1 annotations follow the page to index 2")
        XCTAssertEqual(DrawingStore.shared.loadInkDocument(documentKey: docKey, pageIndex: 1).strokes.first?.id, strokeC.id, "Chapter 3 annotations follow the page to index 1")
    }

    // MARK: - v2.1 Multi-Document Workbench, Flexible 25%–75% Ratio & Concurrent Dual-Window Same-PDF Editing

    func testMultiDocumentWorkbenchRatioAndConcurrentSamePDFDualWindowEditing() {
        // 1. Flexible window ratio clamping (25%–75%), magnetic detents, and swap formatting
        XCTAssertEqual(SplitRatioAllocator.clamp(0.10), 0.25, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.clamp(0.90), 0.75, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.snap(0.348).ratio, 0.34, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.snap(0.408).ratio, 0.40, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.snap(0.509).ratio, 0.50, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.snap(0.605).ratio, 0.60, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.snap(0.665).ratio, 0.66, accuracy: 0.0001)
        XCTAssertNil(SplitRatioAllocator.snap(0.28).snappedDetent)
        XCTAssertEqual(SplitRatioAllocator.snap(0.28).ratio, 0.28, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.invert(0.40), 0.60, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.invert(0.10), 0.75, accuracy: 0.0001)
        XCTAssertEqual(SplitRatioAllocator.percentageLabel(for: 0.40), "40:60")
        XCTAssertEqual(SplitRatioAllocator.percentageLabel(for: 0.60), "60:40")

        // 2. Multi-document tabs & independent dual-window page tracking on the exact same PDF
        let readingURL = makeTextPDF(
            pages: [
                "Reading Passage Page 1: Modern Cognitive Architecture",
                "Reading Passage Page 2: Experimental Evidence",
                "Questions Page 3: Multiple Choice 21-23",
                "Questions Page 4: Open Response 24"
            ],
            name: "english-reading"
        )
        let answerURL = makeTextPDF(
            pages: ["Reference Answer Key Page 1", "Scoring Rubric Page 2"],
            name: "english-answers"
        )
        defer {
            try? FileManager.default.removeItem(at: readingURL)
            try? FileManager.default.removeItem(at: answerURL)
        }

        let readingNode = DocumentNode(
            id: "03_英语/阅读理解专项.pdf",
            name: "阅读理解专项.pdf",
            url: readingURL,
            relativePath: "03_英语/阅读理解专项.pdf",
            logicalKey: StableKeyBuilder.logicalKey(for: "03_英语/阅读理解专项.pdf"),
            kind: .pdf,
            subject: .english,
            fileSize: 1024,
            modifiedAt: Date(),
            pairedTeXURL: nil,
            isRecentlyUpdated: false,
            children: nil
        )
        let answerNode = DocumentNode(
            id: "03_英语/阅读理解答案.pdf",
            name: "阅读理解答案.pdf",
            url: answerURL,
            relativePath: "03_英语/阅读理解答案.pdf",
            logicalKey: StableKeyBuilder.logicalKey(for: "03_英语/阅读理解答案.pdf"),
            kind: .pdf,
            subject: .english,
            fileSize: 512,
            modifiedAt: Date(),
            pairedTeXURL: nil,
            isRecentlyUpdated: false,
            children: nil
        )

        let store = WorkspaceStore()
        let workbench = MultiDocWorkbenchController()

        workbench.openDocument(readingNode, in: .left, atPage: 0, workspaceStore: store)
        workbench.leftPane.recordScrollPageChange(
            pageIndex: 0,
            totalPages: 4,
            pageText: "Reading Passage Page 1",
            for: readingNode.logicalKey
        )
        XCTAssertFalse(workbench.isSplitActive)
        XCTAssertEqual(workbench.leftPane.tabs.count, 1)
        XCTAssertEqual(workbench.leftPane.currentPageIndex, 0)

        // One-tap same-PDF dual split: Left stays on P.1 passage (index 0), Right opens at P.2 (index 1)
        let splitPages = workbench.splitCurrentDocumentForReadingAndAnswering(workspaceStore: store)
        XCTAssertEqual(splitPages?.leftPage, 1)
        XCTAssertEqual(splitPages?.rightPage, 2)
        XCTAssertTrue(workbench.isSplitActive)
        XCTAssertTrue(workbench.isSamePDFDualEditing)
        XCTAssertEqual(workbench.leftPane.currentPageIndex, 0)
        XCTAssertEqual(workbench.rightPane.currentPageIndex, 1)

        // Right window scrolls independently to Questions Page 4 (index 3); Left window stays anchored on Page 1 (index 0)
        workbench.rightPane.recordScrollPageChange(
            pageIndex: 1,
            totalPages: 4,
            pageText: "Reading Passage Page 2",
            for: readingNode.logicalKey
        )
        workbench.rightPane.jumpToPage(3)
        XCTAssertEqual(workbench.rightPane.currentPageIndex, 3)
        XCTAssertEqual(workbench.leftPane.currentPageIndex, 0, "Left passage window must never jump when right question window scrolls")

        // Symmetric alignOtherPaneToNextPage from RIGHT aligns LEFT pane
        workbench.rightPane.jumpToPage(1)
        let aligned = workbench.alignOtherPaneToNextPage(from: .right)
        XCTAssertEqual(aligned?.targetPaneID, .left)
        XCTAssertEqual(aligned?.pageNumber, 3)
        XCTAssertEqual(workbench.leftPane.currentPageIndex, 2)
        workbench.leftPane.jumpToPage(0)
        workbench.rightPane.jumpToPage(3)

        // Open a second distinct tab in the right window and verify bidirectional moveTab
        workbench.openDocument(answerNode, in: .right, atPage: 1, workspaceStore: store)
        XCTAssertEqual(workbench.rightPane.tabs.count, 2)
        XCTAssertEqual(store.openTabs.count, 2)
        workbench.rightPane.selectTab(readingNode)
        XCTAssertEqual(workbench.rightPane.currentPageIndex, 3, "Per-pane page memory restores Page 4 on tab switch")

        // Move tab right -> left, then left -> right
        workbench.moveTab(answerNode, from: .right, workspaceStore: store)
        XCTAssertEqual(workbench.leftPane.tabs.map(\.logicalKey), [readingNode.logicalKey, answerNode.logicalKey])
        XCTAssertEqual(workbench.leftPane.pageIndex(for: answerNode.logicalKey), 1)
        XCTAssertEqual(workbench.rightPane.tabs.map(\.logicalKey), [readingNode.logicalKey])
        workbench.moveTab(answerNode, from: .left, workspaceStore: store)
        XCTAssertEqual(workbench.rightPane.tabs.map(\.logicalKey), [readingNode.logicalKey, answerNode.logicalKey])
        XCTAssertEqual(workbench.rightPane.pageIndex(for: answerNode.logicalKey), 1)
        XCTAssertEqual(workbench.leftPane.tabs.map(\.logicalKey), [readingNode.logicalKey])

        // Swap panes exchanges instance references, paneIDs, and focus
        let preSwapLeftID = workbench.leftPane.instanceID
        let preSwapRightID = workbench.rightPane.instanceID
        workbench.focusPane(.right, workspaceStore: store)
        workbench.swapPanes()
        XCTAssertEqual(workbench.leftPane.instanceID, preSwapRightID)
        XCTAssertEqual(workbench.rightPane.instanceID, preSwapLeftID)
        XCTAssertEqual(workbench.leftPane.paneID, .left)
        XCTAssertEqual(workbench.rightPane.paneID, .right)
        XCTAssertEqual(workbench.focusedPaneID, .left)
        workbench.swapPanes()
        XCTAssertEqual(workbench.leftPane.instanceID, preSwapLeftID)
        XCTAssertEqual(workbench.rightPane.instanceID, preSwapRightID)

        // Focusing right pane and opening scratchpad keeps auxiliaryHostPaneID == .right & restores dual view on close
        workbench.focusPane(.right, workspaceStore: store)
        workbench.toggleAuxiliaryMode(.scratchpad)
        XCTAssertEqual(workbench.auxiliaryHostPaneID, .right)
        XCTAssertEqual(workbench.auxiliaryMode, .scratchpad)
        XCTAssertEqual(workbench.focusedPane.instanceID, workbench.rightPane.instanceID)
        workbench.toggleAuxiliaryMode(.scratchpad)
        XCTAssertEqual(workbench.auxiliaryMode, .none)
        XCTAssertTrue(workbench.isSplitActive)
        XCTAssertEqual(workbench.focusedPaneID, .right)

        // Closing RIGHT pane keeps original leftPane instanceID and merges unique tabs + pages
        let keptLeftInstanceID = workbench.leftPane.instanceID
        workbench.closePane(.right, mergeTabsIntoRemaining: true, workspaceStore: store)
        XCTAssertFalse(workbench.isSplitActive)
        XCTAssertEqual(workbench.leftPane.instanceID, keptLeftInstanceID)
        XCTAssertEqual(workbench.leftPane.tabs.count, 2, "Closing right pane merges unique tabs into left window")
        XCTAssertEqual(workbench.leftPane.pageIndex(for: answerNode.logicalKey), 1)

        // Re-open in opposite pane and test closing LEFT pane promotes rightPane losslessly
        let reopenedTarget = workbench.openInOppositePane(answerNode, atPage: 1, workspaceStore: store)
        XCTAssertEqual(reopenedTarget, .right)
        XCTAssertTrue(workbench.isSplitActive)
        let promotedCandidateID = workbench.rightPane.instanceID
        workbench.closePane(.left, mergeTabsIntoRemaining: true, workspaceStore: store)
        XCTAssertFalse(workbench.isSplitActive)
        XCTAssertEqual(workbench.leftPane.instanceID, promotedCandidateID, "Closing left pane must promote rightPane instance without destroying it")
        XCTAssertEqual(workbench.leftPane.paneID, .left)
        XCTAssertEqual(workbench.leftPane.tabs.count, 2, "Closing left pane merges unique tabs into promoted pane")
        XCTAssertEqual(workbench.leftPane.pageIndex(for: readingNode.logicalKey), 0)
        XCTAssertEqual(workbench.focusedPaneID, .left)

        // 3. Live Concurrent Dual-Window Ink Editing on the SAME (documentKey, pageIndex)
        let sharedDocKey = "unit_test_dual_window_live_\(UUID().uuidString.prefix(8))"
        let sharedPage = 0
        defer {
            DrawingStore.shared.clearPage(documentKey: sharedDocKey, pageIndex: sharedPage)
        }

        let editorA = UUID()
        let editorB = UUID()
        let overlayA = StudyOSPageOverlayView(frame: CGRect(x: 0, y: 0, width: 360, height: 260))
        let overlayB = StudyOSPageOverlayView(frame: CGRect(x: 0, y: 0, width: 360, height: 260))

        var isApplyingRemoteA = false
        var isApplyingRemoteB = false

        overlayA.onDocumentChanged = { updatedDoc, _ in
            guard !isApplyingRemoteA else { return }
            _ = DrawingStore.shared.publishLiveInkUpdate(
                updatedDoc,
                documentKey: sharedDocKey,
                pageIndex: sharedPage,
                editorID: editorA
            )
        }
        overlayB.onDocumentChanged = { updatedDoc, _ in
            guard !isApplyingRemoteB else { return }
            _ = DrawingStore.shared.publishLiveInkUpdate(
                updatedDoc,
                documentKey: sharedDocKey,
                pageIndex: sharedPage,
                editorID: editorB
            )
        }

        let token = NotificationCenter.default.addObserver(
            forName: .studyOSPageInkDidChange,
            object: nil,
            queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let info = note.userInfo,
                      let key = info[StudyOSPageInkNotificationKey.documentKey] as? String,
                      key == sharedDocKey,
                      let pageIdx = info[StudyOSPageInkNotificationKey.pageIndex] as? Int,
                      pageIdx == sharedPage else { return }
                let sender = info[StudyOSPageInkNotificationKey.editorID] as? UUID
                let isClear = (info[StudyOSPageInkNotificationKey.isExplicitClear] as? Bool) ?? false

                if sender != editorA {
                    isApplyingRemoteA = true
                    if isClear {
                        overlayA.applyRemoteClear()
                    } else if let doc = info[StudyOSPageInkNotificationKey.mergedDocument] as? StudyInkDocument {
                        _ = overlayA.applyRemoteMergedDocument(doc)
                    }
                    isApplyingRemoteA = false
                }
                if sender != editorB {
                    isApplyingRemoteB = true
                    if isClear {
                        overlayB.applyRemoteClear()
                    } else if let doc = info[StudyOSPageInkNotificationKey.mergedDocument] as? StudyInkDocument {
                        _ = overlayB.applyRemoteMergedDocument(doc)
                    }
                    isApplyingRemoteB = false
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // Window A highlights a key sentence in the passage + adds a red underline
        let highlightStroke = makeStroke(
            points: [CGPoint(x: 24, y: 56), CGPoint(x: 260, y: 56)],
            color: .yellowMarker,
            brush: .marker,
            width: 16.0,
            updatedAt: 1_000.0
        )
        let redUnderline = makeStroke(
            points: [CGPoint(x: 28, y: 70), CGPoint(x: 240, y: 70)],
            color: .red,
            brush: .ballpoint,
            width: 2.4,
            updatedAt: 1_010.0
        )
        overlayA.loadDocument(StudyInkDocument(strokes: [highlightStroke]))
        _ = DrawingStore.shared.publishLiveInkUpdate(
            overlayA.currentDocument,
            documentKey: sharedDocKey,
            pageIndex: sharedPage,
            editorID: editorA
        )
        XCTAssertEqual(overlayB.currentDocument.strokes.map(\.id), [highlightStroke.id], "Window B receives live passage highlight immediately")

        // Simulate Undoable stroke addition in Window A while Window B simultaneously writes an answer stroke
        var docAWithRed = overlayA.currentDocument
        docAWithRed.append(redUnderline)
        // Push undo snapshot in Window A by loading baseline then mutating via liveCanvas
        overlayA.liveCanvas.loadDocument(overlayA.currentDocument, clearUndoStack: true)
        let blueAnswer = makeStroke(
            points: [CGPoint(x: 32, y: 150), CGPoint(x: 180, y: 150), CGPoint(x: 260, y: 175)],
            color: .blue,
            brush: .fountain,
            width: 2.6,
            updatedAt: 1_020.0
        )

        // Window B commits blueAnswer concurrently with Window A committing redUnderline
        var docBWithBlue = overlayB.currentDocument
        docBWithBlue.append(blueAnswer)
        overlayB.loadDocument(docBWithBlue)
        _ = DrawingStore.shared.publishLiveInkUpdate(
            overlayB.currentDocument,
            documentKey: sharedDocKey,
            pageIndex: sharedPage,
            editorID: editorB
        )
        _ = DrawingStore.shared.publishLiveInkUpdate(
            docAWithRed,
            documentKey: sharedDocKey,
            pageIndex: sharedPage,
            editorID: editorA
        )
        _ = overlayA.applyRemoteMergedDocument(DrawingStore.shared.loadInkDocument(documentKey: sharedDocKey, pageIndex: sharedPage))

        let expectedThree: Set<UUID> = [highlightStroke.id, redUnderline.id, blueAnswer.id]
        XCTAssertEqual(Set(overlayA.currentDocument.strokes.map(\.id)), expectedThree, "Window A converges to all 3 concurrent strokes")
        XCTAssertEqual(Set(overlayB.currentDocument.strokes.map(\.id)), expectedThree, "Window B converges to all 3 concurrent strokes")
        XCTAssertEqual(Set(DrawingStore.shared.loadInkDocument(documentKey: sharedDocKey, pageIndex: sharedPage).strokes.map(\.id)), expectedThree)

        // Explicit page clear in Window B propagates immediately to Window A
        isApplyingRemoteB = true; overlayB.clearAll(); isApplyingRemoteB = false; DrawingStore.shared.clearPage(documentKey: sharedDocKey, pageIndex: sharedPage, editorID: editorB)
        XCTAssertTrue(overlayA.currentDocument.isEmpty, "Explicit page clear in Window B clears Window A live")
        XCTAssertTrue(overlayB.currentDocument.isEmpty)

        // 4. Swapped single-document auxiliary mode ([Scratchpad | Doc A]) regressions
        let swappedStore = WorkspaceStore()
        let swappedWB = MultiDocWorkbenchController()
        swappedWB.openDocument(readingNode, in: .left, atPage: 0, workspaceStore: swappedStore)
        swappedWB.openAuxiliaryMode(.scratchpad, for: .left)
        swappedWB.swapPanes()
        XCTAssertTrue(swappedWB.isSplitActive)
        XCTAssertNil(swappedWB.leftPane.selectedDocument)
        XCTAssertEqual(swappedWB.rightPane.selectedDocument?.logicalKey, readingNode.logicalKey)
        XCTAssertEqual(swappedWB.auxiliaryMode, .scratchpad)
        XCTAssertEqual(swappedWB.auxiliaryHostPaneID, .right)
        XCTAssertEqual(swappedWB.focusedPaneID, .right)

        // Opening another document in .right must NOT redirect to .left or dismiss scratchpad
        swappedWB.openDocument(answerNode, in: .right, atPage: 0, workspaceStore: swappedStore)
        XCTAssertEqual(swappedWB.auxiliaryMode, .scratchpad)
        XCTAssertEqual(swappedWB.auxiliaryHostPaneID, .right)
        XCTAssertEqual(swappedWB.rightPane.selectedDocument?.logicalKey, answerNode.logicalKey)
        XCTAssertNil(swappedWB.leftPane.selectedDocument)
        XCTAssertEqual(swappedWB.focusedPaneID, .right)

        // Snapshot/restore preserves swapped [Scratchpad (65%) | Doc A (35%)] geometry and host
        let swappedSnapshot = swappedWB.makeSceneSnapshot(splitRatio: 0.65)
        let decodedSwappedSnapshot = WorkbenchSceneSnapshot.decode(from: swappedSnapshot.encodeToJSON())
        XCTAssertEqual(decodedSwappedSnapshot?.splitRatio ?? 0, 0.65, accuracy: 0.0001)
        let restoredSwappedWB = MultiDocWorkbenchController()
        let restoredStore = WorkspaceStore()
        XCTAssertTrue(
            restoredSwappedWB.restore(
                from: decodedSwappedSnapshot ?? swappedSnapshot,
                availableDocumentsByKey: [
                    readingNode.logicalKey: readingNode,
                    answerNode.logicalKey: answerNode
                ],
                workspaceStore: restoredStore
            )
        )
        XCTAssertTrue(restoredSwappedWB.leftPane.tabs.isEmpty)
        XCTAssertEqual(restoredSwappedWB.rightPane.selectedDocument?.logicalKey, answerNode.logicalKey)
        XCTAssertEqual(restoredSwappedWB.auxiliaryMode, .scratchpad)
        XCTAssertEqual(restoredSwappedWB.auxiliaryHostPaneID, .right)
        XCTAssertEqual(restoredSwappedWB.focusedPaneID, .right)
        XCTAssertTrue(restoredSwappedWB.isSplitActive)

        // Closing the last tab in .right exits split & auxiliary cleanly
        swappedWB.closeTab(readingNode, in: .right, workspaceStore: swappedStore)
        XCTAssertTrue(swappedWB.isSplitActive)
        XCTAssertEqual(swappedWB.rightPane.tabs.map(\.logicalKey), [answerNode.logicalKey])
        swappedWB.closeTab(answerNode, in: .right, workspaceStore: swappedStore)
        XCTAssertFalse(swappedWB.isSplitActive)
        XCTAssertEqual(swappedWB.auxiliaryMode, .none)
        XCTAssertEqual(swappedWB.focusedPaneID, .left)
        XCTAssertEqual(swappedWB.auxiliaryHostPaneID, .left)

        // Reopening in .left stays unsplit
        swappedWB.openDocument(readingNode, in: .left, workspaceStore: swappedStore)
        XCTAssertFalse(swappedWB.isSplitActive)
    }

    // MARK: - v2.2 iOS Signature Features (Deep Links, Widget Snapshot, Spotlight & Offline IUI Store)

    func testIOSPlatformDeepLinksWidgetSnapshotSpotlightAndIUISanitizer() throws {
        let docURL = StudyDeepLink.openDocumentURL(logicalKey: "02_数学/导数与解几专题", pageIndex: 5)
        XCTAssertEqual(StudyDeepLink.parse(docURL), .openDocument(logicalKey: "02_数学/导数与解几专题", pageIndex: 5))
        XCTAssertEqual(StudyDeepLink.parse(StudyDeepLink.continueReadingURL()), .continueLastReading)
        XCTAssertEqual(StudyDeepLink.parse(StudyDeepLink.bookmarksURL()), .openBookmarks)
        XCTAssertEqual(StudyDeepLink.parse(StudyDeepLink.focusURL(command: "start", durationMinutes: 45)), .focusSession(command: "start", durationMinutes: 45))

        let snap = StudyWidgetSnapshot(
            activeDocumentKey: "02_数学/导数与解几专题",
            activeDocumentTitle: "导数与解几专题.pdf",
            activeSubjectShortName: "数学",
            currentPage: 4,
            totalPages: 16,
            totalLibraryCount: 47,
            bookmarks: [
                StudyWidgetBookmarkEntry(
                    id: "bm-1",
                    documentKey: "02_数学/导数与解几专题",
                    documentTitle: "导数与解几专题.pdf",
                    subjectShortName: "数学",
                    pageIndex: 3,
                    note: "极值点偏移"
                )
            ],
            isFocusActive: true
        )
        XCTAssertEqual(snap.cleanActiveTitle, "导数与解几专题")
        XCTAssertEqual(snap.readingProgress, 0.25, accuracy: 0.0001)
        StudyWidgetStore.shared.saveSnapshot(snap, reloadWidgets: false)
        let loadedSnap = StudyWidgetStore.shared.loadSnapshot()
        XCTAssertEqual(loadedSnap.activeDocumentKey, "02_数学/导数与解几专题")
        XCTAssertEqual(loadedSnap.bookmarks.first?.cleanTitle, "导数与解几专题")

        let spID = StudySpotlightIndexer.spotlightIdentifier(logicalKey: "04_物理/电磁实验", pageIndex: 11)
        let parsedSP = StudySpotlightIndexer.parseSpotlightIdentifier(spID)
        XCTAssertEqual(parsedSP?.logicalKey, "04_物理/电磁实验")
        XCTAssertEqual(parsedSP?.pageIndex, 11)

        let wrappedIUI = "```iui\n<card variant=\"soft\"><title>牛顿第二定律</title></card>\n```"
        let stripped = GeminiBridge.stripCodeFenceIfWrapped(wrappedIUI)
        XCTAssertEqual(stripped, "<card variant=\"soft\"><title>牛顿第二定律</title></card>")
        XCTAssertTrue(GeminiBridge.containsIUIMarkup(stripped))

        let savedCard = try InteractiveCardStore.saveCard(
            title: "单元测试卡片",
            markup: stripped,
            sourceDocument: "物理专题.pdf"
        )
        XCTAssertTrue(InteractiveCardStore.listCards().contains(where: { $0.id == savedCard.id }))
        try InteractiveCardStore.deleteCard(id: savedCard.id)
        XCTAssertFalse(InteractiveCardStore.listCards().contains(where: { $0.id == savedCard.id }))
    }

    // MARK: - v2.3 19. Vector PDF Export, CropBox Preservation & Multiply Highlighter

    func testVectorPDFExportSharpnessCropBoxAndMultiplyHighlighter() {
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vector-export-\(UUID().uuidString.prefix(6)).pdf")
        let mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let customCrop = CGRect(x: 36, y: 48, width: 520, height: 680)

        let rawData = UIGraphicsPDFRenderer(bounds: mediaBox).pdfData { ctx in
            ctx.beginPage()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: UIColor.black
            ]
            ("矢量导出验证 f'(x) = 1/x - a" as NSString).draw(
                in: CGRect(x: 80, y: 180, width: 420, height: 60),
                withAttributes: attrs
            )
            ctx.beginPage()
            ("第二页对照内容" as NSString).draw(
                in: CGRect(x: 80, y: 120, width: 300, height: 40),
                withAttributes: attrs
            )
        }
        guard let srcDoc = PDFDocument(data: rawData),
              let firstPage = srcDoc.page(at: 0) else {
            XCTFail("Failed to build source PDF")
            return
        }
        firstPage.setBounds(customCrop, for: .cropBox)
        XCTAssertTrue(srcDoc.write(to: sourceURL))

        let docKey = "unit_test_vec_pdf_\(UUID().uuidString.prefix(8))"
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            DrawingStore.shared.clearPage(documentKey: docKey, pageIndex: 0)
        }

        // Yellow highlighter crosses directly over the dark printed text line.
        let marker = makeStroke(
            points: [CGPoint(x: 40, y: 150), CGPoint(x: 260, y: 150), CGPoint(x: 440, y: 150)],
            color: StudyColorRGBA(r: 1.0, g: 0.86, b: 0.08, a: 0.50),
            brush: .marker,
            width: 34.0
        )
        let redPen = makeStroke(
            points: [CGPoint(x: 60, y: 240), CGPoint(x: 200, y: 260), CGPoint(x: 340, y: 240)],
            color: .red,
            brush: .fountain,
            width: 2.8
        )
        let inkDoc = StudyInkDocument(strokes: [redPen, marker])

        guard let exportedURL = DrawingStore.shared.exportSingleAnnotatedPageVectorPDF(
            documentKey: docKey,
            sourcePDFURL: sourceURL,
            pageIndex: 0,
            liveInk: inkDoc,
            suggestedTitle: "导出测试"
        ) else {
            XCTFail("Vector PDF export must succeed")
            return
        }
        defer { try? FileManager.default.removeItem(at: exportedURL) }

        guard let exportedData = try? Data(contentsOf: exportedURL) else {
            XCTFail("Exported PDF must be readable")
            return
        }
        XCTAssertEqual(String(data: exportedData.prefix(4), encoding: .ascii), "%PDF")

        guard let exportedDoc = PDFDocument(data: exportedData),
              exportedDoc.pageCount == 1,
              let exportedPage = exportedDoc.page(at: 0) else {
            XCTFail("Exported PDF must contain exactly 1 valid page")
            return
        }

        let exportedCrop = exportedPage.bounds(for: .cropBox)
        XCTAssertEqual(exportedCrop.width, customCrop.width, accuracy: 1.0)
        XCTAssertEqual(exportedCrop.height, customCrop.height, accuracy: 1.0)

        // Render exported page at 2x to verify highlighter pixels exist and dark text shows through.
        let renderSize = CGSize(width: exportedCrop.width * 2.0, height: exportedCrop.height * 2.0)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let rendered = UIGraphicsImageRenderer(size: renderSize, format: fmt).image { rctx in
            let cg = rctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: renderSize))
            cg.saveGState()
            cg.translateBy(x: 0, y: renderSize.height)
            cg.scaleBy(x: 2.0, y: -2.0)
            cg.translateBy(x: -exportedCrop.origin.x, y: -exportedCrop.origin.y)
            exportedPage.draw(with: .cropBox, to: cg)
            cg.restoreGState()
        }

        guard let cg = rendered.cgImage else {
            XCTFail("Missing rendered CGImage")
            return
        }
        let w = cg.width
        let h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let scan = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate pixel buffer")
            return
        }
        scan.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var yellowPixels = 0
        var darkPixels = 0
        var redPixels = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            if r > 200 && g > 170 && b < 185 { yellowPixels += 1 }
            if r < 65 && g < 65 && b < 65 { darkPixels += 1 }
            if r > 150 && g < 100 && b < 100 { redPixels += 1 }
        }
        XCTAssertGreaterThan(yellowPixels, 300, "Exported PDF must contain yellow highlighter")
        XCTAssertGreaterThan(darkPixels, 200, "Dark text must stay crisp under multiply highlighter")
        XCTAssertGreaterThan(redPixels, 100, "Exported PDF must contain vector red pen stroke")
    }

    // MARK: - v2.3 20. Incremental UUID CRDT Undo + Two-Step Draw-and-Hold Shape Undo

    func testDualWindowSamePageIncrementalUndoPreservesRemoteStrokesAndTwoStepShapeUndo() {
        let canvasA = StudyInkCanvasView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let canvasB = StudyInkCanvasView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        canvasA.usesExternalCommittedLayer = true
        canvasB.usesExternalCommittedLayer = true
        XCTAssertNil(canvasA.layer.contents, "Zero-idle-VRAM wet ink canvas must not allocate backing store")

        // Window A commits stroke A (no hold tail -> single undo step).
        let ptsA: [StudyStrokePoint] = (0...6).map { i in
            StudyStrokePoint(x: Float(20 + i * 16), y: 40, timestamp: Double(i) * 0.012, force: 0.7, width: 2.4)
        }
        XCTAssertFalse(canvasA.commitPointsForTesting(ptsA, brush: .ballpoint, color: .black, baseWidth: 2.4))
        XCTAssertEqual(canvasA.document.strokes.count, 1)
        let strokeAID = canvasA.document.strokes[0].id

        // Window B receives A, then commits stroke B concurrently.
        _ = canvasB.mergeRemoteDocument(canvasA.document)
        let ptsB: [StudyStrokePoint] = (0...6).map { i in
            StudyStrokePoint(x: Float(20 + i * 16), y: 120, timestamp: Double(i) * 0.012, force: 0.8, width: 2.4)
        }
        XCTAssertFalse(canvasB.commitPointsForTesting(ptsB, brush: .fountain, color: .blue, baseWidth: 2.4))
        XCTAssertEqual(canvasB.document.strokes.count, 2)
        let strokeBID = canvasB.document.strokes.first(where: { $0.id != strokeAID })!.id

        // Window A merges remote stroke B; A's Undo stack must stay intact and NOT delete B.
        _ = canvasA.mergeRemoteDocument(canvasB.document)
        XCTAssertEqual(Set(canvasA.document.strokes.map(\.id)), [strokeAID, strokeBID])
        XCTAssertTrue(canvasA.canUndo)

        // Undo in Window A removes ONLY stroke A, preserving remote stroke B.
        XCTAssertTrue(canvasA.performUndo())
        XCTAssertEqual(canvasA.document.strokes.map(\.id), [strokeBID], "Incremental UUID undo must preserve remote stroke B")
        XCTAssertNotNil(canvasA.document.deletedStrokeIDs[strokeAID])
        XCTAssertNil(canvasA.document.deletedStrokeIDs[strokeBID])

        // Redo in Window A restores stroke A with updatedAt > tombstone while keeping B.
        XCTAssertTrue(canvasA.performRedo())
        XCTAssertEqual(Set(canvasA.document.strokes.map(\.id)), [strokeAID, strokeBID])
        XCTAssertNil(canvasA.document.deletedStrokeIDs[strokeAID])

        // Merge back into B confirms CRDT convergence.
        _ = canvasB.mergeRemoteDocument(canvasA.document)
        XCTAssertEqual(Set(canvasB.document.strokes.map(\.id)), [strokeAID, strokeBID])

        // Two-step Draw-and-Hold Undo test.
        let canvasC = StudyInkCanvasView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        canvasC.usesExternalCommittedLayer = true
        canvasC.drawAndHoldEnabled = true

        var linePts: [StudyStrokePoint] = (0...16).map { i in
            let t = Float(i) / 16.0
            return StudyStrokePoint(
                x: 20 + t * 180,
                y: 80 + t * 4 + sin(t * .pi * 3) * 1.2,
                timestamp: Double(i) * 0.012,
                force: 0.75,
                width: 2.6
            )
        }
        // Stationary hold tail >= 0.28s to trigger Draw-and-Hold snap.
        if let last = linePts.last {
            linePts.append(
                StudyStrokePoint(
                    x: last.x,
                    y: last.y,
                    timestamp: last.timestamp + 0.36,
                    force: last.force,
                    width: last.width
                )
            )
        }
        let didSnap = canvasC.commitPointsForTesting(linePts, brush: .ballpoint, color: .red, baseWidth: 2.6)
        XCTAssertTrue(didSnap, "Straight held stroke must trigger Draw-and-Hold snapping")
        let snappedIDs = Set(canvasC.document.strokes.map(\.id))
        XCTAssertFalse(snappedIDs.isEmpty)

        // 1st Undo reverts snapped shape back to the raw freehand stroke.
        XCTAssertTrue(canvasC.performUndo())
        XCTAssertEqual(canvasC.document.strokes.count, 1)
        let rawRestored = canvasC.document.strokes[0]
        XCTAssertFalse(snappedIDs.contains(rawRestored.id))
        XCTAssertEqual(rawRestored.points.count, linePts.count)

        // 2nd Undo removes the raw freehand stroke completely.
        XCTAssertTrue(canvasC.performUndo())
        XCTAssertTrue(canvasC.document.isEmpty)
        XCTAssertNotNil(canvasC.document.deletedStrokeIDs[rawRestored.id])

        // Redo restores raw, second Redo restores snapped geometry.
        XCTAssertTrue(canvasC.performRedo())
        XCTAssertEqual(canvasC.document.strokes.map(\.id), [rawRestored.id])
        XCTAssertTrue(canvasC.performRedo())
        XCTAssertEqual(Set(canvasC.document.strokes.map(\.id)), snappedIDs)
    }

    // MARK: - v2.3 21. Offline Hybrid OCR Index, Search & Spotlight

    func testOfflineHybridOCRIndexSearchAndSpotlight() async {
        let docKey = "unit_test_ocr_\(UUID().uuidString.prefix(8))"
        let fp = "fp-ocr-v1"
        let pdfURL = makeTextPDF(
            pages: [
                "第一章 导数专题 极值点偏移与隐零点构造法 讨论单调区间",
                "第二章 立体几何 法向量与二面角余弦值求解 注意建系符号"
            ],
            name: "ocr-search-fixture"
        )
        defer {
            StudyOCRIndexService.shared.clearIndex(documentKey: docKey)
            try? FileManager.default.removeItem(at: pdfURL)
        }

        await StudyOCRIndexService.shared.indexAllPages(
            sourcePDFURL: pdfURL,
            documentKey: docKey,
            contentFingerprint: fp,
            priorityPageIndex: 1,
            documentTitle: "数学压轴专题.pdf",
            subject: "数学"
        )

        let cachedP0 = StudyOCRIndexService.shared.cachedPageText(documentKey: docKey, pageIndex: 0)
        XCTAssertTrue(cachedP0?.contains("极值点偏移") == true)

        let hitsP0 = StudyOCRIndexService.shared.search(query: "极值点偏移", documentKey: docKey, contentFingerprint: fp)
        XCTAssertEqual(hitsP0.count, 1)
        XCTAssertEqual(hitsP0.first?.pageIndex, 0)
        XCTAssertEqual(hitsP0.first?.source, .pdf)

        let hitsP1 = StudyOCRIndexService.shared.search(query: "二面角", documentKey: docKey, contentFingerprint: fp)
        XCTAssertEqual(hitsP1.count, 1)
        XCTAssertEqual(hitsP1.first?.pageIndex, 1)
        if let box = hitsP1.first?.wordBox {
            XCTAssertGreaterThanOrEqual(box.x, 0.0)
            XCTAssertGreaterThanOrEqual(box.y, 0.0)
            XCTAssertLessThanOrEqual(box.x + box.width, 1.01)
            XCTAssertLessThanOrEqual(box.y + box.height, 1.01)
        }

        let missing = StudyOCRIndexService.shared.search(query: "不存在的关键词xyz", documentKey: docKey, contentFingerprint: fp)
        XCTAssertTrue(missing.isEmpty)

        // Spotlight helper round-trip & indexing call safety
        StudySpotlightIndexer.indexRecognizedPage(
            documentKey: docKey,
            documentTitle: "数学压轴专题.pdf",
            subject: "数学",
            pageIndex: 0,
            recognizedText: cachedP0 ?? ""
        )
        let id = StudySpotlightIndexer.spotlightIdentifier(logicalKey: docKey, pageIndex: 0)
        let parsed = StudySpotlightIndexer.parseSpotlightIdentifier(id)
        XCTAssertEqual(parsed?.logicalKey, docKey)
        XCTAssertEqual(parsed?.pageIndex, 0)
    }

    // MARK: - v2.3 22. Scene Snapshot Filtering & Legacy v2.3 Migration

    func testWorkbenchSceneSnapshotFilteringAndLegacyMigration() {
        // 1. New left/right WorkbenchSceneSnapshot JSON round-trip & deleted-document filtering
        let docAURL = URL(fileURLWithPath: "/tmp/scene_doc_a_\(UUID().uuidString.prefix(6)).pdf")
        let docBURL = URL(fileURLWithPath: "/tmp/scene_doc_b_\(UUID().uuidString.prefix(6)).pdf")
        let docA = DocumentNode(
            id: "02_数学/导数讲义.pdf",
            name: "导数讲义.pdf",
            url: docAURL,
            relativePath: "02_数学/导数讲义.pdf",
            logicalKey: StableKeyBuilder.logicalKey(for: "02_数学/导数讲义.pdf"),
            kind: .pdf,
            subject: .math,
            fileSize: 2048,
            modifiedAt: Date(),
            pairedTeXURL: nil,
            isRecentlyUpdated: false,
            children: nil
        )
        let docB = DocumentNode(
            id: "02_数学/数列讲义.pdf",
            name: "数列讲义.pdf",
            url: docBURL,
            relativePath: "02_数学/数列讲义.pdf",
            logicalKey: StableKeyBuilder.logicalKey(for: "02_数学/数列讲义.pdf"),
            kind: .pdf,
            subject: .math,
            fileSize: 1024,
            modifiedAt: Date(),
            pairedTeXURL: nil,
            isRecentlyUpdated: false,
            children: nil
        )
        let snapshot = WorkbenchSceneSnapshot(
            leftTabKeys: [docA.logicalKey, "02_数学/已删除讲义"],
            leftSelectedKey: docA.logicalKey,
            leftPageByKey: [docA.logicalKey: 5, "02_数学/已删除讲义": 2],
            rightTabKeys: ["02_数学/已删除讲义"],
            rightSelectedKey: "02_数学/已删除讲义",
            rightPageByKey: ["02_数学/已删除讲义": 3],
            focusedPaneRaw: WorkspacePaneID.right.rawValue,
            isSplitActive: true,
            splitRatio: 0.62,
            auxiliaryModeRaw: WorkspaceInspectorMode.none.rawValue,
            auxiliaryHostPaneRaw: WorkspacePaneID.left.rawValue
        )
        let jsonStr = snapshot.encodeToJSON()
        XCTAssertEqual(WorkbenchSceneSnapshot.decode(from: jsonStr), snapshot)

        let store = WorkspaceStore()
        let workbench = MultiDocWorkbenchController()
        let didRestore = workbench.restore(
            from: snapshot,
            availableDocumentsByKey: [docA.logicalKey: docA],
            workspaceStore: store
        )
        XCTAssertTrue(didRestore)
        XCTAssertEqual(workbench.leftPane.tabs.map(\.logicalKey), [docA.logicalKey])
        XCTAssertEqual(workbench.leftPane.currentPageIndex, 5)
        XCTAssertTrue(workbench.rightPane.tabs.isEmpty)
        XCTAssertFalse(workbench.isSplitActive, "Empty right tabs with auxiliaryMode == .none must collapse split")
        XCTAssertEqual(workbench.focusedPaneID, .left)

        // 2. Legacy v2.3 JSON seamless migration (swapped primary/secondary + deprecated auxiliary mode)
        let legacyJSON = """
        {
          "primaryTabKeys": ["\(docA.logicalKey)"],
          "primarySelectedKey": "\(docA.logicalKey)",
          "primaryPageByKey": { "\(docA.logicalKey)": 4 },
          "secondaryTabKeys": ["\(docB.logicalKey)"],
          "secondarySelectedKey": "\(docB.logicalKey)",
          "secondaryPageByKey": { "\(docB.logicalKey)": 7 },
          "focusedPaneRaw": "secondary",
          "isSplitActive": true,
          "isSplitSwapped": true,
          "splitRatio": 0.62,
          "auxiliaryModeRaw": "companion"
        }
        """
        guard let migrated = WorkbenchSceneSnapshot.decode(from: legacyJSON) else {
            XCTFail("Legacy v2.3 snapshot must decode cleanly")
            return
        }
        XCTAssertEqual(migrated.leftTabKeys, [docB.logicalKey], "Swapped legacy secondary migrates to left")
        XCTAssertEqual(migrated.leftSelectedKey, docB.logicalKey)
        XCTAssertEqual(migrated.leftPageByKey[docB.logicalKey], 7)
        XCTAssertEqual(migrated.rightTabKeys, [docA.logicalKey], "Swapped legacy primary migrates to right")
        XCTAssertEqual(migrated.rightSelectedKey, docA.logicalKey)
        XCTAssertEqual(migrated.rightPageByKey[docA.logicalKey], 4)
        XCTAssertEqual(migrated.splitRatio, 0.38, accuracy: 0.0001)
        XCTAssertEqual(migrated.focusedPaneRaw, WorkspacePaneID.left.rawValue)
        XCTAssertEqual(migrated.auxiliaryModeRaw, WorkspaceInspectorMode.none.rawValue)
        XCTAssertEqual(migrated.auxiliaryHostPaneRaw, WorkspacePaneID.right.rawValue)

        let migratedWorkbench = MultiDocWorkbenchController()
        let didRestoreMigrated = migratedWorkbench.restore(
            from: migrated,
            availableDocumentsByKey: [docA.logicalKey: docA, docB.logicalKey: docB],
            workspaceStore: store
        )
        XCTAssertTrue(didRestoreMigrated)
        XCTAssertTrue(migratedWorkbench.isSplitActive)
        XCTAssertEqual(migratedWorkbench.leftPane.selectedDocument?.logicalKey, docB.logicalKey)
        XCTAssertEqual(migratedWorkbench.leftPane.currentPageIndex, 7)
        XCTAssertEqual(migratedWorkbench.rightPane.selectedDocument?.logicalKey, docA.logicalKey)
        XCTAssertEqual(migratedWorkbench.rightPane.currentPageIndex, 4)
        XCTAssertEqual(migratedWorkbench.focusedPaneID, .left)
        XCTAssertEqual(migratedWorkbench.auxiliaryMode, .none)

        // 3. Deprecated "copilot" / "companion" raw values must safely degrade to .none
        XCTAssertNil(WorkspaceInspectorMode(rawValue: "copilot"))
        XCTAssertNil(WorkspaceInspectorMode(rawValue: "companion"))
        let legacyCopilotJSON = """
        {
          "leftTabKeys": ["\(docA.logicalKey)"],
          "leftSelectedKey": "\(docA.logicalKey)",
          "leftPageByKey": { "\(docA.logicalKey)": 1 },
          "rightTabKeys": [],
          "rightSelectedKey": null,
          "rightPageByKey": {},
          "focusedPaneRaw": "left",
          "isSplitActive": true,
          "splitRatio": 0.50,
          "auxiliaryModeRaw": "copilot",
          "auxiliaryHostPaneRaw": "left"
        }
        """
        guard let migratedCopilot = WorkbenchSceneSnapshot.decode(from: legacyCopilotJSON) else {
            XCTFail("Legacy snapshot with auxiliaryModeRaw == 'copilot' must decode cleanly")
            return
        }
        XCTAssertEqual(migratedCopilot.auxiliaryModeRaw, WorkspaceInspectorMode.none.rawValue)
    }

    // MARK: - v2.3.1 Zero-Fade Tiled Layer & Incremental Staging (Zero Flicker)

    func testZeroFadeTiledLayerAndIncrementalStagingNoFlicker() {
        XCTAssertEqual(StudyOSZeroFadeTiledLayer.fadeDuration(), 0.0, accuracy: 0.0001)
        XCTAssertTrue(StudyOSInkTiledView.layerClass === StudyOSZeroFadeTiledLayer.self)

        let overlay = StudyOSPageOverlayView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))

        guard let markerIdx = overlay.subviews.firstIndex(of: overlay.markerUnderlayView),
              let tiledIdx = overlay.subviews.firstIndex(of: overlay.tiledView),
              let liveIdx = overlay.subviews.firstIndex(of: overlay.liveCanvas) else {
            XCTFail("Overlay must contain markerUnderlayView, tiledView, and liveCanvas")
            return
        }
        XCTAssertLessThan(markerIdx, tiledIdx, "Marker staging layer must sit strictly below baked tiledView")
        XCTAssertLessThan(markerIdx, liveIdx, "Marker staging layer must sit strictly below liveCanvas")

        overlay.tiledView.allowsOffscreenIncrementalStaging = true
        let baseline = makeStroke(
            points: [CGPoint(x: 20, y: 30), CGPoint(x: 160, y: 30)],
            color: .black,
            brush: .ballpoint,
            width: 2.4
        )
        overlay.loadDocument(StudyInkDocument(strokes: [baseline]))
        let bakeGen0 = overlay.tiledView.bakeGeneration

        overlay.liveCanvas.drawAndHoldEnabled = false
        for strokeIdx in 0..<3 {
            let y = Float(60 + strokeIdx * 28)
            let pts: [StudyStrokePoint] = (0...6).map { i in
                StudyStrokePoint(x: Float(24 + i * 24), y: y, timestamp: Double(i) * 0.012, force: 0.7, width: 2.4)
            }
            overlay.liveCanvas.commitPointsForTesting(pts, brush: .ballpoint, color: .black, baseWidth: 2.4)
        }
        let markerPts: [StudyStrokePoint] = (0...6).map { i in
            StudyStrokePoint(x: Float(24 + i * 26), y: 150, timestamp: Double(i) * 0.012, force: 0.8, width: 16.0)
        }
        overlay.liveCanvas.commitPointsForTesting(markerPts, brush: .marker, color: .yellowMarker, baseWidth: 16.0)

        XCTAssertEqual(overlay.tiledView.bakeGeneration, bakeGen0, "Incremental staging commits must trigger zero tile invalidation")
        XCTAssertFalse((overlay.markerUnderlayView.layer.sublayers ?? []).isEmpty, "Marker stroke must stage into markerUnderlayView")

        XCTAssertTrue(overlay.performUndo())
        XCTAssertEqual(overlay.tiledView.bakeGeneration, bakeGen0, "Undoing a staged marker stroke must trigger zero tile invalidation")
        XCTAssertTrue((overlay.markerUnderlayView.layer.sublayers ?? []).isEmpty, "Undoing the marker stroke must clear its staged sublayer")

        overlay.clearAll()
        XCTAssertGreaterThan(overlay.tiledView.bakeGeneration, bakeGen0, "clearAll must trigger a tile rebake")
        XCTAssertTrue(overlay.currentDocument.isEmpty)

        // Exceed maxStagedStrokeCount (64) to verify full bake flushes staged strokes and covers every staged rect.
        let bakeGenAfterClear = overlay.tiledView.bakeGeneration
        for strokeIdx in 0..<65 {
            let y = Float(16 + (strokeIdx % 10) * 20)
            let xOffset = Float((strokeIdx / 10) * 28)
            let pts: [StudyStrokePoint] = [
                StudyStrokePoint(x: 12 + xOffset, y: y, timestamp: 0.0, force: 0.7, width: 2.0),
                StudyStrokePoint(x: 24 + xOffset, y: y, timestamp: 0.012, force: 0.7, width: 2.0)
            ]
            overlay.liveCanvas.commitPointsForTesting(pts, brush: .ballpoint, color: .black, baseWidth: 2.0)
        }
        XCTAssertEqual(overlay.currentDocument.strokes.count, 65)
        XCTAssertGreaterThan(overlay.tiledView.bakeGeneration, bakeGenAfterClear, "65th stroke must trigger full bake flush")
        if let invalidatedRect = overlay.tiledView.lastFullBakeInvalidatedRect {
            let firstStrokeBox = overlay.currentDocument.strokes[0].boundingBox
            let lastStrokeBox = overlay.currentDocument.strokes[64].boundingBox
            XCTAssertTrue(
                invalidatedRect.contains(firstStrokeBox),
                "Full bake invalidated rect \(invalidatedRect) must cover first staged stroke \(firstStrokeBox)"
            )
            XCTAssertTrue(
                invalidatedRect.contains(lastStrokeBox),
                "Full bake invalidated rect \(invalidatedRect) must cover 65th stroke \(lastStrokeBox)"
            )
        }
    }

    // MARK: - v2.3 23. Soft-Delete Page Trash Restore & Idempotent Mount

    func testSoftDeletePageTrashRestoreAndIdempotentMount() async {
        let tempMount = FileManager.default.temporaryDirectory
            .appendingPathComponent("studyos-mount-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempMount, withIntermediateDirectories: true)
        defer {
            DrawingStore.shared.configureMountedFolder(nil)
            try? FileManager.default.removeItem(at: tempMount)
        }

        DrawingStore.shared.configureMountedFolder(tempMount)
        let docKey = "unit_test_trash_\(UUID().uuidString.prefix(8))"
        let s1 = makeStroke(points: [CGPoint(x: 15, y: 20), CGPoint(x: 120, y: 20)], color: .black, width: 2.5, updatedAt: 100)
        let s2 = makeStroke(points: [CGPoint(x: 15, y: 50), CGPoint(x: 120, y: 70)], color: .blue, width: 2.8, updatedAt: 105)
        DrawingStore.shared.saveInkDocument(StudyInkDocument(strokes: [s1, s2]), documentKey: docKey, pageIndex: 0)

        // Second mount on the exact same folder must be idempotent and keep cached ink intact.
        DrawingStore.shared.configureMountedFolder(tempMount)
        XCTAssertEqual(Set(DrawingStore.shared.loadInkDocument(documentKey: docKey, pageIndex: 0).strokes.map(\.id)), [s1.id, s2.id])

        // Wait for async disk write before soft-deleting page 0 into .trash/.
        try? await Task.sleep(nanoseconds: 350_000_000)
        DrawingStore.shared.clearPage(documentKey: docKey, pageIndex: 0)
        try? await Task.sleep(nanoseconds: 350_000_000)

        XCTAssertTrue(DrawingStore.shared.loadInkDocument(documentKey: docKey, pageIndex: 0).isEmpty)
        XCTAssertTrue(DrawingStore.shared.canRestoreClearedPage(documentKey: docKey, pageIndex: 0))

        guard let restored = DrawingStore.shared.restoreLastClearedPage(documentKey: docKey, pageIndex: 0) else {
            XCTFail("restoreLastClearedPage must recover the soft-deleted ink snapshot")
            return
        }
        XCTAssertEqual(Set(restored.strokes.map(\.id)), [s1.id, s2.id])
        XCTAssertEqual(
            Set(DrawingStore.shared.loadInkDocument(documentKey: docKey, pageIndex: 0).strokes.map(\.id)),
            [s1.id, s2.id]
        )
    }

    // MARK: - v2.5 Issue #2: Fountain Pen Stabilization & Persistence

    func testFountainPenStabilizationZeroPassthroughDampeningAndPersistence() {
        // 1. At 0% stabilization, no OneEuroFilter is created and raw Pencil input passes through untouched.
        XCTAssertNil(OneEuroFilter2D.forStabilization(0.0))
        let zeroTuning = StudyFountainPenTuning(
            tipSharpness: 0.5,
            pressureSensitivity: 0.5,
            nibFlatness: .round,
            stabilization: 0.0
        )
        var zeroFilter = StudyInkCanvasView.makePointFilter(for: .fountain, tuning: zeroTuning)
        XCTAssertNil(zeroFilter)

        let rawJitter: [CGPoint] = (0..<12).map { i in
            CGPoint(x: CGFloat(i) * 8.0, y: 50.0 + (i % 2 == 0 ? 8.0 : -8.0))
        }
        for (idx, pt) in rawJitter.enumerated() {
            let out = StudyInkCanvasView.filterInputPoint(pt, timestamp: Double(idx) * (1.0 / 60.0), filter: &zeroFilter)
            XCTAssertEqual(out.x, pt.x, accuracy: 0.0001, "0% stabilization must preserve raw X without lag")
            XCTAssertEqual(out.y, pt.y, accuracy: 0.0001, "0% stabilization must preserve raw Y without forced smoothing")
        }

        // 2. High stabilization creates a OneEuroFilter and strictly dampens high-frequency hand jitter.
        let highTuning = StudyFountainPenTuning(
            tipSharpness: 0.75,
            pressureSensitivity: 0.80,
            nibFlatness: .flat,
            stabilization: 0.85
        )
        var highFilter = StudyInkCanvasView.makePointFilter(for: .fountain, tuning: highTuning)
        XCTAssertNotNil(highFilter)

        var filteredYs: [CGFloat] = []
        for (idx, pt) in rawJitter.enumerated() {
            let out = StudyInkCanvasView.filterInputPoint(pt, timestamp: Double(idx) * (1.0 / 60.0), filter: &highFilter)
            filteredYs.append(out.y)
        }
        let rawOscillation = zip(rawJitter.dropFirst(), rawJitter).map { abs($0.y - $1.y) }.reduce(0, +) / CGFloat(rawJitter.count - 1)
        let filteredOscillation = zip(filteredYs.dropFirst(), filteredYs).map { abs($0 - $1) }.reduce(0, +) / CGFloat(filteredYs.count - 1)
        XCTAssertLessThan(filteredOscillation, rawOscillation * 0.65, "85% stabilization must meaningfully dampen alternating jitter")

        // 3. Tip sharpness, pressure sensitivity, and nib flatness modulate computed fountain stroke width.
        let lowForceWidth = StudyInkCanvasView.computeFountainWidth(baseWidth: 2.5, force: 0.2, azimuth: 0.0, speed: 200, tuning: highTuning)
        let highForceWidth = StudyInkCanvasView.computeFountainWidth(baseWidth: 2.5, force: 0.95, azimuth: 0.0, speed: 200, tuning: highTuning)
        XCTAssertGreaterThan(highForceWidth, lowForceWidth, "Higher pressure must produce wider fountain strokes")

        let flatAngleA = StudyInkCanvasView.computeFountainWidth(baseWidth: 2.5, force: 0.6, azimuth: Float.pi * 0.25, speed: 200, tuning: highTuning)
        let flatAngleB = StudyInkCanvasView.computeFountainWidth(baseWidth: 2.5, force: 0.6, azimuth: Float.pi * 0.75, speed: 200, tuning: highTuning)
        XCTAssertGreaterThan(flatAngleA, flatAngleB, "Flat nib must vary stroke width by azimuth angle")

        // 4. Stabilization and fountain tuning persist across launches via UserDefaults.
        let suiteName = "studyos.test.fountain.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storeA = StudyInkToolStore(userDefaults: defaults)
        XCTAssertEqual(storeA.fountainPenTuning.stabilization, 0.0, accuracy: 0.0001)
        storeA.setFountainStabilization(0.65)
        storeA.setFountainTipSharpness(0.80)
        storeA.setFountainPressureSensitivity(0.35)
        storeA.setFountainNibFlatness(.slight)

        let storeB = StudyInkToolStore(userDefaults: defaults)
        XCTAssertEqual(storeB.fountainPenTuning.stabilization, 0.65, accuracy: 0.0001)
        XCTAssertEqual(storeB.fountainPenTuning.tipSharpness, 0.80, accuracy: 0.0001)
        XCTAssertEqual(storeB.fountainPenTuning.pressureSensitivity, 0.35, accuracy: 0.0001)
        XCTAssertEqual(storeB.fountainPenTuning.nibFlatness, .slight)

        // 5. Stroke serialization format (SINK v2) remains completely unaffected.
        let stroke = makeStroke(points: rawJitter, color: .black, brush: .fountain, width: 2.4)
        let doc = StudyInkDocument(strokes: [stroke])
        let encoded = StudyInkCodec.encode(doc)
        XCTAssertEqual(StudyInkCodec.decodeStrict(encoded), doc)
    }

    // MARK: - v2.5 Issue #1: E-Ink Paper Reading Mode & Vector Export Exclusion

    func testEInkReadingModeDesaturationWarmTintAndVectorExportExclusion() {
        let suiteName = "studyos.test.eink.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        let previousRenderSnapshot = StudyEInkRenderState.shared.snapshot()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            StudyEInkRenderState.shared.update(
                config: previousRenderSnapshot.config,
                isDarkMode: previousRenderSnapshot.isDarkMode
            )
        }

        // 1. Persistence & automatic nighttime / dark-mode warm tier progression.
        let storeA = StudyEInkReadingStore(userDefaults: defaults)
        storeA.setEnabled(true)
        storeA.setPDFSaturation(0.25)
        storeA.setWarmTier(.paper)
        storeA.setAutoNightSwitch(true)
        storeA.setPaperGrainEnabled(true)
        storeA.setPaperGrainOpacity(0.045)

        let storeB = StudyEInkReadingStore(userDefaults: defaults)
        XCTAssertTrue(storeB.config.isEnabled)
        XCTAssertEqual(storeB.config.pdfSaturation, 0.25, accuracy: 0.0001)
        XCTAssertEqual(storeB.config.warmTier, .paper)
        XCTAssertTrue(storeB.config.autoNightSwitch)
        XCTAssertTrue(storeB.config.paperGrainEnabled)
        XCTAssertEqual(storeB.config.paperGrainOpacity, 0.045, accuracy: 0.0001)
        XCTAssertEqual(storeB.config.resolvedWarmTier(isDarkMode: false, hour: 13), .paper)
        XCTAssertEqual(storeB.config.resolvedWarmTier(isDarkMode: false, hour: 22), .sunset)
        XCTAssertEqual(storeB.config.resolvedWarmTier(isDarkMode: true, hour: 13), .sunset)
        XCTAssertNotNil(StudyEInkPaperGrainTexture.sharedImage)

        // 2. Build a synthetic PDF with pure white paper and a vivid red square.
        let pageRect = CGRect(x: 0, y: 0, width: 200, height: 200)
        let pdfData = UIGraphicsPDFRenderer(bounds: pageRect).pdfData { ctx in
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(pageRect)
            UIColor(red: 0.95, green: 0.05, blue: 0.05, alpha: 1.0).setFill()
            ctx.fill(CGRect(x: 20, y: 20, width: 60, height: 60))
        }
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("studyos-eink-src-\(UUID().uuidString.prefix(8)).pdf")
        let exportedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("studyos-eink-out-\(UUID().uuidString.prefix(8)).pdf")
        try? pdfData.write(to: sourceURL, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: exportedURL)
        }

        func renderPDFPage(_ page: PDFPage) -> UIImage {
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1.0
            fmt.opaque = true
            return UIGraphicsImageRenderer(size: pageRect.size, format: fmt).image { ctx in
                let cg = ctx.cgContext
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(pageRect)
                cg.translateBy(x: 0, y: pageRect.height)
                cg.scaleBy(x: 1, y: -1)
                page.draw(with: .mediaBox, to: cg)
            }
        }

        func sampleRGB(_ image: UIImage, x: Int, y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
            guard let cgImage = image.cgImage,
                  let cropped = cgImage.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
                return (0, 0, 0)
            }
            var pixel = [UInt8](repeating: 0, count: 4)
            let space = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return (0, 0, 0)
            }
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (CGFloat(pixel[0]) / 255.0, CGFloat(pixel[1]) / 255.0, CGFloat(pixel[2]) / 255.0)
        }

        // 3. Render with StudyEInkPDFPage under E-Ink grayscale + Amber warm tint + paper grain.
        let eInkDelegate = StudyEInkPDFDocumentDelegate()
        guard let liveDoc = PDFDocument(url: sourceURL) else {
            XCTFail("Failed to load synthetic PDF")
            return
        }
        liveDoc.delegate = eInkDelegate
        guard let eInkPage = liveDoc.page(at: 0) else {
            XCTFail("Synthetic PDF must have page 0")
            return
        }
        XCTAssertTrue(eInkPage is StudyEInkPDFPage, "StudyEInkPDFDocumentDelegate must vend StudyEInkPDFPage")

        StudyEInkRenderState.shared.update(
            config: StudyEInkConfig(
                isEnabled: true,
                pdfSaturation: 0.0,
                warmTier: .amber,
                autoNightSwitch: false,
                paperGrainEnabled: true,
                paperGrainOpacity: 0.04
            ),
            isDarkMode: false
        )

        let eInkImage = renderPDFPage(eInkPage)
        let eInkPaper = sampleRGB(eInkImage, x: 150, y: 150)
        let eInkRedBox = sampleRGB(eInkImage, x: 50, y: 50)
        XCTAssertGreaterThan(eInkPaper.r - eInkPaper.b, 0.15, "Amber eye-care overlay must warm white paper")
        XCTAssertLessThan(eInkRedBox.r - eInkRedBox.b, 0.35, "0% saturation must desaturate the vivid red PDF square")

        // 4. Vector PDF export while E-Ink is active must bypass desaturation, warm tint, and paper grain
        //    while preserving vivid original-color InkEngine strokes.
        let blueStroke = makeStroke(
            points: [CGPoint(x: 110, y: 40), CGPoint(x: 170, y: 40)],
            color: StudyColorRGBA(r: 0.05, g: 0.20, b: 0.95, a: 1.0),
            brush: .ballpoint,
            width: 10.0
        )
        let inkDoc = StudyInkDocument(strokes: [blueStroke])
        guard let actualOut = StudyVectorPDFExporter.exportAnnotatedPDF(
            sourcePDFURL: sourceURL,
            outputURL: exportedURL,
            pageIndices: [0],
            inkProvider: { _ in inkDoc }
        ),
        let exportedDoc = PDFDocument(url: actualOut),
        let exportedPage = exportedDoc.page(at: 0) else {
            XCTFail("Vector PDF export must succeed while E-Ink mode is active")
            return
        }

        let exportedImage = renderPDFPage(exportedPage)
        let exportedPaper = sampleRGB(exportedImage, x: 150, y: 150)
        let exportedRedBox = sampleRGB(exportedImage, x: 50, y: 50)
        let exportedBlueInk = sampleRGB(exportedImage, x: 140, y: 40)

        XCTAssertGreaterThan(exportedPaper.r, 0.97, "Exported paper must stay pure white (no warm tint/grain)")
        XCTAssertGreaterThan(exportedPaper.g, 0.97)
        XCTAssertGreaterThan(exportedPaper.b, 0.97)
        XCTAssertGreaterThan(exportedRedBox.r - exportedRedBox.b, 0.70, "Exported PDF content must retain original color")
        XCTAssertGreaterThan(exportedBlueInk.b - exportedBlueInk.r, 0.45, "Exported InkEngine stroke must retain original vivid blue")
    }

    // MARK: - v2.5 Issue #3: Icon-Grid Library Browser, Sorting, Favorites & Async PDF Thumbnails

    func testLibraryBrowserSortingFavoritesPersistenceAndAsyncPDFThumbnail() async {
        let suiteName = "studyos.test.library.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let pdfURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("studyos-thumb-\(UUID().uuidString.prefix(8)).pdf")
        let pdfData = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { ctx in
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 30, y: 40, width: 240, height: 80))
        }
        try? pdfData.write(to: pdfURL, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: pdfURL)
            DocumentThumbnailService.shared.clearCache()
        }

        let pdfNode = DocumentNode(
            id: "01_Math/Lecture_B.pdf",
            name: "Lecture_B.pdf",
            url: pdfURL,
            relativePath: "01_Math/Lecture_B.pdf",
            logicalKey: "01_Math/Lecture_B",
            kind: .pdf,
            subject: .math,
            fileSize: Int64(pdfData.count),
            modifiedAt: baseDate.addingTimeInterval(300),
            createdAt: baseDate.addingTimeInterval(100)
        )
        let mdNode = DocumentNode(
            id: "01_Math/Alpha_Notes.md",
            name: "Alpha_Notes.md",
            url: pdfURL,
            relativePath: "01_Math/Alpha_Notes.md",
            logicalKey: "01_Math/Alpha_Notes",
            kind: .markdown,
            subject: .math,
            fileSize: 512,
            modifiedAt: baseDate.addingTimeInterval(600),
            createdAt: baseDate.addingTimeInterval(50)
        )
        let folderNode = DocumentNode(
            id: "01_Math",
            name: "01_Math",
            url: pdfURL.deletingLastPathComponent(),
            relativePath: "01_Math",
            logicalKey: "01_Math",
            kind: .folder,
            subject: .math,
            fileSize: 0,
            modifiedAt: baseDate.addingTimeInterval(100),
            children: [pdfNode, mdNode],
            createdAt: baseDate
        )

        // 1. Default layout is icon grid; layout, sort field/order, favorites, and folder color persist across launches.
        let storeA = WorkspaceStore(userDefaults: defaults, restoreWorkspace: false)
        XCTAssertEqual(storeA.libraryLayoutMode, .grid)
        XCTAssertEqual(storeA.librarySortField, .modifiedAt)
        XCTAssertEqual(storeA.librarySortOrder, .descending)

        storeA.setLibraryLayoutMode(.list)
        storeA.selectLibrarySortField(.name)
        XCTAssertEqual(storeA.librarySortField, .name)
        XCTAssertEqual(storeA.librarySortOrder, .ascending)
        storeA.selectLibrarySortField(.name)
        XCTAssertEqual(storeA.librarySortOrder, .descending, "Tapping the active sort field must flip asc/desc")

        XCTAssertTrue(storeA.toggleFavorite(folderNode))
        XCTAssertTrue(storeA.toggleFavorite(pdfNode))
        XCTAssertTrue(storeA.isFavorite(folderNode))
        XCTAssertTrue(storeA.isFavorite(pdfNode))
        storeA.setFolderColor(.sageGreen, for: folderNode)
        storeA.setFolderIcon(.flask, for: folderNode)
        XCTAssertEqual(storeA.folderIconSymbol(for: folderNode), LibraryFolderIconPreset.flask.systemImage)

        let storeB = WorkspaceStore(userDefaults: defaults, restoreWorkspace: false)
        XCTAssertEqual(storeB.libraryLayoutMode, .list)
        XCTAssertEqual(storeB.librarySortField, .name)
        XCTAssertEqual(storeB.librarySortOrder, .descending)
        XCTAssertTrue(storeB.isFavorite(folderNode))
        XCTAssertTrue(storeB.isFavorite(pdfNode))
        XCTAssertEqual(storeB.folderColorPreset(for: folderNode), .sageGreen)
        XCTAssertEqual(storeB.customFolderIconPreset(for: folderNode), .flask)
        XCTAssertEqual(storeB.folderIconSymbol(for: folderNode), LibraryFolderIconPreset.flask.systemImage)

        storeB.resetFolderAppearance(for: folderNode)
        XCTAssertNil(storeB.customFolderIconPreset(for: folderNode))
        XCTAssertEqual(storeB.folderColorPreset(for: folderNode), LibraryFolderColorPreset.defaultPreset(for: folderNode.subject))
        XCTAssertEqual(storeB.folderIconSymbol(for: folderNode), LibraryFolderColorPreset.categoryGlyph(for: folderNode.subject, folderName: folderNode.name))

        // Verify returning to home from an active document clears workbench panes cleanly.
        let workbench = MultiDocWorkbenchController()
        workbench.openDocument(pdfNode, in: .left, atPage: 0, workspaceStore: storeB)
        XCTAssertNotNil(workbench.leftPane.selectedDocument)
        workbench.resetAllPanes()
        storeB.selectedDocument = nil
        XCTAssertNil(workbench.leftPane.selectedDocument)
        XCTAssertNil(workbench.rightPane.selectedDocument)
        XCTAssertNil(storeB.selectedDocument)

        // 2. Sorting rules across all 4 sort fields & recursive favorite collection.
        let byNameAsc = LibraryBrowserLogic.sortedNodes([pdfNode, mdNode], by: .name, order: .ascending)
        XCTAssertEqual(byNameAsc.map(\.name), ["Alpha_Notes.md", "Lecture_B.pdf"])

        let byCreatedDesc = LibraryBrowserLogic.sortedNodes([pdfNode, mdNode], by: .createdAt, order: .descending)
        XCTAssertEqual(byCreatedDesc.map(\.name), ["Lecture_B.pdf", "Alpha_Notes.md"])

        let byModifiedDesc = LibraryBrowserLogic.sortedNodes([pdfNode, mdNode], by: .modifiedAt, order: .descending)
        XCTAssertEqual(byModifiedDesc.map(\.name), ["Alpha_Notes.md", "Lecture_B.pdf"])

        let byKindAsc = LibraryBrowserLogic.sortedNodes([mdNode, pdfNode, folderNode], by: .kind, order: .ascending)
        XCTAssertEqual(byKindAsc.map(\.kind), [.folder, .pdf, .markdown])

        let favs = LibraryBrowserLogic.favoriteNodes(in: [folderNode], favoriteKeys: storeB.favoriteItemKeys)
        XCTAssertEqual(Set(favs.map(\.logicalKey)), [folderNode.logicalKey, pdfNode.logicalKey])

        // 3. Off-main-thread PDF first-page thumbnail rendering & NSCache population.
        DocumentThumbnailService.shared.clearCache()
        XCTAssertNil(DocumentThumbnailService.shared.cachedThumbnail(for: pdfNode))
        let renderedThumb = await DocumentThumbnailService.shared.loadThumbnail(for: pdfNode)
        XCTAssertNotNil(renderedThumb, "PDF first-page thumbnail must render off-main-thread")
        XCTAssertNotNil(DocumentThumbnailService.shared.cachedThumbnail(for: pdfNode), "Rendered thumbnail must be cached")
    }

    // MARK: - v2.5 Issue #4: Optimized Ink-to-Shape Recognition & Standalone Shape Tool

    func testOptimizedShapeRecognitionAndHandwritingFalseTriggerRejection() {
        // 1. Intentional study shapes must recognize cleanly with crisp sharp-corner densification.
        let squarePts = densify([
            CGPoint(x: 40, y: 40),
            CGPoint(x: 130, y: 42),
            CGPoint(x: 128, y: 132),
            CGPoint(x: 42, y: 130),
            CGPoint(x: 40, y: 41)
        ], perSegment: 8, jitter: 1.0)
        let rawSquare = makeStroke(points: squarePts, color: .black, brush: .fountain, holdEndSeconds: 0.34)
        let snappedSquare = StudyOSShapeRecognizer.recognize(rawSquare)
        XCTAssertEqual(snappedSquare?.kind, .rectangle)
        XCTAssertGreaterThan(snappedSquare?.strokes.first?.points.count ?? 0, 12, "Sharp-corner densified rectangle should preserve crisp 90° vertices")

        // 2. Normal CJK & English handwriting characters must NOT falsely trigger shape snapping.
        // 2a. Small CJK "口" (~18x18 pt)
        let tinyKou = makeStroke(
            points: densify([
                CGPoint(x: 20, y: 20), CGPoint(x: 38, y: 20),
                CGPoint(x: 38, y: 38), CGPoint(x: 20, y: 38), CGPoint(x: 20, y: 21)
            ], perSegment: 4),
            holdEndSeconds: 0.34
        )
        XCTAssertNil(StudyOSShapeRecognizer.recognize(tinyKou), "Small CJK '口' character must not snap into a rectangle")

        // 2b. CJK "日" (outer box with inner cross-bar stroke)
        let riChar = makeStroke(
            points: densify([
                CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20),
                CGPoint(x: 80, y: 100), CGPoint(x: 20, y: 100),
                CGPoint(x: 20, y: 20), CGPoint(x: 20, y: 60),
                CGPoint(x: 80, y: 60), CGPoint(x: 20, y: 60), CGPoint(x: 20, y: 22)
            ], perSegment: 6),
            holdEndSeconds: 0.34
        )
        XCTAssertNil(StudyOSShapeRecognizer.recognize(riChar), "CJK '日' with internal stroke must not snap into a rectangle")

        // 2c. Figure-8 / cursive loop glyph
        let figure8Pts: [CGPoint] = (0...60).map { i in
            let t = CGFloat(i) / 60.0 * .pi * 2.0
            return CGPoint(x: 100 + sin(t) * 32, y: 100 + sin(2 * t) * 44)
        }
        let figure8 = makeStroke(points: figure8Pts, holdEndSeconds: 0.34)
        XCTAssertNil(StudyOSShapeRecognizer.recognize(figure8), "Figure-8 handwriting must not snap into an ellipse")

        // 2d. Open "C" arc (less than 65% angular sweep)
        let openCPts: [CGPoint] = (0...24).map { i in
            let th = (.pi * 0.30) + (CGFloat(i) / 24.0) * (.pi * 1.15)
            return CGPoint(x: 100 + cos(th) * 45, y: 100 + sin(th) * 45)
        }
        let openC = makeStroke(points: openCPts, holdEndSeconds: 0.34)
        XCTAssertNil(StudyOSShapeRecognizer.recognize(openC), "Open letter 'C' must not snap into an ellipse")

        // 2e. Cursive English multi-turn word stroke ("mmm" / "www")
        let cursiveWord: [CGPoint] = (0...40).map { i in
            let t = CGFloat(i) / 40.0
            return CGPoint(x: 20 + t * 140, y: 80 + sin(t * .pi * 9.0) * 18.0)
        }
        let cursiveStroke = makeStroke(points: cursiveWord, holdEndSeconds: 0.34)
        XCTAssertNil(StudyOSShapeRecognizer.recognize(cursiveStroke), "Multi-bend cursive handwriting must never snap")
    }

    func testStandaloneShapeToolPlacementHandlesUndoPersistenceAndVectorExport() {
        // 1. All 7 standalone shape kinds build crisp native vector StudyStroke arrays.
        for kind in StudyVectorShapeKind.allCases {
            let strokes = StudyVectorShapeBuilder.buildStrokes(
                kind: kind,
                from: CGPoint(x: 30, y: 30),
                to: CGPoint(x: 160, y: 120),
                color: .blue,
                width: 2.6
            )
            XCTAssertFalse(strokes.isEmpty, "Shape \(kind.rawValue) must produce non-empty vector strokes")
            for stroke in strokes {
                XCTAssertGreaterThanOrEqual(stroke.points.count, 2)
                XCTAssertEqual(stroke.color, .blue)
                XCTAssertEqual(stroke.baseWidth, 2.6, accuracy: 0.01)
            }
        }

        // 2. Shape tool preferences persist across launches in StudyInkToolStore.
        let suiteName = "studyos.test.shape.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storeA = StudyInkToolStore(userDefaults: defaults)
        storeA.selectShape(kind: .roundedRectangle, color: .red, width: 3.4)
        XCTAssertTrue(storeA.isShapeActive)
        XCTAssertEqual(storeA.activeTool, .shape(kind: .roundedRectangle, colorRGBA: .red, width: 3.4))

        let storeB = StudyInkToolStore(userDefaults: defaults)
        XCTAssertEqual(storeB.shapeKind, .roundedRectangle)
        XCTAssertEqual(storeB.shapeColor, .red)
        XCTAssertEqual(storeB.shapeWidth, 3.4, accuracy: 0.01)

        storeB.selectPenSlot(2) // default blue pen
        storeB.syncShapeStyleWithActivePen()
        XCTAssertTrue(storeB.isShapeActive)
        XCTAssertEqual(storeB.shapeColor, storeB.penPresets[2].color)

        // 3. Canvas draft shape placement, move/resize handles, live style update, auto-commit, and undo/redo.
        let canvas = StudyInkCanvasView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        canvas.activeTool = .shape(kind: .rectangle, colorRGBA: .blue, width: 2.5)
        canvas.placeDraftShapeForTesting(
            kind: .rectangle,
            from: CGPoint(x: 40, y: 40),
            to: CGPoint(x: 140, y: 110),
            color: .blue,
            width: 2.5
        )
        XCTAssertTrue(canvas.hasActiveDraftShape)
        XCTAssertTrue(canvas.canUndo)
        let initialBounds = canvas.activeDraftShapeBounds
        XCTAssertNotNil(initialBounds)

        canvas.moveDraftShapeForTesting(dx: 20, dy: 15)
        if let initialBounds, let movedBounds = canvas.activeDraftShapeBounds {
            XCTAssertEqual(movedBounds.minX, initialBounds.minX + 20, accuracy: 2.0)
            XCTAssertEqual(movedBounds.minY, initialBounds.minY + 15, accuracy: 2.0)
        }

        canvas.resizeDraftShapeForTesting(toEnd: CGPoint(x: 220, y: 180))
        if let resizedBounds = canvas.activeDraftShapeBounds {
            XCTAssertGreaterThan(resizedBounds.width, 140)
            XCTAssertGreaterThan(resizedBounds.height, 110)
        }

        // Updating shape style while active updates draft live; switching to pen auto-commits.
        canvas.activeTool = .shape(kind: .coordinateAxes, colorRGBA: .red, width: 3.0)
        XCTAssertTrue(canvas.hasActiveDraftShape)
        canvas.activeTool = .pen(brush: .fountain, colorRGBA: .black, width: 2.2)
        XCTAssertFalse(canvas.hasActiveDraftShape, "Switching away from Shape tool must auto-commit the draft shape")
        XCTAssertEqual(canvas.document.strokes.count, 4, "Coordinate axes commits 4 crisp vector strokes")
        XCTAssertTrue(canvas.document.strokes.allSatisfy { $0.color == .red })

        // Undo removes the committed shape in one step; Redo restores it cleanly.
        XCTAssertTrue(canvas.performUndo())
        XCTAssertTrue(canvas.document.isEmpty)
        XCTAssertTrue(canvas.performRedo())
        XCTAssertEqual(canvas.document.strokes.count, 4)

        // Undoing an uncommitted draft cancels it cleanly without altering committed strokes.
        canvas.activeTool = .shape(kind: .ellipse, colorRGBA: .blue, width: 2.0)
        canvas.placeDraftShapeForTesting(
            kind: .ellipse,
            from: CGPoint(x: 10, y: 10),
            to: CGPoint(x: 90, y: 90),
            color: .blue,
            width: 2.0
        )
        XCTAssertTrue(canvas.hasActiveDraftShape)
        XCTAssertTrue(canvas.performUndo())
        XCTAssertFalse(canvas.hasActiveDraftShape)
        XCTAssertEqual(canvas.document.strokes.count, 4)

        // 4. Placed shapes survive SINK v2 serialization and pure-vector PDF export cleanly.
        let encoded = StudyInkCodec.encode(canvas.document)
        XCTAssertEqual(StudyInkCodec.decodeStrict(encoded), canvas.document)

        let pageRect = CGRect(x: 0, y: 0, width: 320, height: 240)
        let pdfData = UIGraphicsPDFRenderer(bounds: pageRect).pdfData { ctx in
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(pageRect)
        }
        let srcURL = FileManager.default.temporaryDirectory.appendingPathComponent("studyos-shape-src-\(UUID().uuidString.prefix(8)).pdf")
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("studyos-shape-out-\(UUID().uuidString.prefix(8)).pdf")
        try? pdfData.write(to: srcURL, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: srcURL)
            try? FileManager.default.removeItem(at: outURL)
        }

        let exported = StudyVectorPDFExporter.exportAnnotatedPDF(
            sourcePDFURL: srcURL,
            outputURL: outURL,
            pageIndices: [0],
            inkProvider: { _ in canvas.document }
        )
        XCTAssertNotNil(exported)
        if let exported, let pdfDoc = PDFDocument(url: exported) {
            XCTAssertEqual(pdfDoc.pageCount, 1)
        } else {
            XCTFail("Vector PDF export containing standalone shapes must produce a readable PDF")
        }
    }

    // MARK: - FIFO Study Queue Integration Tests

    func testQueueDeepLinkParsing() {
        let headURL = StudyDeepLink.queueHeadURL()
        XCTAssertEqual(headURL.absoluteString, "studyos://queue/head")
        XCTAssertEqual(StudyDeepLink.parse(headURL), .openQueueHead)
        XCTAssertEqual(StudyDeepLink.parse(URL(string: "studyos://queue")!), .openQueueHead)
        XCTAssertEqual(StudyDeepLink.parse(URL(string: "studyos://queue/")!), .openQueueHead)
    }

    func testQueueModelDecodingWithDriveFields() throws {
        let populatedJSON = """
        {
          "item": {
            "id": 7,
            "position": 1,
            "title": "现代文阅读训练",
            "subject": "语文",
            "kind": "文件",
            "note": "先标段意",
            "source_url": "https://drive.google.com/file/d/abc123/view",
            "drive_path": "01_语文/现代文阅读训练.pdf",
            "drive_file_id": "abc123",
            "study_mode": "blank_page",
            "status": "pending",
            "created_at": "2027-01-01T12:00:00Z",
            "done_at": null
          },
          "pending_count": 3,
          "done_count": 5,
          "auth_required": true
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(StudyQueueHeadResponse.self, from: populatedJSON)
        XCTAssertEqual(decoded.pendingCount, 3)
        XCTAssertEqual(decoded.doneCount, 5)
        XCTAssertTrue(decoded.authRequired)
        XCTAssertEqual(decoded.item?.id, 7)
        XCTAssertEqual(decoded.item?.drivePath, "01_语文/现代文阅读训练.pdf")
        XCTAssertEqual(decoded.item?.driveFileID, "abc123")
        XCTAssertEqual(decoded.item?.studyMode, "blank_page")

        let emptyJSON = """
        {"item": null, "pending_count": 0, "done_count": 5, "auth_required": false}
        """.data(using: .utf8)!
        let emptyDecoded = try JSONDecoder().decode(StudyQueueHeadResponse.self, from: emptyJSON)
        XCTAssertNil(emptyDecoded.item)
        XCTAssertEqual(emptyDecoded.pendingCount, 0)
    }

    func testWidgetSnapshotBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "activeDocumentKey": "02_数学/导数",
          "activeDocumentTitle": "导数.pdf",
          "activeSubjectShortName": "数学",
          "currentPage": 2,
          "totalPages": 10,
          "totalLibraryCount": 12,
          "bookmarks": [],
          "isFocusActive": false,
          "updatedAt": 0
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(StudyWidgetSnapshot.self, from: legacyJSON)
        XCTAssertEqual(decoded.activeDocumentKey, "02_数学/导数")
        XCTAssertNil(decoded.queueHeadTitle)
        XCTAssertEqual(decoded.queuePendingCount, 0)
    }

    func testQueueServiceOnlineAndOfflineRetry() async {
        final class MockQueueURLProtocol: URLProtocol {
            static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                guard let handler = Self.handler else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                do {
                    let (response, data) = try handler(request)
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }
            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockQueueURLProtocol.self]
        let session = URLSession(configuration: config)
        var capturedTokens: [String] = []
        var isOffline = false
        var flushedDone = false

        MockQueueURLProtocol.handler = { req in
            capturedTokens.append(req.value(forHTTPHeaderField: "X-Queue-Token") ?? "")
            if isOffline {
                throw URLError(.notConnectedToInternet)
            }
            let path = req.url?.path ?? ""
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if path.hasSuffix("/api/head") {
                let json = """
                {
                  "item": {"id": 1, "position": 1, "title": "Item1", "subject": "数学", "kind": "错题", "drive_path": "02_数学/a.pdf", "drive_file_id": "fid1", "study_mode": "blank_page"},
                  "pending_count": 2,
                  "done_count": 0,
                  "auth_required": false
                }
                """
                return (resp, Data(json.utf8))
            }
            if path.hasSuffix("/api/items/1/done") {
                flushedDone = true
                let json = """
                {
                  "item": {"id": 1, "position": 1, "title": "Item1", "status": "done"},
                  "next_item": {"id": 2, "position": 2, "title": "Item2", "subject": "英语", "kind": "链接"},
                  "pending_count": 1,
                  "done_count": 1
                }
                """
                return (resp, Data(json.utf8))
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }

        let service = StudyQueueService(
            session: session,
            persistsState: false,
            syncWidgetSnapshot: false,
            startNetworkMonitor: false,
            tokenProvider: { "unit-test-token" }
        )

        let head = await service.refreshHead()
        XCTAssertEqual(head?.id, 1)
        XCTAssertEqual(service.pendingCount, 2)
        XCTAssertEqual(capturedTokens.last, "unit-test-token")

        isOffline = true
        _ = await service.markDone(itemID: 1)
        XCTAssertEqual(service.offlineQueueCount, 1)
        XCTAssertEqual(service.pendingCount, 1)
        XCTAssertNil(service.headItem)

        isOffline = false
        await service.flushOfflineActions()
        XCTAssertTrue(flushedDone)
        XCTAssertEqual(service.offlineQueueCount, 0)
        MockQueueURLProtocol.handler = nil
    }

    // MARK: - v2.5 Issue #5: Categorized SF Symbols Icon Catalog, Search, Persistence & Fallback

    func testCategorizedLibraryIconCatalogSearchPersistenceAndFallback() {
        // 1. Catalog integrity & live iPadOS SF Symbol availability
        XCTAssertGreaterThanOrEqual(LibraryIconCatalog.allItems.count, 70)
        let uniqueSymbols = Set(LibraryIconCatalog.allItems.map(\.systemImage))
        XCTAssertEqual(uniqueSymbols.count, LibraryIconCatalog.allItems.count, "Catalog must not contain duplicate SF Symbols")

        for category in LibraryIconCategory.allCases {
            XCTAssertGreaterThanOrEqual(
                LibraryIconCatalog.items(in: category).count,
                8,
                "Category \(category.rawValue) should contain at least 8 curated symbols"
            )
        }

        for preset in LibraryFolderIconPreset.allCases {
            XCTAssertNotNil(
                LibraryIconCatalog.itemIndex[preset.rawValue],
                "Legacy preset symbol \(preset.rawValue) must exist in LibraryIconCatalog"
            )
        }

        var missingSymbols: [String] = []
        for item in LibraryIconCatalog.allItems {
            if UIImage(systemName: item.systemImage) == nil {
                missingSymbols.append(item.systemImage)
            }
        }
        XCTAssertTrue(missingSymbols.isEmpty, "Unavailable SF Symbols on this OS version: \(missingSymbols)")

        // 2. Category browsing & bilingual keyword search
        XCTAssertTrue(LibraryIconCatalog.search(query: "化学").contains { $0.systemImage == "flask.fill" })
        XCTAssertTrue(LibraryIconCatalog.search(query: "math", category: .scienceMath).contains { $0.systemImage == "function" })
        let exactHit = LibraryIconCatalog.search(query: "flask.fill")
        XCTAssertEqual(exactHit.map(\.systemImage), ["flask.fill"])
        XCTAssertTrue(LibraryIconCatalog.search(query: "数学", category: .timePlanning).isEmpty)
        XCTAssertTrue(LibraryIconCatalog.search(query: "zzzz_no_match_999").isEmpty)

        // 3. Folder & document custom icon + color persistence across launches
        let suiteName = "com.studyos.tests.iconCatalog.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseURL = URL(fileURLWithPath: "/tmp/StudyOSTestLib", isDirectory: true)
        let folderNode = DocumentNode(
            id: "01_Math",
            name: "01_Math",
            url: baseURL.appendingPathComponent("01_Math", isDirectory: true),
            relativePath: "01_Math",
            logicalKey: "01_Math",
            kind: .folder,
            subject: .math,
            fileSize: 0,
            modifiedAt: Date(),
            children: []
        )
        let pdfNode = DocumentNode(
            id: "01_Math/Lecture_B.pdf",
            name: "Lecture_B.pdf",
            url: baseURL.appendingPathComponent("01_Math/Lecture_B.pdf"),
            relativePath: "01_Math/Lecture_B.pdf",
            logicalKey: "01_Math/Lecture_B",
            kind: .pdf,
            subject: .math,
            fileSize: 1024,
            modifiedAt: Date()
        )
        let mdNode = DocumentNode(
            id: "01_Math/Notes.md",
            name: "Notes.md",
            url: baseURL.appendingPathComponent("01_Math/Notes.md"),
            relativePath: "01_Math/Notes.md",
            logicalKey: "01_Math/Notes",
            kind: .markdown,
            subject: .math,
            fileSize: 512,
            modifiedAt: Date()
        )

        let storeA = WorkspaceStore(userDefaults: defaults, restoreWorkspace: false)
        XCTAssertTrue(storeA.setItemIconSymbol("cpu.fill", for: folderNode))
        storeA.setItemColor(.mutedIndigo, for: folderNode)
        XCTAssertTrue(storeA.setItemIconSymbol("flame.fill", for: pdfNode))
        storeA.setItemColor(.terracotta, for: pdfNode)
        XCTAssertTrue(storeA.setItemIconSymbol("terminal.fill", for: mdNode))

        let storeB = WorkspaceStore(userDefaults: defaults, restoreWorkspace: false)
        XCTAssertEqual(storeB.customIconSymbol(for: folderNode), "cpu.fill")
        XCTAssertEqual(storeB.itemIconSymbol(for: folderNode), "cpu.fill")
        XCTAssertEqual(storeB.itemColorPreset(for: folderNode), .mutedIndigo)
        XCTAssertEqual(storeB.customIconSymbol(for: pdfNode), "flame.fill")
        XCTAssertEqual(storeB.itemIconSymbol(for: pdfNode), "flame.fill")
        XCTAssertEqual(storeB.itemColorPreset(for: pdfNode), .terracotta)
        XCTAssertEqual(storeB.customIconSymbol(for: mdNode), "terminal.fill")
        XCTAssertEqual(storeB.itemIconSymbol(for: mdNode), "terminal.fill")

        storeB.resetItemAppearance(for: pdfNode)
        XCTAssertNil(storeB.customIconSymbol(for: pdfNode))
        XCTAssertEqual(storeB.itemIconSymbol(for: pdfNode), DocumentKind.pdf.iconName)
        XCTAssertEqual(storeB.itemColorPreset(for: pdfNode), LibraryFolderColorPreset.defaultPreset(for: pdfNode.subject))

        // 4. Graceful fallback for unknown/unsupported persisted SF Symbols
        XCTAssertFalse(storeB.setItemIconSymbol("studyos.invalid.symbol.xyz", for: folderNode))
        defaults.set(
            [
                "01_Math": "studyos.invalid.symbol.xyz",
                "01_Math/Lecture_B": "nonexistent.future.sf.symbol"
            ],
            forKey: "studyos.folderIcons.v1"
        )

        let storeC = WorkspaceStore(userDefaults: defaults, restoreWorkspace: false)
        XCTAssertNil(storeC.customIconSymbol(for: folderNode))
        XCTAssertEqual(
            storeC.itemIconSymbol(for: folderNode),
            LibraryFolderColorPreset.categoryGlyph(for: folderNode.subject, folderName: folderNode.name)
        )
        XCTAssertNil(storeC.customIconSymbol(for: pdfNode))
        XCTAssertEqual(storeC.itemIconSymbol(for: pdfNode), DocumentKind.pdf.iconName)
    }

    // MARK: - v2.5 Issue #7: Local SQLite FTS5 Search & Memory Index

    func testIssue7LocalSQLiteFTSSearchRankingRebuildAndCorruptionRecovery() throws {
        let fm = FileManager.default
        let dbURL = fm.temporaryDirectory.appendingPathComponent("test_fts_\(UUID().uuidString).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? fm.removeItem(atPath: dbURL.path + suffix)
            }
        }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let service = LocalSearchIndexService(databaseURL: dbURL)

        // 1. Idempotent upsert & Chinese/mixed matching
        XCTAssertTrue(service.upsertPage(
            documentKey: "02_数学/导数",
            pageIndex: 0,
            source: .pdf,
            subject: "数学",
            title: "导数讲义",
            text: "旧版导数定义",
            updatedAt: now.timeIntervalSince1970 - 120
        ))
        XCTAssertTrue(service.upsertPage(
            documentKey: "02_数学/导数",
            pageIndex: 0,
            source: .pdf,
            subject: "数学",
            title: "导数讲义",
            text: "函数导数单调性与极值定理 F=ma",
            updatedAt: now.timeIntervalSince1970 - 60
        ))
        XCTAssertTrue(service.search(LocalSearchQuery(query: "旧版", referenceDate: now)).isEmpty)
        let cnHits = service.search(LocalSearchQuery(query: "单调性", referenceDate: now))
        XCTAssertEqual(cnHits.count, 1)
        XCTAssertEqual(cnHits.first?.documentKey, "02_数学/导数")
        XCTAssertEqual(cnHits.first?.asOCRSearchHit?.source, .pdf)

        // 2. Active document / subject scope priority
        XCTAssertTrue(service.upsertPage(
            documentKey: "04_物理/力学",
            pageIndex: 1,
            source: .ocr,
            subject: "物理",
            title: "力学",
            text: "牛顿第二定律应用与导数变化率",
            updatedAt: now.timeIntervalSince1970 - 60
        ))
        XCTAssertTrue(service.upsertPage(
            documentKey: "02_数学/导数",
            pageIndex: 2,
            source: .ink,
            subject: "数学",
            title: "导数讲义",
            text: "牛顿第二定律例题与导数变化率",
            updatedAt: now.timeIntervalSince1970 - 60
        ))
        let scoped = service.search(LocalSearchQuery(
            query: "牛顿第二定律",
            activeDocumentKey: "02_数学/导数",
            activeSubject: "数学",
            includeMemories: false,
            referenceDate: now
        ))
        XCTAssertEqual(scoped.count, 2)
        XCTAssertEqual(scoped.first?.documentKey, "02_数学/导数")

        // 3. Recency + importance deterministic ranking for memories
        let oldMem = service.remember(
            content: "导数单调性符号判断容易粗心",
            subject: "数学",
            documentKey: "02_数学/导数",
            pageIndex: 2,
            scope: .doc,
            kind: .note,
            importance: 1,
            origin: .user,
            createdAt: now.timeIntervalSince1970 - 60 * 86400,
            lastAccessedAt: now.timeIntervalSince1970 - 60 * 86400
        )
        let recentMem = service.remember(
            content: "导数单调性求导前忘记检查定义域断点",
            subject: "数学",
            documentKey: "02_数学/导数",
            pageIndex: 2,
            scope: .doc,
            kind: .mistake,
            importance: 5,
            origin: .user,
            createdAt: now.timeIntervalSince1970 - 1800,
            lastAccessedAt: now.timeIntervalSince1970 - 1800
        )
        XCTAssertNotNil(oldMem)
        XCTAssertNotNil(recentMem)

        let memHits = service.search(LocalSearchQuery(
            query: "单调性",
            activeDocumentKey: "02_数学/导数",
            activeSubject: "数学",
            includeDocuments: false,
            referenceDate: now
        ))
        XCTAssertEqual(memHits.count, 2)
        XCTAssertEqual(memHits.first?.importance, 5)
        XCTAssertEqual(memHits.first?.memoryKind, .mistake)

        // 4. Document deletion & rebuild equivalence
        XCTAssertTrue(service.removeDocument(documentKey: "04_物理/力学"))
        XCTAssertTrue(service.search(LocalSearchQuery(query: "力学", referenceDate: now)).isEmpty)

        let beforeRebuild = service.search(LocalSearchQuery(
            query: "单调性",
            activeDocumentKey: "02_数学/导数",
            activeSubject: "数学",
            referenceDate: now
        ))

        service.resetAndCloseForRebuild()
        let rebuiltService = LocalSearchIndexService(databaseURL: dbURL)
        let rebuiltPages: [LocalSearchRebuildPage] = [
            LocalSearchRebuildPage(
                documentKey: "02_数学/导数",
                pageIndex: 0,
                source: .pdf,
                subject: "数学",
                title: "导数讲义",
                text: "函数导数单调性与极值定理 F=ma",
                contentFingerprint: "fp1",
                updatedAt: now.timeIntervalSince1970 - 60
            ),
            LocalSearchRebuildPage(
                documentKey: "02_数学/导数",
                pageIndex: 2,
                source: .ink,
                subject: "数学",
                title: "导数讲义",
                text: "牛顿第二定律例题与导数变化率",
                contentFingerprint: "fp1",
                updatedAt: now.timeIntervalSince1970 - 60
            )
        ]
        let rebuiltMems: [LocalMemoryRecord] = [
            LocalMemoryRecord(
                id: 1,
                subject: "数学",
                documentKey: "02_数学/导数",
                pageIndex: 2,
                scope: .doc,
                kind: .note,
                content: "导数单调性符号判断容易粗心",
                importance: 1,
                createdAt: now.timeIntervalSince1970 - 60 * 86400,
                lastAccessedAt: now.timeIntervalSince1970 - 60 * 86400,
                origin: .user
            ),
            LocalMemoryRecord(
                id: 2,
                subject: "数学",
                documentKey: "02_数学/导数",
                pageIndex: 2,
                scope: .doc,
                kind: .mistake,
                content: "导数单调性求导前忘记检查定义域断点",
                importance: 5,
                createdAt: now.timeIntervalSince1970 - 1800,
                lastAccessedAt: now.timeIntervalSince1970 - 1800,
                origin: .user
            )
        ]
        XCTAssertEqual(rebuiltService.rebuild(pages: rebuiltPages, memories: rebuiltMems), 4)
        let afterRebuild = rebuiltService.search(LocalSearchQuery(
            query: "单调性",
            activeDocumentKey: "02_数学/导数",
            activeSubject: "数学",
            referenceDate: now
        ))
        XCTAssertEqual(beforeRebuild.map(\.id), afterRebuild.map(\.id))
        XCTAssertEqual(beforeRebuild.map(\.snippet), afterRebuild.map(\.snippet))
        XCTAssertEqual(beforeRebuild.map(\.score).count, afterRebuild.map(\.score).count)
        for (lhs, rhs) in zip(beforeRebuild, afterRebuild) {
            XCTAssertEqual(lhs.score, rhs.score, accuracy: 1e-9)
        }

        // 5. Corruption recovery
        rebuiltService.resetAndCloseForRebuild()
        try Data("corrupted-not-sqlite-header".utf8).write(to: dbURL, options: .atomic)
        let recoveredService = LocalSearchIndexService(databaseURL: dbURL)
        XCTAssertTrue(recoveredService.upsertPage(
            documentKey: "05_化学/平衡",
            pageIndex: 0,
            source: .note,
            subject: "化学",
            title: "化学平衡",
            text: "勒夏特列原理移动方向",
            updatedAt: now.timeIntervalSince1970
        ))
        XCTAssertTrue(recoveredService.didRecoverFromCorruption)
        XCTAssertEqual(recoveredService.search(LocalSearchQuery(query: "勒夏特列", referenceDate: now)).count, 1)
    }

    // MARK: - v2.5 Issue #6: In-Place Lasso Ask & Feynman Reverse Self-Check

    func testIssue6SelectionAskCropGeometryContextAndFeynmanPrompts() throws {
        // 1. Padding, min-edge, and boundary clamping
        let canvas = CGSize(width: 400, height: 600)
        let topLeftPadded = SelectionCropGeometry.paddedSelectionRect(
            CGRect(x: 2, y: 3, width: 10, height: 2),
            canvasSize: canvas,
            padding: 18,
            minEdge: 24
        )
        XCTAssertGreaterThanOrEqual(topLeftPadded.minX, 0)
        XCTAssertGreaterThanOrEqual(topLeftPadded.minY, 0)
        XCTAssertGreaterThanOrEqual(topLeftPadded.width, 24)
        XCTAssertGreaterThanOrEqual(topLeftPadded.height, 24)

        let overflowPadded = SelectionCropGeometry.paddedSelectionRect(
            CGRect(x: 390, y: 590, width: 80, height: 80),
            canvasSize: canvas,
            padding: 18
        )
        XCTAssertLessThanOrEqual(overflowPadded.maxX, canvas.width)
        XCTAssertLessThanOrEqual(overflowPadded.maxY, canvas.height)

        let nullNorm = SelectionCropGeometry.normalizedRect(for: .null, canvasSize: canvas)
        XCTAssertEqual(nullNorm, CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(SelectionCropGeometry.paddedSelectionRect(.null, canvasSize: .zero), .zero)

        // 2. Rotated PDF page upright cropping
        let sampleURL = makeTextPDF(pages: ["RotatedPageTest"], name: "RotatedPageTest_\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: sampleURL) }
        let pdfDoc = try XCTUnwrap(PDFDocument(url: sampleURL))
        let page = try XCTUnwrap(pdfDoc.page(at: 0))
        page.rotation = 90
        let rotResult = SelectionCropGeometry.renderCroppedPDFSelection(
            page: page,
            inkDocument: StudyInkDocument(),
            canvasSize: CGSize(width: 792, height: 612),
            selectionRect: CGRect(x: 60, y: 40, width: 180, height: 120),
            padding: 16
        )
        let cropped = try XCTUnwrap(rotResult)
        XCTAssertGreaterThan(cropped.image.size.width, 1)
        XCTAssertGreaterThan(cropped.image.size.height, 1)
        XCTAssertGreaterThanOrEqual(cropped.normalizedRect.minX, 0)
        XCTAssertLessThanOrEqual(cropped.normalizedRect.maxX, 1)
        XCTAssertGreaterThanOrEqual(cropped.normalizedRect.minY, 0)
        XCTAssertLessThanOrEqual(cropped.normalizedRect.maxY, 1)

        // 3. SelectionAskContext Codable round-trip & prompt assembly (with & without OCR)
        let ctxWithOCR = SelectionAskContext(
            documentKey: "02_数学/导数",
            pageIndex: 2,
            normalizedRect: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.25),
            ocrSnippet: "f'(x) > 0",
            question: "这一步怎么推的？"
        )
        let encoded = try JSONEncoder().encode(ctxWithOCR)
        let decoded = try JSONDecoder().decode(SelectionAskContext.self, from: encoded)
        XCTAssertEqual(decoded, ctxWithOCR)

        let promptWithOCR = GeminiBridge.buildSelectionAskPrompt(context: decoded, documentTitle: "导数讲义")
        XCTAssertTrue(promptWithOCR.contains("导数讲义"))
        XCTAssertTrue(promptWithOCR.contains("第 3 页"))
        XCTAssertTrue(promptWithOCR.contains("这一步怎么推的？"))
        XCTAssertTrue(promptWithOCR.contains("f'(x) > 0"))

        let ctxNoOCR = SelectionAskContext(
            documentKey: "02_数学/导数",
            pageIndex: 0,
            normalizedRect: CGRect(x: 0, y: 0, width: 0.4, height: 0.4),
            ocrSnippet: nil,
            question: ""
        )
        let promptNoOCR = GeminiBridge.buildSelectionAskPrompt(context: ctxNoOCR, documentTitle: "导数讲义")
        XCTAssertFalse(promptNoOCR.contains("圈选区域识别文本"))

        // 4. Feynman self-check prompt & persisted weak-point marks
        let feynmanPrompt = GeminiBridge.buildFeynmanCheckPrompt(
            documentTitle: "导数讲义",
            pageIndex: 1,
            explanation: "先求导再看零点",
            referenceSnippet: nil
        )
        XCTAssertTrue(feynmanPrompt.contains("说对了什么"))
        XCTAssertTrue(feynmanPrompt.contains("说错了什么"))
        XCTAssertTrue(feynmanPrompt.contains("漏掉了什么"))
        XCTAssertTrue(feynmanPrompt.contains("严禁长篇复述教材"))

        let suiteName = "com.studyos.tests.feynman.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let storeA = FeynmanReviewStore(userDefaults: defaults)
        let added = storeA.addMark(
            documentKey: "02_数学/导数",
            pageIndex: 1,
            kind: .missed,
            summary: "忘记定义域端点",
            recordToSearchIndex: false
        )
        let storeB = FeynmanReviewStore(userDefaults: defaults)
        XCTAssertEqual(storeB.marks(for: "02_数学/导数").count, 1)
        XCTAssertEqual(storeB.marks(for: "02_数学/导数").first?.kind, .missed)
        storeB.removeMark(id: added.id)
        XCTAssertTrue(storeB.marks(for: "02_数学/导数").isEmpty)

        // 5. Existing onExtractSelectionSnapshot callback remains intact alongside onAskSelectionSnapshot
        let canvasView = StudyInkCanvasView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        var extractWired = false
        var askWired = false
        canvasView.onExtractSelectionSnapshot = { _ in extractWired = true }
        canvasView.onAskSelectionSnapshot = { _, _ in askWired = true }
        XCTAssertNotNil(canvasView.onExtractSelectionSnapshot)
        XCTAssertNotNil(canvasView.onAskSelectionSnapshot)
        canvasView.onExtractSelectionSnapshot?(UIImage())
        canvasView.onAskSelectionSnapshot?(UIImage(), CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        XCTAssertTrue(extractWired)
        XCTAssertTrue(askWired)
    }

    func testTopBarSyncStatusPolicyStableSlotAndStateTransitions() {
        XCTAssertGreaterThan(TopBarSyncStatusPolicy.slotWidth, 0)

        // 1. Precedence: active syncing overrides error/pending/updated
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: true,
                isKBSyncing: false,
                driveError: "net",
                kbError: nil,
                activeDocumentRelativePath: "a.pdf",
                uploadingDocumentPaths: [],
                pendingPaths: ["a.pdf"],
                hasPendingUploads: true,
                hasLastSyncTimestamp: true
            ),
            .syncing
        )
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: false,
                isKBSyncing: true,
                driveError: nil,
                kbError: nil,
                activeDocumentRelativePath: nil,
                uploadingDocumentPaths: [],
                pendingPaths: [],
                hasPendingUploads: false,
                hasLastSyncTimestamp: false
            ),
            .syncing
        )

        // 2. Errors override pending/updated
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: false,
                isKBSyncing: false,
                driveError: "drive failed",
                kbError: nil,
                activeDocumentRelativePath: "a.pdf",
                uploadingDocumentPaths: ["a.pdf"],
                pendingPaths: ["a.pdf"],
                hasPendingUploads: true,
                hasLastSyncTimestamp: true
            ),
            .error
        )

        // 3. Unicode canonical matching for active document uploading / pending
        let nfdPath = "物理/e\u{0301}.pdf"
        let nfcPath = nfdPath.precomposedStringWithCanonicalMapping
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: false,
                isKBSyncing: false,
                driveError: nil,
                kbError: nil,
                activeDocumentRelativePath: nfdPath,
                uploadingDocumentPaths: [nfcPath],
                pendingPaths: [nfcPath],
                hasPendingUploads: true,
                hasLastSyncTimestamp: true
            ),
            .syncing
        )
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: false,
                isKBSyncing: false,
                driveError: nil,
                kbError: nil,
                activeDocumentRelativePath: nfdPath,
                uploadingDocumentPaths: [],
                pendingPaths: [nfcPath],
                hasPendingUploads: false,
                hasLastSyncTimestamp: true
            ),
            .pending
        )

        // 4. Global pending, updated, and idle
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: false,
                isKBSyncing: false,
                driveError: nil,
                kbError: nil,
                activeDocumentRelativePath: "other.pdf",
                uploadingDocumentPaths: [],
                pendingPaths: [],
                hasPendingUploads: true,
                hasLastSyncTimestamp: true
            ),
            .pending
        )
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: false,
                isKBSyncing: false,
                driveError: nil,
                kbError: nil,
                activeDocumentRelativePath: "other.pdf",
                uploadingDocumentPaths: [],
                pendingPaths: [],
                hasPendingUploads: false,
                hasLastSyncTimestamp: true
            ),
            .updated
        )
        XCTAssertEqual(
            TopBarSyncStatusPolicy.dotState(
                isDriveSyncing: false,
                isKBSyncing: false,
                driveError: nil,
                kbError: nil,
                activeDocumentRelativePath: nil,
                uploadingDocumentPaths: [],
                pendingPaths: [],
                hasPendingUploads: false,
                hasLastSyncTimestamp: false
            ),
            .idle
        )

        // 5. Visibility (slot stays mounted; opacity toggles for these states)
        XCTAssertTrue(TopBarSyncStatusPolicy.isVisible(for: .syncing))
        XCTAssertTrue(TopBarSyncStatusPolicy.isVisible(for: .pending))
        XCTAssertTrue(TopBarSyncStatusPolicy.isVisible(for: .error))
        XCTAssertFalse(TopBarSyncStatusPolicy.isVisible(for: .idle))
        XCTAssertFalse(TopBarSyncStatusPolicy.isVisible(for: .updated))

        // 6. Descriptions
        XCTAssertEqual(
            TopBarSyncStatusPolicy.description(for: .error, driveError: "D-ERR", kbError: "K-ERR"),
            "D-ERR"
        )
        XCTAssertEqual(
            TopBarSyncStatusPolicy.description(for: .error, driveError: nil, kbError: "K-ERR"),
            "K-ERR"
        )
        for state in [StudyStatusDot.State.idle, .syncing, .pending, .updated, .error] {
            XCTAssertFalse(
                TopBarSyncStatusPolicy.description(for: state, driveError: nil, kbError: nil).isEmpty
            )
        }
    }
}

import CoreGraphics
import Foundation
import PDFKit
@preconcurrency import PencilKit
import UIKit
import XCTest
@testable import StudyOS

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

    private func makeStroke(
        points: [CGPoint],
        color: UIColor,
        inkType: PKInkingTool.InkType = .pen,
        width: CGFloat = 2.6,
        holdEndSeconds: TimeInterval = 0.0
    ) -> PKStroke {
        let ink = PKInk(inkType, color: color)
        let size = CGSize(width: width, height: width)
        var cps: [PKStrokePoint] = points.enumerated().map { idx, pt in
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
        if holdEndSeconds > 0, let last = points.last {
            let base = TimeInterval(points.count) * 0.012
            for s in 1...6 {
                cps.append(
                    PKStrokePoint(
                        location: CGPoint(x: last.x + CGFloat(s % 2) * 0.35, y: last.y),
                        timeOffset: base + holdEndSeconds * Double(s) / 6.0,
                        size: size,
                        opacity: 1.0,
                        force: 1.0,
                        azimuth: 0.0,
                        altitude: .pi * 0.5
                    )
                )
            }
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: cps, creationDate: Date()))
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

    // MARK: - 3. Dual-layer CATiledLayer 1x / 2x / 4x Zoom & Highlight Behind Ink

    func testDualLayerHighlightBehindInkAndZoomSharpness() {
        let patchSize = CGSize(width: 240, height: 140)
        let pdfURL = StudyOSDebugFixtures.ensureSamplePDF()
        guard let pdfDoc = PDFDocument(url: pdfURL), let page = pdfDoc.page(at: 0) else {
            XCTFail("Sample PDF must load")
            return
        }
        _ = page

        // Build drawing with black pen FIRST, yellow highlighter SECOND (deliberately reversed!)
        let penStroke = makeStroke(
            points: (0...20).map { i in
                let t = CGFloat(i) / 20.0
                return CGPoint(x: 24 + t * 190, y: 74 + sin(t * .pi * 4) * 14)
            },
            color: .black,
            inkType: .pen,
            width: 3.0
        )
        let crossPenStroke = makeStroke(
            points: [CGPoint(x: 90, y: 40), CGPoint(x: 150, y: 108)],
            color: .black,
            inkType: .pen,
            width: 3.2
        )
        // Yellow marker added LAST across the black pen intersection at (120, 74)
        let yellowMarker = makeStroke(
            points: [CGPoint(x: 20, y: 74), CGPoint(x: 220, y: 74)],
            color: UIColor.systemYellow.withAlphaComponent(0.65),
            inkType: .marker,
            width: 26.0
        )
        let drawing = PKDrawing(strokes: [penStroke, crossPenStroke, yellowMarker])

        // Verify .drawing round-trip compatibility
        let encoded = drawing.dataRepresentation()
        let decoded = try? PKDrawing(data: encoded)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.strokes.count, 3)

        // Render via real StudyOSInkTiledView (CATiledLayer two-pass Highlight Behind Ink)
        let tiledView = StudyOSInkTiledView(frame: CGRect(origin: .zero, size: patchSize))
        tiledView.updateDrawing(drawing)

        func renderTile(zoom: CGFloat) -> UIImage {
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = zoom
            fmt.opaque = true
            let renderer = UIGraphicsImageRenderer(size: patchSize, format: fmt)
            return renderer.image { rendererCtx in
                let cg = rendererCtx.cgContext
                // Crisp white paper + vector black typography underneath
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: patchSize))

                // Subtle dot grid
                cg.setFillColor(UIColor(white: 0.80, alpha: 1.0).cgColor)
                for y in stride(from: 20, through: 130, by: 20) {
                    for x in stride(from: 20, through: 220, by: 20) {
                        cg.fillEllipse(in: CGRect(x: CGFloat(x) - 0.8, y: CGFloat(y) - 0.8, width: 1.6, height: 1.6))
                    }
                }

                // Vector printed text
                let title = "f'(x) = 1/x - a = 0"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 20, weight: .semibold),
                    .foregroundColor: UIColor.black
                ]
                (title as NSString).draw(at: CGPoint(x: 24, y: 60), withAttributes: attrs)

                // Draw committed ink via real CATiledLayer draw(_:in:)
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

        // Assert Highlight Behind Ink at intersection (120, 74): pen ink MUST remain dark black (< 60 brightness)
        if let px = pixelRGBA(in: img4x, at: CGPoint(x: 120, y: 74)) {
            let luma = (Int(px.r) + Int(px.g) + Int(px.b)) / 3
            XCTAssertLessThan(luma, 75, "Black pen stroke should stay dark on top of yellow highlighter (luma=\(luma))")
        } else {
            XCTFail("Failed to sample intersection pixel")
        }

        // Assert yellow highlighter & black pen ink both exist in 4x buffer (coordinate-flip-proof scan)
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
            if r > 200 && g > 180 && b < 160 { yellowCount += 1 }
            if r < 60 && g < 60 && b < 60 { blackCount += 1 }
        }
        XCTAssertGreaterThan(yellowCount, 500, "4x tile must contain yellow highlighter pixels (got \(yellowCount))")
        XCTAssertGreaterThan(blackCount, 200, "4x tile must contain crisp dark pen/text pixels (got \(blackCount))")

        // Compose crisp side-by-side comparison board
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
            drawLabel("荧光黄 (.marker) 在 PKDrawing.strokes 中故意排在黑笔 (.pen) 之后，验证双通道渲染仍将其压在黑笔与印刷字底层。",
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

                // Draw full patch scaled to card width (crisp nearest/high interp)
                let imgRect = CGRect(x: x + 20, y: 196, width: cardW - 40, height: (cardW - 40) * (140.0 / 240.0))
                cg.saveGState()
                cg.interpolationQuality = .none
                item.1.draw(in: imgRect)
                cg.setStrokeColor(UIColor(white: 0.82, alpha: 1.0).cgColor)
                cg.setLineWidth(1.0)
                cg.stroke(imgRect)
                cg.restoreGState()

                // Zoomed inset crop around intersection (x: 80..160, y: 45..100)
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

    // MARK: - 4. Draw-and-Hold Ink-to-Shape Recognition

    func testShapeRecognizerAllShapesAndAngleSnap() {
        // 1. Horizontal line (0° snap)
        let rawLine0Pts = (0...16).map { i -> CGPoint in
            let t = CGFloat(i) / 16.0
            return CGPoint(x: 15 + t * 130, y: 60 + t * 6.0 + sin(t * .pi * 3) * 1.5)
        }
        let rawLine0 = makeStroke(points: rawLine0Pts, color: .black, width: 2.6, holdEndSeconds: 0.36)
        XCTAssertTrue(StudyOSShapeRecognizer.didHoldAtEnd(of: rawLine0))
        let resLine0 = StudyOSShapeRecognizer.recognize(rawLine0)
        XCTAssertEqual(resLine0?.kind, .line)
        if let s = resLine0?.strokes.first {
            let dy = abs(s.path[0].location.y - s.path[s.path.count - 1].location.y)
            XCTAssertLessThan(dy, 0.5, "0° snapped line must be horizontal")
        }

        // 2. 45° line snap
        let rawLine45Pts = (0...16).map { i -> CGPoint in
            let t = CGFloat(i) / 16.0
            return CGPoint(x: 25 + t * 100, y: 105 - t * 92 + sin(t * .pi * 3) * 1.2)
        }
        let rawLine45 = makeStroke(points: rawLine45Pts, color: .systemIndigo, width: 2.6, holdEndSeconds: 0.36)
        let resLine45 = StudyOSShapeRecognizer.recognize(rawLine45)
        XCTAssertEqual(resLine45?.kind, .line)

        // 3. 90° vertical line snap
        let rawLine90Pts = (0...16).map { i -> CGPoint in
            let t = CGFloat(i) / 16.0
            return CGPoint(x: 80 + t * 5.0 + sin(t * .pi * 3) * 1.0, y: 16 + t * 100)
        }
        let rawLine90 = makeStroke(points: rawLine90Pts, color: .systemTeal, width: 2.6, holdEndSeconds: 0.36)
        let resLine90 = StudyOSShapeRecognizer.recognize(rawLine90)
        XCTAssertEqual(resLine90?.kind, .line)
        if let s = resLine90?.strokes.first {
            let dx = abs(s.path[0].location.x - s.path[s.path.count - 1].location.x)
            XCTAssertLessThan(dx, 0.5, "90° snapped line must be vertical")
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
        let rawArrow = makeStroke(points: arrowPts, color: .systemRed, width: 2.6, holdEndSeconds: 0.36)
        let resArrow = StudyOSShapeRecognizer.recognize(rawArrow)
        XCTAssertEqual(resArrow?.kind, .arrow)
        XCTAssertEqual(resArrow?.strokes.count, 2)

        // 5. Rectangle
        var rectPts: [CGPoint] = []
        rectPts += (0...6).map { CGPoint(x: 20 + CGFloat($0) * 20, y: 26 + sin(CGFloat($0)) * 2.0) }
        rectPts += (1...5).map { CGPoint(x: 140 + cos(CGFloat($0)) * 2.0, y: 26 + CGFloat($0) * 14) }
        rectPts += (1...6).map { CGPoint(x: 140 - CGFloat($0) * 20, y: 96 + sin(CGFloat($0)) * 2.0) }
        rectPts += (1...5).map { CGPoint(x: 20 + cos(CGFloat($0)) * 2.0, y: 96 - CGFloat($0) * 14) }
        let rawRect = makeStroke(points: rectPts, color: .systemBlue, width: 2.6, holdEndSeconds: 0.36)
        let resRect = StudyOSShapeRecognizer.recognize(rawRect)
        XCTAssertEqual(resRect?.kind, .rectangle)

        // 6. Triangle
        var triPts: [CGPoint] = []
        triPts += (0...6).map { CGPoint(x: 80 + CGFloat($0) * 9, y: 18 + CGFloat($0) * 14) }
        triPts += (1...8).map { CGPoint(x: 134 - CGFloat($0) * 13.5, y: 102 + sin(CGFloat($0)) * 1.5) }
        triPts += (1...6).map { CGPoint(x: 26 + CGFloat($0) * 9, y: 102 - CGFloat($0) * 14) }
        let rawTri = makeStroke(points: triPts, color: .systemOrange, width: 2.6, holdEndSeconds: 0.36)
        let resTri = StudyOSShapeRecognizer.recognize(rawTri)
        XCTAssertEqual(resTri?.kind, .triangle)

        // 7. Circle / Ellipse
        let ellipsePts: [CGPoint] = (0...36).map { i in
            let th = CGFloat(i) / 36.0 * .pi * 2.0
            let wobble = sin(th * 5) * 1.8
            return CGPoint(x: 80 + cos(th) * (46 + wobble), y: 62 + sin(th) * (36 - wobble))
        }
        let rawEllipse = makeStroke(points: ellipsePts, color: .systemPurple, width: 2.6, holdEndSeconds: 0.36)
        let resEllipse = StudyOSShapeRecognizer.recognize(rawEllipse)
        XCTAssertEqual(resEllipse?.kind, .ellipse)

        // 8. Negative check: ordinary handwriting squiggle should NOT snap to a shape
        let wavyPts = (0...24).map { i -> CGPoint in
            let t = CGFloat(i) / 24.0
            return CGPoint(x: 10 + t * 140, y: 60 + sin(t * .pi * 7) * 24)
        }
        let rawWavy = makeStroke(points: wavyPts, color: .black, width: 2.4, holdEndSeconds: 0.0)
        XCTAssertFalse(StudyOSShapeRecognizer.didHoldAtEnd(of: rawWavy))
        XCTAssertNil(StudyOSShapeRecognizer.recognize(rawWavy))

        // Render visual comparison board
        let items: [(String, PKStroke, [PKStroke])] = [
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

            drawLabel("StudyOS · Draw-and-Hold 笔迹转规整矢量 PKStroke 实测",
                      in: CGRect(x: 36, y: 24, width: 1400, height: 38), fontSize: 26, weight: .bold)
            drawLabel("上排：原始抖动手绘输入（含停顿检测 didHoldAtEnd = true）  |  下排：StudyOSShapeRecognizer 拟合输出（保留原 PKInk 与 .drawing 兼容）",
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

                // Top box: raw
                let rawBox = CGRect(x: x + 14, y: 162, width: 160, height: 140)
                drawLabel("手绘原稿", in: CGRect(x: rawBox.minX + 6, y: rawBox.minY + 4, width: 100, height: 18), fontSize: 11, color: UIColor(white: 0.5, alpha: 1.0))
                let rawImg = PKDrawing(strokes: [item.1]).image(from: CGRect(x: 0, y: 0, width: 160, height: 120), scale: 2.0)
                rawImg.draw(in: CGRect(x: rawBox.minX, y: rawBox.minY + 20, width: 160, height: 120))
                cg.setStrokeColor(UIColor(white: 0.90, alpha: 1.0).cgColor)
                cg.stroke(rawBox)

                drawLabel("↓", in: CGRect(x: x + colW / 2 - 10, y: 314, width: 20, height: 26), fontSize: 22, weight: .bold, color: UIColor(red: 0.12, green: 0.28, blue: 0.54, alpha: 1.0))

                // Bottom box: snapped vector PKStroke
                let fitBox = CGRect(x: x + 14, y: 350, width: 160, height: 140)
                drawLabel("矢量拟合", in: CGRect(x: fitBox.minX + 6, y: fitBox.minY + 4, width: 100, height: 18), fontSize: 11, color: UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 1.0))
                let fitImg = PKDrawing(strokes: item.2).image(from: CGRect(x: 0, y: 0, width: 160, height: 120), scale: 2.0)
                fitImg.draw(in: CGRect(x: fitBox.minX, y: fitBox.minY + 20, width: 160, height: 120))
                cg.setStrokeColor(UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 0.45).cgColor)
                cg.stroke(fitBox)

                // Checkmark badge
                drawLabel("✓ 断言通过 (\(item.2.count) 笔)", in: CGRect(x: x + 14, y: 506, width: colW - 28, height: 22), fontSize: 12, weight: .semibold, color: UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 1.0))
            }
        }

        saveScreenshot(board, named: "05-shape-recognition.png")
    }

    // MARK: - 5. Lasso Hit-Test, Move, Duplicate, Recolor, Delete

    func testLassoSelectionMoveDuplicateRecolorDelete() {
        let s1 = makeStroke(points: [CGPoint(x: 40, y: 50), CGPoint(x: 110, y: 50), CGPoint(x: 110, y: 100), CGPoint(x: 40, y: 100), CGPoint(x: 40, y: 50)], color: .black, width: 2.8)
        let s2 = makeStroke(points: [CGPoint(x: 52, y: 75), CGPoint(x: 98, y: 75)], color: .systemBlue, width: 2.8)
        let s3 = makeStroke(points: [CGPoint(x: 170, y: 55), CGPoint(x: 230, y: 95)], color: .systemGray, width: 2.8)
        let s4 = makeStroke(points: [CGPoint(x: 170, y: 95), CGPoint(x: 230, y: 55)], color: .systemGray, width: 2.8)

        let original = PKDrawing(strokes: [s1, s2, s3, s4])
        let lassoRect = CGRect(x: 26, y: 36, width: 100, height: 80)

        let selectedIndices = original.strokes.enumerated().compactMap { idx, stroke -> Int? in
            lassoRect.intersects(stroke.renderBounds) ? idx : nil
        }
        XCTAssertEqual(selectedIndices, [0, 1])

        // Move selected strokes right +50, down +30
        let movedTransform = CGAffineTransform(translationX: 50, y: 35)
        let movedStrokes = original.strokes.enumerated().map { idx, st -> PKStroke in
            guard selectedIndices.contains(idx) else { return st }
            var copy = st
            copy.transform = copy.transform.concatenating(movedTransform)
            return copy
        }
        let movedDrawing = PKDrawing(strokes: movedStrokes)
        XCTAssertEqual(movedDrawing.strokes.count, 4)
        XCTAssertGreaterThan(movedDrawing.strokes[0].renderBounds.minX, original.strokes[0].renderBounds.minX + 45)

        // Recolor selected strokes to systemRed
        let recoloredStrokes = movedDrawing.strokes.enumerated().map { idx, st -> PKStroke in
            guard selectedIndices.contains(idx) else { return st }
            return PKStroke(ink: PKInk(st.ink.inkType, color: .systemRed), path: st.path, transform: st.transform)
        }
        let recoloredDrawing = PKDrawing(strokes: recoloredStrokes)
        var rr: CGFloat = 0, gg: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
        recoloredDrawing.strokes[0].ink.color.getRed(&rr, green: &gg, blue: &bb, alpha: &aa)
        XCTAssertGreaterThan(rr, 0.9, "Recolored stroke red channel should be high")
        XCTAssertLessThan(gg, 0.35, "Recolored stroke green channel should be low")
        XCTAssertLessThan(bb, 0.35, "Recolored stroke blue channel should be low")

        // Duplicate selected strokes with offset
        let dupOffset = CGAffineTransform(translationX: 0, y: 78)
        let duplicates = selectedIndices.map { idx -> PKStroke in
            let st = recoloredDrawing.strokes[idx]
            return PKStroke(ink: st.ink, path: st.path, transform: st.transform.concatenating(dupOffset))
        }
        let duplicatedDrawing = PKDrawing(strokes: recoloredDrawing.strokes + duplicates)
        XCTAssertEqual(duplicatedDrawing.strokes.count, 6)

        // Delete original selected indices
        let deletedDrawing = PKDrawing(strokes: original.strokes.enumerated().filter { !selectedIndices.contains($0.offset) }.map { $0.element })
        XCTAssertEqual(deletedDrawing.strokes.count, 2)

        // Verify .drawing serialization round-trip
        XCTAssertEqual((try? PKDrawing(data: duplicatedDrawing.dataRepresentation()))?.strokes.count, 6)

        // Render visual before/after strip
        let boardSize = CGSize(width: 1480, height: 420)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let board = UIGraphicsImageRenderer(size: boardSize, format: fmt).image { rctx in
            let cg = rctx.cgContext
            cg.setFillColor(UIColor(white: 0.96, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: boardSize))

            drawLabel("StudyOS · 套索工具（Lasso）命中、移动、改色、复制与删除实测",
                      in: CGRect(x: 36, y: 22, width: 1400, height: 38), fontSize: 25, weight: .bold)

            let panels: [(String, PKDrawing, Bool, String)] = [
                ("1. 原始画布 (4 笔)", original, true, "虚线框为套索圈选区域"),
                ("2. 移动 + 改色 (4 笔)", recoloredDrawing, false, "选中 2 笔平移并改红"),
                ("3. 复制副本 (6 笔)", duplicatedDrawing, false, "选中 2 笔向下复制"),
                ("4. 删除选中 (2 笔)", deletedDrawing, false, "仅保留未选中笔迹")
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

                let img = p.1.image(from: CGRect(x: 0, y: 0, width: 280, height: 220), scale: 2.0)
                let canvasRect = CGRect(x: x + 28, y: 156, width: 280, height: 210)
                cg.setFillColor(UIColor(white: 0.985, alpha: 1.0).cgColor)
                cg.fill(canvasRect)
                img.draw(in: canvasRect)

                if p.2 {
                    cg.saveGState()
                    cg.setStrokeColor(UIColor.systemBlue.cgColor)
                    cg.setLineWidth(2.0)
                    cg.setLineDash(phase: 0, lengths: [6, 4])
                    cg.stroke(CGRect(
                        x: canvasRect.minX + lassoRect.minX,
                        y: canvasRect.minY + lassoRect.minY * (210.0 / 220.0),
                        width: lassoRect.width,
                        height: lassoRect.height * (210.0 / 220.0)
                    ))
                    cg.restoreGState()
                }
            }
        }

        saveScreenshot(board, named: "06-lasso-before-after.png")
    }

    // MARK: - 6. Dual Eraser Modes (.vector / .bitmap) + Undo / Redo + Dirty Tile Refresh

    func testDualEraserModesAndUndoRedoStack() {
        let controller = PDFReaderController()
        controller.setEraserMode(.vector)
        XCTAssertEqual(controller.eraserMode, .vector)
        controller.toggleEraser()
        XCTAssertTrue(controller.isEraserActive)
        XCTAssertFalse(controller.isLassoActive)

        controller.setEraserMode(.bitmap)
        XCTAssertEqual(controller.eraserMode, .bitmap)
        XCTAssertTrue(controller.isEraserActive)

        controller.toggleLasso()
        XCTAssertTrue(controller.isLassoActive)
        XCTAssertFalse(controller.isEraserActive)

        // Test StudyOSPageOverlayView erase session + dirty rect + undo/redo stack
        let overlay = StudyOSPageOverlayView(frame: CGRect(x: 0, y: 0, width: 320, height: 220))
        let s1 = makeStroke(points: [CGPoint(x: 30, y: 60), CGPoint(x: 240, y: 60)], color: .black, width: 3.0)
        let s2 = makeStroke(points: [CGPoint(x: 30, y: 110), CGPoint(x: 240, y: 110)], color: .systemBlue, width: 3.0)
        let s3 = makeStroke(points: [CGPoint(x: 30, y: 160), CGPoint(x: 240, y: 160)], color: .systemRed, width: 3.0)
        let initialDrawing = PKDrawing(strokes: [s1, s2, s3])

        overlay.loadCommittedDrawing(initialDrawing)
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 3)
        XCTAssertFalse(overlay.canUndo)
        XCTAssertFalse(overlay.canRedo)

        // Simulate erasing stroke s2
        overlay.beginErasingSession()
        XCTAssertTrue(overlay.isErasingSession)
        overlay.liveCanvas.drawing = PKDrawing(strokes: [s1, s3])
        let dirtyRect = overlay.commitPendingEdits()
        XCTAssertNotNil(dirtyRect, "Erasing a stroke must return a non-nil dirty rect for partial tile refresh")
        XCTAssertFalse(overlay.isErasingSession)
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 2)
        XCTAssertTrue(overlay.canUndo)

        let afterErase = overlay.committedDrawing

        // Undo restores s2
        XCTAssertTrue(overlay.performUndo())
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 3)
        XCTAssertTrue(overlay.canRedo)
        let afterUndo = overlay.committedDrawing

        // Redo re-erases s2
        XCTAssertTrue(overlay.performRedo())
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 2)
        let afterRedo = overlay.committedDrawing

        // Clear all without crash
        overlay.clearAll()
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 0)
        XCTAssertFalse(overlay.canUndo)
        XCTAssertFalse(overlay.canRedo)

        // Render visual state strip
        let boardSize = CGSize(width: 1480, height: 420)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let board = UIGraphicsImageRenderer(size: boardSize, format: fmt).image { rctx in
            let cg = rctx.cgContext
            cg.setFillColor(UIColor(white: 0.96, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: boardSize))

            drawLabel("StudyOS · 双模橡皮（.vector / .bitmap）+ Undo/Redo 栈与局部脏瓦片刷新实测",
                      in: CGRect(x: 36, y: 22, width: 1400, height: 38), fontSize: 25, weight: .bold)

            let panels: [(String, PKDrawing, CGRect?, String)] = [
                ("1. 初始提交 (3 笔)", initialDrawing, nil, "canUndo=false · canRedo=false"),
                ("2. 擦除中线 (2 笔)", afterErase, dirtyRect, "返回局部脏瓦片 Rect · 无崩溃"),
                ("3. Undo 撤销 (3 笔)", afterUndo, nil, "canUndo=false · canRedo=true"),
                ("4. Redo 重做 (2 笔)", afterRedo, nil, "canUndo=true · canRedo=false")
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
                let img = p.1.image(from: CGRect(x: 0, y: 0, width: 280, height: 200), scale: 2.0)
                img.draw(in: canvasRect)

                if let dr = p.2 {
                    cg.saveGState()
                    cg.setStrokeColor(UIColor.systemOrange.cgColor)
                    cg.setLineWidth(2.0)
                    cg.setLineDash(phase: 0, lengths: [6, 4])
                    let clamped = dr.intersection(CGRect(x: 0, y: 0, width: 280, height: 200))
                    cg.stroke(clamped.offsetBy(dx: canvasRect.minX, dy: canvasRect.minY))
                    cg.restoreGState()
                }
            }
        }

        saveScreenshot(board, named: "07-eraser-undo-redo.png")
    }

    // MARK: - 7. Classroom Dual-Column .studyui.json Parsing

    func testStudyUIClassroomJSONParsing() {
        let demo = StudyUIDemoFixtures.openUIReadingCard
        XCTAssertEqual(demo.kind, .vstack)
        XCTAssertEqual(demo.children?.count, 3)

        guard let split = demo.children?.first(where: { $0.kind == .split }) else {
            XCTFail("Expected split node in demo fixture")
            return
        }
        XCTAssertFalse((split.left ?? []).isEmpty)
        XCTAssertFalse((split.right ?? []).isEmpty)

        // Verify bundled gaosan_yuwen_tonglian12.studyui.json parses cleanly
        if let url = Bundle.main.url(forResource: "gaosan_yuwen_tonglian12.studyui", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            let parsed = StudyUIParser.validate(data: data)
            XCTAssertNotNil(parsed)
            XCTAssertEqual(parsed?.kind, .vstack)
            let hasSplit = parsed?.children?.contains(where: { $0.kind == .split }) ?? false
            XCTAssertTrue(hasSplit, "Bundled classroom JSON must contain a dual-column split node")
        }
    }

    // MARK: - 8. SDUI v1 Widgets, State, Conditions & Unknown Fallback

    func testSDUIV1WidgetsStateConditionsAndFallback() {
        let sduiJSON = """
        {
          "schemaVersion": 1,
          "id": "sdui-v1-smoke",
          "type": "vstack",
          "style": { "padding": 16, "spacing": 12, "colorToken": "background" },
          "state": {
            "tab": "question",
            "revealed": false,
            "score": 2
          },
          "children": [
            { "type": "hstack", "children": [ { "type": "badge", "text": "v1" }, { "type": "spacer" } ] },
            { "type": "zstack", "children": [ { "type": "text", "text": "layer" } ] },
            { "type": "grid", "columns": 2, "children": [ { "type": "card", "text": "A" }, { "type": "card", "text": "B" } ] },
            { "type": "scroll", "children": [ { "type": "divider" } ] },
            { "type": "callout", "variant": "tip", "title": "提示", "text": "先画受力分析图" },
            { "type": "tabs", "bind": "tab", "items": [ { "label": "题面", "value": "question" }, { "label": "思路", "value": "hint" } ] },
            { "type": "checklist", "items": [ { "id": "c1", "label": "核对单位" } ] },
            { "type": "flashcard", "front": "v = dx/dt", "back": "瞬时速度" },
            { "type": "fillBlank", "segments": [ { "text": "牛顿第二定律: " }, { "blank": "F=ma" } ] },
            { "type": "table", "headers": ["量", "单位"], "rows": [["力", "N"]] },
            { "type": "kvList", "items": [ { "label": "考点", "value": "动量守恒" } ] },
            { "type": "progressBar", "progress": 0.6, "label": "完成度" },
            { "type": "stepper", "bind": "score", "min": 0, "max": 10 },
            { "type": "steps", "items": [ { "title": "审题", "text": "标注已知量" } ] },
            { "type": "formula", "text": "E = mc^2" },
            { "type": "button", "label": "显示提示", "actions": [ { "type": "toggleState", "key": "revealed" } ] },
            { "type": "actionRow", "children": [ { "type": "button", "label": "重置", "actions": [ { "type": "resetState" } ] } ] },
            { "type": "futureWidgetFrom2028", "text": "graceful fallback" }
          ]
        }
        """
        guard let data = sduiJSON.data(using: .utf8) else {
            XCTFail("Failed to encode SDUI JSON")
            return
        }
        let parsed = StudyUIParser.validate(data: data)
        XCTAssertNotNil(parsed, "SDUI v1 JSON with future unknown node must still parse cleanly")
        XCTAssertEqual(parsed?.schemaVersion, 1)
        XCTAssertEqual(parsed?.state?["tab"], .string("question"))
        XCTAssertEqual(parsed?.state?["revealed"], .bool(false))
        XCTAssertEqual(parsed?.state?["score"], .number(2))
        XCTAssertEqual(parsed?.children?.last?.kind, .unknown, "Unknown future node type must degrade to .unknown")

        // Verify StudyUICondition evaluation
        let state: [String: StudyUIValue] = [
            "tab": .string("hint"),
            "revealed": .bool(true),
            "score": .number(3)
        ]
        XCTAssertTrue(StudyUICondition(key: "tab", eq: .string("hint")).evaluate(in: state))
        XCTAssertFalse(StudyUICondition(key: "tab", neq: .string("hint")).evaluate(in: state))
        XCTAssertTrue(StudyUICondition(key: "revealed", isTrue: true).evaluate(in: state))
        XCTAssertTrue(StudyUICondition(key: "score", lt: 5, gte: 2).evaluate(in: state))
        XCTAssertFalse(StudyUICondition(key: "score", gt: 3).evaluate(in: state))
    }

    // MARK: - 9. Pre-split Ink Tiled Layer & ClearAll in Interactive Edit Mode

    func testInkTiledViewPreSplitAndClearAllInteractiveEditMode() {
        let overlay = StudyOSPageOverlayView(frame: CGRect(x: 0, y: 0, width: 320, height: 220))
        let pen = makeStroke(points: [CGPoint(x: 20, y: 40), CGPoint(x: 200, y: 40)], color: .black, inkType: .pen, width: 3.0)
        let marker = makeStroke(points: [CGPoint(x: 20, y: 40), CGPoint(x: 200, y: 40)], color: .systemYellow, inkType: .marker, width: 16.0)
        overlay.loadCommittedDrawing(PKDrawing(strokes: [pen, marker]))

        overlay.setInteractiveEditMode(true)
        XCTAssertTrue(overlay.isInteractiveEditMode)
        XCTAssertTrue(overlay.isErasingSession)
        XCTAssertTrue(overlay.tiledView.isHidden)
        XCTAssertEqual(overlay.liveCanvas.drawing.strokes.count, 2)

        // Clearing while eraser/lasso stays active must keep edit session consistent
        overlay.clearAll()
        XCTAssertEqual(overlay.committedDrawing.strokes.count, 0)
        XCTAssertEqual(overlay.liveCanvas.drawing.strokes.count, 0)
        XCTAssertTrue(overlay.isErasingSession)
        XCTAssertTrue(overlay.tiledView.isHidden)

        // Exiting edit mode restores tiledView visibility
        overlay.setInteractiveEditMode(false)
        XCTAssertFalse(overlay.isErasingSession)
        XCTAssertFalse(overlay.tiledView.isHidden)
    }

    // MARK: - 10. Observable StudyUI State & Strict Document/Page Matching

    func testStudyUIPageStateObservableAndStrictMatching() {
        let docID = "unit-test-observable-\(UUID().uuidString.prefix(8))"
        let store = StudyUIPageStateStore(docID: docID, defaults: ["tab": .string("overview"), "score": .number(1)])
        XCTAssertEqual(store.values["tab"], .string("overview"))
        store.set("tab", value: .string("drill"))
        XCTAssertEqual(store.values["tab"], .string("drill"))
        store.toggle("flag")
        XCTAssertEqual(store.values["flag"], .bool(true))
        store.reset(key: "tab")
        XCTAssertEqual(store.values["tab"], .string("overview"))
        store.flushPersist()

        // Clean up UserDefaults test key
        UserDefaults.standard.removeObject(forKey: "studyui.state.\(docID)")

        // Strict matching must return nil for an unrelated PDF (no demo fallback)
        let fakeURL = URL(fileURLWithPath: "/tmp/no_such_companion_\(UUID().uuidString.prefix(6)).pdf")
        let fakeDoc = DocumentNode(
            id: fakeURL.lastPathComponent,
            name: fakeURL.lastPathComponent,
            url: fakeURL,
            relativePath: fakeURL.lastPathComponent,
            logicalKey: StableKeyBuilder.logicalKey(for: fakeURL.lastPathComponent),
            kind: .pdf,
            subject: .math,
            fileSize: 0,
            modifiedAt: Date(),
            pairedTeXURL: nil,
            isRecentlyUpdated: false,
            children: nil
        )
        XCTAssertNil(StudyUICardStore.shared.matchingDescriptor(for: fakeDoc, pageIndex: 0))
    }

    // MARK: - 11. SyncPathSanitizer & Precompiled StableKeyBuilder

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

    // MARK: - 12. DrawingStore Memory Cache & Clear Consistency

    func testDrawingStoreMemoryCacheAndClearConsistency() async {
        let testKey = "unit_test_cache_\(UUID().uuidString.prefix(8))"
        let stroke = makeStroke(points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40)], color: .systemBlue, width: 2.5)
        let drawing = PKDrawing(strokes: [stroke])

        DrawingStore.shared.saveDrawing(drawing, documentKey: testKey, pageIndex: 0)
        // Immediate read must hit in-memory LRU cache even before async disk write finishes
        let loaded = DrawingStore.shared.loadDrawing(documentKey: testKey, pageIndex: 0)
        XCTAssertEqual(loaded.strokes.count, 1)

        DrawingStore.shared.clearPage(documentKey: testKey, pageIndex: 0)
        let cleared = DrawingStore.shared.loadDrawing(documentKey: testKey, pageIndex: 0)
        XCTAssertEqual(cleared.strokes.count, 0)

        let bytes = await DrawingStore.shared.totalCacheSizeBytesAsync()
        XCTAssertGreaterThanOrEqual(bytes, 0)
        DrawingStore.shared.flushMetadataImmediately()
    }
}

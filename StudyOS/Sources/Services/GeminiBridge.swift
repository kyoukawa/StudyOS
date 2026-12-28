import PDFKit
import PencilKit
import UIKit

enum GeminiBridge {
    /// Composites a PDFPage and its aligned PKDrawing overlay into a memory-safe, upright PNG UIImage.
    /// Automatically caps the longest pixel edge to `maxDimension` to keep RAM usage safe on iPad.
    static func renderAnnotatedPDFPage(
        page: PDFPage,
        drawing: PKDrawing,
        canvasSize: CGSize,
        maxDimension: CGFloat = 2200
    ) -> UIImage? {
        let cropBounds = page.bounds(for: .cropBox)
        guard cropBounds.width > 1, cropBounds.height > 1 else { return nil }

        let longestEdge = max(cropBounds.width, cropBounds.height)
        let targetScale = min(2.0, maxDimension / longestEdge)
        let pixelWidth = max(1, Int((cropBounds.width * targetScale).rounded()))
        let pixelHeight = max(1, Int((cropBounds.height * targetScale).rounded()))
        let targetSize = CGSize(width: pixelWidth, height: pixelHeight)

        return autoreleasepool {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true

            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let image = renderer.image { rendererContext in
                let cg = rendererContext.cgContext

                // Crisp white paper background
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: targetSize))

                // Draw PDF page right-side up in CoreGraphics coordinate space
                cg.saveGState()
                cg.translateBy(x: 0, y: targetSize.height)
                cg.scaleBy(x: targetScale, y: -targetScale)
                cg.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
                page.draw(with: .cropBox, to: cg)
                cg.restoreGState()

                // Overlay PencilKit strokes aligned to the same page frame
                if !drawing.strokes.isEmpty, canvasSize.width > 1, canvasSize.height > 1 {
                    let inkScale = targetSize.width / canvasSize.width
                    let inkImage = drawing.image(
                        from: CGRect(origin: .zero, size: canvasSize),
                        scale: max(1.0, min(3.0, inkScale))
                    )
                    inkImage.draw(in: CGRect(origin: .zero, size: targetSize))
                }
            }
            return image
        }
    }

    static func copyImageToPasteboard(_ image: UIImage) {
        if let pngData = image.pngData() {
            UIPasteboard.general.setData(pngData, forPasteboardType: "public.png")
        } else {
            UIPasteboard.general.image = image
        }
    }

    static let iuiSystemPrompt: String = """
    请根据下面的学习资料，用简洁的中文生成一张自包含的交互式学习卡片。
    要求：
    1. 直接输出可被离线 <intelligent-ui> 运行时渲染的原始 IUI 标记（例如 <card>、<section>、<callout>、<steps>、<quiz> 等），不要附加多余寒暄或解释。
    2. 结构清晰：先提炼核心概念/解题结论，再给分步思路（<steps>）、易错提醒（<callout>）与 1~2 道随堂自测（<quiz>）。
    3. 不要引用外部图片、脚本或网络链接；内容紧凑，适合 iPad 单屏阅读与复习。
    """

    static func buildPromptTemplate(
        documentTitle: String,
        pageLabel: String,
        snippet: String,
        instruction: String = "请先提炼这道题/本页的核心思路，再指出最容易丢分的易错点。"
    ) -> String {
        var text = "【\(documentTitle) · \(pageLabel)】\n\(instruction)"
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let capped = String(trimmed.prefix(1500))
            text += "\n\n参考文本：\n\(capped)"
        }
        return text
    }

    static func buildIUIPrompt(
        documentTitle: String,
        pageLabel: String,
        snippet: String
    ) -> String {
        var text = "\(iuiSystemPrompt)\n\n【\(documentTitle) · \(pageLabel)】"
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let capped = String(trimmed.prefix(1500))
            text += "\n\n参考内容：\n\(capped)"
        }
        return text
    }

    static func sanitizeIUIMarkup(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```") else {
            return trimmed
        }

        let afterOpen = trimmed.dropFirst(3)
        let inner: Substring
        if let newlineIndex = afterOpen.firstIndex(where: { $0.isNewline }) {
            let bodyStart = afterOpen.index(after: newlineIndex)
            let body = afterOpen[bodyStart...]
            guard body.count >= 3 else { return trimmed }
            inner = body.dropLast(3)
        } else {
            guard afterOpen.count >= 3 else { return "" }
            inner = afterOpen.dropLast(3)
        }

        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func copyTextToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    /// Presents UIActivityViewController safely on iPadOS with a properly anchored popover.
    @MainActor
    static func presentShareSheet(items: [Any], sourceView: UIView? = nil) {
        guard !items.isEmpty else { return }
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let rootVC = windowScene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return
        }

        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }

        let activityVC = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            let anchorView = sourceView ?? topVC.view
            popover.sourceView = anchorView
            if let anchorView {
                popover.sourceRect = CGRect(
                    x: anchorView.bounds.midX,
                    y: sourceView != nil ? anchorView.bounds.maxY : 88,
                    width: 1,
                    height: 1
                )
            }
            popover.permittedArrowDirections = [.up, .any]
        }

        topVC.present(activityVC, animated: true)
    }
}

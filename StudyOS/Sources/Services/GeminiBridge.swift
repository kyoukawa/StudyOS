import PDFKit
import PencilKit
import UIKit

enum GeminiBridge {
    /// Composites a PDFPage and its aligned native `StudyInkDocument` overlay into a memory-safe, upright PNG UIImage.
    /// Automatically caps the longest pixel edge to `maxDimension` to keep RAM usage safe on iPad and iPhone.
    static func renderAnnotatedPDFPage(
        page: PDFPage,
        inkDocument: StudyInkDocument,
        canvasSize: CGSize,
        maxDimension: CGFloat = 2200
    ) -> UIImage? {
        let cropBounds = page.bounds(for: .cropBox)
        guard cropBounds.width > 1, cropBounds.height > 1 else { return nil }

        let rot = ((page.rotation % 360) + 360) % 360
        let isSwapped = (rot == 90 || rot == 270)
        let displaySize = isSwapped
            ? CGSize(width: cropBounds.height, height: cropBounds.width)
            : cropBounds.size
        let longestEdge = max(displaySize.width, displaySize.height)
        guard longestEdge > 1 else { return nil }
        let targetScale = min(2.0, maxDimension / longestEdge)
        let pixelWidth = max(1, Int((displaySize.width * targetScale).rounded()))
        let pixelHeight = max(1, Int((displaySize.height * targetScale).rounded()))
        let targetSize = CGSize(width: pixelWidth, height: pixelHeight)

        return autoreleasepool {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true

            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let image = renderer.image { rendererContext in
                let cg = rendererContext.cgContext

                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: targetSize))

                cg.saveGState()
                cg.translateBy(x: 0, y: targetSize.height)
                cg.scaleBy(x: targetScale, y: -targetScale)
                if rot == 0 {
                    cg.translateBy(x: -cropBounds.origin.x, y: -cropBounds.origin.y)
                } else {
                    cg.concatenate(page.transform(for: .cropBox))
                }
                page.draw(with: .cropBox, to: cg)
                cg.restoreGState()

                if !inkDocument.strokes.isEmpty, canvasSize.width > 1, canvasSize.height > 1 {
                    var indexed = inkDocument
                    indexed.rebuildIndex()
                    let sx = targetSize.width / canvasSize.width
                    let sy = targetSize.height / canvasSize.height
                    cg.saveGState()
                    cg.scaleBy(x: sx, y: sy)
                    StudyInkRenderer.draw(
                        indexed,
                        in: cg,
                        clipRect: CGRect(origin: .zero, size: canvasSize),
                        scale: max(1.0, min(3.0, sx)),
                        markerBlendMode: .multiply
                    )
                    cg.restoreGState()
                }
            }
            return image
        }
    }

    /// Legacy `PKDrawing` compatibility wrapper forwarding to the native `StudyInkDocument` renderer.
    static func renderAnnotatedPDFPage(
        page: PDFPage,
        drawing: PKDrawing,
        canvasSize: CGSize,
        maxDimension: CGFloat = 2200
    ) -> UIImage? {
        renderAnnotatedPDFPage(
            page: page,
            inkDocument: StudyInkCodec.fromPKDrawing(drawing),
            canvasSize: canvasSize,
            maxDimension: maxDimension
        )
    }

    static func copyImageToPasteboard(_ image: UIImage) {
        if let pngData = image.pngData() {
            UIPasteboard.general.setData(pngData, forPasteboardType: "public.png")
        } else {
            UIPasteboard.general.image = image
        }
    }

    static func copyImageAndTextToPasteboard(image: UIImage, text: String) {
        if let pngData = image.pngData() {
            let item: [String: Any] = [
                "public.png": pngData,
                "public.utf8-plain-text": text
            ]
            UIPasteboard.general.setItems([item])
        } else {
            copyImageToPasteboard(image)
            copyTextToPasteboard(text)
        }
    }

    static func buildSelectionAskPrompt(context: SelectionAskContext, documentTitle: String) -> String {
        FeynmanPromptBuilder.buildSelectionAskPrompt(context: context, documentTitle: documentTitle)
    }

    static func buildFeynmanCheckPrompt(
        documentTitle: String,
        pageIndex: Int,
        explanation: String,
        referenceSnippet: String? = nil
    ) -> String {
        FeynmanPromptBuilder.buildFeynmanCheckPrompt(
            documentTitle: documentTitle,
            pageIndex: pageIndex,
            explanation: explanation,
            referenceSnippet: referenceSnippet
        )
    }

    static let iuiSystemPrompt: String = """
    请根据以下学习资料，生成一张可被 StudyOS 离线 <intelligent-ui> 引擎直接渲染的可交互学习卡片（使用简体中文）。
    输出规则（严格遵守）：
    1. 直接输出混合 Markdown 与 IUI 标签的原始标记，不要用 ``` 代码围栏包住整篇回复，不要附加多余寒暄。
    2. 响应式状态与控制流：
       - <state name="showAns" value={false} />、<derive name="done" value={...} />
       - {#if showAns}...{:else}...{/if}、{#each items as item, i (item.id)}...{/each}
       - 双向绑定与事件：bind:value={x}、on:click={showAns = !showAns}
    3. 布局与文本标签：
       - <card variant="soft|outline|elevated">、<row>、<grid columns={2}>、<divider />
       - <title>、<text>、<badge>、<list>
    4. 预设与交互组件：
       - 展示：<Stat>、<Chart>、<DataTable>、<CodeBlock>
       - 交互：<Tabs>、<Accordion>、<Collapsible>、<Button>、<Input>、<Slider>、<Switch>、<Progress>
    5. 严禁使用 <script>、<iframe>、<query>、任何外部 URL 或外链图片；不要编造未列出的自定义标签。
    6. 内容聚焦核心概念拆解、易错对比与 1~2 道可点击切换答案的自测小练习，紧凑适合 iPad 与 iPhone 阅读。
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
        buildIUIPromptTemplate(
            documentTitle: documentTitle,
            pageLabel: pageLabel,
            snippet: snippet
        )
    }

    static func buildIUIPromptTemplate(
        documentTitle: String,
        pageLabel: String,
        snippet: String,
        instruction: String = "请围绕本页核心考点生成一张可交互学习卡片（包含概念拆解、易错对比或自测小练习）。"
    ) -> String {
        var text = "\(iuiSystemPrompt)\n\n【\(documentTitle) · \(pageLabel)】\n任务：\(instruction)"
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let capped = String(trimmed.prefix(1500))
            text += "\n\n当前页参考文本：\n\(capped)"
        }
        return text
    }

    static func readTextFromPasteboard() -> String? {
        guard let raw = UIPasteboard.general.string,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return raw
    }

    static func sanitizeIUIMarkup(_ raw: String) -> String {
        stripCodeFenceIfWrapped(raw)
    }

    /// Strips a single outer Markdown code fence (e.g. ```iui ... ```) when the entire text is wrapped by it.
    static func stripCodeFenceIfWrapped(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }

        let lines = trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        if lines.count == 1 {
            guard trimmed.hasSuffix("```"), trimmed.count >= 6 else { return trimmed }
            let inner = String(trimmed.dropFirst(3).dropLast(3))
            if inner.contains("```") { return trimmed }
            return inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let firstLine = lines[0]
        let fenceLen = firstLine.prefix(while: { $0 == "`" }).count
        guard fenceLen >= 3 else { return trimmed }
        let fencePrefix = String(repeating: "`", count: fenceLen)

        let lastLineTrimmed = lines[lines.count - 1].trimmingCharacters(in: .whitespaces)
        guard lastLineTrimmed.hasPrefix(fencePrefix),
              lastLineTrimmed.allSatisfy({ $0 == "`" }),
              lastLineTrimmed.count >= fenceLen else {
            return trimmed
        }

        for idx in 1..<(lines.count - 1) {
            let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
            if candidate.hasPrefix(fencePrefix),
               candidate.allSatisfy({ $0 == "`" }),
               candidate.count >= fenceLen {
                return trimmed
            }
        }

        return lines[1..<(lines.count - 1)]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func containsIUIMarkup(_ text: String) -> Bool {
        let markers = [
            "<card",
            "<state",
            "<derive",
            "<Tabs",
            "<Accordion",
            "<Collapsible",
            "<Stat",
            "<Chart",
            "<DataTable",
            "<CodeBlock",
            "<Button",
            "<Input",
            "<Slider",
            "<Switch",
            "<Progress",
            "<grid",
            "{#if ",
            "{#each ",
            "bind:value=",
            "on:click="
        ]
        return markers.contains { text.contains($0) }
    }

    static func copyTextToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    /// Presents UIActivityViewController safely on iOS & iPadOS with a properly anchored popover.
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

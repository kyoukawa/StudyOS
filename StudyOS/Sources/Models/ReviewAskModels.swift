import Combine
import CoreGraphics
import Foundation
import PDFKit
import UIKit

/// Minimal context carried when a user lassos a region to ask a follow-up question in place.
struct SelectionAskContext: Codable, Equatable, Sendable {
    let documentKey: String
    let pageIndex: Int
    /// Normalized bounding box in top-left `[0, 1]` coordinates relative to the displayed page/canvas.
    let normalizedRect: CGRect
    /// Optional OCR / PDF text snippet overlapping `normalizedRect`; nil degrades cleanly to image-only ask.
    let ocrSnippet: String?
    let question: String
}

enum SelectionAskQuickTemplate: String, CaseIterable, Identifiable, Sendable {
    case howDerived = "这一步怎么推的？"
    case whyValid = "这里为什么成立？"
    case intuition = "换个直觉解释"
    case pitfalls = "有哪些易错点？"

    var id: String { rawValue }
}

/// Safe, clamping geometry and rendering helpers for lasso-based region crops.
enum SelectionCropGeometry {
    static func paddedSelectionRect(
        _ rawRect: CGRect,
        canvasSize: CGSize,
        padding: CGFloat = 18.0,
        minEdge: CGFloat = 24.0
    ) -> CGRect {
        guard canvasSize.width.isFinite, canvasSize.height.isFinite,
              canvasSize.width > 0, canvasSize.height > 0,
              !rawRect.isNull, !rawRect.isInfinite else {
            return .zero
        }
        let std = rawRect.standardized
        guard std.origin.x.isFinite, std.origin.y.isFinite,
              std.size.width.isFinite, std.size.height.isFinite else {
            return .zero
        }

        let safePadding = max(0, padding)
        var x0 = std.minX - safePadding
        var y0 = std.minY - safePadding
        var x1 = std.maxX + safePadding
        var y1 = std.maxY + safePadding

        let safeMinW = min(canvasSize.width, max(1.0, minEdge))
        let safeMinH = min(canvasSize.height, max(1.0, minEdge))
        if (x1 - x0) < safeMinW {
            let cx = (x0 + x1) * 0.5
            x0 = cx - safeMinW * 0.5
            x1 = cx + safeMinW * 0.5
        }
        if (y1 - y0) < safeMinH {
            let cy = (y0 + y1) * 0.5
            y0 = cy - safeMinH * 0.5
            y1 = cy + safeMinH * 0.5
        }

        if x0 < 0 {
            x1 = min(canvasSize.width, x1 - x0)
            x0 = 0
        }
        if y0 < 0 {
            y1 = min(canvasSize.height, y1 - y0)
            y0 = 0
        }
        if x1 > canvasSize.width {
            x0 = max(0, x0 - (x1 - canvasSize.width))
            x1 = canvasSize.width
        }
        if y1 > canvasSize.height {
            y0 = max(0, y0 - (y1 - canvasSize.height))
            y1 = canvasSize.height
        }

        let clampedX = max(0, min(canvasSize.width, x0))
        let clampedY = max(0, min(canvasSize.height, y0))
        let clampedW = max(0, min(canvasSize.width - clampedX, x1 - clampedX))
        let clampedH = max(0, min(canvasSize.height - clampedY, y1 - clampedY))
        return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }

    static func normalizedRect(for cropRect: CGRect, canvasSize: CGSize) -> CGRect {
        guard canvasSize.width > 0, canvasSize.height > 0,
              !cropRect.isNull, !cropRect.isInfinite else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let std = cropRect.standardized
        let nx = max(0.0, min(1.0, std.minX / canvasSize.width))
        let ny = max(0.0, min(1.0, std.minY / canvasSize.height))
        let nw = max(0.0, min(1.0 - nx, std.width / canvasSize.width))
        let nh = max(0.0, min(1.0 - ny, std.height / canvasSize.height))
        return CGRect(x: nx, y: ny, width: nw, height: nh)
    }

    static func pixelCropRect(from normalizedRect: CGRect, imagePixelSize: CGSize) -> CGRect {
        guard imagePixelSize.width >= 1, imagePixelSize.height >= 1 else {
            return .zero
        }
        let norm = Self.normalizedRect(for: normalizedRect, canvasSize: CGSize(width: 1, height: 1))
        let maxW = floor(imagePixelSize.width)
        let maxH = floor(imagePixelSize.height)
        let x = max(0, min(maxW - 1, floor(norm.minX * imagePixelSize.width)))
        let y = max(0, min(maxH - 1, floor(norm.minY * imagePixelSize.height)))
        let w = max(1, min(maxW - x, ceil(norm.width * imagePixelSize.width)))
        let h = max(1, min(maxH - y, ceil(norm.height * imagePixelSize.height)))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    static func renderCroppedPDFSelection(
        page: PDFPage,
        inkDocument: StudyInkDocument,
        canvasSize: CGSize,
        normalizedRect: CGRect,
        maxPageDimension: CGFloat = 2200
    ) -> UIImage? {
        guard let fullImage = GeminiBridge.renderAnnotatedPDFPage(
            page: page,
            inkDocument: inkDocument,
            canvasSize: canvasSize,
            maxDimension: maxPageDimension
        ), let cgImage = fullImage.cgImage else {
            return nil
        }

        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        let cropRect = pixelCropRect(from: normalizedRect, imagePixelSize: pixelSize)
        guard cropRect.width >= 1, cropRect.height >= 1,
              let cropped = cgImage.cropping(to: cropRect) else {
            return nil
        }
        return UIImage(cgImage: cropped, scale: 1.0, orientation: .up)
    }

    static func renderCroppedPDFSelection(
        page: PDFPage,
        inkDocument: StudyInkDocument,
        canvasSize: CGSize,
        selectionRect: CGRect,
        padding: CGFloat = 18.0,
        maxPageDimension: CGFloat = 2200
    ) -> (image: UIImage, normalizedRect: CGRect)? {
        let padded = paddedSelectionRect(selectionRect, canvasSize: canvasSize, padding: padding)
        guard padded.width >= 1, padded.height >= 1 else { return nil }
        let norm = normalizedRect(for: padded, canvasSize: canvasSize)
        guard let image = renderCroppedPDFSelection(
            page: page,
            inkDocument: inkDocument,
            canvasSize: canvasSize,
            normalizedRect: norm,
            maxPageDimension: maxPageDimension
        ) else {
            return nil
        }
        return (image, norm)
    }

    static func renderCroppedInkSelection(
        inkDocument: StudyInkDocument,
        canvasSize: CGSize,
        selectionRect: CGRect,
        padding: CGFloat = 18.0,
        scale: CGFloat = 2.0
    ) -> (image: UIImage, normalizedRect: CGRect)? {
        let effectiveCanvas: CGSize
        if canvasSize.width > 1 && canvasSize.height > 1 {
            effectiveCanvas = canvasSize
        } else {
            effectiveCanvas = CGSize(width: max(100, selectionRect.maxX + padding), height: max(100, selectionRect.maxY + padding))
        }
        let padded = paddedSelectionRect(selectionRect, canvasSize: effectiveCanvas, padding: padding)
        guard padded.width >= 1, padded.height >= 1 else { return nil }
        var indexed = inkDocument
        indexed.rebuildIndex()
        guard let image = StudyInkRenderer.renderImage(
            indexed,
            bounds: padded,
            scale: max(1.0, min(3.0, scale)),
            opaqueWhite: true
        ) else {
            return nil
        }
        let norm = normalizedRect(for: padded, canvasSize: effectiveCanvas)
        return (image, norm)
    }
}

/// Lightweight persisted weak-point marker created during Feynman reverse self-checks.
struct FeynmanWeakPointMark: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Codable, Identifiable, Sendable {
        case wrong = "错"
        case missed = "漏"

        var id: String { rawValue }
    }

    let id: UUID
    let documentKey: String
    let pageIndex: Int
    let kind: Kind
    let summary: String
    let createdAt: Date

    init(
        id: UUID = UUID(),
        documentKey: String,
        pageIndex: Int,
        kind: Kind,
        summary: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.documentKey = documentKey
        self.pageIndex = max(0, pageIndex)
        self.kind = kind
        self.summary = summary
        self.createdAt = createdAt
    }
}

@MainActor
final class FeynmanReviewStore: ObservableObject {
    static let shared = FeynmanReviewStore()

    @Published private(set) var marks: [FeynmanWeakPointMark] = []

    private let storageKey = "studyos.feynmanMarks.v1"
    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        load()
    }

    func marks(for documentKey: String) -> [FeynmanWeakPointMark] {
        marks.filter { $0.documentKey == documentKey }
            .sorted { lhs, rhs in
                if lhs.pageIndex != rhs.pageIndex {
                    return lhs.pageIndex < rhs.pageIndex
                }
                return lhs.createdAt > rhs.createdAt
            }
    }

    @discardableResult
    func addMark(
        documentKey: String,
        pageIndex: Int,
        kind: FeynmanWeakPointMark.Kind,
        summary: String,
        subject: String = "",
        recordToSearchIndex: Bool = true
    ) -> FeynmanWeakPointMark {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSummary = trimmed.isEmpty ? "第 \(pageIndex + 1) 页待回看（\(kind.rawValue)）" : trimmed
        let mark = FeynmanWeakPointMark(
            documentKey: documentKey,
            pageIndex: pageIndex,
            kind: kind,
            summary: effectiveSummary
        )
        marks.insert(mark, at: 0)
        persist()

        if recordToSearchIndex {
            let memKind: LocalMemoryKind = kind == .wrong ? .mistake : .gap
            let resolvedSubject = subject.isEmpty ? SubjectTag.infer(from: documentKey).shortName : subject
            let memContent = "[\(kind.rawValue)] \(effectiveSummary)"
            Task.detached(priority: .utility) {
                _ = LocalSearchIndexService.shared.remember(
                    content: memContent,
                    subject: resolvedSubject,
                    documentKey: documentKey,
                    pageIndex: max(0, pageIndex),
                    scope: .doc,
                    kind: memKind,
                    importance: 4,
                    origin: .user
                )
            }
        }
        return mark
    }

    func removeMark(id: UUID) {
        marks.removeAll { $0.id == id }
        persist()
    }

    private func load() {
        guard let data = userDefaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([FeynmanWeakPointMark].self, from: data) else {
            return
        }
        marks = decoded
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(marks) else { return }
        userDefaults.set(data, forKey: storageKey)
    }
}

/// Prompt assembly helpers for in-place lasso follow-up questions and Feynman reverse self-checks.
enum FeynmanPromptBuilder {
    static func buildSelectionAskPrompt(
        context: SelectionAskContext,
        documentTitle: String
    ) -> String {
        let pageLabel = "第 \(max(1, context.pageIndex + 1)) 页"
        let xPct = Int((max(0, min(1, context.normalizedRect.minX)) * 100).rounded())
        let yPct = Int((max(0, min(1, context.normalizedRect.minY)) * 100).rounded())
        let wPct = Int((max(0, min(1, context.normalizedRect.width)) * 100).rounded())
        let hPct = Int((max(0, min(1, context.normalizedRect.height)) * 100).rounded())
        let questionText = context.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQuestion = questionText.isEmpty
            ? "请结合我圈选的局部区域，讲清这一步的推导依据与核心直觉。"
            : questionText

        var parts: [String] = [
            "【StudyOS 圈选原地追问】",
            "文稿：\(documentTitle)（\(pageLabel)，区域位置 x:\(xPct)% y:\(yPct)% w:\(wPct)% h:\(hPct)%）",
            "问题：\(effectiveQuestion)"
        ]
        if let snippet = context.ocrSnippet?.trimmingCharacters(in: .whitespacesAndNewlines),
           !snippet.isEmpty {
            parts.append("圈选区域识别文本：\n\(String(snippet.prefix(600)))")
        }
        parts.append("请直接针对圈选局部给出清晰、简洁的解答，并指出下一步容易出错的地方。")
        return parts.joined(separator: "\n\n")
    }

    static func buildFeynmanCheckPrompt(
        documentTitle: String,
        pageIndex: Int,
        explanation: String,
        referenceSnippet: String? = nil
    ) -> String {
        let pageLabel = "第 \(max(1, pageIndex + 1)) 页"
        let trimmedExp = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        let studentExplanation = trimmedExp.isEmpty ? "（未输入文字，请结合我随后粘贴/上传的白纸草稿进行核对）" : trimmedExp

        var parts: [String] = [
            "【StudyOS 费曼反向自检 · 换你来讲】",
            "你现在扮演一位认真的初学听众，请核对我的口述/手写复述。严格只输出以下三份简洁核对清单，严禁长篇复述教材：",
            "1. ✅ 说对了什么\n2. ❌ 说错了什么（明确指出哪一步概念/推理有问题）\n3. 🕳️ 漏掉了什么（指出建议回看原页核对的关键前提或步骤）",
            "原稿定位：\(documentTitle) · \(pageLabel)",
            "我的复述：\n\(studentExplanation)"
        ]
        if let ref = referenceSnippet?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ref.isEmpty {
            parts.append("参考原文摘要（供核对，不要照抄）：\n\(String(ref.prefix(1200)))")
        }
        return parts.joined(separator: "\n\n")
    }

    static func buildFeynmanCheckIUIPrompt(
        documentTitle: String,
        pageIndex: Int,
        explanation: String,
        referenceSnippet: String? = nil
    ) -> String {
        let checkPrompt = buildFeynmanCheckPrompt(
            documentTitle: documentTitle,
            pageIndex: pageIndex,
            explanation: explanation,
            referenceSnippet: referenceSnippet
        )
        return "\(GeminiBridge.iuiSystemPrompt)\n\n\(checkPrompt)\n\n请将上述「对 / 错 / 漏」核对清单输出为一张简洁可折叠的 IUI 自检卡片。"
    }
}

import Foundation
import SwiftUI

// MARK: - Declarative Generative UI Protocol (StudyUI)

enum StudyUITextStyle: String, Codable, Sendable {
    case title
    case body
    case serifQuote
}

struct StudyUIQuizOption: Codable, Identifiable, Sendable, Equatable {
    let key: String
    let text: String
    var id: String { key }
}

/// Recursive, Sendable declarative node tree for lightweight interactive reading cards.
/// Supports 9 core primitives and gracefully degrades unknown types during decoding.
struct StudyUINode: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case split
        case card
        case vstack
        case text
        case quote
        case collapse
        case highlight
        case quiz
        case divider
        case unknown
    }

    let id: String
    let kind: Kind
    let rawType: String
    var title: String?
    var text: String?
    var textStyle: StudyUITextStyle?
    var anchorID: String?
    var isExpandedByDefault: Bool?
    var children: [StudyUINode]?
    var left: [StudyUINode]?
    var right: [StudyUINode]?
    var options: [StudyUIQuizOption]?
    var answerKey: String?
    var explanation: String?

    enum CodingKeys: String, CodingKey {
        case id, type, title, text, textStyle, anchorID
        case isExpandedByDefault, children, left, right
        case options, answerKey, explanation
    }

    init(
        id: String = UUID().uuidString,
        kind: Kind,
        rawType: String? = nil,
        title: String? = nil,
        text: String? = nil,
        textStyle: StudyUITextStyle? = nil,
        anchorID: String? = nil,
        isExpandedByDefault: Bool? = nil,
        children: [StudyUINode]? = nil,
        left: [StudyUINode]? = nil,
        right: [StudyUINode]? = nil,
        options: [StudyUIQuizOption]? = nil,
        answerKey: String? = nil,
        explanation: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.rawType = rawType ?? kind.rawValue
        self.title = title
        self.text = text
        self.textStyle = textStyle
        self.anchorID = anchorID
        self.isExpandedByDefault = isExpandedByDefault
        self.children = children
        self.left = left
        self.right = right
        self.options = options
        self.answerKey = answerKey
        self.explanation = explanation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let typeStr = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        self.rawType = typeStr
        self.kind = Kind(rawValue: typeStr) ?? .unknown
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.title = try? c.decode(String.self, forKey: .title)
        self.text = try? c.decode(String.self, forKey: .text)
        self.textStyle = try? c.decode(StudyUITextStyle.self, forKey: .textStyle)
        self.anchorID = try? c.decode(String.self, forKey: .anchorID)
        self.isExpandedByDefault = try? c.decode(Bool.self, forKey: .isExpandedByDefault)
        self.children = try? c.decode([StudyUINode].self, forKey: .children)
        self.left = try? c.decode([StudyUINode].self, forKey: .left)
        self.right = try? c.decode([StudyUINode].self, forKey: .right)
        self.options = try? c.decode([StudyUIQuizOption].self, forKey: .options)
        self.answerKey = try? c.decode(String.self, forKey: .answerKey)
        self.explanation = try? c.decode(String.self, forKey: .explanation)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(rawType, forKey: .type)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(textStyle, forKey: .textStyle)
        try c.encodeIfPresent(anchorID, forKey: .anchorID)
        try c.encodeIfPresent(isExpandedByDefault, forKey: .isExpandedByDefault)
        try c.encodeIfPresent(children, forKey: .children)
        try c.encodeIfPresent(left, forKey: .left)
        try c.encodeIfPresent(right, forKey: .right)
        try c.encodeIfPresent(options, forKey: .options)
        try c.encodeIfPresent(answerKey, forKey: .answerKey)
        try c.encodeIfPresent(explanation, forKey: .explanation)
    }
}

// MARK: - Tolerant JSON Parser

enum StudyUIParser {
    static func parse(json: String) -> StudyUINode {
        guard let data = json.data(using: .utf8) else {
            return fallbackNode(message: "无法读取 JSON 文本")
        }
        return parse(data: data)
    }

    static func parse(data: Data) -> StudyUINode {
        do {
            return try JSONDecoder().decode(StudyUINode.self, from: data)
        } catch {
            return fallbackNode(message: "内容仍在生成或格式待修正（\(error.localizedDescription)）")
        }
    }

    private static func fallbackNode(message: String) -> StudyUINode {
        StudyUINode(kind: .card, children: [
            StudyUINode(kind: .text, text: message, textStyle: .body)
        ])
    }
}

// MARK: - Editorial Minimalist Palette

private enum StudyUIPalette {
    static let hairline = Color(red: 0xD8 / 255.0, green: 0xDE / 255.0, blue: 0xE4 / 255.0)
    static let accent = Color(red: 0x4E / 255.0, green: 0x67 / 255.0, blue: 0x7D / 255.0)
    static let paperLight = Color(red: 0xFB / 255.0, green: 0xFA / 255.0, blue: 0xF7 / 255.0)
}

// MARK: - Native SwiftUI Renderer

struct DynamicNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var isExpanded: Bool
    @State private var selectedOptionKey: String?

    init(node: StudyUINode, activeAnchor: Binding<String?> = .constant(nil)) {
        self.node = node
        self._activeAnchor = activeAnchor
        self._isExpanded = State(initialValue: node.isExpandedByDefault ?? false)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(.secondarySystemBackground) : StudyUIPalette.paperLight
    }

    private var dividerColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : StudyUIPalette.hairline
    }

    private var isAnchorHighlighted: Bool {
        guard let anchor = node.anchorID, !anchor.isEmpty else { return false }
        return activeAnchor == anchor
    }

    var body: some View {
        switch node.kind {
        case .split:
            splitView
        case .card:
            cardView
        case .vstack:
            VStack(alignment: .leading, spacing: 10) {
                ForEach(node.children ?? []) { child in
                    DynamicNodeView(node: child, activeAnchor: $activeAnchor)
                }
            }
        case .text:
            textView
        case .quote:
            quoteView
        case .collapse:
            collapseView
        case .highlight:
            highlightView
        case .quiz:
            quizView
        case .divider:
            Rectangle()
                .fill(dividerColor)
                .frame(height: 0.75)
                .padding(.vertical, 4)
        case .unknown:
            Text(node.text ?? "未识别的组件：\(node.rawType)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(dividerColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder
    private var splitView: some View {
        let leftNodes = node.left ?? []
        let rightNodes = node.right ?? []
        if sizeClass == .compact {
            VStack(alignment: .leading, spacing: 12) {
                paneColumn(leftNodes)
                Rectangle().fill(dividerColor).frame(height: 0.75)
                paneColumn(rightNodes)
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                paneColumn(leftNodes).frame(maxWidth: .infinity, alignment: .leading)
                Rectangle().fill(dividerColor).frame(width: 0.75)
                paneColumn(rightNodes).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func paneColumn(_ nodes: [StudyUINode]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(nodes) { child in
                DynamicNodeView(node: child, activeAnchor: $activeAnchor)
            }
        }
    }

    private var cardView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.system(.subheadline, design: .serif, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            ForEach(node.children ?? []) { child in
                DynamicNodeView(node: child, activeAnchor: $activeAnchor)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isAnchorHighlighted ? StudyUIPalette.accent : dividerColor, lineWidth: isAnchorHighlighted ? 1.4 : 0.75)
        )
    }

    @ViewBuilder
    private var textView: some View {
        let content = node.text ?? ""
        switch node.textStyle ?? .body {
        case .title:
            Text(content)
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(.primary)
        case .serifQuote:
            Text(content)
                .font(.system(.body, design: .serif))
                .italic()
                .foregroundStyle(.secondary)
                .lineSpacing(5)
        case .body:
            Text(content)
                .font(.system(.subheadline, design: .default))
                .foregroundStyle(.primary.opacity(0.92))
                .lineSpacing(4)
        }
    }

    private var quoteView: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isAnchorHighlighted ? StudyUIPalette.accent : dividerColor)
                .frame(width: 2.5)
            Text(node.text ?? "")
                .font(.system(.subheadline, design: .serif))
                .foregroundStyle(.primary.opacity(0.86))
                .lineSpacing(5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { toggleAnchor() }
    }

    private var collapseView: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                    if let anchor = node.anchorID, !anchor.isEmpty {
                        activeAnchor = isExpanded ? anchor : nil
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(node.title ?? "展开解析")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isAnchorHighlighted ? StudyUIPalette.accent : .primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Rectangle().fill(dividerColor).frame(height: 0.75)
                VStack(alignment: .leading, spacing: 8) {
                    if let body = node.text, !body.isEmpty {
                        Text(body)
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineSpacing(4)
                    }
                    ForEach(node.children ?? []) { child in
                        DynamicNodeView(node: child, activeAnchor: $activeAnchor)
                    }
                }
                .padding(12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isAnchorHighlighted ? StudyUIPalette.accent : dividerColor, lineWidth: isAnchorHighlighted ? 1.4 : 0.75)
        )
    }

    private var highlightView: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { toggleAnchor() }
        } label: {
            Text(node.text ?? "")
                .font(.footnote.weight(.medium))
                .foregroundStyle(isAnchorHighlighted ? Color.white : StudyUIPalette.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isAnchorHighlighted ? StudyUIPalette.accent : StudyUIPalette.accent.opacity(0.11),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private var quizView: some View {
        let answer = node.answerKey ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            if let prompt = node.text, !prompt.isEmpty {
                Text(prompt)
                    .font(.system(.subheadline, design: .serif, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineSpacing(4)
            }
            ForEach(node.options ?? []) { option in
                let isSelected = selectedOptionKey == option.key
                let isCorrect = option.key == answer
                let strokeColor: Color = {
                    guard selectedOptionKey != nil else { return dividerColor }
                    if isCorrect { return .green }
                    if isSelected { return .red }
                    return dividerColor
                }()
                let bgColor: Color = {
                    guard selectedOptionKey != nil else { return cardBackground }
                    if isCorrect { return Color.green.opacity(0.10) }
                    if isSelected { return Color.red.opacity(0.09) }
                    return cardBackground
                }()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedOptionKey = option.key }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(option.key).")
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(isCorrect && selectedOptionKey != nil ? .green : (isSelected ? .red : StudyUIPalette.accent))
                        Text(option.text)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(bgColor, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(strokeColor, lineWidth: 0.9))
                }
                .buttonStyle(.plain)
            }
            if selectedOptionKey != nil, let explanation = node.explanation, !explanation.isEmpty {
                Text(selectedOptionKey == answer ? "正确 · \(explanation)" : "解析 · 正确答案 \(answer)。\(explanation)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .padding(.top, 2)
            }
        }
        .padding(14)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(dividerColor, lineWidth: 0.75))
    }

    private func toggleAnchor() {
        guard let anchor = node.anchorID, !anchor.isEmpty else { return }
        activeAnchor = (activeAnchor == anchor) ? nil : anchor
    }
}

// MARK: - Demo Fixtures & Preview

enum StudyUIDemoFixtures {
    static let openUIReadingCardJSON = #"""
    {
      "id": "demo-root",
      "type": "vstack",
      "children": [
        { "id": "h1", "type": "text", "text": "OpenUI 与生成式 UI", "textStyle": "title" },
        {
          "id": "split-1",
          "type": "split",
          "left": [
            {
              "id": "orig-card",
              "type": "card",
              "title": "原文摘录",
              "children": [
                {
                  "id": "q1",
                  "type": "quote",
                  "anchorID": "protocol",
                  "text": "模型不再吐出冗长的 HTML，而是输出受约束的声明式节点树，由原生组件直接渲染并响应交互。"
                },
                { "id": "tag1", "type": "highlight", "anchorID": "protocol", "text": "受约束声明式协议" }
              ]
            }
          ],
          "right": [
            {
              "id": "check-1",
              "type": "collapse",
              "anchorID": "protocol",
              "title": "核查卡 · 与纯 WebView 的区别",
              "isExpandedByDefault": true,
              "text": "原生 SwiftUI 节点直接参与字体缩放、深色模式、无障碍和触控反馈，解析失败或遇到未知字段也能优雅降级。"
            }
          ]
        },
        { "id": "div-1", "type": "divider" },
        {
          "id": "quiz-1",
          "type": "quiz",
          "text": "语文选择题复盘：下列对“受约束声明式协议”在阅读场景中的作用，概括最准确的一项是？",
          "options": [
            { "key": "A", "text": "完全替代教材原文，不再需要核对出处" },
            { "key": "B", "text": "以有限原语稳定承载结构与交互，同时保留优雅降级空间" },
            { "key": "C", "text": "让模型自由编写任意脚本代码以追求花哨动效" },
            { "key": "D", "text": "必须联网执行第三方前端框架才能完成基础排版" }
          ],
          "answerKey": "B",
          "explanation": "原语集合受控可避免输出失控和运行时崩溃，原生渲染也兼顾纸感与性能。"
        }
      ]
    }
    """#

    static var openUIReadingCard: StudyUINode {
        StudyUIParser.parse(json: openUIReadingCardJSON)
    }
}

private struct StudyUIDemoPreviewHost: View {
    @State private var activeAnchor: String? = "protocol"

    var body: some View {
        ScrollView {
            DynamicNodeView(node: StudyUIDemoFixtures.openUIReadingCard, activeAnchor: $activeAnchor)
                .padding(20)
        }
        .background(Color(.systemGroupedBackground))
    }
}

#Preview("StudyUI · OpenUI 双栏卡") {
    StudyUIDemoPreviewHost()
}

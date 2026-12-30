import Foundation
import SwiftUI

private struct StudyUIOnJumpToPageKey: EnvironmentKey {
    static let defaultValue: ((Int) -> Void)? = nil
}

private struct StudyUICurrentPageIndexKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    /// Callback fired by `.jumpToPage` actions. Receives a 0-based `pageIndex`.
    var studyUIOnJumpToPage: ((Int) -> Void)? {
        get { self[StudyUIOnJumpToPageKey.self] }
        set { self[StudyUIOnJumpToPageKey.self] = newValue }
    }

    /// Optional 0-based current PDF page index used to evaluate `StudyUINode.pageRange` visibility.
    var studyUICurrentPageIndex: Int? {
        get { self[StudyUICurrentPageIndexKey.self] }
        set { self[StudyUICurrentPageIndexKey.self] = newValue }
    }
}

// MARK: - Declarative Generative UI Protocol (StudyUI v2, 100% v1 Backward Compatible)

enum StudyUITextStyle: String, Codable, Sendable {
    case title
    case body
    case serifQuote
}

enum StudyUIColorToken: String, Codable, Sendable {
    case background
    case surface
    case muted
    case accent
    case success
    case warning
    case danger
    case ink
    case secondary
    case clear
}

enum StudyUIAlignment: String, Codable, Sendable {
    case leading
    case center
    case trailing
}

struct StudyUIStyle: Codable, Sendable, Equatable {
    var padding: Double?
    var spacing: Double?
    var cornerRadius: Double?
    var colorToken: StudyUIColorToken?
    var fontScale: Double?
    var alignment: StudyUIAlignment?
    var lineHeight: Double?
    var hidden: Bool?
}

/// Arbitrary recursive JSON value used to preserve unknown schema fields across decode/encode round-trips.
enum StudyJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([StudyJSONValue])
    case object([String: StudyJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([StudyJSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: StudyJSONValue].self) {
            self = .object(obj)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        case .string(let s): try container.encode(s)
        case .array(let arr): try container.encode(arr)
        case .object(let obj): try container.encode(obj)
        }
    }
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

/// Type-safe JSON primitive for page-level `state`, `when` conditions, and `setState` actions.
enum StudyUIValue: Codable, Sendable, Equatable {
    case string(String)
    case bool(Bool)
    case number(Double)
    case stringArray([String])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let arr = try? c.decode([String].self) {
            self = .stringArray(arr)
        } else {
            self = .string("")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .stringArray(let arr): try c.encode(arr)
        }
    }

    var asString: String {
        switch self {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n.rounded() == n ? String(Int(n)) : String(n)
        case .stringArray(let arr): return arr.joined(separator: ",")
        }
    }

    var asBool: Bool {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s.lowercased() == "true" || s == "1"
        case .stringArray(let arr): return !arr.isEmpty
        }
    }

    var asDouble: Double {
        switch self {
        case .number(let n): return n
        case .bool(let b): return b ? 1 : 0
        case .string(let s): return Double(s) ?? 0
        case .stringArray(let arr): return Double(arr.count)
        }
    }

    var asStringArray: [String] {
        switch self {
        case .stringArray(let arr): return arr
        case .string(let s): return s.isEmpty ? [] : [s]
        default: return []
        }
    }
}

struct StudyUICondition: Codable, Sendable, Equatable {
    var key: String
    var eq: StudyUIValue?
    var neq: StudyUIValue?
    var isTrue: Bool?
    var isFalse: Bool?
    var gt: Double?
    var lt: Double?
    var gte: Double?
    var lte: Double?

    func evaluate(in state: [String: StudyUIValue]) -> Bool {
        let current = state[key]
        if let eq, current != eq { return false }
        if let neq, current == neq { return false }
        if isTrue == true, (current?.asBool ?? false) == false { return false }
        if isFalse == true, (current?.asBool ?? false) == true { return false }
        if let gt, (current?.asDouble ?? 0) <= gt { return false }
        if let lt, (current?.asDouble ?? 0) >= lt { return false }
        if let gte, (current?.asDouble ?? 0) < gte { return false }
        if let lte, (current?.asDouble ?? 0) > lte { return false }
        return true
    }
}

struct StudyUIAction: Codable, Sendable, Equatable {
    enum ActionType: String, Codable, Sendable {
        case setState
        case toggleState
        case jumpToAnchor
        case jumpToPage
        case openURL
        case copyText
        case resetState
        case triggerAI
        case unknown
    }

    var type: ActionType
    var key: String?
    var value: StudyUIValue?
    var anchorID: String?
    /// 0-based target page index for `.jumpToPage` (v2 preferred).
    var pageIndex: Int?
    /// 1-based target page number for `.jumpToPage` (converted to 0-based `pageIndex` on dispatch).
    var page: Int?
    var url: String?
    var text: String?
    var prompt: String?
    var unknownFields: [String: StudyJSONValue]? = nil

    enum CodingKeys: String, CodingKey, CaseIterable {
        case type, key, value, anchorID, pageIndex, page, url, text, prompt
    }

    init(
        type: ActionType,
        key: String? = nil,
        value: StudyUIValue? = nil,
        anchorID: String? = nil,
        pageIndex: Int? = nil,
        page: Int? = nil,
        url: String? = nil,
        text: String? = nil,
        prompt: String? = nil,
        unknownFields: [String: StudyJSONValue]? = nil
    ) {
        self.type = type
        self.key = key
        self.value = value
        self.anchorID = anchorID
        self.pageIndex = pageIndex
        self.page = page
        self.url = url
        self.text = text
        self.prompt = prompt
        self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        self.type = ActionType(rawValue: raw) ?? .unknown
        self.key = try? c.decode(String.self, forKey: .key)
        self.value = try? c.decode(StudyUIValue.self, forKey: .value)
        self.anchorID = try? c.decode(String.self, forKey: .anchorID)
        self.pageIndex = try? c.decode(Int.self, forKey: .pageIndex)
        self.page = try? c.decode(Int.self, forKey: .page)
        self.url = try? c.decode(String.self, forKey: .url)
        self.text = try? c.decode(String.self, forKey: .text)
        self.prompt = try? c.decode(String.self, forKey: .prompt)

        let knownKeys = Set(CodingKeys.allCases.map(\.stringValue))
        let dynamic = try decoder.container(keyedBy: DynamicCodingKey.self)
        var extras: [String: StudyJSONValue] = [:]
        for key in dynamic.allKeys where !knownKeys.contains(key.stringValue) {
            if let value = try? dynamic.decode(StudyJSONValue.self, forKey: key) {
                extras[key.stringValue] = value
            }
        }
        self.unknownFields = extras.isEmpty ? nil : extras
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type.rawValue, forKey: .type)
        try c.encodeIfPresent(key, forKey: .key)
        try c.encodeIfPresent(value, forKey: .value)
        try c.encodeIfPresent(anchorID, forKey: .anchorID)
        try c.encodeIfPresent(pageIndex, forKey: .pageIndex)
        try c.encodeIfPresent(page, forKey: .page)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(prompt, forKey: .prompt)
        if let unknownFields, !unknownFields.isEmpty {
            var dynamic = encoder.container(keyedBy: DynamicCodingKey.self)
            for (k, v) in unknownFields {
                if let key = DynamicCodingKey(stringValue: k) {
                    try dynamic.encode(v, forKey: key)
                }
            }
        }
    }
}

struct StudyUIQuizOption: Codable, Identifiable, Sendable, Equatable {
    let key: String
    let text: String
    var id: String { key }
}

struct StudyUIChecklistItem: Codable, Identifiable, Sendable, Equatable {
    let id: String
    let text: String
    var checked: Bool?
}

struct StudyUIKeyValuePair: Codable, Identifiable, Sendable, Equatable {
    let key: String
    let value: String
    var id: String { "\(key):\(value)" }
}

struct StudyUIStepItem: Codable, Identifiable, Sendable, Equatable {
    let title: String
    var detail: String?
    var tag: String?
    var id: String { "\(title):\(tag ?? "")" }
}

struct StudyUIActionItem: Codable, Identifiable, Sendable, Equatable {
    let title: String
    var icon: String?
    var variant: String?
    var actions: [StudyUIAction]?
    var id: String { title }
}

struct StudyUINode: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case split, card, vstack, hstack, zstack, grid, scroll, spacer, divider, badge, chip
        case text, quote, collapse, highlight, quiz, noteArea
        case tabs, segmented, callout, tip, warning, keyPoint, checklist, flashcard
        case fillBlank, cloze, table, kvList, progressBar, stepper, counter
        case timeline, steps, image, formula, button, actionRow
        case unknown
    }

    let id: String
    let kind: Kind
    let rawType: String
    var schemaVersion: Int?
    /// Logical document name or filename that this companion card targets (v1).
    var targetDocument: String?
    /// Stable normalized document key that this companion card targets (v2).
    var targetDocumentKey: String?
    /// Optional 1-based target page number for page-scoped v2 cards.
    var targetPage: Int?
    /// Optional monotonic revision number for hot-update tracking (v2).
    var revision: Int?
    /// Optional 1-based page routing table (e.g. `"1": { ... }, "2": { ... }`) for multi-page single-file cards.
    var pages: [String: StudyUINode]?
    /// Optional 1-based inclusive page range `[start, end]` restricting node visibility.
    var pageRange: [Int]?
    /// Optional ISO-8601 timestamp describing when the card was last updated.
    var updatedAt: String?

    var title: String?
    var text: String?
    var textStyle: StudyUITextStyle?
    var anchorID: String?
    var isExpandedByDefault: Bool?
    var noteHeight: CGFloat?
    var placeholder: String?
    var children: [StudyUINode]?
    var left: [StudyUINode]?
    var right: [StudyUINode]?
    var options: [StudyUIQuizOption]?
    var answerKey: String?
    var explanation: String?

    var style: StudyUIStyle?
    var state: [String: StudyUIValue]?
    var bind: String?
    var when: StudyUICondition?
    var actions: [StudyUIAction]?
    var ratio: Double?
    var columns: Int?
    var axis: String?
    var maxHeight: Double?
    var minLength: Double?
    var icon: String?
    var variant: String?
    var systemName: String?
    var url: String?
    var caption: String?
    var front: String?
    var back: String?
    var hint: String?
    var blanks: [String]?
    var items: [StudyUIChecklistItem]?
    var actionItems: [StudyUIActionItem]?
    var headers: [String]?
    var rows: [[String]]?
    var pairs: [StudyUIKeyValuePair]?
    var steps: [StudyUIStepItem]?
    var value: Double?
    var minValue: Double?
    var maxValue: Double?
    var stepSize: Double?
    var unit: String?
    var unknownFields: [String: StudyJSONValue]? = nil

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, type, schemaVersion
        case targetDocument, targetDocumentKey, targetPage, revision
        case pages, pageRange, updatedAt
        case title, text, textStyle, anchorID
        case isExpandedByDefault, noteHeight, placeholder
        case children, left, right
        case options, answerKey, explanation
        case style, state, bind, when, actions
        case ratio, columns, axis, maxHeight, minLength
        case icon, variant, systemName, url, caption
        case front, back, hint, blanks
        case items, headers, rows, pairs, steps
        case value, unit
        case minValue = "min"
        case maxValue = "max"
        case stepSize = "step"
    }

    init(
        id: String = UUID().uuidString,
        kind: Kind,
        rawType: String? = nil,
        schemaVersion: Int? = nil,
        targetDocument: String? = nil,
        targetDocumentKey: String? = nil,
        targetPage: Int? = nil,
        revision: Int? = nil,
        pages: [String: StudyUINode]? = nil,
        pageRange: [Int]? = nil,
        updatedAt: String? = nil,
        title: String? = nil,
        text: String? = nil,
        textStyle: StudyUITextStyle? = nil,
        anchorID: String? = nil,
        isExpandedByDefault: Bool? = nil,
        noteHeight: CGFloat? = nil,
        placeholder: String? = nil,
        children: [StudyUINode]? = nil,
        left: [StudyUINode]? = nil,
        right: [StudyUINode]? = nil,
        options: [StudyUIQuizOption]? = nil,
        answerKey: String? = nil,
        explanation: String? = nil,
        style: StudyUIStyle? = nil,
        state: [String: StudyUIValue]? = nil,
        bind: String? = nil,
        when: StudyUICondition? = nil,
        actions: [StudyUIAction]? = nil,
        unknownFields: [String: StudyJSONValue]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.rawType = rawType ?? kind.rawValue
        self.schemaVersion = schemaVersion
        self.targetDocument = targetDocument
        self.targetDocumentKey = targetDocumentKey
        self.targetPage = targetPage
        self.revision = revision
        self.pages = pages
        self.pageRange = pageRange
        self.updatedAt = updatedAt
        self.title = title
        self.text = text
        self.textStyle = textStyle
        self.anchorID = anchorID
        self.isExpandedByDefault = isExpandedByDefault
        self.noteHeight = noteHeight
        self.placeholder = placeholder
        self.children = children
        self.left = left
        self.right = right
        self.options = options
        self.answerKey = answerKey
        self.explanation = explanation
        self.style = style
        self.state = state
        self.bind = bind
        self.when = when
        self.actions = actions
        self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let typeStr = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        self.rawType = typeStr
        self.kind = Kind(rawValue: typeStr) ?? .unknown
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.schemaVersion = try? c.decode(Int.self, forKey: .schemaVersion)
        self.targetDocument = try? c.decode(String.self, forKey: .targetDocument)
        self.targetDocumentKey = try? c.decode(String.self, forKey: .targetDocumentKey)
        self.targetPage = try? c.decode(Int.self, forKey: .targetPage)
        self.revision = try? c.decode(Int.self, forKey: .revision)
        self.pages = try? c.decode([String: StudyUINode].self, forKey: .pages)
        self.pageRange = try? c.decode([Int].self, forKey: .pageRange)
        self.updatedAt = try? c.decode(String.self, forKey: .updatedAt)
        self.title = try? c.decode(String.self, forKey: .title)
        self.text = try? c.decode(String.self, forKey: .text)
        self.textStyle = try? c.decode(StudyUITextStyle.self, forKey: .textStyle)
        self.anchorID = try? c.decode(String.self, forKey: .anchorID)
        self.isExpandedByDefault = try? c.decode(Bool.self, forKey: .isExpandedByDefault)
        if let h = try? c.decode(Double.self, forKey: .noteHeight) {
            self.noteHeight = CGFloat(h)
        }
        self.placeholder = try? c.decode(String.self, forKey: .placeholder)
        self.children = try? c.decode([StudyUINode].self, forKey: .children)
        self.left = try? c.decode([StudyUINode].self, forKey: .left)
        self.right = try? c.decode([StudyUINode].self, forKey: .right)
        self.options = try? c.decode([StudyUIQuizOption].self, forKey: .options)
        self.answerKey = try? c.decode(String.self, forKey: .answerKey)
        self.explanation = try? c.decode(String.self, forKey: .explanation)
        self.style = try? c.decode(StudyUIStyle.self, forKey: .style)
        self.state = try? c.decode([String: StudyUIValue].self, forKey: .state)
        self.bind = try? c.decode(String.self, forKey: .bind)
        self.when = try? c.decode(StudyUICondition.self, forKey: .when)
        self.actions = try? c.decode([StudyUIAction].self, forKey: .actions)
        self.ratio = try? c.decode(Double.self, forKey: .ratio)
        self.columns = try? c.decode(Int.self, forKey: .columns)
        self.axis = try? c.decode(String.self, forKey: .axis)
        self.maxHeight = try? c.decode(Double.self, forKey: .maxHeight)
        self.minLength = try? c.decode(Double.self, forKey: .minLength)
        self.icon = try? c.decode(String.self, forKey: .icon)
        self.variant = try? c.decode(String.self, forKey: .variant)
        self.systemName = try? c.decode(String.self, forKey: .systemName)
        self.url = try? c.decode(String.self, forKey: .url)
        self.caption = try? c.decode(String.self, forKey: .caption)
        self.front = try? c.decode(String.self, forKey: .front)
        self.back = try? c.decode(String.self, forKey: .back)
        self.hint = try? c.decode(String.self, forKey: .hint)
        self.blanks = try? c.decode([String].self, forKey: .blanks)
        self.headers = try? c.decode([String].self, forKey: .headers)
        self.rows = try? c.decode([[String]].self, forKey: .rows)
        self.pairs = try? c.decode([StudyUIKeyValuePair].self, forKey: .pairs)
        self.steps = try? c.decode([StudyUIStepItem].self, forKey: .steps)
        self.value = try? c.decode(Double.self, forKey: .value)
        self.minValue = try? c.decode(Double.self, forKey: .minValue)
        self.maxValue = try? c.decode(Double.self, forKey: .maxValue)
        self.stepSize = try? c.decode(Double.self, forKey: .stepSize)
        self.unit = try? c.decode(String.self, forKey: .unit)
        if self.kind == .actionRow {
            self.actionItems = try? c.decode([StudyUIActionItem].self, forKey: .items)
        } else {
            self.items = try? c.decode([StudyUIChecklistItem].self, forKey: .items)
        }

        let knownKeys = Set(CodingKeys.allCases.map(\.stringValue))
        let dynamic = try decoder.container(keyedBy: DynamicCodingKey.self)
        var extras: [String: StudyJSONValue] = [:]
        for key in dynamic.allKeys where !knownKeys.contains(key.stringValue) {
            if let value = try? dynamic.decode(StudyJSONValue.self, forKey: key) {
                extras[key.stringValue] = value
            }
        }
        self.unknownFields = extras.isEmpty ? nil : extras
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(rawType, forKey: .type)
        try c.encodeIfPresent(schemaVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(targetDocument, forKey: .targetDocument)
        try c.encodeIfPresent(targetDocumentKey, forKey: .targetDocumentKey)
        try c.encodeIfPresent(targetPage, forKey: .targetPage)
        try c.encodeIfPresent(revision, forKey: .revision)
        try c.encodeIfPresent(pages, forKey: .pages)
        try c.encodeIfPresent(pageRange, forKey: .pageRange)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(textStyle, forKey: .textStyle)
        try c.encodeIfPresent(anchorID, forKey: .anchorID)
        try c.encodeIfPresent(isExpandedByDefault, forKey: .isExpandedByDefault)
        try c.encodeIfPresent(noteHeight.map(Double.init), forKey: .noteHeight)
        try c.encodeIfPresent(placeholder, forKey: .placeholder)
        try c.encodeIfPresent(children, forKey: .children)
        try c.encodeIfPresent(left, forKey: .left)
        try c.encodeIfPresent(right, forKey: .right)
        try c.encodeIfPresent(options, forKey: .options)
        try c.encodeIfPresent(answerKey, forKey: .answerKey)
        try c.encodeIfPresent(explanation, forKey: .explanation)
        try c.encodeIfPresent(style, forKey: .style)
        try c.encodeIfPresent(state, forKey: .state)
        try c.encodeIfPresent(bind, forKey: .bind)
        try c.encodeIfPresent(when, forKey: .when)
        try c.encodeIfPresent(actions, forKey: .actions)
        try c.encodeIfPresent(ratio, forKey: .ratio)
        try c.encodeIfPresent(columns, forKey: .columns)
        try c.encodeIfPresent(axis, forKey: .axis)
        try c.encodeIfPresent(maxHeight, forKey: .maxHeight)
        try c.encodeIfPresent(minLength, forKey: .minLength)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(variant, forKey: .variant)
        try c.encodeIfPresent(systemName, forKey: .systemName)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(caption, forKey: .caption)
        try c.encodeIfPresent(front, forKey: .front)
        try c.encodeIfPresent(back, forKey: .back)
        try c.encodeIfPresent(hint, forKey: .hint)
        try c.encodeIfPresent(blanks, forKey: .blanks)
        try c.encodeIfPresent(headers, forKey: .headers)
        try c.encodeIfPresent(rows, forKey: .rows)
        try c.encodeIfPresent(pairs, forKey: .pairs)
        try c.encodeIfPresent(steps, forKey: .steps)
        try c.encodeIfPresent(value, forKey: .value)
        try c.encodeIfPresent(minValue, forKey: .minValue)
        try c.encodeIfPresent(maxValue, forKey: .maxValue)
        try c.encodeIfPresent(stepSize, forKey: .stepSize)
        try c.encodeIfPresent(unit, forKey: .unit)
        if kind == .actionRow {
            try c.encodeIfPresent(actionItems, forKey: .items)
        } else {
            try c.encodeIfPresent(items, forKey: .items)
        }
        if let unknownFields, !unknownFields.isEmpty {
            var dynamic = encoder.container(keyedBy: DynamicCodingKey.self)
            for (k, v) in unknownFields {
                if let key = DynamicCodingKey(stringValue: k) {
                    try dynamic.encode(v, forKey: key)
                }
            }
        }
    }
}

// MARK: - Tolerant JSON Parser

enum StudyUIParser {
    private static let sharedDecoder = JSONDecoder()

    static func parse(json: String) -> StudyUINode {
        guard let data = json.data(using: .utf8) else {
            return fallbackNode(message: "无法读取 JSON 文本")
        }
        return parse(data: data)
    }

    static func parse(data: Data) -> StudyUINode {
        do {
            return try sharedDecoder.decode(StudyUINode.self, from: data)
        } catch {
            return fallbackNode(message: "内容仍在生成或格式待修正（\(error.localizedDescription)）")
        }
    }

    static func validate(data: Data) -> StudyUINode? {
        try? sharedDecoder.decode(StudyUINode.self, from: data)
    }

    private static func fallbackNode(message: String) -> StudyUINode {
        StudyUINode(kind: .card, children: [
            StudyUINode(kind: .text, text: message, textStyle: .body)
        ])
    }
}

// MARK: - Demo Fixtures & Preview

enum StudyUIDemoFixtures {
    static let openUIReadingCardJSON = #"""
    {
      "schemaVersion": 1,
      "id": "demo-root",
      "type": "vstack",
      "state": { "tab": "overview", "score": 8 },
      "children": [
        { "id": "h1", "type": "text", "text": "OpenUI 与生成式 UI", "textStyle": "title" },
        {
          "id": "tabs-1",
          "type": "tabs",
          "bind": "tab",
          "options": [
            { "key": "overview", "text": "概览" },
            { "key": "drill", "text": "练习" }
          ]
        },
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
              "text": "原生 SwiftUI 节点直接参与字体缩放、深色模式、无障碍和触控反馈，解析失败或遇到未知字段也能优雅降级。",
              "children": [
                { "id": "note-demo", "type": "noteArea", "title": "课堂笔记", "placeholder": "在此用 Apple Pencil 记笔记…", "noteHeight": 120 }
              ]
            }
          ]
        }
      ]
    }
    """#

    static var openUIReadingCard: StudyUINode {
        StudyUIParser.parse(json: openUIReadingCardJSON)
    }
}

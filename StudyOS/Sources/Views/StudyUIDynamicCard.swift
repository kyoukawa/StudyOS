import Foundation
@preconcurrency import PencilKit
import SwiftUI
import UIKit

private struct StudyUISharedToolPickerKey: EnvironmentKey {
    static let defaultValue: PKToolPicker? = nil
}

extension EnvironmentValues {
    var studyUISharedToolPicker: PKToolPicker? {
        get { self[StudyUISharedToolPickerKey.self] }
        set { self[StudyUISharedToolPickerKey.self] = newValue }
    }
}


// MARK: - Declarative Generative UI Protocol (StudyUI v1)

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
        case .number(let n):
            return n.rounded() == n ? String(Int(n)) : String(n)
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
    var url: String?
    var text: String?
    var prompt: String?

    init(
        type: ActionType,
        key: String? = nil,
        value: StudyUIValue? = nil,
        anchorID: String? = nil,
        url: String? = nil,
        text: String? = nil,
        prompt: String? = nil
    ) {
        self.type = type
        self.key = key
        self.value = value
        self.anchorID = anchorID
        self.url = url
        self.text = text
        self.prompt = prompt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        self.type = ActionType(rawValue: raw) ?? .unknown
        self.key = try? c.decode(String.self, forKey: .key)
        self.value = try? c.decode(StudyUIValue.self, forKey: .value)
        self.anchorID = try? c.decode(String.self, forKey: .anchorID)
        self.url = try? c.decode(String.self, forKey: .url)
        self.text = try? c.decode(String.self, forKey: .text)
        self.prompt = try? c.decode(String.self, forKey: .prompt)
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

/// Recursive, Sendable declarative node tree for StudyOS SDUI hot-update cards
/// and classroom dual-column review sheets with embedded PencilKit note areas.
struct StudyUINode: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        // Core & Layout primitives
        case split
        case card
        case vstack
        case hstack
        case zstack
        case grid
        case scroll
        case spacer
        case divider
        case badge
        case chip

        // Existing study controls
        case text
        case quote
        case collapse
        case highlight
        case quiz
        case noteArea

        // Rich SDUI study widgets
        case tabs
        case segmented
        case callout
        case tip
        case warning
        case keyPoint
        case checklist
        case flashcard
        case fillBlank
        case cloze
        case table
        case kvList
        case progressBar
        case stepper
        case counter
        case timeline
        case steps
        case image
        case formula
        case button
        case actionRow

        // Forward compatibility fallback
        case unknown
    }

    let id: String
    let kind: Kind
    let rawType: String
    var schemaVersion: Int?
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

    // SDUI layout, state & actions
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

    enum CodingKeys: String, CodingKey {
        case id, type, schemaVersion, title, text, textStyle, anchorID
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
        actions: [StudyUIAction]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.rawType = rawType ?? kind.rawValue
        self.schemaVersion = schemaVersion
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
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let typeStr = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        self.rawType = typeStr
        self.kind = Kind(rawValue: typeStr) ?? .unknown
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.schemaVersion = try? c.decode(Int.self, forKey: .schemaVersion)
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
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(rawType, forKey: .type)
        try c.encodeIfPresent(schemaVersion, forKey: .schemaVersion)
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

    static func validate(data: Data) -> StudyUINode? {
        try? JSONDecoder().decode(StudyUINode.self, from: data)
    }

    private static func fallbackNode(message: String) -> StudyUINode {
        StudyUINode(kind: .card, children: [
            StudyUINode(kind: .text, text: message, textStyle: .body)
        ])
    }
}

// MARK: - Per-Document Page State Store (Persisted via UserDefaults)

@MainActor
final class StudyUIPageStateStore: ObservableObject {
    @Published var values: [String: StudyUIValue] = [:]
    let docID: String
    private let defaults: [String: StudyUIValue]
    private var storageKey: String { "studyui.state.\(docID)" }

    init(docID: String, defaults: [String: StudyUIValue] = [:]) {
        self.docID = docID
        self.defaults = defaults
        var merged = defaults
        if let raw = UserDefaults.standard.data(forKey: "studyui.state.\(docID)"),
           let decoded = try? JSONDecoder().decode([String: StudyUIValue].self, from: raw) {
            for (k, v) in decoded {
                merged[k] = v
            }
        }
        self.values = merged
    }

    func set(_ key: String, value: StudyUIValue) {
        values[key] = value
        persist()
    }

    func toggle(_ key: String) {
        let next = !(values[key]?.asBool ?? false)
        set(key, value: .bool(next))
    }

    func reset(key: String? = nil) {
        if let key {
            values[key] = defaults[key]
        } else {
            values = defaults
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

// MARK: - Hot-Update Card Store (Drive Cache + Local Mounted Folder + Bundled Fallback)

struct StudyUICardDescriptor: Identifiable, Sendable, Equatable {
    enum Source: String, Sendable {
        case driveCache = "云盘热更"
        case localFolder = "本地目录"
        case bundled = "内置保底"
    }

    let id: String
    let title: String
    let fileName: String
    let url: URL
    let source: Source
    let modifiedAt: Date
}

@MainActor
final class StudyUICardStore: ObservableObject {
    static let shared = StudyUICardStore()
    static let cardsDirectoryName = "StudyOS_Cards"

    @Published private(set) var cards: [StudyUICardDescriptor] = []
    @Published private(set) var isRefreshing: Bool = false
    @Published var lastRefreshMessage: String?

    private init() {
        reloadLocalCatalog(mountedRootURL: nil)
    }

    static var cacheDirectoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent(cardsDirectoryName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func reloadLocalCatalog(mountedRootURL: URL?) {
        var byID: [String: StudyUICardDescriptor] = [:]
        let fm = FileManager.default

        func ingest(url: URL, source: StudyUICardDescriptor.Source) {
            let name = url.lastPathComponent
            guard name.lowercased().hasSuffix(".studyui.json") else { return }
            guard let data = try? Data(contentsOf: url),
                  let node = StudyUIParser.validate(data: data) else {
                return
            }
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let modified = (attrs?[.modificationDate] as? Date) ?? Date.distantPast
            let displayTitle = node.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (displayTitle?.isEmpty == false ? displayTitle! : name.replacingOccurrences(of: ".studyui.json", with: ""))
            let descriptor = StudyUICardDescriptor(
                id: node.id,
                title: resolvedTitle,
                fileName: name,
                url: url,
                source: source,
                modifiedAt: modified
            )
            if let existing = byID[node.id] {
                if modified >= existing.modifiedAt {
                    byID[node.id] = descriptor
                }
            } else {
                byID[node.id] = descriptor
            }
        }

        if let resURL = Bundle.main.resourceURL,
           let items = try? fm.contentsOfDirectory(at: resURL, includingPropertiesForKeys: nil) {
            for url in items { ingest(url: url, source: .bundled) }
        }

        let cacheURL = Self.cacheDirectoryURL
        if let items = try? fm.contentsOfDirectory(at: cacheURL, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in items { ingest(url: url, source: .driveCache) }
        }

        if let root = mountedRootURL {
            let accessed = root.startAccessingSecurityScopedResource()
            defer { if accessed { root.stopAccessingSecurityScopedResource() } }
            if let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    ingest(url: url, source: .localFolder)
                }
            }
        }

        cards = byID.values.sorted { lhs, rhs in
            if lhs.source != rhs.source {
                let rank: (StudyUICardDescriptor.Source) -> Int = { src in
                    switch src {
                    case .driveCache: return 0
                    case .localFolder: return 1
                    case .bundled: return 2
                    }
                }
                return rank(lhs.source) < rank(rhs.source)
            }
            return lhs.modifiedAt > rhs.modifiedAt
        }
    }

    /// Strictly matches a `.studyui.json` descriptor to the active PDF document.
    /// Returns `nil` when no companion card exists for this document (never falls back to demo cards).
    func matchingDescriptor(for documentNode: DocumentNode) -> StudyUICardDescriptor? {
        let baseName = documentNode.url.deletingPathExtension().lastPathComponent
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseName.isEmpty else { return nil }
        return cards.first { descriptor in
            let cardStem = descriptor.url.lastPathComponent
                .replacingOccurrences(of: ".studyui.json", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: ".json", with: "", options: .caseInsensitive)
                .precomposedStringWithCanonicalMapping
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cardID = descriptor.id.precomposedStringWithCanonicalMapping.lowercased()
            let cardTitle = descriptor.title.precomposedStringWithCanonicalMapping.lowercased()
            return cardStem == baseName
                || cardID == baseName
                || cardTitle == baseName
                || cardStem.hasPrefix(baseName + "_")
                || cardStem.hasPrefix(baseName + "-")
        }
    }

    func loadNode(for descriptor: StudyUICardDescriptor) -> StudyUINode {
        guard let data = try? Data(contentsOf: descriptor.url) else {
            return StudyUIParser.parse(json: "{\"id\":\"err\",\"type\":\"text\",\"text\":\"无法读取卡片文件\"}")
        }
        return StudyUIParser.parse(data: data)
    }

    func hotRefresh(
        authService: GoogleDriveAuthService,
        syncService: GoogleDriveSyncService,
        mountedRootURL: URL?
    ) async -> String {
        guard !isRefreshing else { return "正在刷新…" }
        isRefreshing = true
        defer { isRefreshing = false }

        var message = ""
        if authService.isSignedIn {
            do {
                let updated = try await syncService.refreshStudyUICards(authService: authService)
                reloadLocalCatalog(mountedRootURL: mountedRootURL)
                message = updated > 0 ? "已热更新 \(updated) 张卡片" : "卡片已是最新"
            } catch {
                reloadLocalCatalog(mountedRootURL: mountedRootURL)
                message = "云盘刷新失败，已重载本地缓存"
            }
        } else {
            reloadLocalCatalog(mountedRootURL: mountedRootURL)
            message = "已重载本地卡片（登录云盘可自动热更）"
        }
        lastRefreshMessage = message
        return message
    }
}

// MARK: - X iOS Minimalist Rounded Palette (60-30-10 Low-Saturation, WCAG AA)

private enum StudyUIPalette {
    static let hairline = Color(red: 0xD8 / 255.0, green: 0xDE / 255.0, blue: 0xE4 / 255.0)
    static let accent = Color(red: 0x2F / 255.0, green: 0x5D / 255.0, blue: 0x8A / 255.0)
    static let success = Color(red: 0x1F / 255.0, green: 0x6F / 255.0, blue: 0x4A / 255.0)
    static let warning = Color(red: 0x9A / 255.0, green: 0x5B / 255.0, blue: 0x13 / 255.0)
    static let danger = Color(red: 0xB4 / 255.0, green: 0x23 / 255.0, blue: 0x18 / 255.0)
    static let paperLight = Color(red: 0xFA / 255.0, green: 0xFA / 255.0, blue: 0xF8 / 255.0)
    static let mutedLight = Color(red: 0xF1 / 255.0, green: 0xF3 / 255.0, blue: 0xF5 / 255.0)

    static func color(for token: StudyUIColorToken?, scheme: ColorScheme) -> Color {
        switch token {
        case .background: return Color(.systemGroupedBackground)
        case .surface: return scheme == .dark ? Color(.secondarySystemBackground) : paperLight
        case .muted: return scheme == .dark ? Color.white.opacity(0.06) : mutedLight
        case .accent: return accent
        case .success: return success
        case .warning: return warning
        case .danger: return danger
        case .ink: return .primary
        case .secondary: return .secondary
        case .clear: return .clear
        case .none: return scheme == .dark ? Color(.secondarySystemBackground) : paperLight
        }
    }
}

// MARK: - Lightweight Embedded PencilKit Note Area (.noteArea)

private struct StudyUINoteCanvasView: View {
    let docID: String
    let nodeID: String
    let title: String?
    let placeholder: String?
    let height: CGFloat
    let pencilOnly: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.studyUISharedToolPicker) private var sharedToolPicker
    @State private var canvasRef: PKCanvasView?
    @State private var hasDrawing: Bool = false

    private var storageKey: String { "\(docID)__ui_\(nodeID)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "pencil.tip")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(StudyUIPalette.accent.opacity(0.9))
                Text(title ?? "课堂笔记")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasDrawing {
                    Button { canvasRef?.undoManager?.undo() } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.caption.weight(.medium))
                            .frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("撤销笔迹")

                    Button { canvasRef?.undoManager?.redo() } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.caption.weight(.medium))
                            .frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("重做笔迹")

                    Button {
                        canvasRef?.drawing = PKDrawing()
                        canvasRef?.undoManager?.removeAllActions()
                        hasDrawing = false
                        DrawingStore.shared.saveDrawing(PKDrawing(), documentKey: storageKey, pageIndex: 0)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("清空笔记")
                }
            }

            ZStack(alignment: .topLeading) {
                StudyUILightDotGrid(spacing: 18, dotSize: 1.2)
                    .allowsHitTesting(false)

                if !hasDrawing, let placeholder, !placeholder.isEmpty {
                    Text(placeholder)
                        .font(.caption)
                        .foregroundStyle(.secondary.opacity(0.65))
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                }

                StudyUIPencilCanvasRepresentable(
                    storageKey: storageKey,
                    pencilOnly: pencilOnly,
                    sharedToolPicker: sharedToolPicker,
                    onCanvasReady: { canvas in canvasRef = canvas },
                    onDrawingChanged: { nonEmpty in
                        if hasDrawing != nonEmpty { hasDrawing = nonEmpty }
                    }
                )
            }
            .frame(height: max(96, height))
            .background(
                colorScheme == .dark ? Color.white.opacity(0.03) : Color.white.opacity(0.75),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.10) : StudyUIPalette.hairline,
                        lineWidth: 0.75
                    )
            )
        }
        .padding(.top, 4)
    }
}

private struct StudyUILightDotGrid: View {
    let spacing: CGFloat
    let dotSize: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let color = colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
            var x: CGFloat = spacing
            while x < size.width {
                var y: CGFloat = spacing
                while y < size.height {
                    let rect = CGRect(x: x - dotSize / 2, y: y - dotSize / 2, width: dotSize, height: dotSize)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                    y += spacing
                }
                x += spacing
            }
        }
    }
}

private struct StudyUIPencilCanvasRepresentable: UIViewRepresentable {
    let storageKey: String
    let pencilOnly: Bool
    let sharedToolPicker: PKToolPicker?
    let onCanvasReady: (PKCanvasView) -> Void
    let onDrawingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(storageKey: storageKey, sharedToolPicker: sharedToolPicker, onDrawingChanged: onDrawingChanged)
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.bounces = false
        canvas.bouncesZoom = false
        canvas.delaysContentTouches = false
        canvas.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        canvas.tool = sharedToolPicker?.selectedTool ?? PKInkingTool(.pen, color: .label, width: 2.0)
        if let picker = sharedToolPicker {
            picker.addObserver(canvas)
            picker.setVisible(true, forFirstResponder: canvas)
        }
        canvas.delegate = context.coordinator

        let scale = min(3.0, max(2.0, UIScreen.main.scale))
        canvas.contentScaleFactor = scale
        canvas.layer.shouldRasterize = false

        context.coordinator.isLoading = true
        let loaded = DrawingStore.shared.loadDrawing(documentKey: storageKey, pageIndex: 0)
        canvas.drawing = loaded
        context.coordinator.isLoading = false

        DispatchQueue.main.async {
            onCanvasReady(canvas)
            onDrawingChanged(!loaded.strokes.isEmpty)
        }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        let desiredPolicy: PKCanvasViewDrawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        if canvas.drawingPolicy != desiredPolicy {
            canvas.drawingPolicy = desiredPolicy
        }
        if context.coordinator.storageKey != storageKey {
            context.coordinator.flushPendingSave(canvas: canvas)
            context.coordinator.storageKey = storageKey
            context.coordinator.isLoading = true
            let loaded = DrawingStore.shared.loadDrawing(documentKey: storageKey, pageIndex: 0)
            canvas.drawing = loaded
            context.coordinator.isLoading = false
            onDrawingChanged(!loaded.strokes.isEmpty)
        }
    }

    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        coordinator.flushPendingSave(canvas: canvas)
        if let picker = coordinator.sharedToolPicker {
            picker.setVisible(false, forFirstResponder: canvas)
            picker.removeObserver(canvas)
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var storageKey: String
        weak var sharedToolPicker: PKToolPicker?
        var isLoading: Bool = false
        let onDrawingChanged: (Bool) -> Void
        private var pendingSave: DispatchWorkItem?

        init(storageKey: String, sharedToolPicker: PKToolPicker?, onDrawingChanged: @escaping (Bool) -> Void) {
            self.storageKey = storageKey
            self.sharedToolPicker = sharedToolPicker
            self.onDrawingChanged = onDrawingChanged
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            if let picker = sharedToolPicker {
                picker.setVisible(true, forFirstResponder: canvasView)
                if !canvasView.isFirstResponder && canvasView.window != nil {
                    canvasView.becomeFirstResponder()
                }
            }
        }
        private var hasPendingSave: Bool = false


        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isLoading else { return }
            onDrawingChanged(!canvasView.drawing.strokes.isEmpty)
            hasPendingSave = true
            pendingSave?.cancel()
            let keySnapshot = storageKey
            let workItem = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView, self.hasPendingSave, !self.isLoading else { return }
                self.hasPendingSave = false
                let drawingSnapshot = canvasView.drawing
                Task { @MainActor in
                    DrawingStore.shared.saveDrawing(drawingSnapshot, documentKey: keySnapshot, pageIndex: 0)
                }
            }
            pendingSave = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
        }

        func flushPendingSave(canvas: PKCanvasView) {
            pendingSave?.cancel()
            pendingSave = nil
            guard hasPendingSave, !isLoading else { return }
            hasPendingSave = false
            let drawingSnapshot = canvas.drawing
            let keySnapshot = storageKey
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    DrawingStore.shared.saveDrawing(drawingSnapshot, documentKey: keySnapshot, pageIndex: 0)
                }
            } else {
                Task { @MainActor in
                    DrawingStore.shared.saveDrawing(drawingSnapshot, documentKey: keySnapshot, pageIndex: 0)
                }
            }
        }
    }
}

// MARK: - Native SwiftUI SDUI Renderer

struct DynamicNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    var docID: String = "default"
    var pencilOnly: Bool = true
    var expandAllTrigger: Bool? = nil
    var pageState: StudyUIPageStateStore? = nil
    var onActionToast: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL

    @State private var isExpanded: Bool
    @State private var selectedOptionKey: String?
    @State private var splitRatio: CGFloat
    @State private var localState: [String: StudyUIValue] = [:]
    @State private var isCardFlipped: Bool = false
    @State private var revealedBlanks: Set<Int> = []
    @State private var localCheckedIDs: Set<String> = []

    init(
        node: StudyUINode,
        activeAnchor: Binding<String?> = .constant(nil),
        docID: String = "default",
        pencilOnly: Bool = true,
        expandAllTrigger: Bool? = nil,
        pageState: StudyUIPageStateStore? = nil,
        onActionToast: ((String) -> Void)? = nil
    ) {
        self.node = node
        self._activeAnchor = activeAnchor
        self.docID = docID
        self.pencilOnly = pencilOnly
        self.expandAllTrigger = expandAllTrigger
        self.pageState = pageState
        self.onActionToast = onActionToast
        self._isExpanded = State(initialValue: node.isExpandedByDefault ?? false)
        let clamped = min(max(0.32, node.ratio ?? 0.46), 0.65)
        self._splitRatio = State(initialValue: CGFloat(clamped))
        let seeded = (node.items ?? []).compactMap { ($0.checked == true) ? $0.id : nil }
        self._localCheckedIDs = State(initialValue: Set(seeded))
    }

    private var stateDict: [String: StudyUIValue] {
        pageState?.values ?? localState
    }

    private var isVisible: Bool {
        if node.style?.hidden == true { return false }
        if let when = node.when {
            return when.evaluate(in: stateDict)
        }
        return true
    }

    private var cardBackground: Color {
        StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme)
    }

    private var dividerColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : StudyUIPalette.hairline
    }

    private var isAnchorHighlighted: Bool {
        guard let anchor = node.anchorID, !anchor.isEmpty else { return false }
        return activeAnchor == anchor
    }

    private var defaultCornerRadius: CGFloat {
        CGFloat(node.style?.cornerRadius ?? 12)
    }

    private var defaultSpacing: CGFloat {
        CGFloat(node.style?.spacing ?? 10)
    }

    private var defaultPadding: CGFloat {
        CGFloat(node.style?.padding ?? 14)
    }

    private var horizontalAlign: HorizontalAlignment {
        switch node.style?.alignment {
        case .center: return .center
        case .trailing: return .trailing
        default: return .leading
        }
    }

    private var fontScale: CGFloat {
        CGFloat(min(max(0.75, node.style?.fontScale ?? 1.0), 1.6))
    }

    private var bodyLineSpacing: CGFloat {
        let lh = CGFloat(node.style?.lineHeight ?? 1.65)
        return max(3.5, (lh - 1.0) * 10.0)
    }

    var body: some View {
        if isVisible {
            contentBody
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch node.kind {
        case .split:
            splitView
        case .card:
            cardView
        case .vstack:
            VStack(alignment: horizontalAlign, spacing: defaultSpacing) {
                ForEach(node.children ?? []) { child in
                    renderChild(child)
                }
            }
        case .hstack:
            HStack(alignment: .center, spacing: defaultSpacing) {
                ForEach(node.children ?? []) { child in
                    renderChild(child)
                }
            }
        case .zstack:
            ZStack {
                ForEach(node.children ?? []) { child in
                    renderChild(child)
                }
            }
        case .grid:
            let count = max(1, min(4, node.columns ?? 2))
            let cols = Array(repeating: GridItem(.flexible(), spacing: defaultSpacing), count: count)
            LazyVGrid(columns: cols, spacing: defaultSpacing) {
                ForEach(node.children ?? []) { child in
                    renderChild(child)
                }
            }
        case .scroll:
            let isHorizontal = (node.axis?.lowercased() == "horizontal")
            ScrollView(isHorizontal ? .horizontal : .vertical, showsIndicators: true) {
                if isHorizontal {
                    HStack(spacing: defaultSpacing) {
                        ForEach(node.children ?? []) { child in renderChild(child) }
                    }
                } else {
                    VStack(alignment: horizontalAlign, spacing: defaultSpacing) {
                        ForEach(node.children ?? []) { child in renderChild(child) }
                    }
                }
            }
            .frame(maxHeight: node.maxHeight.map { CGFloat($0) })
        case .spacer:
            Spacer(minLength: node.minLength.map { CGFloat($0) })
        case .divider:
            Rectangle()
                .fill(dividerColor)
                .frame(height: 0.75)
                .padding(.vertical, 4)
        case .badge, .chip:
            badgeView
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
        case .noteArea:
            StudyUINoteCanvasView(
                docID: docID,
                nodeID: node.id,
                title: node.title,
                placeholder: node.placeholder,
                height: node.noteHeight ?? 150,
                pencilOnly: pencilOnly
            )
        case .tabs, .segmented:
            tabsView
        case .callout, .tip, .warning, .keyPoint:
            calloutView
        case .checklist:
            checklistView
        case .flashcard:
            flashcardView
        case .fillBlank, .cloze:
            clozeView
        case .table, .kvList:
            tableView
        case .progressBar:
            progressBarView
        case .stepper, .counter:
            stepperView
        case .timeline, .steps:
            stepsView
        case .image:
            imageView
        case .formula:
            formulaView
        case .button:
            singleButtonView(
                title: node.title ?? node.text ?? "操作",
                icon: node.icon,
                variant: node.variant ?? "primary",
                actions: node.actions ?? []
            )
        case .actionRow:
            actionRowView
        case .unknown:
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(node.text ?? "未识别组件：\(node.rawType)（升级 StudyOS 可完整渲染）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func renderChild(_ child: StudyUINode) -> some View {
        DynamicNodeView(
            node: child,
            activeAnchor: $activeAnchor,
            docID: docID,
            pencilOnly: pencilOnly,
            expandAllTrigger: expandAllTrigger,
            pageState: pageState,
            onActionToast: onActionToast
        )
    }

    // MARK: - Split Dual-Column Layout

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
            GeometryReader { geo in
                let clampedRatio = min(max(0.32, splitRatio), 0.65)
                let handleWidth: CGFloat = 12
                let availableWidth = max(100, geo.size.width - handleWidth)
                let leftWidth = availableWidth * clampedRatio

                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        paneColumn(leftNodes)
                            .padding(.trailing, 10)
                            .padding(.bottom, 32)
                    }
                    .frame(width: leftWidth)

                    ZStack {
                        Color.clear
                        Capsule()
                            .fill(dividerColor)
                            .frame(width: 2.5, height: 42)
                    }
                    .frame(width: handleWidth)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                let proposed = (leftWidth + value.translation.width) / availableWidth
                                splitRatio = min(max(0.32, proposed), 0.65)
                            }
                    )

                    ScrollViewReader { proxy in
                        ScrollView {
                            paneColumn(rightNodes)
                                .padding(.leading, 10)
                                .padding(.bottom, 48)
                        }
                        .onChange(of: activeAnchor) { _, newAnchor in
                            guard let newAnchor, !newAnchor.isEmpty else { return }
                            if let target = findNode(withAnchor: newAnchor, in: rightNodes) {
                                withAnimation(.snappy(duration: 0.25)) {
                                    proxy.scrollTo(target.id, anchor: .top)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(minHeight: 540)
        }
    }

    private func findNode(withAnchor anchor: String, in nodes: [StudyUINode]) -> StudyUINode? {
        for item in nodes {
            if item.anchorID == anchor { return item }
            if let children = item.children, let found = findNode(withAnchor: anchor, in: children) {
                return found
            }
        }
        return nil
    }

    private func paneColumn(_ nodes: [StudyUINode]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(nodes) { child in
                renderChild(child).id(child.id)
            }
        }
    }

    // MARK: - Core Study Widgets

    private var cardView: some View {
        VStack(alignment: horizontalAlign, spacing: defaultSpacing) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 16 * fontScale, weight: .semibold, design: .serif))
                    .foregroundStyle(.primary)
            }
            ForEach(node.children ?? []) { child in
                renderChild(child)
            }
        }
        .padding(defaultPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(isAnchorHighlighted ? StudyUIPalette.accent : dividerColor, lineWidth: isAnchorHighlighted ? 1.5 : 0.75)
        )
    }

    private var badgeView: some View {
        HStack(spacing: 4) {
            if let icon = node.icon, !icon.isEmpty {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
            }
            Text(node.text ?? node.title ?? "")
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(isAnchorHighlighted ? Color.white : StudyUIPalette.color(for: node.style?.colorToken ?? .accent, scheme: colorScheme))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            isAnchorHighlighted ? StudyUIPalette.accent : StudyUIPalette.color(for: .muted, scheme: colorScheme),
            in: Capsule()
        )
        .contentShape(Capsule())
        .onTapGesture {
            if let anchor = node.anchorID, !anchor.isEmpty {
                withAnimation(.snappy(duration: 0.2)) { toggleAnchor() }
            }
            if let actions = node.actions, !actions.isEmpty {
                executeActions(actions)
            }
        }
    }

    @ViewBuilder
    private var textView: some View {
        let content = node.text ?? ""
        switch node.textStyle ?? .body {
        case .title:
            Text(content)
                .font(.system(size: 20 * fontScale, weight: .semibold, design: .serif))
                .foregroundStyle(.primary)
                .lineSpacing(bodyLineSpacing * 0.7)
        case .serifQuote:
            Text(content)
                .font(.system(size: 16 * fontScale, design: .serif))
                .italic()
                .foregroundStyle(.secondary)
                .lineSpacing(bodyLineSpacing)
        case .body:
            Text(content)
                .font(.system(size: 15 * fontScale))
                .foregroundStyle(.primary.opacity(0.90))
                .lineSpacing(bodyLineSpacing)
        }
    }

    private var quoteView: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isAnchorHighlighted ? StudyUIPalette.accent : dividerColor)
                .frame(width: 2.5)
            Text(node.text ?? "")
                .font(.system(size: 15 * fontScale, design: .serif))
                .foregroundStyle(.primary.opacity(isAnchorHighlighted ? 1.0 : 0.88))
                .lineSpacing(bodyLineSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, isAnchorHighlighted ? 8 : 0)
        .background(
            isAnchorHighlighted ? StudyUIPalette.accent.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.2)) { toggleAnchor() }
        }
    }

    private var collapseView: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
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
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Rectangle().fill(dividerColor).frame(height: 0.75)
                VStack(alignment: .leading, spacing: 10) {
                    if let body = node.text, !body.isEmpty {
                        Text(body)
                            .font(.system(size: 14.5 * fontScale))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineSpacing(bodyLineSpacing)
                    }
                    ForEach(node.children ?? []) { child in
                        renderChild(child)
                    }
                }
                .padding(14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isAnchorHighlighted ? StudyUIPalette.accent : dividerColor, lineWidth: isAnchorHighlighted ? 1.5 : 0.75)
        )
        .onChange(of: activeAnchor) { _, newAnchor in
            guard let anchor = node.anchorID, !anchor.isEmpty, newAnchor == anchor else { return }
            if !isExpanded {
                withAnimation(.snappy(duration: 0.22)) { isExpanded = true }
            }
        }
        .onChange(of: expandAllTrigger) { _, newValue in
            guard let newValue else { return }
            withAnimation(.snappy(duration: 0.2)) { isExpanded = newValue }
        }
    }

    private var highlightView: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { toggleAnchor() }
        } label: {
            Text(node.text ?? "")
                .font(.footnote.weight(.medium))
                .foregroundStyle(isAnchorHighlighted ? Color.white : StudyUIPalette.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 32)
                .background(
                    isAnchorHighlighted ? StudyUIPalette.accent : StudyUIPalette.accent.opacity(0.10),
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
                    .font(.system(size: 15 * fontScale, weight: .medium, design: .serif))
                    .foregroundStyle(.primary)
                    .lineSpacing(bodyLineSpacing)
            }
            ForEach(node.options ?? []) { option in
                let isSelected = selectedOptionKey == option.key
                let isCorrect = option.key == answer
                let strokeColor: Color = {
                    guard selectedOptionKey != nil else { return dividerColor }
                    if isCorrect { return StudyUIPalette.success }
                    if isSelected { return StudyUIPalette.danger }
                    return dividerColor
                }()
                let bgColor: Color = {
                    guard selectedOptionKey != nil else { return cardBackground }
                    if isCorrect { return StudyUIPalette.success.opacity(0.08) }
                    if isSelected { return StudyUIPalette.danger.opacity(0.08) }
                    return cardBackground
                }()
                Button {
                    withAnimation(.snappy(duration: 0.18)) { selectedOptionKey = option.key }
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        Text("\(option.key).")
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(isCorrect && selectedOptionKey != nil ? StudyUIPalette.success : (isSelected ? StudyUIPalette.danger : StudyUIPalette.accent))
                        Text(option.text)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(bgColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(strokeColor, lineWidth: 0.9))
                }
                .buttonStyle(.plain)
            }
            if selectedOptionKey != nil, let explanation = node.explanation, !explanation.isEmpty {
                Text("答案 \(answer) · \(explanation)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(bodyLineSpacing * 0.7)
                    .padding(.top, 2)
            }
        }
        .padding(defaultPadding)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(isAnchorHighlighted ? StudyUIPalette.accent : dividerColor, lineWidth: isAnchorHighlighted ? 1.5 : 0.75)
        )
    }

    // MARK: - Rich SDUI Study Widgets

    private var tabsView: some View {
        let options = node.options ?? []
        let bindKey = node.bind ?? node.id
        let activeKey = stateDict[bindKey]?.asString ?? options.first?.key ?? ""

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(options) { opt in
                    let isSelected = activeKey == opt.key
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            updateState(bindKey, value: .string(opt.key))
                        }
                    } label: {
                        Text(opt.text)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(
                                isSelected ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white) : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Capsule())

            if let children = node.children, !children.isEmpty {
                ForEach(children) { child in renderChild(child) }
            }
        }
    }

    private var calloutView: some View {
        let accentColor: Color = {
            switch node.kind {
            case .warning: return StudyUIPalette.warning
            case .tip: return StudyUIPalette.success
            case .keyPoint: return StudyUIPalette.accent
            default: return StudyUIPalette.color(for: node.style?.colorToken ?? .accent, scheme: colorScheme)
            }
        }()
        let iconName: String = node.icon ?? {
            switch node.kind {
            case .warning: return "exclamationmark.triangle"
            case .tip: return "lightbulb"
            case .keyPoint: return "bookmark"
            default: return "info.circle"
            }
        }()

        return HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accentColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                if let title = node.title, !title.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: iconName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accentColor)
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                }
                if let text = node.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 14.5 * fontScale))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(bodyLineSpacing)
                }
                ForEach(node.children ?? []) { child in renderChild(child) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(defaultPadding)
        .background(accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
    }

    private var checklistView: some View {
        let listItems = node.items ?? []
        let bindKey = node.bind ?? "checklist_\(node.id)"
        let storedIDs: Set<String> = {
            if let arr = pageState?.values[bindKey]?.asStringArray {
                return Set(arr)
            }
            return localCheckedIDs
        }()

        return VStack(alignment: .leading, spacing: 2) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.bottom, 6)
            }
            ForEach(listItems) { item in
                let checked = storedIDs.contains(item.id)
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        var next = storedIDs
                        if checked { next.remove(item.id) } else { next.insert(item.id) }
                        localCheckedIDs = next
                        updateState(bindKey, value: .stringArray(Array(next).sorted()))
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(checked ? StudyUIPalette.success : .secondary.opacity(0.7))
                        Text(item.text)
                            .font(.subheadline)
                            .strikethrough(checked)
                            .foregroundStyle(checked ? .secondary : .primary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item.id != listItems.last?.id {
                    Rectangle().fill(dividerColor).frame(height: 0.75)
                }
            }
        }
        .padding(defaultPadding)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(dividerColor, lineWidth: 0.75)
        )
    }

    private var flashcardView: some View {
        let masteryKey = node.bind ?? "mastered_\(node.id)"
        let mastered = stateDict[masteryKey]?.asBool ?? false

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(node.title ?? "闪卡")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        updateState(masteryKey, value: .bool(!mastered))
                    }
                } label: {
                    Label(mastered ? "已掌握" : "待巩固", systemImage: mastered ? "checkmark.circle.fill" : "circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(mastered ? StudyUIPalette.success : .secondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Text(isCardFlipped ? (node.back ?? node.text ?? "") : (node.front ?? node.text ?? ""))
                .font(.system(size: isCardFlipped ? 15 * fontScale : 17 * fontScale, weight: isCardFlipped ? .regular : .semibold, design: .serif))
                .foregroundStyle(.primary)
                .lineSpacing(bodyLineSpacing)
                .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)

            HStack {
                if !isCardFlipped, let hint = node.hint, !hint.isEmpty {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(isCardFlipped ? "点击翻回正面" : "点击翻转查看答案")
                        .font(.caption)
                        .foregroundStyle(StudyUIPalette.accent)
                }
                Spacer()
            }
        }
        .padding(16)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isCardFlipped ? StudyUIPalette.accent.opacity(0.6) : dividerColor, lineWidth: isCardFlipped ? 1.2 : 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.22)) {
                isCardFlipped.toggle()
            }
        }
    }

    private var clozeView: some View {
        let segments = parseClozeSegments(from: node.text ?? "")
        let allBlankIndices = segments.compactMap { $0.isBlank ? $0.index : nil }
        let allRevealed = !allBlankIndices.isEmpty && allBlankIndices.allSatisfy { revealedBlanks.contains($0) }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(node.title ?? "填空默写")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if !allBlankIndices.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            revealedBlanks = allRevealed ? [] : Set(allBlankIndices)
                        }
                    } label: {
                        Text(allRevealed ? "全部遮住" : "显示全部")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(StudyUIPalette.accent)
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(segments) { seg in
                    if seg.isBlank {
                        let shown = revealedBlanks.contains(seg.index)
                        Button {
                            withAnimation(.snappy(duration: 0.16)) {
                                if shown { revealedBlanks.remove(seg.index) } else { revealedBlanks.insert(seg.index) }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: shown ? "eye" : "eye.slash")
                                    .font(.caption)
                                    .foregroundStyle(shown ? StudyUIPalette.accent : .secondary)
                                Text(shown ? seg.content : "点击显示答案（\(seg.content.count) 字）")
                                    .font(.system(size: 14.5 * fontScale, weight: shown ? .medium : .regular))
                                    .foregroundStyle(shown ? StudyUIPalette.accent : .secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 40)
                            .background(
                                shown ? StudyUIPalette.accent.opacity(0.08) : StudyUIPalette.color(for: .muted, scheme: colorScheme),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                        }
                        .buttonStyle(.plain)
                    } else if !seg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(seg.content)
                            .font(.system(size: 15 * fontScale, design: .serif))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineSpacing(bodyLineSpacing)
                    }
                }
            }
        }
        .padding(defaultPadding)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(dividerColor, lineWidth: 0.75)
        )
    }

    private var tableView: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.bottom, 8)
            }

            if let pairs = node.pairs, !pairs.isEmpty {
                ForEach(Array(pairs.enumerated()), id: \.offset) { idx, pair in
                    HStack(alignment: .top, spacing: 12) {
                        Text(pair.key)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        Text(pair.value)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 9)
                    if idx < pairs.count - 1 {
                        Rectangle().fill(dividerColor).frame(height: 0.75)
                    }
                }
            } else {
                if let headers = node.headers, !headers.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                            Text(h)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 8)
                    Rectangle().fill(dividerColor).frame(height: 1.0)
                }
                ForEach(Array((node.rows ?? []).enumerated()), id: \.offset) { rIdx, row in
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 8)
                    if rIdx < (node.rows?.count ?? 0) - 1 {
                        Rectangle().fill(dividerColor).frame(height: 0.75)
                    }
                }
            }
        }
        .padding(defaultPadding)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(dividerColor, lineWidth: 0.75)
        )
    }

    private var progressBarView: some View {
        let minV = node.minValue ?? 0
        let maxV = max(minV + 1, node.maxValue ?? 100)
        let rawVal = node.bind.flatMap { stateDict[$0]?.asDouble } ?? node.value ?? 0
        let clamped = min(max(minV, rawVal), maxV)
        let fraction = (clamped - minV) / (maxV - minV)
        let unit = node.unit ?? "%"

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(node.title ?? "复习进度")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(Int(clamped))\(unit)")
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .foregroundStyle(StudyUIPalette.accent)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(StudyUIPalette.color(for: .muted, scheme: colorScheme))
                    Capsule().fill(StudyUIPalette.accent).frame(width: max(6, geo.size.width * fraction))
                }
            }
            .frame(height: 8)
        }
        .padding(defaultPadding)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(dividerColor, lineWidth: 0.75)
        )
    }

    private var stepperView: some View {
        let bindKey = node.bind ?? "counter_\(node.id)"
        let minV = node.minValue ?? 0
        let maxV = node.maxValue ?? 20
        let step = node.stepSize ?? 1
        let current = stateDict[bindKey]?.asDouble ?? node.value ?? minV
        let unit = node.unit ?? ""

        return HStack(spacing: 12) {
            Text(node.title ?? "自评计分")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Button {
                let next = max(minV, current - step)
                updateState(bindKey, value: .number(next))
            } label: {
                Image(systemName: "minus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Circle())
            }
            .buttonStyle(.plain)

            Text("\(Int(current))\(unit)")
                .font(.headline.monospacedDigit())
                .frame(minWidth: 48)

            Button {
                let next = min(maxV, current + step)
                updateState(bindKey, value: .number(next))
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, defaultPadding)
        .padding(.vertical, 8)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(dividerColor, lineWidth: 0.75)
        )
    }

    private var stepsView: some View {
        let items = node.steps ?? []
        return VStack(alignment: .leading, spacing: 12) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { idx, step in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(idx + 1)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(StudyUIPalette.accent)
                        .frame(width: 24, height: 24)
                        .background(StudyUIPalette.accent.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(step.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            if let tag = step.tag, !tag.isEmpty {
                                Text(tag)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Capsule())
                            }
                        }
                        if let detail = step.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineSpacing(bodyLineSpacing * 0.75)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(defaultPadding)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(dividerColor, lineWidth: 0.75)
        )
    }

    private var formulaView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(node.text ?? "")
                .font(.system(size: 16 * fontScale, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 10))
            if let caption = node.caption, !caption.isEmpty {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(defaultPadding)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: defaultCornerRadius, style: .continuous)
                .strokeBorder(dividerColor, lineWidth: 0.75)
        )
    }

    private var imageView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sys = node.systemName, !sys.isEmpty {
                Image(systemName: sys)
                    .font(.largeTitle)
                    .foregroundStyle(StudyUIPalette.accent)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 10))
            } else if let urlStr = node.url, let remote = URL(string: urlStr), ["http", "https"].contains(remote.scheme?.lowercased()) {
                AsyncImage(url: remote) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit()
                            .frame(maxHeight: CGFloat(node.maxHeight ?? 240))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    case .failure:
                        Label("图片加载失败", systemImage: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    default:
                        ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
            }
            if let caption = node.caption, !caption.isEmpty {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actionRowView: some View {
        HStack(spacing: 10) {
            ForEach(node.actionItems ?? []) { item in
                singleButtonView(
                    title: item.title,
                    icon: item.icon,
                    variant: item.variant ?? "secondary",
                    actions: item.actions ?? []
                )
            }
        }
    }

    private func singleButtonView(title: String, icon: String?, variant: String, actions: [StudyUIAction]) -> some View {
        let isPrimary = variant == "primary"
        let isSubtle = variant == "subtle"

        return Button {
            executeActions(actions)
        } label: {
            HStack(spacing: 6) {
                if let icon, !icon.isEmpty {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.medium))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isPrimary ? Color.white : (isSubtle ? .secondary : .primary))
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(
                isPrimary ? StudyUIPalette.accent : StudyUIPalette.color(for: isSubtle ? .clear : .muted, scheme: colorScheme),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(isPrimary ? Color.clear : dividerColor, lineWidth: isSubtle ? 0 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers (State, Actions, Cloze Parsing)

    private func toggleAnchor() {
        guard let anchor = node.anchorID, !anchor.isEmpty else { return }
        activeAnchor = (activeAnchor == anchor) ? nil : anchor
    }

    private func updateState(_ key: String, value: StudyUIValue) {
        if let pageState {
            pageState.set(key, value: value)
        } else {
            localState[key] = value
        }
    }

    private func executeActions(_ actions: [StudyUIAction]) {
        for action in actions {
            switch action.type {
            case .setState:
                if let key = action.key, let val = action.value {
                    withAnimation(.snappy(duration: 0.2)) {
                        updateState(key, value: val)
                    }
                }
            case .toggleState:
                if let key = action.key {
                    withAnimation(.snappy(duration: 0.2)) {
                        if let pageState { pageState.toggle(key) } else {
                            localState[key] = .bool(!(localState[key]?.asBool ?? false))
                        }
                    }
                }
            case .jumpToAnchor:
                if let anchor = action.anchorID, !anchor.isEmpty {
                    withAnimation(.snappy(duration: 0.22)) { activeAnchor = anchor }
                }
            case .openURL:
                if let raw = action.url, let target = URL(string: raw), ["http", "https"].contains(target.scheme?.lowercased()) {
                    openURL(target)
                }
            case .copyText:
                if let txt = action.text {
                    UIPasteboard.general.string = txt
                    onActionToast?("已复制到剪贴板")
                }
            case .resetState:
                withAnimation(.snappy(duration: 0.2)) {
                    if let pageState { pageState.reset(key: action.key) } else {
                        if let k = action.key { localState.removeValue(forKey: k) } else { localState.removeAll() }
                    }
                }
                onActionToast?("已重置卡片状态")
            case .triggerAI:
                let prompt = action.prompt ?? action.text ?? "请讲解当前卡片内容"
                UIPasteboard.general.string = prompt
                onActionToast?("已复制 AI 提问词")
            case .unknown:
                break
            }
        }
    }

    private struct ClozeSegment: Identifiable {
        let index: Int
        let content: String
        let isBlank: Bool
        var id: Int { index }
    }

    private func parseClozeSegments(from text: String) -> [ClozeSegment] {
        var result: [ClozeSegment] = []
        var remaining = text[...]
        var idx = 0
        while let open = remaining.range(of: "{{"), let close = remaining[open.upperBound...].range(of: "}}") {
            let prefix = String(remaining[..<open.lowerBound])
            if !prefix.isEmpty {
                result.append(ClozeSegment(index: idx, content: prefix, isBlank: false))
                idx += 1
            }
            let blank = String(remaining[open.upperBound..<close.lowerBound])
            result.append(ClozeSegment(index: idx, content: blank, isBlank: true))
            idx += 1
            remaining = remaining[close.upperBound...]
        }
        let tail = String(remaining)
        if !tail.isEmpty {
            result.append(ClozeSegment(index: idx, content: tail, isBlank: false))
        }
        return result
    }
}

// MARK: - Full-Screen Classroom Dual-Column Review View (with Hot-Update!)

struct StudyUIClassroomView: View {
    @Binding var pencilOnly: Bool
    let mountedRootURL: URL?
    let onExit: () -> Void

    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @StateObject private var cardStore = StudyUICardStore.shared

    @State private var selectedCardID: String?
    @State private var rootNode: StudyUINode?
    @State private var pageState: StudyUIPageStateStore?
    @State private var activeAnchor: String?
    @State private var expandAllTrigger: Bool?
    @State private var isAllExpanded: Bool = true
    @State private var toastText: String?

    private var activeDescriptor: StudyUICardDescriptor? {
        if let selectedCardID, let found = cardStore.cards.first(where: { $0.id == selectedCardID }) {
            return found
        }
        return cardStore.cards.first
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer().frame(height: 58)

                if let rootNode, let descriptor = activeDescriptor {
                    if rootNode.kind == .vstack,
                       let splitChild = (rootNode.children ?? []).first(where: { $0.kind == .split }) {
                        DynamicNodeView(
                            node: splitChild,
                            activeAnchor: $activeAnchor,
                            docID: descriptor.id,
                            pencilOnly: pencilOnly,
                            expandAllTrigger: expandAllTrigger,
                            pageState: pageState,
                            onActionToast: { showToast($0) }
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    } else {
                        ScrollView {
                            DynamicNodeView(
                                node: rootNode,
                                activeAnchor: $activeAnchor,
                                docID: descriptor.id,
                                pencilOnly: pencilOnly,
                                expandAllTrigger: expandAllTrigger,
                                pageState: pageState,
                                onActionToast: { showToast($0) }
                            )
                            .padding(16)
                        }
                        .refreshable {
                            await performHotRefresh()
                        }
                    }
                } else {
                    ContentUnavailableView("暂无双栏复习卡片", systemImage: "doc.text.magnifyingglass", description: Text("点击右上角刷新按钮从云盘热更新 .studyui.json 卡片。"))
                }
            }

            // Minimal floating Liquid Glass capsule toolbar
            HStack(spacing: 8) {
                Button(action: onExit) {
                    Image(systemName: "xmark")
                        .font(.callout.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("退出双栏复盘")

                Divider().frame(height: 16)

                if cardStore.cards.count > 1 {
                    Menu {
                        ForEach(cardStore.cards) { card in
                            Button {
                                selectCard(card)
                            } label: {
                                Label("\(card.title)（\(card.source.rawValue)）", systemImage: card.id == activeDescriptor?.id ? "checkmark" : "doc.text")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(activeDescriptor?.title ?? "双栏复盘")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)
                    }
                } else {
                    Text(activeDescriptor?.title ?? "双栏复盘")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                }

                Spacer(minLength: 4)

                Button {
                    isAllExpanded.toggle()
                    expandAllTrigger = isAllExpanded
                } label: {
                    Image(systemName: isAllExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                        .font(.callout.weight(.medium))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel(isAllExpanded ? "折叠全部解析" : "展开全部解析")

                Button {
                    pencilOnly.toggle()
                    showToast(pencilOnly ? "仅 Apple Pencil 书写（手指滑动）" : "手指与 Pencil 均可书写")
                } label: {
                    Image(systemName: pencilOnly ? "pencil.tip.crop.circle.fill" : "hand.draw")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(pencilOnly ? Color.accentColor : Color.primary)
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("切换仅笔书写")

                Button {
                    Task { await performHotRefresh() }
                } label: {
                    if cardStore.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 30, height: 30)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.callout.weight(.medium))
                            .frame(width: 30, height: 30)
                    }
                }
                .disabled(cardStore.isRefreshing)
                .accessibilityLabel("热更新卡片 JSON")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .studyOSGlassCapsule(prominent: true)
            .padding(.horizontal, 16)
            .padding(.top, 10)

            if let toastText {
                Text(toastText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .studyOSGlassCapsule(prominent: true)
                    .padding(.top, 64)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            cardStore.reloadLocalCatalog(mountedRootURL: mountedRootURL)
            if let first = cardStore.cards.first {
                selectCard(first)
            }
        }
    }

    private func selectCard(_ descriptor: StudyUICardDescriptor) {
        selectedCardID = descriptor.id
        activeAnchor = nil
        let loaded = cardStore.loadNode(for: descriptor)
        rootNode = loaded
        pageState = StudyUIPageStateStore(docID: descriptor.id, defaults: loaded.state ?? [:])
    }

    private func performHotRefresh() async {
        let msg = await cardStore.hotRefresh(
            authService: googleDriveAuth,
            syncService: googleDriveSync,
            mountedRootURL: mountedRootURL
        )
        if let active = activeDescriptor {
            let loaded = cardStore.loadNode(for: active)
            rootNode = loaded
            pageState = StudyUIPageStateStore(docID: active.id, defaults: loaded.state ?? [:])
        }
        showToast(msg)
    }

    private func showToast(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) { toastText = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastText == text {
                withAnimation(.easeOut(duration: 0.2)) { toastText = nil }
            }
        }
    }
}


// MARK: - Seamless Inline Generative UI Companion (Unified Reader Entry Point)

struct StudyUIInlineCompanionView: View {
    let documentNode: DocumentNode
    let pageIndex: Int
    let pencilOnly: Bool
    let showToolPicker: Bool
    let sharedToolPicker: PKToolPicker
    let mountedRootURL: URL?
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @StateObject private var cardStore = StudyUICardStore.shared

    @State private var matchedDescriptor: StudyUICardDescriptor?
    @State private var rootNode: StudyUINode?
    @State private var pageState: StudyUIPageStateStore?
    @State private var activeAnchor: String?
    @State private var toastText: String?

    var body: some View {
        VStack(spacing: 0) {
            // Minimal hairline header matching reader chrome
            HStack(spacing: 8) {
                Image(systemName: matchedDescriptor != nil ? "sparkles" : "square.and.pencil")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)

                Text(matchedDescriptor?.title ?? "第 \(pageIndex + 1) 页 · 伴学笔记")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button {
                    Task { await performHotRefresh() }
                } label: {
                    if cardStore.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 34, height: 34)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                            .frame(width: 34, height: 34)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("刷新伴学卡片")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起伴学栏")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider()
                .opacity(0.6)

            // Body: matched document-scoped .studyui.json OR clean page-scoped dot-grid PencilKit notes
            Group {
                if let rootNode, let descriptor = matchedDescriptor {
                    ScrollView {
                        DynamicNodeView(
                            node: rootNode,
                            activeAnchor: $activeAnchor,
                            docID: "\(descriptor.id)__p\(pageIndex)",
                            pencilOnly: pencilOnly,
                            expandAllTrigger: nil,
                            pageState: pageState,
                            onActionToast: { showToast($0) }
                        )
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                    }
                    .environment(\.studyUISharedToolPicker, showToolPicker ? sharedToolPicker : nil)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("当前页暂无配套 .studyui.json 交互卡片，可直接在此记录本页笔记，或点击右上角刷新同步。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)

                        StudyUINoteCanvasView(
                            docID: documentNode.logicalKey,
                            nodeID: "page_\(pageIndex)",
                            title: "第 \(pageIndex + 1) 页随手笔记",
                            placeholder: "用 Apple Pencil 在此处书写推理或批注…",
                            height: 460,
                            pencilOnly: pencilOnly
                        )
                        .environment(\.studyUISharedToolPicker, showToolPicker ? sharedToolPicker : nil)

                        Spacer(minLength: 0)
                    }
                    .padding(18)
                }
            }
        }
        .background(
            colorScheme == .dark
                ? Color(.secondarySystemBackground)
                : Color(uiColor: UIColor(white: 0.985, alpha: 1.0))
        )
        .overlay(alignment: .bottom) {
            if let toastText {
                Text(toastText)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .studyOSGlassCapsule(prominent: true)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            reloadMatch()
        }
        .onChange(of: documentNode.logicalKey) { _, _ in
            reloadMatch()
        }
        .onChange(of: pageIndex) { _, _ in
            activeAnchor = nil
        }
    }

    private func reloadMatch() {
        cardStore.reloadLocalCatalog(mountedRootURL: mountedRootURL)
        if let found = cardStore.matchingDescriptor(for: documentNode) {
            matchedDescriptor = found
            let loaded = cardStore.loadNode(for: found)
            rootNode = loaded
            pageState = StudyUIPageStateStore(docID: found.id, defaults: loaded.state ?? [:])
        } else {
            matchedDescriptor = nil
            rootNode = nil
            pageState = nil
        }
    }

    private func performHotRefresh() async {
        let msg = await cardStore.hotRefresh(
            authService: googleDriveAuth,
            syncService: googleDriveSync,
            mountedRootURL: mountedRootURL
        )
        reloadMatch()
        showToast(msg)
    }

    private func showToast(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) { toastText = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastText == text {
                withAnimation(.easeOut(duration: 0.2)) { toastText = nil }
            }
        }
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

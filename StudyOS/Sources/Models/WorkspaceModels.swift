import Foundation
import SwiftUI

enum SubjectTag: String, CaseIterable, Codable, Identifiable, Hashable {
    case chinese = "01_语文"
    case math = "02_数学"
    case english = "03_英语"
    case physics = "04_物理"
    case chemistry = "05_化学"
    case geography = "06_地理"
    case examArchive = "00_月考与复盘"
    case reading = "08_阅读收藏"
    case other = "未分类"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .chinese: return "语文"
        case .math: return "数学"
        case .english: return "英语"
        case .physics: return "物理"
        case .chemistry: return "化学"
        case .geography: return "地理"
        case .examArchive: return "复盘"
        case .reading: return "阅读"
        case .other: return "其他"
        }
    }

    var accentColor: Color {
        switch self {
        case .chinese: return .red
        case .math: return .blue
        case .english: return .indigo
        case .physics: return .orange
        case .chemistry: return .teal
        case .geography: return .green
        case .examArchive: return .purple
        case .reading: return .brown
        case .other: return .secondary
        }
    }

    static func infer(from path: String) -> SubjectTag {
        let lower = path.lowercased()
        if path.contains("01_语文") || lower.contains("语文") { return .chinese }
        if path.contains("02_数学") || lower.contains("数学") { return .math }
        if path.contains("03_英语") || lower.contains("英语") { return .english }
        if path.contains("04_物理") || lower.contains("物理") { return .physics }
        if path.contains("05_化学") || lower.contains("化学") { return .chemistry }
        if path.contains("06_地理") || lower.contains("地理") { return .geography }
        if path.contains("00_月考") || lower.contains("复盘") { return .examArchive }
        if path.contains("08_阅读") || lower.contains("阅读收藏") { return .reading }
        return .other
    }
}

enum DocumentKind: String, Codable, Hashable {
    case pdf
    case html
    case markdown
    case latex
    case folder
    case other

    var iconName: String {
        switch self {
        case .pdf: return "doc.richtext.fill"
        case .html: return "safari.fill"
        case .markdown: return "doc.text.fill"
        case .latex: return "sum"
        case .folder: return "folder.fill"
        case .other: return "doc.fill"
        }
    }

    static func from(url: URL, isDirectory: Bool) -> DocumentKind {
        if isDirectory { return .folder }
        switch url.pathExtension.lowercased() {
        case "pdf": return .pdf
        case "html", "htm": return .html
        case "md", "markdown": return .markdown
        case "tex": return .latex
        default: return .other
        }
    }
}

enum WorkspaceInspectorMode: String, CaseIterable, Identifiable {
    case none
    case scratchpad  // "演算"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "收起"
        case .scratchpad: return "演算"
        }
    }

    var systemImage: String {
        switch self {
        case .none: return "sidebar.right"
        case .scratchpad: return "square.and.pencil"
        }
    }
}

enum ScratchPaperTemplate: String, CaseIterable, Codable, Identifiable, Sendable {
    case dot = "点阵"
    case grid = "方格"
    case ruled = "横线"
    case blank = "空白"

    var id: String { rawValue }
}

struct ExtractedSnippetItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let documentKey: String
    let sourcePageIndex: Int
    let imageFileName: String
    let createdAt: Date
}

enum StableKeyBuilder {
    private static let datePrefixRegex = try? NSRegularExpression(
        pattern: #"^\d{4}[-_]?\d{2}[-_]?\d{2}[_\-\s]+"#
    )
    private static let suffixRegexes: [NSRegularExpression] = [
        #"[_\-\s]+v\d+$"#,
        #"[_\-\s]+\d+页$"#,
        #"[_\-\s]+纯电子版$"#,
        #"[_\-\s]+修订版$"#,
        #"[_\-\s]+最新版$"#,
        #"[_\-\s]+旧版$"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Builds a stable logical key from a library-relative path so that PDF updates
    /// (new date prefix, `_v2`, `_11页`, etc.) never orphan saved PencilKit annotations.
    static func logicalKey(for relativePath: String) -> String {
        let nsPath = relativePath as NSString
        let dir = nsPath.deletingLastPathComponent
        let baseName = nsPath.deletingPathExtension.components(separatedBy: "/").last ?? nsPath.lastPathComponent
        let normalizedBase = normalizeTitle(baseName)
        if dir.isEmpty || dir == "." {
            return normalizedBase
        }
        return "\(dir)/\(normalizedBase)"
    }

    static func normalizeTitle(_ rawBaseName: String) -> String {
        var name = rawBaseName
        if let regex = datePrefixRegex {
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            name = regex.stringByReplacingMatches(in: name, range: range, withTemplate: "")
        }
        var changed = true
        while changed {
            changed = false
            for regex in suffixRegexes {
                let range = NSRange(name.startIndex..<name.endIndex, in: name)
                let updated = regex.stringByReplacingMatches(in: name, range: range, withTemplate: "")
                if updated != name && !updated.trimmingCharacters(in: .whitespaces).isEmpty {
                    name = updated
                    changed = true
                }
            }
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func safeDirectoryName(for logicalKey: String) -> String {
        let sanitized = logicalKey
            .replacingOccurrences(of: "/", with: "__")
            .replacingOccurrences(of: "\\", with: "__")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return sanitized.isEmpty ? "default" : sanitized
    }
}

struct DocumentNode: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL
    let relativePath: String
    let logicalKey: String
    let kind: DocumentKind
    let subject: SubjectTag
    let fileSize: Int64
    let modifiedAt: Date?
    let createdAt: Date?
    var pairedTeXURL: URL?
    var isRecentlyUpdated: Bool = false
    var children: [DocumentNode]?

    init(
        id: String,
        name: String,
        url: URL,
        relativePath: String,
        logicalKey: String,
        kind: DocumentKind,
        subject: SubjectTag,
        fileSize: Int64,
        modifiedAt: Date?,
        pairedTeXURL: URL? = nil,
        isRecentlyUpdated: Bool = false,
        children: [DocumentNode]? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.relativePath = relativePath
        self.logicalKey = logicalKey
        self.kind = kind
        self.subject = subject
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt ?? modifiedAt
        self.pairedTeXURL = pairedTeXURL
        self.isRecentlyUpdated = isRecentlyUpdated
        self.children = children
    }

    var isDirectory: Bool { kind == .folder }
    var hasPairedTeX: Bool { pairedTeXURL != nil }

    var contentFingerprint: String {
        let ts = Int(modifiedAt?.timeIntervalSince1970 ?? 0)
        return "\(fileSize)_\(ts)"
    }

    var formattedSize: String {
        guard fileSize > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    static func == (lhs: DocumentNode, rhs: DocumentNode) -> Bool {
        lhs.id == rhs.id && lhs.modifiedAt == rhs.modifiedAt && lhs.fileSize == rhs.fileSize && lhs.isRecentlyUpdated == rhs.isRecentlyUpdated
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Icon-Grid Library Browser Models & Logic

enum LibraryLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case grid = "grid"
    case list = "list"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return "网格"
        case .list: return "列表"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum LibrarySortField: String, Codable, CaseIterable, Identifiable, Sendable {
    case createdAt = "createdAt"
    case modifiedAt = "modifiedAt"
    case name = "name"
    case kind = "kind"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .createdAt: return "创建日期"
        case .modifiedAt: return "最后修改日期"
        case .name: return "名称"
        case .kind: return "类型"
        }
    }

    var defaultOrder: LibrarySortOrder {
        switch self {
        case .createdAt, .modifiedAt: return .descending
        case .name, .kind: return .ascending
        }
    }
}

enum LibrarySortOrder: String, Codable, CaseIterable, Sendable {
    case ascending = "asc"
    case descending = "desc"

    var toggled: LibrarySortOrder {
        self == .ascending ? .descending : .ascending
    }

    var chevronSymbol: String {
        self == .ascending ? "arrow.up" : "arrow.down"
    }
}

/// Low-saturation 60-30-10 academic folder colors aligned with StudyOS v2.5 palette.
enum LibraryFolderColorPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case oxfordBlue = "oxfordBlue"
    case terracotta = "terracotta"
    case mutedIndigo = "mutedIndigo"
    case warmOchre = "warmOchre"
    case mutedTeal = "mutedTeal"
    case sageGreen = "sageGreen"
    case mutedPlum = "mutedPlum"
    case warmUmber = "warmUmber"
    case coolSlate = "coolSlate"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oxfordBlue: return "岩蓝"
        case .terracotta: return "陶红"
        case .mutedIndigo: return "靛灰"
        case .warmOchre: return "琥珀"
        case .mutedTeal: return "松青"
        case .sageGreen: return "苔绿"
        case .mutedPlum: return "黛紫"
        case .warmUmber: return "胡桃"
        case .coolSlate: return "石板"
        }
    }

    func bodyColor(_ scheme: ColorScheme) -> Color {
        switch self {
        case .oxfordBlue:
            return scheme == .dark
                ? Color(red: 0.34, green: 0.56, blue: 0.78)
                : Color(red: 0.25, green: 0.45, blue: 0.64)
        case .terracotta:
            return scheme == .dark
                ? Color(red: 0.76, green: 0.44, blue: 0.41)
                : Color(red: 0.68, green: 0.39, blue: 0.37)
        case .mutedIndigo:
            return scheme == .dark
                ? Color(red: 0.46, green: 0.52, blue: 0.74)
                : Color(red: 0.35, green: 0.41, blue: 0.60)
        case .warmOchre:
            return scheme == .dark
                ? Color(red: 0.78, green: 0.58, blue: 0.32)
                : Color(red: 0.71, green: 0.51, blue: 0.26)
        case .mutedTeal:
            return scheme == .dark
                ? Color(red: 0.34, green: 0.63, blue: 0.63)
                : Color(red: 0.26, green: 0.51, blue: 0.51)
        case .sageGreen:
            return scheme == .dark
                ? Color(red: 0.41, green: 0.63, blue: 0.49)
                : Color(red: 0.32, green: 0.51, blue: 0.39)
        case .mutedPlum:
            return scheme == .dark
                ? Color(red: 0.58, green: 0.47, blue: 0.69)
                : Color(red: 0.46, green: 0.37, blue: 0.56)
        case .warmUmber:
            return scheme == .dark
                ? Color(red: 0.62, green: 0.50, blue: 0.40)
                : Color(red: 0.53, green: 0.42, blue: 0.33)
        case .coolSlate:
            return scheme == .dark
                ? Color(red: 0.48, green: 0.53, blue: 0.60)
                : Color(red: 0.43, green: 0.48, blue: 0.55)
        }
    }

    static func defaultPreset(for subject: SubjectTag) -> LibraryFolderColorPreset {
        switch subject {
        case .chinese: return .terracotta
        case .math: return .oxfordBlue
        case .english: return .mutedIndigo
        case .physics: return .warmOchre
        case .chemistry: return .mutedTeal
        case .geography: return .sageGreen
        case .examArchive: return .mutedPlum
        case .reading: return .warmUmber
        case .other: return .coolSlate
        }
    }

    static func categoryGlyph(for subject: SubjectTag, folderName: String) -> String {
        switch subject {
        case .chinese: return "book.closed.fill"
        case .math: return "function"
        case .english: return "textformat.abc"
        case .physics: return "atom"
        case .chemistry: return "flask.fill"
        case .geography: return "globe.asia.australia.fill"
        case .examArchive: return "graduationcap.fill"
        case .reading: return "books.vertical.fill"
        case .other:
            let lower = folderName.lowercased()
            if lower.contains("import") || lower.contains("导入") { return "tray.and.arrow.down.fill" }
            if lower.contains("note") || lower.contains("笔记") { return "note.text" }
            if lower.contains("exam") || lower.contains("试") { return "graduationcap.fill" }
            return "folder.fill"
        }
    }
}

enum LibraryFolderIconPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case folder = "folder.fill"
    case book = "book.closed.fill"
    case books = "books.vertical.fill"
    case flask = "flask.fill"
    case graduationCap = "graduationcap.fill"
    case pencil = "pencil.and.outline"
    case star = "star.fill"
    case function = "function"
    case atom = "atom"
    case abc = "textformat.abc"
    case globe = "globe.asia.australia.fill"
    case document = "doc.text.fill"
    case lightbulb = "lightbulb.fill"
    case bookmark = "bookmark.fill"
    case chart = "chart.xyaxis.line"
    case tray = "tray.and.arrow.down.fill"

    var id: String { rawValue }
    var systemImage: String { rawValue }

    var title: String {
        switch self {
        case .folder: return "文件夹"
        case .book: return "书本"
        case .books: return "书架"
        case .flask: return "实验"
        case .graduationCap: return "考试"
        case .pencil: return "笔记"
        case .star: return "重点"
        case .function: return "数学"
        case .atom: return "物理"
        case .abc: return "英语"
        case .globe: return "地理"
        case .document: return "讲义"
        case .lightbulb: return "灵感"
        case .bookmark: return "错题"
        case .chart: return "图表"
        case .tray: return "归档"
        }
    }
}

enum LibraryBrowserLogic {
    static func sortedNodes(
        _ nodes: [DocumentNode],
        by field: LibrarySortField,
        order: LibrarySortOrder
    ) -> [DocumentNode] {
        nodes.sorted { lhs, rhs in
            if field != .kind && lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let cmp: ComparisonResult
            switch field {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name)
            case .createdAt:
                let ld = lhs.createdAt ?? lhs.modifiedAt ?? .distantPast
                let rd = rhs.createdAt ?? rhs.modifiedAt ?? .distantPast
                cmp = ld == rd ? lhs.name.localizedStandardCompare(rhs.name) : (ld < rd ? .orderedAscending : .orderedDescending)
            case .modifiedAt:
                let ld = lhs.modifiedAt ?? .distantPast
                let rd = rhs.modifiedAt ?? .distantPast
                cmp = ld == rd ? lhs.name.localizedStandardCompare(rhs.name) : (ld < rd ? .orderedAscending : .orderedDescending)
            case .kind:
                let lk = kindSortRank(lhs.kind)
                let rk = kindSortRank(rhs.kind)
                cmp = lk == rk ? lhs.name.localizedStandardCompare(rhs.name) : (lk < rk ? .orderedAscending : .orderedDescending)
            }
            if cmp == .orderedSame {
                return lhs.relativePath < rhs.relativePath
            }
            return order == .ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    static func favoriteNodes(
        in nodes: [DocumentNode],
        favoriteKeys: Set<String>
    ) -> [DocumentNode] {
        guard !favoriteKeys.isEmpty else { return [] }
        var collected: [DocumentNode] = []
        var seen = Set<String>()
        func walk(_ list: [DocumentNode]) {
            for node in list {
                if favoriteKeys.contains(node.logicalKey), seen.insert(node.id).inserted {
                    collected.append(node)
                }
                if let children = node.children, !children.isEmpty {
                    walk(children)
                }
            }
        }
        walk(nodes)
        return collected
    }

    private static func kindSortRank(_ kind: DocumentKind) -> Int {
        switch kind {
        case .folder: return 0
        case .pdf: return 1
        case .markdown: return 2
        case .html: return 3
        case .latex: return 4
        case .other: return 5
        }
    }
}

struct PageAnnotationMeta: Codable, Identifiable, Hashable {
    let documentKey: String
    var pageIndex: Int
    var normalizedAnchorText: String
    var contentFingerprint: String
    var updatedAt: Date
    var strokeCount: Int

    var id: String { "\(documentKey)_p\(pageIndex)" }
}

struct DocumentContextSnapshot: Equatable {
    var documentTitle: String
    var documentKey: String
    var pageIndex: Int
    var totalPages: Int
    var selectedText: String
    var pageTextSnippet: String
    var activeTeXSnippet: String = ""

    var pageLabel: String {
        if totalPages > 0 {
            return "\(pageIndex + 1)/\(totalPages)"
        }
        return "单页"
    }

    var effectiveSnippet: String {
        let trimmedSelection = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSelection.isEmpty { return trimmedSelection }
        return pageTextSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct RecentEntry: Codable, Identifiable, Hashable {
    let relativePath: String
    let documentKey: String?
    let name: String
    let kindRaw: String
    let subjectRaw: String
    var lastOpenedAt: Date
    var lastPageIndex: Int

    var id: String { documentKey ?? relativePath }
}

struct BookmarkItem: Codable, Identifiable, Hashable {
    let id: UUID
    let documentKey: String?
    let documentHash: String
    let relativePath: String
    let documentTitle: String
    let kindRaw: String
    let subjectRaw: String
    let pageIndex: Int
    var anchorLabel: String
    var note: String
    let createdAt: Date

    var stableKey: String {
        documentKey ?? StableKeyBuilder.logicalKey(for: relativePath)
    }

    var subject: SubjectTag {
        SubjectTag(rawValue: subjectRaw) ?? .other
    }

    var kind: DocumentKind {
        DocumentKind(rawValue: kindRaw) ?? .other
    }

    var pageBadge: String {
        kind == .pdf ? "P.\(pageIndex + 1)" : kind.rawValue.uppercased()
    }

    init(
        id: UUID = UUID(),
        documentKey: String,
        documentHash: String = "",
        relativePath: String,
        documentTitle: String,
        kindRaw: String,
        subjectRaw: String,
        pageIndex: Int,
        anchorLabel: String = "",
        note: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.documentKey = documentKey
        self.documentHash = documentHash
        self.relativePath = relativePath
        self.documentTitle = documentTitle
        self.kindRaw = kindRaw
        self.subjectRaw = subjectRaw
        self.pageIndex = pageIndex
        self.anchorLabel = anchorLabel
        self.note = note
        self.createdAt = createdAt
    }
}

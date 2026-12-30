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
    case companion   // "学案"
    case comparePDF  // "对照"
    case scratchpad  // "演算"
    case copilot     // "助教"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "收起"
        case .companion: return "学案"
        case .comparePDF: return "对照"
        case .scratchpad: return "演算"
        case .copilot: return "助教"
        }
    }

    var systemImage: String {
        switch self {
        case .none: return "sidebar.right"
        case .companion: return "book.pages"
        case .comparePDF: return "doc.on.doc"
        case .scratchpad: return "square.and.pencil"
        case .copilot: return "sparkles"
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
    var pairedTeXURL: URL?
    var isRecentlyUpdated: Bool = false
    var children: [DocumentNode]?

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

struct ChatMessage: Identifiable, Codable, Hashable {
    enum Role: String, Codable, Hashable {
        case system
        case user
        case assistant
    }

    let id: UUID
    let role: Role
    var content: String
    let timestamp: Date
    var anchorLabel: String?

    init(
        id: UUID = UUID(),
        role: Role,
        content: String,
        timestamp: Date = Date(),
        anchorLabel: String? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.anchorLabel = anchorLabel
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

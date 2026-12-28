import Foundation

struct TeXOutlineItem: Identifiable, Hashable {
    let id: String
    let level: Int          // 1 = section, 2 = subsection, 3 = box/problem
    let title: String
    let lineIndex: Int
    let estimatedFraction: Double

    var displayPrefix: String {
        switch level {
        case 1: return "§"
        case 2: return "·"
        default: return "▸"
        }
    }
}

enum TeXParser {
    private static let sectionRegex = try? NSRegularExpression(
        pattern: #"\\(section|subsection|subsubsection)\*?\{([^{}\n]+)\}"#
    )
    private static let boxTitleRegex = try? NSRegularExpression(
        pattern: #"\\begin\{(?:tcolorbox|problem|question|example|theorem|exercise|错题)\}\s*\[[^\]]*title\s*=\s*\{?([^\]\}\n]+)\}?"#
    )

    static func parseOutline(from source: String) -> [TeXOutlineItem] {
        let lines = source.components(separatedBy: .newlines)
        guard !lines.isEmpty else { return [] }
        let total = Double(max(1, lines.count))
        var items: [TeXOutlineItem] = []

        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("%") { continue }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = sectionRegex?.firstMatch(in: line, range: nsRange),
               let kindRange = Range(match.range(at: 1), in: line),
               let titleRange = Range(match.range(at: 2), in: line) {
                let kind = String(line[kindRange])
                let title = cleanTeXTitle(String(line[titleRange]))
                let level: Int = (kind == "section") ? 1 : (kind == "subsection" ? 2 : 3)
                if !title.isEmpty {
                    items.append(
                        TeXOutlineItem(
                            id: "L\(index)_\(title.prefix(16))",
                            level: level,
                            title: title,
                            lineIndex: index,
                            estimatedFraction: Double(index) / total
                        )
                    )
                }
                continue
            }

            if let match = boxTitleRegex?.firstMatch(in: line, range: nsRange),
               let titleRange = Range(match.range(at: 1), in: line) {
                let title = cleanTeXTitle(String(line[titleRange]))
                if !title.isEmpty {
                    items.append(
                        TeXOutlineItem(
                            id: "B\(index)_\(title.prefix(16))",
                            level: 3,
                            title: title,
                            lineIndex: index,
                            estimatedFraction: Double(index) / total
                        )
                    )
                }
            }
        }
        return items
    }

    static func extractSectionSnippet(
        from source: String,
        aroundLine startLine: Int,
        maxChars: Int = 2800
    ) -> String {
        let lines = source.components(separatedBy: .newlines)
        guard !lines.isEmpty else { return "" }
        let safeStart = max(0, min(startLine, lines.count - 1))

        var endLine = lines.count
        if safeStart + 1 < lines.count {
            for idx in (safeStart + 1)..<lines.count {
                let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("\\section") || trimmed.hasPrefix("\\end{document}") {
                    endLine = idx
                    break
                }
            }
        }

        let slice = lines[safeStart..<endLine].joined(separator: "\n")
        return String(slice.prefix(maxChars))
    }

    static func extractSectionSnippet(
        from source: String,
        matchingPageText pageText: String,
        fallbackFraction: Double,
        maxChars: Int = 2800
    ) -> String {
        let outline = parseOutline(from: source)
        let compactPage = pageText
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            .lowercased()

        if !compactPage.isEmpty {
            // Try matching the most specific heading present in the PDF page text
            for item in outline {
                let key = item.title
                    .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
                    .lowercased()
                if key.count >= 2 && compactPage.contains(key) {
                    return extractSectionSnippet(from: source, aroundLine: item.lineIndex, maxChars: maxChars)
                }
            }
        }

        // Fallback to nearest outline item by proportional page position
        if !outline.isEmpty {
            let best = outline
                .filter { $0.estimatedFraction <= fallbackFraction + 0.05 }
                .last ?? outline.first!
            return extractSectionSnippet(from: source, aroundLine: best.lineIndex, maxChars: maxChars)
        }

        let lines = source.components(separatedBy: .newlines)
        let approxLine = Int(Double(max(0, lines.count - 1)) * max(0.0, min(1.0, fallbackFraction)))
        return extractSectionSnippet(from: source, aroundLine: approxLine, maxChars: maxChars)
    }

    private static func cleanTeXTitle(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: #"\\textbf\{([^}]*)\}"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\emph\{([^}]*)\}"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "~", with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

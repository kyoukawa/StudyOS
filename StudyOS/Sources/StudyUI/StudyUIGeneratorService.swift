import Foundation

enum StudyUIGeneratorError: LocalizedError {
    case missingAPIKey
    case invalidEndpoint
    case invalidResponse
    case httpStatus(Int, String)
    case emptyContent
    case invalidGeneratedJSON

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先在「设置」中配置 API Key（密钥仅保存在系统 Keychain）。"
        case .invalidEndpoint:
            return "API Base URL 格式无效，请检查设置。"
        case .invalidResponse:
            return "模型服务返回了无效响应。"
        case .httpStatus(let code, let detail):
            return "生成失败（HTTP \(code)）：\(detail)"
        case .emptyContent:
            return "模型未返回学案 JSON 内容，请重试。"
        case .invalidGeneratedJSON:
            return "生成的 JSON 未通过 StudyUI 校验，请重试或改用离线生成。"
        }
    }
}

@MainActor
final class StudyUIGeneratorService {
    private static let maxInputCharacters = 24_000
    private static let maxAIContextCharacters = 6_000

    private static let headingRegex = try? NSRegularExpression(
        pattern: #"^(?:#{1,4}\s+(.+)|\\(?:sub)*section\*?\{([^}]+)\}|第[一二三四五六七八九十百千万\d]+[章节讲课部分]\s*[:：、.\s]*(.*)|[一二三四五六七八九十]+、\s*(.+)|【([^】]{2,40})】)$"#
    )
    private static let problemRegex = try? NSRegularExpression(
        pattern: #"^(?:例题?\s*\d+[A-Za-z]?|变式\s*\d+|练习\s*\d+|习题\s*\d+|第\s*\d+\s*题|(?:Problem|Exercise|Question|Q)\s*\d+|\d+\s*[\.、．\)）]|[（(]\d+[）)])\s*(.*)$"#,
        options: [.caseInsensitive]
    )
    private static let displayMathRegex = try? NSRegularExpression(
        pattern: #"(?:\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\begin\{(?:equation|align|gather)\*?\}[\s\S]*?\\end\{(?:equation|align|gather)\*?\})"#
    )
    private static let inlineMathRegex = try? NSRegularExpression(
        pattern: #"(?<!\$)\$(?!\$)([^$\n]{2,140})(?<!\$)\$(?!\$)"#
    )
    private static let keyPointMarkers = ["注意", "易错", "提示", "关键", "结论", "定理", "性质", "方法", "要点", "总结", "公式"]
    private static let formulaSymbols = ["=", "∑", "∫", "√", "≤", "≥", "≠", "→", "⇒", "∈", "∀", "∃", "lim", "sin", "cos", "tan", "log", "ln", "Δ", "π", "∂"]

    // MARK: - Deterministic Offline Generator (<50ms)

    static func generateOfflineCard(
        title: String,
        documentKey: String,
        pageIndex: Int,
        pageText: String,
        texSnippet: String = ""
    ) -> StudyUINode {
        let safePageIndex = max(0, pageIndex)
        let oneBasedPage = safePageIndex + 1
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty ? "第 \(oneBasedPage) 页随堂学案" : "\(trimmedTitle) · 第 \(oneBasedPage) 页"
        let combinedRaw = mergeInputs(pageText: pageText, texSnippet: texSnippet)
        let capped = String(combinedRaw.prefix(maxInputCharacters))

        let extracted = extractStructure(from: capped)
        let cardID = makeStableCardID(documentKey: documentKey, pageIndex: safePageIndex)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let scoreStateKey = "selfScore"
        let checkStateKey = "checklist"

        var children: [StudyUINode] = []

        // Header + jumpToPage back-link
        children.append(
            StudyUINode(
                id: "\(cardID)-title",
                kind: .text,
                text: displayTitle,
                textStyle: .title
            )
        )

        var jumpAction = StudyUIAction(type: .jumpToPage, page: oneBasedPage)
        jumpAction.pageIndex = safePageIndex
        var jumpButton = StudyUINode(
            id: "\(cardID)-jump",
            kind: .button,
            title: "跳回原页 P\(oneBasedPage)",
            actions: [jumpAction]
        )
        jumpButton.icon = "arrow.uturn.backward.circle"
        jumpButton.variant = "secondary"
        children.append(jumpButton)

        // Summary callout
        let summaryText: String
        if extracted.isEmpty {
            summaryText = "当前页未检测到足够的可选文本（可能为扫描版 PDF）。你可以先在下方随堂演算区手写推导，或接入 AI 生成更完整的结构化学案。"
        } else {
            var parts: [String] = []
            if !extracted.headings.isEmpty { parts.append("章节/要点 \(extracted.headings.count) 条") }
            if !extracted.problems.isEmpty { parts.append("题号 \(extracted.problems.count) 道") }
            if !extracted.formulas.isEmpty { parts.append("公式 \(extracted.formulas.count) 条") }
            if !extracted.keyPoints.isEmpty { parts.append("提示 \(extracted.keyPoints.count) 条") }
            summaryText = parts.isEmpty
                ? "已基于本页文本生成离线复习框架，可配合勾选清单与手写演算使用。"
                : "离线提取完成：\(parts.joined(separator: "、"))。展开下方模块逐项核查。"
        }
        var callout = StudyUINode(
            id: "\(cardID)-summary",
            kind: .callout,
            title: extracted.keyPoints.first.map { _ in "核心提示与概览" } ?? "本页学案概览",
            text: extracted.keyPoints.first ?? summaryText
        )
        callout.icon = "sparkles"
        callout.variant = extracted.keyPoints.isEmpty ? "info" : "tip"
        if !extracted.keyPoints.isEmpty {
            callout.children = [
                StudyUINode(id: "\(cardID)-summary-meta", kind: .text, text: summaryText, textStyle: .body)
            ]
        }
        children.append(callout)

        // Collapsible headings / outline overview
        if !extracted.headings.isEmpty {
            var headingChildren: [StudyUINode] = []
            for (idx, heading) in extracted.headings.prefix(12).enumerated() {
                headingChildren.append(
                    StudyUINode(
                        id: "\(cardID)-h-\(idx)",
                        kind: .text,
                        text: "• \(heading)",
                        textStyle: .body
                    )
                )
            }
            children.append(
                StudyUINode(
                    id: "\(cardID)-headings",
                    kind: .collapse,
                    title: "知识结构（\(min(extracted.headings.count, 12))）",
                    isExpandedByDefault: true,
                    children: headingChildren
                )
            )
        }

        // Collapsible formulas
        if !extracted.formulas.isEmpty {
            var formulaNodes: [StudyUINode] = []
            for (idx, expr) in extracted.formulas.prefix(10).enumerated() {
                var fNode = StudyUINode(
                    id: "\(cardID)-formula-\(idx)",
                    kind: .formula,
                    title: "公式 \(idx + 1)",
                    text: expr
                )
                fNode.caption = "核对定义域、符号与边界条件"
                formulaNodes.append(fNode)
            }
            children.append(
                StudyUINode(
                    id: "\(cardID)-formulas",
                    kind: .collapse,
                    title: "核心公式速览（\(min(extracted.formulas.count, 10))）",
                    isExpandedByDefault: true,
                    children: formulaNodes
                )
            )
        }

        // Collapsible numbered problems
        if !extracted.problems.isEmpty {
            var problemNodes: [StudyUINode] = []
            for (idx, prob) in extracted.problems.prefix(12).enumerated() {
                problemNodes.append(
                    StudyUINode(
                        id: "\(cardID)-prob-\(idx)",
                        kind: .collapse,
                        title: prob.label,
                        text: prob.body.isEmpty ? "结合原页题干完成审题与推导。" : prob.body,
                        isExpandedByDefault: idx == 0,
                        children: [
                            StudyUINode(
                                id: "\(cardID)-prob-tip-\(idx)",
                                kind: .text,
                                text: "排查步骤：标出已知量 → 选定定理/公式 → 检查边界与单位。",
                                textStyle: .body
                            )
                        ]
                    )
                )
            }
            children.append(
                StudyUINode(
                    id: "\(cardID)-problems",
                    kind: .collapse,
                    title: "题目拆解（\(min(extracted.problems.count, 12))）",
                    isExpandedByDefault: true,
                    children: problemNodes
                )
            )
        }

        // Extra key points if more than one
        if extracted.keyPoints.count > 1 {
            let extraNodes = extracted.keyPoints.dropFirst().prefix(6).enumerated().map { idx, point in
                StudyUINode(
                    id: "\(cardID)-kp-\(idx)",
                    kind: .quote,
                    text: point
                )
            }
            children.append(
                StudyUINode(
                    id: "\(cardID)-keypoints",
                    kind: .collapse,
                    title: "易错与结论提醒（\(min(extracted.keyPoints.count - 1, 6))）",
                    isExpandedByDefault: false,
                    children: Array(extraNodes)
                )
            )
        }

        // Interactive checklist
        var checklistItems: [StudyUIChecklistItem] = [
            StudyUIChecklistItem(id: "chk-read", text: "通读第 \(oneBasedPage) 页核心概念与限制条件", checked: false),
            StudyUIChecklistItem(id: "chk-formula", text: extracted.formulas.isEmpty ? "圈出本页关键结论或定义" : "默写并核对本页核心公式", checked: false),
            StudyUIChecklistItem(id: "chk-problem", text: extracted.problems.isEmpty ? "完成至少一道对应练习或变式" : "独立完成本页标注的 \(min(extracted.problems.count, 12)) 道题目", checked: false),
            StudyUIChecklistItem(id: "chk-review", text: "在下方演算区整理易错步骤", checked: false)
        ]
        if extracted.problems.isEmpty && extracted.formulas.isEmpty {
            checklistItems.append(
                StudyUIChecklistItem(id: "chk-summary", text: "用一句话总结本页主旨", checked: false)
            )
        }
        var checklistNode = StudyUINode(
            id: "\(cardID)-checklist",
            kind: .checklist,
            title: "本页自查清单",
            bind: checkStateKey
        )
        checklistNode.items = checklistItems
        children.append(checklistNode)

        // Self-score stepper
        var stepperNode = StudyUINode(
            id: "\(cardID)-stepper",
            kind: .stepper,
            title: "掌握度自评",
            bind: scoreStateKey
        )
        stepperNode.value = 0
        stepperNode.minValue = 0
        stepperNode.maxValue = 10
        stepperNode.stepSize = 1
        stepperNode.unit = "分"
        children.append(stepperNode)

        // Handwriting note area
        children.append(
            StudyUINode(
                id: "\(cardID)-note",
                kind: .noteArea,
                title: "随堂演算与批注",
                noteHeight: 160,
                placeholder: "在此用 Apple Pencil 推导、圈画易错点…"
            )
        )

        var root = StudyUINode(
            id: cardID,
            kind: .vstack,
            schemaVersion: 2,
            targetDocument: documentKey,
            updatedAt: timestamp,
            title: displayTitle,
            children: children,
            state: [scoreStateKey: .number(0)]
        )
        root.targetDocumentKey = documentKey
        root.targetPage = oneBasedPage
        root.revision = 1
        return root
    }

    // MARK: - AI Generator (Non-Streaming OpenAI-Compatible)

    static func generateWithAI(
        aiClient: AIClient,
        title: String,
        documentKey: String,
        pageIndex: Int,
        pageText: String,
        texSnippet: String = ""
    ) async throws -> StudyUINode {
        guard let rawKey = KeychainStore.load(key: KeychainStore.Keys.apiKey) else {
            throw StudyUIGeneratorError.missingAPIKey
        }
        let apiKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw StudyUIGeneratorError.missingAPIKey
        }
        guard let endpointURL = makeChatCompletionsURL(from: aiClient.baseURLString) else {
            throw StudyUIGeneratorError.invalidEndpoint
        }

        let safePageIndex = max(0, pageIndex)
        let oneBasedPage = safePageIndex + 1
        let model = aiClient.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "deepseek-chat"
            : aiClient.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = buildStudyUIGenerationPrompt(
            title: title,
            pageIndex: safePageIndex,
            pageText: pageText,
            texSnippet: texSnippet
        )

        let body: [String: Any] = [
            "model": model,
            "messages": [
                [
                    "role": "system",
                    "content": "你是 StudyOS 讲义学案编译器。只输出合法的 StudyUI v2 JSON 对象，不要包含解释文字或 Markdown 代码块。"
                ],
                [
                    "role": "user",
                    "content": prompt
                ]
            ],
            "temperature": 0.2,
            "stream": false
        ]

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw StudyUIGeneratorError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let detail = String(data: data.prefix(512), encoding: .utf8) ?? "请求异常"
            throw StudyUIGeneratorError.httpStatus(http.statusCode, detail)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let rawContent = message["content"] as? String else {
            throw StudyUIGeneratorError.emptyContent
        }

        let cleanedJSON = stripMarkdownCodeFences(rawContent)
        guard let cardData = cleanedJSON.data(using: .utf8),
              var node = StudyUIParser.validate(data: cardData) else {
            throw StudyUIGeneratorError.invalidGeneratedJSON
        }

        if node.schemaVersion == nil { node.schemaVersion = 2 }
        if node.targetDocument == nil || node.targetDocument?.isEmpty == true {
            node.targetDocument = documentKey
        }
        if node.targetDocumentKey == nil || node.targetDocumentKey?.isEmpty == true {
            node.targetDocumentKey = documentKey
        }
        if node.targetPage == nil {
            node.targetPage = oneBasedPage
        }
        if node.revision == nil {
            node.revision = 1
        }
        if node.updatedAt == nil {
            node.updatedAt = ISO8601DateFormatter().string(from: Date())
        }
        if node.title == nil || node.title?.isEmpty == true {
            node.title = title.isEmpty ? "第 \(oneBasedPage) 页学案" : "\(title) · 第 \(oneBasedPage) 页"
        }
        return node
    }

    // MARK: - Persistence & Catalog Reload

    @discardableResult
    static func saveGeneratedCard(
        _ node: StudyUINode,
        documentKey: String,
        pageIndex: Int?
    ) throws -> StudyUICardDescriptor {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(node)

        guard StudyUIParser.validate(data: data) != nil else {
            throw StudyUIGeneratorError.invalidGeneratedJSON
        }

        let normalizedStem = StableKeyBuilder.normalizeTitle(documentKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseStem = normalizedStem.isEmpty ? "study_card" : normalizedStem
        let fileStem: String
        if let pageIndex {
            fileStem = "\(baseStem)_p\(max(0, pageIndex) + 1)"
        } else {
            fileStem = baseStem
        }
        let fileName = "\(fileStem).studyui.json"

        // Validates JSON, writes atomically into StudyUICardStore.cacheDirectoryURL,
        // refreshes the in-memory catalog while preserving mounted-folder entries,
        // and posts `.studyUICardsDidUpdate`.
        return try StudyUICardStore.shared.saveOrUpdateCard(jsonData: data, fileName: fileName)
    }

    // MARK: - Prompt Builder

    static func buildStudyUIGenerationPrompt(
        title: String,
        pageIndex: Int,
        pageText: String,
        texSnippet: String = ""
    ) -> String {
        let oneBasedPage = max(0, pageIndex) + 1
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "未命名文档"
            : title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cappedPageText = String(pageText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxAIContextCharacters))
        let cappedTeX = String(texSnippet.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxAIContextCharacters / 2))

        var prompt = """
        请根据以下教材/试卷单页内容，生成一份严格合法的 StudyUI v2 JSON 互动学案。

        要求：
        1. 只输出一个纯 JSON 对象（不要 Markdown 代码围栏，不要前后解释文字）。
        2. 顶层必须包含：
           - "schemaVersion": 2
           - "id": 稳定的英文/数字短横线 ID
           - "type": "vstack"
           - "title": "\(resolvedTitle) · 第 \(oneBasedPage) 页"
           - "targetPage": \(oneBasedPage)
           - "revision": 1
           - "state": 初始状态键值（如 {"selfScore": 0}）
           - "children": 组件数组
        3. 合理组合以下原生组件类型：callout、collapse、formula、steps、checklist、flashcard、fillBlank、quiz、stepper、noteArea、button。
        4. 添加一个返回原页的 button，其 actions 包含 {"type":"jumpToPage","page":\(oneBasedPage),"pageIndex":\(max(0, pageIndex))}。
        5. 所有文案使用简练中文，直击考点、公式条件、易错点与解题步骤；末尾保留一个 noteArea（noteHeight: 160）供手写演算。

        文档标题：\(resolvedTitle)
        当前页码：第 \(oneBasedPage) 页
        """

        if !cappedPageText.isEmpty {
            prompt += "\n\n【本页提取文本】\n\"\"\"\n\(cappedPageText)\n\"\"\""
        }
        if !cappedTeX.isEmpty {
            prompt += "\n\n【配套 TeX 源码片段】\n\"\"\"\n\(cappedTeX)\n\"\"\""
        }
        if cappedPageText.isEmpty && cappedTeX.isEmpty {
            prompt += "\n\n（当前页无提取文本，请按标题与页码生成通用的结构化自查与演算框架。）"
        }
        return prompt
    }

    // MARK: - Private Helpers

    private struct ExtractedProblem {
        let label: String
        let body: String
    }

    private struct ExtractedStructure {
        var headings: [String] = []
        var problems: [ExtractedProblem] = []
        var formulas: [String] = []
        var keyPoints: [String] = []

        var isEmpty: Bool {
            headings.isEmpty && problems.isEmpty && formulas.isEmpty && keyPoints.isEmpty
        }
    }

    private static func mergeInputs(pageText: String, texSnippet: String) -> String {
        let a = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = texSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return "\(a)\n\n\(b)"
    }

    private static func makeStableCardID(documentKey: String, pageIndex: Int) -> String {
        let normalized = StableKeyBuilder.normalizeTitle(documentKey)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        let ascii = normalized.unicodeScalars.filter {
            ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) || $0 == "-" || $0 == "_"
        }
        let prefix = String(String.UnicodeScalarView(ascii)).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        let hash = String(SyncPathSanitizer.sha256Hex(of: Data(documentKey.utf8)).prefix(8))
        let stem = prefix.isEmpty ? "card-\(hash)" : "\(prefix.prefix(24))-\(hash)"
        return "\(stem)-p\(pageIndex + 1)"
    }

    private static func extractStructure(from text: String) -> ExtractedStructure {
        var result = ExtractedStructure()
        guard !text.isEmpty else { return result }

        // 1. Display math formulas
        if let regex = displayMathRegex {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for match in matches.prefix(10) {
                var raw = ns.substring(with: match.range)
                if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                    raw = ns.substring(with: match.range(at: 1))
                } else if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound {
                    raw = ns.substring(with: match.range(at: 2))
                }
                let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty && !result.formulas.contains(cleaned) {
                    result.formulas.append(cleaned)
                }
            }
        }

        // 2. Inline math formulas
        if result.formulas.count < 10, let regex = inlineMathRegex {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                if result.formulas.count >= 10 { break }
                guard match.range(at: 1).location != NSNotFound else { continue }
                let expr = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if expr.count >= 3 && !result.formulas.contains(expr) {
                    result.formulas.append(expr)
                }
            }
        }

        // 3. Line-by-line scan for headings, problems, key points, and plain-text equations
        let lines = text.components(separatedBy: .newlines)
        var seenHeadings = Set<String>()
        var seenProblems = Set<String>()
        var seenKeyPoints = Set<String>()

        for rawLine in lines.prefix(400) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.count < 2 || line.hasPrefix("%") { continue }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)

            if let regex = headingRegex,
               let match = regex.firstMatch(in: line, range: nsRange) {
                var heading = line
                for g in 1..<match.numberOfRanges {
                    if match.range(at: g).location != NSNotFound,
                       let r = Range(match.range(at: g), in: line) {
                        let candidate = line[r].trimmingCharacters(in: .whitespacesAndNewlines)
                        if !candidate.isEmpty {
                            heading = candidate
                            break
                        }
                    }
                }
                let cleanHeading = String(heading.prefix(80))
                if cleanHeading.count >= 2 && seenHeadings.insert(cleanHeading).inserted {
                    result.headings.append(cleanHeading)
                    continue
                }
            }

            if let regex = problemRegex,
               let match = regex.firstMatch(in: line, range: nsRange) {
                let bodyRange = match.range(at: 1)
                let body = (bodyRange.location != NSNotFound ? Range(bodyRange, in: line).map { String(line[$0]) } : "") ?? ""
                let prefixEnd = (bodyRange.location != NSNotFound ? bodyRange.location : line.utf16.count)
                let rawLabel = (line as NSString).substring(to: min(prefixEnd, (line as NSString).length))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let label = rawLabel.isEmpty ? "题目 \(result.problems.count + 1)" : String(rawLabel.prefix(24))
                let trimmedBody = String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
                let dedupeKey = "\(label)|\(trimmedBody.prefix(20))"
                if seenProblems.insert(dedupeKey).inserted {
                    result.problems.append(ExtractedProblem(label: label, body: trimmedBody))
                    continue
                }
            }

            if keyPointMarkers.contains(where: { line.contains($0) }) && line.count <= 200 {
                let trimmed = String(line.prefix(160))
                if seenKeyPoints.insert(trimmed).inserted {
                    result.keyPoints.append(trimmed)
                }
            }

            if result.formulas.count < 10 && line.count >= 4 && line.count <= 120 {
                let symbolHits = formulaSymbols.reduce(0) { $0 + (line.contains($1) ? 1 : 0) }
                if symbolHits >= 2 && !result.formulas.contains(line) {
                    result.formulas.append(line)
                }
            }
        }

        return result
    }

    private static func makeChatCompletionsURL(from rawBaseURL: String) -> URL? {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        let target = trimmed.hasSuffix("/chat/completions") ? trimmed : "\(trimmed)/chat/completions"
        guard let url = URL(string: target),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    static func stripMarkdownCodeFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let newline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newline)...])
            } else {
                text = String(text.dropFirst(3))
            }
            if let closing = text.range(of: "```", options: .backwards) {
                text = String(text[..<closing.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let firstBrace = text.firstIndex(of: "{"),
           let lastBrace = text.lastIndex(of: "}"),
           firstBrace <= lastBrace {
            return String(text[firstBrace...lastBrace])
        }
        return text
    }
}

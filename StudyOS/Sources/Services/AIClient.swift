import Foundation

@MainActor
final class AIClient: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var isStreaming: Bool = false
    @Published var lastError: String?

    @Published var baseURLString: String {
        didSet { UserDefaults.standard.set(baseURLString, forKey: Self.baseURLKey) }
    }

    @Published var modelName: String {
        didSet { UserDefaults.standard.set(modelName, forKey: Self.modelKey) }
    }

    private static let baseURLKey = "studyos.ai.baseURL"
    private static let modelKey = "studyos.ai.model"

    init() {
        baseURLString = UserDefaults.standard.string(forKey: Self.baseURLKey) ?? "https://api.deepseek.com/v1"
        modelName = UserDefaults.standard.string(forKey: Self.modelKey) ?? "deepseek-chat"
    }

    var hasAPIKey: Bool {
        guard let key = KeychainStore.load(key: KeychainStore.Keys.apiKey) else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func clearConversation() {
        messages.removeAll()
        lastError = nil
    }

    func sendMessage(userPrompt: String, context: DocumentContextSnapshot) async {
        let trimmedPrompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty, !isStreaming else { return }

        guard let apiKey = KeychainStore.load(key: KeychainStore.Keys.apiKey),
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastError = "请先在「设置」中配置 API Key（密钥仅保存在 iPad 系统 Keychain）。"
            return
        }

        guard let endpointURL = makeChatCompletionsURL() else {
            lastError = "API Base URL 格式无效，请检查设置。"
            return
        }

        lastError = nil
        let anchor = "\(context.documentTitle) · \(context.pageLabel)"
        messages.append(ChatMessage(role: .user, content: trimmedPrompt, anchorLabel: anchor))

        let assistantMessageID = UUID()
        messages.append(ChatMessage(id: assistantMessageID, role: .assistant, content: "", anchorLabel: anchor))
        isStreaming = true

        do {
            let payloadMessages = buildRequestMessages(context: context)
            let body: [String: Any] = [
                "model": modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "deepseek-chat" : modelName,
                "messages": payloadMessages,
                "temperature": 0.4,
                "stream": true
            ]

            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 90
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }

            if !(200...299).contains(httpResponse.statusCode) {
                var errData = Data()
                for try await byte in bytes {
                    errData.append(byte)
                    if errData.count > 4096 { break }
                }
                let errText = String(data: errData, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
                throw NSError(domain: "AIClient", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "请求失败 (\(httpResponse.statusCode))：\(errText)"])
            }

            let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            var accumulated = ""

            if contentType.contains("application/json") && !contentType.contains("event-stream") {
                var jsonData = Data()
                for try await byte in bytes {
                    jsonData.append(byte)
                }
                if let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                   let choices = json["choices"] as? [[String: Any]],
                   let msg = choices.first?["message"] as? [String: Any],
                   let fullContent = msg["content"] as? String {
                    accumulated = fullContent
                    updateMessage(id: assistantMessageID, content: accumulated)
                }
            } else {
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    guard line.hasPrefix("data:") else { continue }
                    let dataString = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if dataString == "[DONE]" { break }
                    guard let jsonData = dataString.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                          let choices = json["choices"] as? [[String: Any]],
                          let firstChoice = choices.first else {
                        continue
                    }

                    if let delta = firstChoice["delta"] as? [String: Any],
                       let token = delta["content"] as? String {
                        accumulated += token
                        updateMessage(id: assistantMessageID, content: accumulated)
                    } else if let msg = firstChoice["message"] as? [String: Any],
                              let fullContent = msg["content"] as? String {
                        accumulated = fullContent
                        updateMessage(id: assistantMessageID, content: accumulated)
                    }
                }
            }

            if accumulated.isEmpty {
                updateMessage(id: assistantMessageID, content: "（未收到回复内容，请重试）")
            }
        } catch {
            lastError = error.localizedDescription
            updateMessage(id: assistantMessageID, content: "请求出错：\(error.localizedDescription)")
        }

        isStreaming = false
    }

    private func makeChatCompletionsURL() -> URL? {
        var trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: "\(trimmed)/chat/completions")
    }

    private func buildRequestMessages(context: DocumentContextSnapshot) -> [[String: String]] {
        var systemText = """
        你是 StudyOS 内置的高三备考助教，回答须简练、逻辑清晰、直指核心考点与易错点，先讲思路再给结论或变式。
        当前锚定文档：\(context.documentTitle)（\(context.pageLabel)）。
        """
        let snippet = context.effectiveSnippet
        if !snippet.isEmpty {
            let capped = String(snippet.prefix(3500))
            systemText += "\n\n当前选中/本页提取文本：\n\"\"\"\n\(capped)\n\"\"\""
        }

        var result: [[String: String]] = [
            ["role": "system", "content": systemText]
        ]

        let history = messages.dropLast().suffix(10)
        for msg in history where msg.role != .system && !msg.content.isEmpty {
            result.append([
                "role": msg.role.rawValue,
                "content": msg.content
            ])
        }
        return result
    }

    private func updateMessage(id: UUID, content: String) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[idx].content = content
    }
}

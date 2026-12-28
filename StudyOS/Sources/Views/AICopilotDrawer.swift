import SwiftUI

struct AICopilotDrawer: View {
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var aiClient: AIClient
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    let onCopyCurrentPageImage: () -> Void
    let onCopyCurrentPageText: () -> Void
    let onCopyPromptTemplate: () -> Void
    let onShareCurrentPage: () -> Void
    let onJumpToBookmarks: () -> Void

    @State private var draftInput: String = ""
    @State private var showOptionalAPI: Bool = false

    private let quickChips: [(title: String, prompt: String)] = [
        ("提炼本页思路", "请提炼本页内容的核心解题思路与知识框架，控制在 5 点以内。"),
        ("排查易错点", "请结合本页内容，列出最容易丢分的 3 个审题/计算/概念易错点及规避方法。"),
        ("生成2道变式", "请基于本页核心考点生成 2 道高考难度的变式训练题，并附简要解题方向。")
    ]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    contextCard
                    geminiSplitViewCard
                    optionalAPISection
                }
                .padding(12)
            }
        }
        .background(Color(.secondarySystemBackground))
    }

    private var headerBar: some View {
        HStack {
            Label("Gemini 分屏工作台", systemImage: "sparkles")
                .font(.headline)
            Spacer()
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var contextCard: some View {
        let ctx = workspaceStore.activeContext
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(ctx.documentTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(ctx.pageLabel)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            if !ctx.effectiveSnippet.isEmpty {
                Text(ctx.effectiveSnippet)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var geminiSplitViewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Gemini 订阅直用（免 API Key）", systemImage: "rectangle.split.2x1.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }

            Text("在 iPad 右侧以 Split View 或 Slide Over 打开 Gemini App，点下方按钮一键复制后直接粘贴提问。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                onCopyCurrentPageImage()
            } label: {
                Label("复制当前页图（含手写批注）", systemImage: "doc.on.doc.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)

            HStack(spacing: 8) {
                Button {
                    onCopyCurrentPageText()
                } label: {
                    Label("复制当前页文字", systemImage: "doc.plaintext")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)

                Button {
                    onShareCurrentPage()
                } label: {
                    Label("打开分享面板", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                Button {
                    onCopyPromptTemplate()
                } label: {
                    Label("复制提问模板", systemImage: "text.quote")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)

                Button {
                    onJumpToBookmarks()
                } label: {
                    Label("错题书签 (\(workspaceStore.bookmarks.count))", systemImage: "bookmark.fill")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var optionalAPISection: some View {
        DisclosureGroup(isExpanded: $showOptionalAPI) {
            VStack(alignment: .leading, spacing: 10) {
                if !aiClient.hasAPIKey {
                    Text("无需填写也可正常使用上方 Gemini 分屏直用工作流。若想在抽屉内直连 DeepSeek / OpenAI 兼容接口，可前往设置保存密钥（仅存于本机 Keychain）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("前往设置配置 API Key") {
                        onOpenSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    HStack {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(quickChips, id: \.title) { chip in
                                    Button {
                                        send(prompt: chip.prompt)
                                    } label: {
                                        Text(chip.title)
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .disabled(aiClient.isStreaming)
                                }
                            }
                        }
                        if !aiClient.messages.isEmpty {
                            Button {
                                aiClient.clearConversation()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                        }
                    }

                    ForEach(aiClient.messages) { msg in
                        ChatBubbleView(message: msg)
                    }

                    if let err = aiClient.lastError {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }

                    HStack(alignment: .bottom, spacing: 6) {
                        TextField("直连追问…", text: $draftInput, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                        Button {
                            let text = draftInput
                            draftInput = ""
                            send(prompt: text)
                        } label: {
                            if aiClient.isStreaming {
                                ProgressView()
                                    .frame(width: 28, height: 28)
                            } else {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 26))
                            }
                        }
                        .disabled(draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || aiClient.isStreaming)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Label("可选：直连 API Key", systemImage: "key")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func send(prompt: String) {
        let context = workspaceStore.activeContext
        Task {
            await aiClient.sendMessage(userPrompt: prompt, context: context)
        }
    }
}

private struct ChatBubbleView: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 20) }
            VStack(alignment: .leading, spacing: 4) {
                if let anchor = message.anchorLabel, message.role == .user {
                    Text(anchor)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
                Text(message.content.isEmpty ? "思考中…" : message.content)
                    .font(.caption)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                message.role == .user ? Color.accentColor : Color(.tertiarySystemBackground),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .foregroundStyle(message.role == .user ? .white : .primary)
            if message.role != .user { Spacer(minLength: 16) }
        }
    }
}

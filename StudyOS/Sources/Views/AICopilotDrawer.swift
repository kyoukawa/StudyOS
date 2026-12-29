import SwiftUI

struct AICopilotDrawer: View {
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var aiClient: AIClient
    var showsHeader: Bool = true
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
        ("思路", "请提炼本页内容的核心解题思路与知识框架，控制在 5 点以内。"),
        ("易错", "请结合本页内容，列出最容易丢分的 3 个审题/计算/概念易错点及规避方法。"),
        ("变式", "请基于本页核心考点生成 2 道高考难度的变式训练题，并附简要解题方向。")
    ]

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader {
                headerBar
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    contextCard
                    geminiSplitViewCard
                    optionalAPISection
                }
                .padding(12)
            }
        }
        .background(StudyOSGlassCanvasBackground())
    }

    private var headerBar: some View {
        HStack {
            Label("Gemini", systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .studyOSGlassCapsule()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var contextCard: some View {
        let ctx = workspaceStore.activeContext
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(ctx.documentTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(ctx.pageLabel)
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .studyOSGlassCapsule(tint: .accentColor)
                    .foregroundStyle(Color.accentColor)
            }

            if !ctx.effectiveSnippet.isEmpty {
                Text(ctx.effectiveSnippet)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(12)
        .studyOSGlassCard(cornerRadius: 16)
    }

    private var geminiSplitViewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onCopyCurrentPageImage) {
                Label("复制当前页图", systemImage: "doc.on.doc.fill")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)

            HStack(spacing: 8) {
                Button(action: onCopyCurrentPageText) {
                    Label("文字", systemImage: "doc.plaintext")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .studyOSGlassCapsule()

                Button(action: onShareCurrentPage) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .studyOSGlassCapsule()
            }

            HStack(spacing: 8) {
                Button(action: onCopyPromptTemplate) {
                    Label("模板", systemImage: "text.quote")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .studyOSGlassCapsule()

                Button(action: onJumpToBookmarks) {
                    Label("书签 \(workspaceStore.bookmarks.count)", systemImage: "bookmark")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .studyOSGlassCapsule()
            }
        }
        .padding(12)
        .studyOSGlassCard(cornerRadius: 16)
    }

    private var optionalAPISection: some View {
        DisclosureGroup(isExpanded: $showOptionalAPI) {
            VStack(alignment: .leading, spacing: 10) {
                if !aiClient.hasAPIKey {
                    Button("配置 API Key") {
                        onOpenSettings()
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .studyOSGlassCapsule()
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
                                            .studyOSGlassCapsule(tint: .accentColor)
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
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
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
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
                        TextField("追问…", text: $draftInput, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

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
            Label("直连 API", systemImage: "key")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .studyOSGlassCard(cornerRadius: 16)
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
            .background {
                if message.role == .user {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.ultraThinMaterial)
                }
            }
            .foregroundStyle(message.role == .user ? .white : .primary)
            if message.role != .user { Spacer(minLength: 16) }
        }
    }
}

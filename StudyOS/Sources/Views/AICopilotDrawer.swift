import SwiftUI

struct AICopilotDrawer: View {
    @Environment(\.colorScheme) private var colorScheme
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
    var onCopyIUIPrompt: (() -> Void)? = nil
    var onOpenInteractiveCard: ((String) -> Void)? = nil

    @State private var draftInput: String = ""
    @State private var showOptionalAPI: Bool = false
    @State private var showLocalCardSheet: Bool = false
    @State private var localCardDraftMarkup: String = ""

    private let quickChips: [(title: String, prompt: String)] = [
        ("思路", "请提炼本页内容的核心解题思路与知识框架，控制在 5 点以内。"),
        ("易错", "请结合本页内容，列出最容易丢分的 3 个审题/计算/概念易错点及规避方法。"),
        ("变式", "请基于本页核心考点生成 2 道高考难度的变式训练题，并附简要解题方向。")
    ]

    private var accentColor: Color {
        StudyDesign.accent(colorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader {
                headerBar
                Rectangle()
                    .fill(StudyDesign.hairline(colorScheme))
                    .frame(height: StudyDesign.hairlineWidth)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                    contextCard
                    geminiSplitViewCard
                    optionalAPISection
                }
                .padding(StudyDesign.spacingM)
            }
        }
        .background(StudyOSGlassCanvasBackground())
        .sheet(isPresented: $showLocalCardSheet) {
            let ctx = workspaceStore.activeContext
            InteractiveCardSheet(
                initialMarkup: localCardDraftMarkup,
                defaultTitle: "\(ctx.documentTitle) · \(ctx.pageLabel)",
                sourceDocument: ctx.documentTitle
            )
        }
    }

    private var headerBar: some View {
        HStack(spacing: StudyDesign.spacingS) {
            Label("AI 助教", systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            StudyIconButton(
                systemImage: "xmark",
                accessibilityLabel: "关闭",
                action: onClose
            )
        }
        .padding(.horizontal, StudyDesign.spacingL)
        .padding(.vertical, StudyDesign.spacingXS)
    }

    private var contextCard: some View {
        let ctx = workspaceStore.activeContext
        return VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            HStack(spacing: StudyDesign.spacingS) {
                Text(ctx.documentTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: StudyDesign.spacingXS)
                Text(ctx.pageLabel)
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .padding(.horizontal, StudyDesign.spacingS)
                    .padding(.vertical, 3)
                    .foregroundStyle(accentColor)
                    .background(
                        accentColor.opacity(colorScheme == .dark ? 0.20 : 0.10),
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(accentColor.opacity(0.28), lineWidth: StudyDesign.hairlineWidth)
                    )
            }

            if !ctx.effectiveSnippet.isEmpty {
                Text(ctx.effectiveSnippet)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(StudyDesign.spacingS)
                    .background(
                        StudyDesign.mutedFill(colorScheme),
                        in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                    )
            }
        }
        .padding(StudyDesign.spacingM)
        .background(
            StudyDesign.elevatedSurface(colorScheme),
            in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }

    private var geminiSplitViewCard: some View {
        VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            Button(action: onCopyCurrentPageImage) {
                Label("复制当前页图", systemImage: "doc.on.doc.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget, alignment: .center)
                    .background(accentColor, in: Capsule(style: .continuous))
                    .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: StudyDesign.spacingS) {
                secondaryActionButton(title: "文字", systemImage: "doc.plaintext", action: onCopyCurrentPageText)
                secondaryActionButton(title: "分享", systemImage: "square.and.arrow.up", action: onShareCurrentPage)
            }

            HStack(spacing: StudyDesign.spacingS) {
                secondaryActionButton(title: "模板", systemImage: "text.quote", action: onCopyPromptTemplate)
                secondaryActionButton(
                    title: "书签 \(workspaceStore.bookmarks.count)",
                    systemImage: "bookmark",
                    action: onJumpToBookmarks
                )
            }

            HStack(spacing: StudyDesign.spacingS) {
                secondaryActionButton(
                    title: "复制 IUI Prompt",
                    systemImage: "sparkles.rectangle.stack",
                    action: triggerCopyIUIPrompt
                )
                secondaryActionButton(
                    title: "粘贴渲染卡片",
                    systemImage: "rectangle.on.rectangle.angled"
                ) {
                    let raw = GeminiBridge.readTextFromPasteboard() ?? ""
                    triggerOpenInteractiveCard(GeminiBridge.stripCodeFenceIfWrapped(raw))
                }
            }
        }
        .padding(StudyDesign.spacingM)
        .background(
            StudyDesign.elevatedSurface(colorScheme),
            in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }

    private func secondaryActionButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                .background(
                    StudyDesign.mutedFill(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var optionalAPISection: some View {
        let canSend = !draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !aiClient.isStreaming

        return DisclosureGroup(isExpanded: $showOptionalAPI) {
            VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                if !aiClient.hasAPIKey {
                    Button(action: onOpenSettings) {
                        Label("配置 API Key", systemImage: "gearshape")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, StudyDesign.spacingM)
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .background(
                                accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10),
                                in: Capsule(style: .continuous)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(accentColor.opacity(0.32), lineWidth: StudyDesign.hairlineWidth)
                            )
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: StudyDesign.spacingXS) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: StudyDesign.spacingS - 2) {
                                ForEach(quickChips, id: \.title) { chip in
                                    Button {
                                        send(prompt: chip.prompt)
                                    } label: {
                                        Text(chip.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(accentColor)
                                            .padding(.horizontal, StudyDesign.spacingM)
                                            .padding(.vertical, 6)
                                            .background(
                                                accentColor.opacity(colorScheme == .dark ? 0.20 : 0.10),
                                                in: Capsule(style: .continuous)
                                            )
                                            .overlay(
                                                Capsule(style: .continuous)
                                                    .strokeBorder(accentColor.opacity(0.30), lineWidth: StudyDesign.hairlineWidth)
                                            )
                                            .frame(minHeight: StudyDesign.minTapTarget)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(aiClient.isStreaming)
                                }
                            }
                        }

                        if !aiClient.messages.isEmpty {
                            StudyIconButton(
                                systemImage: "trash",
                                isDestructive: true,
                                accessibilityLabel: "清空对话",
                                size: 32
                            ) {
                                aiClient.clearConversation()
                            }
                        }
                    }

                    ForEach(aiClient.messages) { msg in
                        ChatBubbleView(message: msg, accentColor: accentColor) { markup in
                            triggerOpenInteractiveCard(GeminiBridge.stripCodeFenceIfWrapped(markup))
                        }
                    }

                    if let err = aiClient.lastError {
                        HStack(spacing: StudyDesign.spacingS) {
                            StudyStatusDot(state: .error, size: 6)
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(StudyDesign.danger)
                        }
                    }

                    HStack(alignment: .bottom, spacing: StudyDesign.spacingS) {
                        TextField("追问…", text: $draftInput, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .font(.subheadline)
                            .padding(.horizontal, StudyDesign.spacingM)
                            .padding(.vertical, StudyDesign.spacingS)
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .background(
                                StudyDesign.mutedFill(colorScheme),
                                in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                            )

                        if aiClient.isStreaming {
                            ProgressView()
                                .frame(width: StudyDesign.minTapTarget, height: StudyDesign.minTapTarget)
                        } else {
                            StudyIconButton(
                                systemImage: "arrow.up",
                                isActive: canSend,
                                activeColor: accentColor,
                                accessibilityLabel: "发送追问",
                                size: 36
                            ) {
                                guard canSend else { return }
                                let text = draftInput
                                draftInput = ""
                                send(prompt: text)
                            }
                            .disabled(!canSend)
                            .opacity(canSend ? 1.0 : 0.45)
                        }
                    }
                }
            }
            .padding(.top, StudyDesign.spacingS)
        } label: {
            Label("直连 API", systemImage: "key")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minHeight: 36)
        }
        .padding(StudyDesign.spacingM)
        .background(
            StudyDesign.elevatedSurface(colorScheme),
            in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }

    private func send(prompt: String) {
        let context = workspaceStore.activeContext
        Task {
            await aiClient.sendMessage(userPrompt: prompt, context: context)
        }
    }

    private func triggerCopyIUIPrompt() {
        if let onCopyIUIPrompt {
            onCopyIUIPrompt()
            return
        }
        let ctx = workspaceStore.activeContext
        let prompt = GeminiBridge.buildIUIPromptTemplate(
            documentTitle: ctx.documentTitle,
            pageLabel: ctx.pageLabel,
            snippet: ctx.effectiveSnippet
        )
        GeminiBridge.copyTextToPasteboard(prompt)
    }

    private func triggerOpenInteractiveCard(_ markup: String) {
        if let onOpenInteractiveCard {
            onOpenInteractiveCard(markup)
            return
        }
        localCardDraftMarkup = markup
        showLocalCardSheet = true
    }
}

private struct ChatBubbleView: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: ChatMessage
    let accentColor: Color
    var onRenderCard: ((String) -> Void)? = nil

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: StudyDesign.spacingL + 4) }
            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                if let anchor = message.anchorLabel, message.role == .user {
                    Text(anchor)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                }
                Text(message.content.isEmpty ? "思考中…" : message.content)
                    .font(.caption)
                    .textSelection(.enabled)

                if message.role != .user && GeminiBridge.containsIUIMarkup(message.content) {
                    Button {
                        onRenderCard?(message.content)
                    } label: {
                        Label("渲染交互卡片", systemImage: "rectangle.on.rectangle.angled")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .studyOSGlassCapsule(tint: accentColor)
                }
            }
            .padding(.horizontal, StudyDesign.spacingM)
            .padding(.vertical, StudyDesign.spacingS)
            .background {
                if message.role == .user {
                    RoundedRectangle(cornerRadius: StudyDesign.cardRadius - 2, style: .continuous)
                        .fill(accentColor)
                } else {
                    RoundedRectangle(cornerRadius: StudyDesign.cardRadius - 2, style: .continuous)
                        .fill(StudyDesign.mutedFill(colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: StudyDesign.cardRadius - 2, style: .continuous)
                                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                        )
                }
            }
            .foregroundStyle(message.role == .user ? .white : .primary)
            if message.role != .user { Spacer(minLength: StudyDesign.spacingL) }
        }
    }
}

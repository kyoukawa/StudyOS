import SwiftUI
import UIKit

/// Payload presented by `SelectionAskSheet` when a user lassos a region to ask a follow-up question.
struct SelectionAskPayload: Identifiable {
    let id = UUID()
    let image: UIImage
    let context: SelectionAskContext
    let documentTitle: String
}

/// Lightweight, BYO-AI sheet for asking an in-place follow-up question about a lassoed page region.
struct SelectionAskSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let payload: SelectionAskPayload
    var onOpenInteractiveCard: ((String) -> Void)? = nil
    var onShowToast: ((String) -> Void)? = nil

    @State private var questionText: String = ""
    @State private var iuiPasteDraft: String = ""
    @State private var showIUIPasteEditor: Bool = false

    init(
        payload: SelectionAskPayload,
        onOpenInteractiveCard: ((String) -> Void)? = nil,
        onShowToast: ((String) -> Void)? = nil
    ) {
        self.payload = payload
        self.onOpenInteractiveCard = onOpenInteractiveCard
        self.onShowToast = onShowToast
        self._questionText = State(initialValue: payload.context.question)
    }

    private var effectiveContext: SelectionAskContext {
        SelectionAskContext(
            documentKey: payload.context.documentKey,
            pageIndex: payload.context.pageIndex,
            normalizedRect: payload.context.normalizedRect,
            ocrSnippet: payload.context.ocrSnippet,
            question: questionText
        )
    }

    private var assembledPrompt: String {
        GeminiBridge.buildSelectionAskPrompt(
            context: effectiveContext,
            documentTitle: payload.documentTitle
        )
    }

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)

        NavigationStack {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: StudyDesign.spacingL) {
                    snapshotPreviewCard(accent: accent)

                    ocrContextSection

                    questionInputSection(accent: accent)

                    actionButtonsSection(accent: accent)

                    if onOpenInteractiveCard != nil {
                        iuiPasteSection(accent: accent)
                    }
                }
                .padding(StudyDesign.spacingL)
            }
            .background(StudyDesign.paperSurface(colorScheme).ignoresSafeArea())
            .navigationTitle("圈选原地追问")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
    }

    private func snapshotPreviewCard(accent: Color) -> some View {
        let xPct = Int((payload.context.normalizedRect.minX * 100).rounded())
        let yPct = Int((payload.context.normalizedRect.minY * 100).rounded())

        return VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            HStack(spacing: 6) {
                Text("第 \(payload.context.pageIndex + 1) 页")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accent.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule(style: .continuous))

                Text("定位 x:\(xPct)% · y:\(yPct)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Text(payload.documentTitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Image(uiImage: payload.image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 220)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )
        }
    }

    @ViewBuilder
    private var ocrContextSection: some View {
        if let snippet = payload.context.ocrSnippet?.trimmingCharacters(in: .whitespacesAndNewlines),
           !snippet.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("命中区域识别文本", systemImage: "text.viewfinder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(snippet)
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        StudyDesign.mutedFill(colorScheme),
                        in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    )
            }
        } else {
            Label("纯图模式（该区域暂无 OCR 文本）", systemImage: "photo")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
        }
    }

    private func questionInputSection(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            Text("你想追问什么？")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SelectionAskQuickTemplate.allCases) { tpl in
                        let isActive = questionText == tpl.rawValue
                        Button {
                            questionText = tpl.rawValue
                        } label: {
                            Text(tpl.rawValue)
                                .font(.caption.weight(isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? .white : .primary.opacity(0.84))
                                .padding(.horizontal, 11)
                                .frame(minHeight: 32)
                                .background(
                                    isActive ? accent : StudyDesign.mutedFill(colorScheme),
                                    in: Capsule(style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            TextField("输入具体疑问（留空将使用默认引导提问）", text: $questionText, axis: .vertical)
                .font(.subheadline)
                .lineLimit(2...4)
                .padding(10)
                .background(
                    StudyDesign.elevatedSurface(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )
        }
    }

    private func actionButtonsSection(accent: Color) -> some View {
        VStack(spacing: StudyDesign.spacingS) {
            Button {
                GeminiBridge.copyImageAndTextToPasteboard(image: payload.image, text: assembledPrompt)
                onShowToast?("已复制局部图 + 追问 Prompt")
                dismiss()
            } label: {
                Label("复制局部图 + 追问 Prompt", systemImage: "doc.on.doc.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                    .background(accent, in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: StudyDesign.spacingS) {
                Button {
                    GeminiBridge.presentShareSheet(items: [payload.image, assembledPrompt])
                } label: {
                    Label("系统分享", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            StudyDesign.mutedFill(colorScheme),
                            in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    GeminiBridge.copyTextToPasteboard(assembledPrompt)
                    onShowToast?("已复制追问 Prompt")
                } label: {
                    Label("仅复制 Prompt", systemImage: "text.quote")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            StudyDesign.mutedFill(colorScheme),
                            in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func iuiPasteSection(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            Button {
                if let clip = GeminiBridge.readTextFromPasteboard(), !clip.isEmpty {
                    let clean = GeminiBridge.sanitizeIUIMarkup(clip)
                    onOpenInteractiveCard?(clean)
                    dismiss()
                } else {
                    withAnimation(.snappy(duration: 0.18)) {
                        showIUIPasteEditor.toggle()
                    }
                }
            } label: {
                Label("粘贴 AI 返回渲染 IUI 自测卡片", systemImage: "rectangle.stack.badge.plus")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(
                        accent.opacity(colorScheme == .dark ? 0.14 : 0.08),
                        in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    )
            }
            .buttonStyle(.plain)

            if showIUIPasteEditor {
                TextField("粘贴 AI 返回的 IUI / Markdown 内容…", text: $iuiPasteDraft, axis: .vertical)
                    .font(.caption.monospaced())
                    .lineLimit(3...6)
                    .padding(10)
                    .background(
                        StudyDesign.elevatedSurface(colorScheme),
                        in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    )
                Button {
                    let clean = GeminiBridge.sanitizeIUIMarkup(iuiPasteDraft)
                    guard !clean.isEmpty else { return }
                    onOpenInteractiveCard?(clean)
                    dismiss()
                } label: {
                    Text("渲染卡片")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(accent, in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Paper-style recall curtain overlaying the original document pane during Feynman "我来讲一遍" mode.
struct FeynmanRecallMaskOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var feynmanStore = FeynmanReviewStore.shared

    let documentKey: String
    let documentTitle: String
    let pageIndex: Int
    @Binding var keepSnippetsOnly: Bool
    let onRevealOriginal: () -> Void
    let onJumpToPage: (Int) -> Void

    @State private var snippetImages: [UIImage] = []

    private var marks: [FeynmanWeakPointMark] {
        feynmanStore.marks(for: documentKey)
    }

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)

        ZStack {
            StudyDesign.paperSurface(colorScheme)
                .ignoresSafeArea()

            VStack(spacing: StudyDesign.spacingL) {
                VStack(spacing: StudyDesign.spacingS) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(accent)

                    Text("我来讲一遍 · 原件已收起")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text("\(documentTitle) · 第 \(pageIndex + 1) 页")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                }

                Toggle(isOn: $keepSnippetsOnly) {
                    Label("仅保留已提取参考切片（最多 3 张）", systemImage: "photo.on.rectangle.angled")
                        .font(.footnote.weight(.medium))
                }
                .toggleStyle(.switch)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: 340)
                .background(
                    StudyDesign.elevatedSurface(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )

                if keepSnippetsOnly && !snippetImages.isEmpty {
                    HStack(spacing: StudyDesign.spacingS) {
                        ForEach(Array(snippetImages.prefix(3).enumerated()), id: \.offset) { _, img in
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 120, maxHeight: 88)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                                )
                        }
                    }
                    .padding(.horizontal, StudyDesign.spacingL)
                }

                if !marks.isEmpty {
                    VStack(spacing: 6) {
                        Text("待回看标记（点按跳转原页）")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(marks.prefix(6)) { mark in
                                    Button {
                                        onJumpToPage(mark.pageIndex)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(mark.kind.rawValue)
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(mark.kind == .wrong ? StudyDesign.danger : StudyDesign.warning)
                                            Text("P.\(mark.pageIndex + 1) \(mark.summary)")
                                                .font(.caption2)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 30)
                                        .background(StudyDesign.elevatedSurface(colorScheme), in: Capsule(style: .continuous))
                                        .overlay(
                                            Capsule(style: .continuous)
                                                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, StudyDesign.spacingL)
                        }
                    }
                }

                Button(action: onRevealOriginal) {
                    Label("恢复原件对照", systemImage: "eye")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .background(accent, in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(StudyDesign.spacingXL)
        }
        .onAppear { loadSnippets() }
        .onChange(of: documentKey) { _, _ in loadSnippets() }
        .onChange(of: keepSnippetsOnly) { _, _ in loadSnippets() }
    }

    private func loadSnippets() {
        snippetImages = Array(DrawingStore.shared.loadSnippetImages(for: documentKey).prefix(3).map(\.image))
    }
}

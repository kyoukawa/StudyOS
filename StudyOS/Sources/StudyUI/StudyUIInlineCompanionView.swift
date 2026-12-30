import SwiftUI
import UIKit

/// Seamless inline generative UI companion pane (ReadOS-style right inspector).
/// Matches v2 `targetDocumentKey`/`targetPage` & normalized titles without demo fallback,
/// supports instant zero-tap hot-updates preserving user state, one-tap offline/AI generation,
/// card pinning across pages, and full-screen dual-column classroom mode.
struct StudyUIInlineCompanionView: View {
    let documentNode: DocumentNode
    let pageIndex: Int
    var pageTextSnippet: String = ""
    var pairedTeXSnippet: String = ""
    let pencilOnly: Bool
    let mountedRootURL: URL?
    var onJumpToPage: ((Int) -> Void)? = nil
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var aiClient: AIClient
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @StateObject private var cardStore = StudyUICardStore.shared
    @ObservedObject private var toolStore = StudyInkToolStore.shared

    @State private var matchedDescriptor: StudyUICardDescriptor?
    @State private var rootNode: StudyUINode?
    @State private var pageState: StudyUIPageStateStore?
    @State private var activeAnchor: String?
    @State private var isCardPinned: Bool = false
    @State private var isGeneratingAI: Bool = false
    @State private var isFullScreenPresented: Bool = false
    @State private var expandAllTrigger: Bool? = nil
    @State private var toastText: String?

    var body: some View {
        let hairline = StudyDesign.hairline(colorScheme)

        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(hairline).frame(height: StudyDesign.hairlineWidth)
            contentBody
        }
        .background(StudyDesign.paperSurface(colorScheme))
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
        .task(id: "\(documentNode.logicalKey)#\(pageIndex)") {
            await reloadMatchAsync(isHotUpdate: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .studyUICardsDidUpdate)) { _ in
            Task { @MainActor in
                await reloadMatchAsync(isHotUpdate: true)
            }
        }
        .onChange(of: pageIndex) { _, _ in
            if !isCardPinned {
                activeAnchor = nil
            }
        }
        .onDisappear {
            pageState?.flushPersist()
        }
        .fullScreenCover(isPresented: $isFullScreenPresented) {
            classroomFullScreenView
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        let accent = StudyDesign.accent(colorScheme)

        return HStack(spacing: 4) {
            Image(systemName: matchedDescriptor != nil ? "sparkles" : "square.and.pencil")
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(matchedDescriptor?.title ?? "第 \(pageIndex + 1) 页 · 随手笔记")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if isCardPinned && matchedDescriptor != nil {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(accent)
                    }
                }

                if let revision = rootNode?.revision, matchedDescriptor != nil {
                    Text("Rev \(revision)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            generateMenu

            if matchedDescriptor != nil {
                StudyIconButton(
                    systemImage: isCardPinned ? "pin.fill" : "pin",
                    isActive: isCardPinned,
                    activeColor: accent,
                    accessibilityLabel: isCardPinned ? "取消固定卡片" : "固定当前卡片"
                ) {
                    withAnimation(.snappy(duration: 0.18)) {
                        isCardPinned.toggle()
                    }
                    showToast(isCardPinned ? "已固定卡片，翻页时保持显示" : "已解除固定")
                }

                StudyIconButton(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    accessibilityLabel: "全屏双栏课堂模式"
                ) {
                    isFullScreenPresented = true
                }
            }

            Button {
                Task { await performHotRefresh() }
            } label: {
                Group {
                    if cardStore.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.subheadline.weight(.medium))
                    }
                }
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("刷新伴学卡片")

            StudyIconButton(
                systemImage: "xmark",
                accessibilityLabel: "收起伴学栏",
                action: onClose
            )
        }
        .padding(.horizontal, StudyDesign.spacingS)
        .padding(.vertical, 4)
    }

    private var generateMenu: some View {
        Menu {
            Button {
                generateOfflineHandout()
            } label: {
                Label("离线快生成本页学案", systemImage: "bolt.fill")
            }

            Button {
                Task { await generateAIHandout() }
            } label: {
                Label(
                    aiClient.hasAPIKey ? "AI 生成交互学案" : "AI 生成交互学案（需先配置 Key）",
                    systemImage: "sparkles"
                )
            }
            .disabled(!aiClient.hasAPIKey || isGeneratingAI)

            Divider()

            Button {
                copyGenerationPrompt()
            } label: {
                Label("复制生成 Prompt", systemImage: "doc.on.doc")
            }

            Button {
                pasteJSONFromClipboard()
            } label: {
                Label("从剪贴板粘贴 JSON", systemImage: "doc.on.clipboard")
            }
        } label: {
            Group {
                if isGeneratingAI {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "wand.and.stars")
                        .font(.subheadline.weight(.medium))
                }
            }
            .foregroundStyle(StudyDesign.accent(colorScheme))
            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel("一键生成本页学案")
    }

    // MARK: - Content Body

    @ViewBuilder
    private var contentBody: some View {
        if let rootNode, let descriptor = matchedDescriptor {
            ScrollView {
                DynamicNodeView(
                    node: rootNode,
                    activeAnchor: $activeAnchor,
                    docID: "\(descriptor.id)__p\(pageIndex)",
                    pencilOnly: pencilOnly,
                    expandAllTrigger: expandAllTrigger,
                    pageState: pageState,
                    onJumpToPage: onJumpToPage,
                    onActionToast: { showToast($0) }
                )
                .padding(.horizontal, StudyDesign.spacingL)
                .padding(.vertical, 14)
            }
            .environment(\.studyUICurrentPageIndex, pageIndex)
            .environment(\.studyUIOnJumpToPage, onJumpToPage)
        } else {
            VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
                    Text("当前页暂无配套 .studyui.json 交互卡片，可直接在此记录笔记，或一键生成本页学案。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)

                    HStack(spacing: StudyDesign.spacingS) {
                        Button {
                            generateOfflineHandout()
                        } label: {
                            Label("一键生成本页学案", systemImage: "wand.and.stars")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 14)
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .background(StudyDesign.accent(colorScheme), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            pasteJSONFromClipboard()
                        } label: {
                            Label("粘贴 JSON", systemImage: "doc.on.clipboard")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 14)
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .background(StudyDesign.mutedFill(colorScheme), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(StudyDesign.spacingM)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    StudyDesign.elevatedSurface(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )

                StudyUINoteCanvasView(
                    docID: documentNode.logicalKey,
                    nodeID: "page_\(pageIndex)",
                    title: "第 \(pageIndex + 1) 页随手笔记",
                    placeholder: "用 Apple Pencil 在此处书写推理或批注…",
                    height: 460,
                    pencilOnly: pencilOnly
                )

                Spacer(minLength: 0)
            }
            .padding(StudyDesign.spacingL)
        }
    }

    // MARK: - Full-Screen Dual-Column Classroom Mode

    @ViewBuilder
    private var classroomFullScreenView: some View {
        let hairline = StudyDesign.hairline(colorScheme)

        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: StudyDesign.spacingS) {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(StudyDesign.accent(colorScheme))

                    Text(matchedDescriptor?.title ?? documentNode.name)
                        .font(.headline)
                        .lineLimit(1)

                    if let rev = rootNode?.revision {
                        Text("Rev \(rev)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(StudyDesign.mutedFill(colorScheme), in: Capsule())
                    }

                    Spacer()

                    StudyIconButton(
                        systemImage: "rectangle.expand.vertical",
                        accessibilityLabel: "全部展开解析"
                    ) {
                        expandAllTrigger = true
                    }

                    StudyIconButton(
                        systemImage: "rectangle.compress.vertical",
                        accessibilityLabel: "全部收起解析"
                    ) {
                        expandAllTrigger = false
                    }

                    StudyIconButton(
                        systemImage: "xmark",
                        accessibilityLabel: "退出全屏课堂模式"
                    ) {
                        isFullScreenPresented = false
                    }
                }
                .padding(.horizontal, StudyDesign.spacingL)
                .padding(.vertical, StudyDesign.spacingS)

                Rectangle().fill(hairline).frame(height: StudyDesign.hairlineWidth)

                if let rootNode, let descriptor = matchedDescriptor {
                    ScrollView {
                        DynamicNodeView(
                            node: rootNode,
                            activeAnchor: $activeAnchor,
                            docID: "\(descriptor.id)__p\(pageIndex)",
                            pencilOnly: pencilOnly,
                            expandAllTrigger: expandAllTrigger,
                            pageState: pageState,
                            onJumpToPage: { targetIdx in
                                isFullScreenPresented = false
                                onJumpToPage?(targetIdx)
                            },
                            onActionToast: { showToast($0) }
                        )
                        .padding(StudyDesign.spacingXL)
                    }
                    .environment(\.studyUICurrentPageIndex, pageIndex)
                    .environment(\.studyUIOnJumpToPage) { targetIdx in
                        isFullScreenPresented = false
                        onJumpToPage?(targetIdx)
                    }
                }
            }
            .background(StudyDesign.paperSurface(colorScheme))
            .overlay(alignment: .bottom) {
                StudyFloatingInkBar(
                    toolStore: toolStore,
                    compact: true,
                    onUndo: {},
                    onRedo: {},
                    onShowToast: { showToast($0) }
                )
                .padding(.bottom, 16)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Matching & Zero-Tap State-Preserving Hot-Update

    private func reloadMatchAsync(isHotUpdate: Bool) async {
        await cardStore.reloadLocalCatalogAsync(mountedRootURL: mountedRootURL)
        guard !Task.isCancelled else { return }
        applyMatch(isHotUpdate: isHotUpdate)
    }

    private func applyMatch(isHotUpdate: Bool) {
        if isCardPinned, let pinnedDescriptor = matchedDescriptor {
            if let refreshedDescriptor = cardStore.cards.first(where: { $0.id == pinnedDescriptor.id }) {
                let loaded = cardStore.loadNode(for: refreshedDescriptor)
                matchedDescriptor = refreshedDescriptor
                rootNode = loaded
                if let existingState = pageState {
                    existingState.mergeDefaults(loaded.state ?? [:])
                } else {
                    pageState = StudyUIPageStateStore(
                        docID: "\(refreshedDescriptor.id)__p\(pageIndex)",
                        defaults: loaded.state ?? [:]
                    )
                }
                if isHotUpdate {
                    showToast("伴学卡片已无感热更新")
                }
            }
            return
        }

        if let resolved = cardStore.resolvedCompanion(for: documentNode, pageIndex: pageIndex) {
            let stateKey = "\(resolved.descriptor.id)__p\(pageIndex)"
            let previousID = matchedDescriptor?.id
            matchedDescriptor = resolved.descriptor
            rootNode = resolved.node

            if let existingState = pageState, existingState.docID == stateKey {
                // Preserve user-modified checklist/score/tab keys across hot updates.
                existingState.mergeDefaults(resolved.node.state ?? [:])
            } else {
                pageState?.flushPersist()
                pageState = StudyUIPageStateStore(docID: stateKey, defaults: resolved.node.state ?? [:])
            }

            if isHotUpdate && (previousID == nil || previousID == resolved.descriptor.id) {
                showToast("伴学卡片已热更新")
            }
        } else {
            pageState?.flushPersist()
            matchedDescriptor = nil
            rootNode = nil
            pageState = nil
        }
    }

    // MARK: - One-Tap Handout Generators

    private func effectiveTitle() -> String {
        let trimmed = documentNode.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "第 \(pageIndex + 1) 页学案" : trimmed
    }

    private func generateOfflineHandout() {
        let generated = StudyUIGeneratorService.generateOfflineCard(
            title: effectiveTitle(),
            documentKey: documentNode.logicalKey,
            pageIndex: pageIndex,
            pageText: pageTextSnippet,
            texSnippet: pairedTeXSnippet
        )
        do {
            let descriptor = try StudyUIGeneratorService.saveGeneratedCard(
                generated,
                documentKey: documentNode.logicalKey,
                pageIndex: pageIndex
            )
            matchedDescriptor = descriptor
            rootNode = generated
            let stateKey = "\(descriptor.id)__p\(pageIndex)"
            if let existing = pageState, existing.docID == stateKey {
                existing.mergeDefaults(generated.state ?? [:])
            } else {
                pageState = StudyUIPageStateStore(docID: stateKey, defaults: generated.state ?? [:])
            }
            showToast("已离线生成第 \(pageIndex + 1) 页学案")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }

    private func generateAIHandout() async {
        guard !isGeneratingAI else { return }
        guard aiClient.hasAPIKey else {
            showToast("请先在设置中配置 AI API Key")
            return
        }
        isGeneratingAI = true
        defer { isGeneratingAI = false }

        do {
            let generated = try await StudyUIGeneratorService.generateWithAI(
                aiClient: aiClient,
                title: effectiveTitle(),
                documentKey: documentNode.logicalKey,
                pageIndex: pageIndex,
                pageText: pageTextSnippet,
                texSnippet: pairedTeXSnippet
            )
            let descriptor = try StudyUIGeneratorService.saveGeneratedCard(
                generated,
                documentKey: documentNode.logicalKey,
                pageIndex: pageIndex
            )
            matchedDescriptor = descriptor
            rootNode = generated
            let stateKey = "\(descriptor.id)__p\(pageIndex)"
            if let existing = pageState, existing.docID == stateKey {
                existing.mergeDefaults(generated.state ?? [:])
            } else {
                pageState = StudyUIPageStateStore(docID: stateKey, defaults: generated.state ?? [:])
            }
            showToast("AI 已生成本页交互学案")
        } catch {
            showToast("AI 生成失败：\(error.localizedDescription)")
        }
    }

    private func copyGenerationPrompt() {
        let prompt = StudyUIGeneratorService.buildStudyUIGenerationPrompt(
            title: effectiveTitle(),
            pageIndex: pageIndex,
            pageText: pageTextSnippet,
            texSnippet: pairedTeXSnippet
        )
        UIPasteboard.general.string = prompt
        showToast("已复制学案生成 Prompt")
    }

    private func pasteJSONFromClipboard() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            showToast("剪贴板为空")
            return
        }
        let cleaned = StudyUIGeneratorService.stripMarkdownCodeFences(raw)
        guard let data = cleaned.data(using: .utf8),
              let node = StudyUIParser.validate(data: data) else {
            showToast("剪贴板 JSON 格式无效")
            return
        }
        do {
            let descriptor = try StudyUIGeneratorService.saveGeneratedCard(
                node,
                documentKey: documentNode.logicalKey,
                pageIndex: pageIndex
            )
            matchedDescriptor = descriptor
            rootNode = node
            let stateKey = "\(descriptor.id)__p\(pageIndex)"
            if let existing = pageState, existing.docID == stateKey {
                existing.mergeDefaults(node.state ?? [:])
            } else {
                pageState = StudyUIPageStateStore(docID: stateKey, defaults: node.state ?? [:])
            }
            showToast("已导入并应用剪贴板卡片")
        } catch {
            showToast("导入失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Refresh & Toast

    private func performHotRefresh() async {
        let msg = await cardStore.hotRefresh(
            authService: googleDriveAuth,
            syncService: googleDriveSync,
            mountedRootURL: mountedRootURL
        )
        applyMatch(isHotUpdate: true)
        showToast(msg)
    }

    private func showToast(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) { toastText = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastText == text {
                withAnimation(.easeOut(duration: 0.2)) { toastText = nil }
            }
        }
    }
}

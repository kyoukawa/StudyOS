@preconcurrency import PencilKit
import SwiftUI

/// Seamless inline generative UI companion pane (ReadOS-style right inspector).
/// Strictly matches page-scoped or document-scoped `.studyui.json` without demo fallback;
/// shows a clean page-scoped dot-grid PencilKit canvas when no companion card exists.
struct StudyUIInlineCompanionView: View {
    let documentNode: DocumentNode
    let pageIndex: Int
    let pencilOnly: Bool
    let showToolPicker: Bool
    let sharedToolPicker: PKToolPicker
    let mountedRootURL: URL?
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var googleDriveAuth: GoogleDriveAuthService
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @StateObject private var cardStore = StudyUICardStore.shared

    @State private var matchedDescriptor: StudyUICardDescriptor?
    @State private var rootNode: StudyUINode?
    @State private var pageState: StudyUIPageStateStore?
    @State private var activeAnchor: String?
    @State private var toastText: String?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.55)
            contentBody
        }
        .background(
            colorScheme == .dark
                ? Color(.secondarySystemBackground)
                : StudyUIPalette.paperLight
        )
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
            await reloadMatchAsync()
        }
        .onChange(of: pageIndex) { _, _ in
            activeAnchor = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: matchedDescriptor != nil ? "sparkles" : "square.and.pencil")
                .font(.caption.weight(.semibold))
                .foregroundStyle(StudyUIPalette.accent)

            Text(matchedDescriptor?.title ?? "第 \(pageIndex + 1) 页 · 随手笔记")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                Task { await performHotRefresh() }
            } label: {
                if cardStore.isRefreshing {
                    ProgressView().controlSize(.small).frame(width: 34, height: 34)
                } else {
                    Image(systemName: "arrow.clockwise").font(.subheadline.weight(.medium)).frame(width: 34, height: 34)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("刷新伴学卡片")

            Button(action: onClose) {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起伴学栏")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var contentBody: some View {
        if let rootNode, let descriptor = matchedDescriptor {
            ScrollView {
                DynamicNodeView(
                    node: rootNode,
                    activeAnchor: $activeAnchor,
                    docID: "\(descriptor.id)__p\(pageIndex)",
                    pencilOnly: pencilOnly,
                    expandAllTrigger: nil,
                    pageState: pageState,
                    onActionToast: { showToast($0) }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .environment(\.studyUISharedToolPicker, showToolPicker ? sharedToolPicker : nil)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("当前页暂无配套 .studyui.json 交互卡片，可直接在此记录本页笔记，或点击右上角刷新同步。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)

                StudyUINoteCanvasView(
                    docID: documentNode.logicalKey,
                    nodeID: "page_\(pageIndex)",
                    title: "第 \(pageIndex + 1) 页随手笔记",
                    placeholder: "用 Apple Pencil 在此处书写推理或批注…",
                    height: 460,
                    pencilOnly: pencilOnly
                )
                .environment(\.studyUISharedToolPicker, showToolPicker ? sharedToolPicker : nil)

                Spacer(minLength: 0)
            }
            .padding(16)
        }
    }

    private func reloadMatchAsync() async {
        await cardStore.reloadLocalCatalogAsync(mountedRootURL: mountedRootURL)
        guard !Task.isCancelled else { return }
        applyMatch()
    }

    private func applyMatch() {
        if let found = cardStore.matchingDescriptor(for: documentNode, pageIndex: pageIndex) {
            matchedDescriptor = found
            let loaded = cardStore.loadNode(for: found)
            rootNode = loaded
            pageState = StudyUIPageStateStore(docID: "\(found.id)__p\(pageIndex)", defaults: loaded.state ?? [:])
        } else {
            matchedDescriptor = nil
            rootNode = nil
            pageState = nil
        }
    }

    private func performHotRefresh() async {
        let msg = await cardStore.hotRefresh(
            authService: googleDriveAuth,
            syncService: googleDriveSync,
            mountedRootURL: mountedRootURL
        )
        applyMatch()
        showToast(msg)
    }

    private func showToast(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) { toastText = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastText == text {
                withAnimation(.easeOut(duration: 0.2)) { toastText = nil }
            }
        }
    }
}

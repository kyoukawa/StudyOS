import Foundation
import SwiftUI
import UIKit

/// Lightweight zero-`@State` recursive dispatcher for StudyUI SDUI v2 nodes.
/// Static leaf nodes incur zero per-node state allocations; interactive widgets manage their own local state.
struct DynamicNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    var docID: String = "default"
    var pencilOnly: Bool = true
    var expandAllTrigger: Bool? = nil
    var pageState: StudyUIPageStateStore? = nil
    var onJumpToPage: ((Int) -> Void)? = nil
    var onActionToast: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.studyUIOnJumpToPage) private var envOnJumpToPage
    @Environment(\.studyUICurrentPageIndex) private var currentPageIndex

    init(
        node: StudyUINode,
        activeAnchor: Binding<String?> = .constant(nil),
        docID: String = "default",
        pencilOnly: Bool = true,
        expandAllTrigger: Bool? = nil,
        pageState: StudyUIPageStateStore? = nil,
        onJumpToPage: ((Int) -> Void)? = nil,
        onActionToast: ((String) -> Void)? = nil
    ) {
        self.node = node
        self._activeAnchor = activeAnchor
        self.docID = docID
        self.pencilOnly = pencilOnly
        self.expandAllTrigger = expandAllTrigger
        self.pageState = pageState
        self.onJumpToPage = onJumpToPage
        self.onActionToast = onActionToast
    }

    private var isWithinPageRange: Bool {
        guard let range = node.pageRange, !range.isEmpty, let pageIndex = currentPageIndex else {
            return true
        }
        let oneBased = pageIndex + 1
        if range.count == 1 {
            return oneBased == range[0]
        }
        let start = min(range[0], range[1])
        let end = max(range[0], range[1])
        return oneBased >= start && oneBased <= end
    }

    private var isVisible: Bool {
        if node.style?.hidden == true { return false }
        if !isWithinPageRange { return false }
        if let when = node.when {
            return when.evaluate(in: pageState?.values ?? [:])
        }
        return true
    }

    var body: some View {
        if isVisible {
            dispatchedContent
        }
    }

    private var horizontalAlign: HorizontalAlignment {
        switch node.style?.alignment {
        case .center: return .center
        case .trailing: return .trailing
        default: return .leading
        }
    }

    private var defaultSpacing: CGFloat {
        CGFloat(node.style?.spacing ?? 10)
    }

    private var dividerColor: Color {
        StudyDesign.hairline(colorScheme)
    }

    private func renderChild(_ child: StudyUINode) -> DynamicNodeView {
        DynamicNodeView(
            node: child,
            activeAnchor: $activeAnchor,
            docID: docID,
            pencilOnly: pencilOnly,
            expandAllTrigger: expandAllTrigger,
            pageState: pageState,
            onJumpToPage: onJumpToPage,
            onActionToast: onActionToast
        )
    }

    @ViewBuilder
    private var dispatchedContent: some View {
        switch node.kind {
        case .split:
            StudyUISplitNodeView(
                node: node,
                activeAnchor: $activeAnchor,
                docID: docID,
                pencilOnly: pencilOnly,
                expandAllTrigger: expandAllTrigger,
                pageState: pageState,
                onJumpToPage: onJumpToPage,
                onActionToast: onActionToast
            )
        case .card:
            StudyUICardNodeView(
                node: node,
                activeAnchor: $activeAnchor,
                docID: docID,
                pencilOnly: pencilOnly,
                expandAllTrigger: expandAllTrigger,
                pageState: pageState,
                onJumpToPage: onJumpToPage,
                onActionToast: onActionToast
            )
        case .vstack:
            VStack(alignment: horizontalAlign, spacing: defaultSpacing) {
                ForEach(node.children ?? []) { renderChild($0) }
            }
        case .hstack:
            HStack(alignment: .center, spacing: defaultSpacing) {
                ForEach(node.children ?? []) { renderChild($0) }
            }
        case .zstack:
            ZStack {
                ForEach(node.children ?? []) { renderChild($0) }
            }
        case .grid:
            let count = max(1, min(4, node.columns ?? 2))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: defaultSpacing), count: count), spacing: defaultSpacing) {
                ForEach(node.children ?? []) { renderChild($0) }
            }
        case .scroll:
            scrollContainer
        case .spacer:
            Spacer(minLength: node.minLength.map { CGFloat($0) })
        case .divider:
            Rectangle().fill(dividerColor).frame(height: StudyDesign.hairlineWidth).padding(.vertical, 4)
        case .badge, .chip:
            StudyUIBadgeNodeView(node: node, activeAnchor: $activeAnchor, onExecute: executeActions)
        case .text:
            StudyUITextNodeView(node: node)
        case .quote:
            StudyUIQuoteNodeView(node: node, activeAnchor: $activeAnchor)
        case .collapse:
            StudyUICollapseNodeView(
                node: node,
                activeAnchor: $activeAnchor,
                docID: docID,
                pencilOnly: pencilOnly,
                expandAllTrigger: expandAllTrigger,
                pageState: pageState,
                onJumpToPage: onJumpToPage,
                onActionToast: onActionToast
            )
        case .highlight:
            StudyUIHighlightNodeView(node: node, activeAnchor: $activeAnchor)
        case .quiz:
            StudyUIQuizNodeView(node: node, activeAnchor: $activeAnchor)
        case .noteArea:
            StudyUINoteCanvasView(
                docID: docID,
                nodeID: node.id,
                title: node.title,
                placeholder: node.placeholder,
                height: node.noteHeight ?? 150,
                pencilOnly: pencilOnly
            )
        case .tabs, .segmented:
            StudyUITabsNodeView(
                node: node,
                activeAnchor: $activeAnchor,
                docID: docID,
                pencilOnly: pencilOnly,
                expandAllTrigger: expandAllTrigger,
                pageState: pageState,
                onJumpToPage: onJumpToPage,
                onActionToast: onActionToast
            )
        case .callout, .tip, .warning, .keyPoint:
            StudyUICalloutNodeView(
                node: node,
                activeAnchor: $activeAnchor,
                docID: docID,
                pencilOnly: pencilOnly,
                expandAllTrigger: expandAllTrigger,
                pageState: pageState,
                onJumpToPage: onJumpToPage,
                onActionToast: onActionToast
            )
        case .checklist:
            StudyUIChecklistNodeView(node: node, pageState: pageState)
        case .flashcard:
            StudyUIFlashcardNodeView(node: node, pageState: pageState)
        case .fillBlank, .cloze:
            StudyUIClozeNodeView(node: node)
        case .table, .kvList:
            StudyUITableNodeView(node: node)
        case .progressBar:
            StudyUIProgressBarNodeView(node: node, pageState: pageState)
        case .stepper, .counter:
            StudyUIStepperNodeView(node: node, pageState: pageState)
        case .timeline, .steps:
            StudyUIStepsNodeView(node: node)
        case .image:
            StudyUIImageNodeView(node: node)
        case .formula:
            StudyUIFormulaNodeView(node: node)
        case .button:
            StudyUIButtonView(
                title: node.title ?? node.text ?? "操作",
                icon: node.icon,
                variant: node.variant ?? "primary",
                actions: node.actions ?? [],
                onExecute: executeActions
            )
        case .actionRow:
            HStack(spacing: 10) {
                ForEach(node.actionItems ?? []) { item in
                    StudyUIButtonView(
                        title: item.title,
                        icon: item.icon,
                        variant: item.variant ?? "secondary",
                        actions: item.actions ?? [],
                        onExecute: executeActions
                    )
                }
            }
        case .unknown:
            HStack(spacing: 8) {
                Image(systemName: "info.circle").font(.caption).foregroundStyle(.secondary)
                Text(node.text ?? "未识别组件：\(node.rawType)（升级 StudyOS 可完整渲染）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                StudyDesign.mutedFill(colorScheme),
                in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
            )
        }
    }

    @ViewBuilder
    private var scrollContainer: some View {
        let isHorizontal = (node.axis?.lowercased() == "horizontal")
        ScrollView(isHorizontal ? .horizontal : .vertical, showsIndicators: true) {
            if isHorizontal {
                HStack(spacing: defaultSpacing) {
                    ForEach(node.children ?? []) { renderChild($0) }
                }
            } else {
                VStack(alignment: horizontalAlign, spacing: defaultSpacing) {
                    ForEach(node.children ?? []) { renderChild($0) }
                }
            }
        }
        .frame(maxHeight: node.maxHeight.map { CGFloat($0) })
    }

    private func executeActions(_ actions: [StudyUIAction]) {
        for action in actions {
            switch action.type {
            case .setState:
                if let key = action.key, let val = action.value {
                    withAnimation(.snappy(duration: 0.2)) { pageState?.set(key, value: val) }
                }
            case .toggleState:
                if let key = action.key {
                    withAnimation(.snappy(duration: 0.2)) { pageState?.toggle(key) }
                }
            case .jumpToAnchor:
                if let anchor = action.anchorID, !anchor.isEmpty {
                    withAnimation(.snappy(duration: 0.22)) { activeAnchor = anchor }
                }
            case .jumpToPage:
                if let targetIndex = action.pageIndex ?? action.page.map({ $0 - 1 }), targetIndex >= 0 {
                    if let onJumpToPage {
                        onJumpToPage(targetIndex)
                    } else {
                        envOnJumpToPage?(targetIndex)
                    }
                    onActionToast?("已跳转至第 \(targetIndex + 1) 页")
                }
            case .openURL:
                if let raw = action.url, let target = URL(string: raw),
                   let scheme = target.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                    openURL(target)
                }
            case .copyText:
                if let txt = action.text {
                    UIPasteboard.general.string = txt
                    onActionToast?("已复制到剪贴板")
                }
            case .resetState:
                withAnimation(.snappy(duration: 0.2)) { pageState?.reset(key: action.key) }
                onActionToast?("已重置卡片状态")
            case .triggerAI:
                let prompt = action.prompt ?? action.text ?? "请讲解当前卡片内容"
                UIPasteboard.general.string = prompt
                onActionToast?("已复制 AI 提问词")
            case .unknown:
                break
            }
        }
    }
}

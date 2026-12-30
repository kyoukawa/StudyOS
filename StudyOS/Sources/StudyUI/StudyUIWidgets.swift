import Foundation
import SwiftUI
import UIKit

// MARK: - Unified StudyDesign-Aligned Palette (60-30-10 Low-Saturation, WCAG AA)

enum StudyUIPalette {
    static let success = StudyDesign.success
    static let warning = StudyDesign.warning
    static let danger = StudyDesign.danger
    static let paperLight = Color(red: 0xFB / 255.0, green: 0xFB / 255.0, blue: 0xFA / 255.0)
    static let mutedLight = Color.black.opacity(0.045)

    static func accent(scheme: ColorScheme) -> Color {
        StudyDesign.accent(scheme)
    }

    static func dividerColor(scheme: ColorScheme) -> Color {
        StudyDesign.hairline(scheme)
    }

    static func color(for token: StudyUIColorToken?, scheme: ColorScheme) -> Color {
        switch token {
        case .background: return Color(.systemGroupedBackground)
        case .surface: return StudyDesign.paperSurface(scheme)
        case .muted: return StudyDesign.mutedFill(scheme)
        case .accent: return StudyDesign.accent(scheme)
        case .success: return StudyDesign.success
        case .warning: return StudyDesign.warning
        case .danger: return StudyDesign.danger
        case .ink: return .primary
        case .secondary: return .secondary
        case .clear: return .clear
        case .none: return StudyDesign.paperSurface(scheme)
        }
    }
}

private func studyUILineSpacing(_ style: StudyUIStyle?) -> CGFloat {
    let lh = CGFloat(style?.lineHeight ?? 1.65)
    return max(3.5, (lh - 1.0) * 10.0)
}

private func studyUIFontScale(_ style: StudyUIStyle?) -> CGFloat {
    CGFloat(min(max(0.75, style?.fontScale ?? 1.0), 1.6))
}

private func studyUIHorizontalAlign(_ style: StudyUIStyle?) -> HorizontalAlignment {
    switch style?.alignment {
    case .center: return .center
    case .trailing: return .trailing
    default: return .leading
    }
}

// MARK: - Pure Native Vector Ink Canvas Wrapper (Zero Legacy Kit Dependencies)

private struct StudyUINoteInkCanvasRepresentable: UIViewRepresentable {
    let storageKey: String
    let pencilOnly: Bool
    @ObservedObject var toolStore: StudyInkToolStore
    var onCanvasReady: ((StudyInkCanvasView) -> Void)?
    var onDrawingChanged: ((Bool) -> Void)?
    var onUndoStateChanged: ((Bool, Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(storageKey: storageKey, onDrawingChanged: onDrawingChanged, onUndoStateChanged: onUndoStateChanged)
    }

    func makeUIView(context: Context) -> StudyInkCanvasView {
        let canvas = StudyInkCanvasView(frame: .zero)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.usesExternalCommittedLayer = false
        canvas.activeTool = toolStore.activeTool
        canvas.applyDrawingPolicy(pencilOnly: pencilOnly)

        let initialDoc = DrawingStore.shared.loadInkDocument(documentKey: storageKey, pageIndex: 0)
        canvas.loadDocument(initialDoc, clearUndoStack: true)

        canvas.onDocumentChanged = { [weak coordinator = context.coordinator] doc, _ in
            coordinator?.handleDocumentChanged(doc)
        }
        canvas.onUndoStateChanged = { [weak coordinator = context.coordinator] canUndo, canRedo in
            coordinator?.onUndoStateChanged?(canUndo, canRedo)
        }

        context.coordinator.currentKey = storageKey
        DispatchQueue.main.async {
            onCanvasReady?(canvas)
            onDrawingChanged?(!initialDoc.isEmpty)
            onUndoStateChanged?(canvas.canUndo, canvas.canRedo)
        }
        return canvas
    }

    func updateUIView(_ canvas: StudyInkCanvasView, context: Context) {
        if canvas.activeTool != toolStore.activeTool {
            canvas.activeTool = toolStore.activeTool
        }
        if canvas.pencilOnly != pencilOnly {
            canvas.applyDrawingPolicy(pencilOnly: pencilOnly)
        }
        context.coordinator.onDrawingChanged = onDrawingChanged
        context.coordinator.onUndoStateChanged = onUndoStateChanged

        if context.coordinator.currentKey != storageKey {
            context.coordinator.flushPendingSave()
            context.coordinator.currentKey = storageKey
            let loaded = DrawingStore.shared.loadInkDocument(documentKey: storageKey, pageIndex: 0)
            canvas.loadDocument(loaded, clearUndoStack: true)
            onDrawingChanged?(!loaded.isEmpty)
            onUndoStateChanged?(canvas.canUndo, canvas.canRedo)
        }
    }

    static func dismantleUIView(_ canvas: StudyInkCanvasView, coordinator: Coordinator) {
        coordinator.flushPendingSave()
    }

    @MainActor
    final class Coordinator {
        var currentKey: String
        var onDrawingChanged: ((Bool) -> Void)?
        var onUndoStateChanged: ((Bool, Bool) -> Void)?
        private var pendingDocument: StudyInkDocument?
        private var pendingWorkItem: DispatchWorkItem?
        private var lastImmediateSaveAt: TimeInterval = 0

        init(
            storageKey: String,
            onDrawingChanged: ((Bool) -> Void)?,
            onUndoStateChanged: ((Bool, Bool) -> Void)?
        ) {
            self.currentKey = storageKey
            self.onDrawingChanged = onDrawingChanged
            self.onUndoStateChanged = onUndoStateChanged
        }

        func handleDocumentChanged(_ doc: StudyInkDocument) {
            onDrawingChanged?(!doc.isEmpty)
            pendingDocument = doc
            pendingWorkItem?.cancel()

            let now = Date().timeIntervalSince1970
            let delay: TimeInterval = (now - lastImmediateSaveAt >= 1.2) ? 0.12 : 0.35
            let keySnapshot = currentKey
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, let pending = self.pendingDocument else { return }
                self.pendingDocument = nil
                self.pendingWorkItem = nil
                self.lastImmediateSaveAt = Date().timeIntervalSince1970
                DrawingStore.shared.saveInkDocument(pending, documentKey: keySnapshot, pageIndex: 0)
            }
            pendingWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        func flushPendingSave() {
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            guard let pending = pendingDocument else { return }
            pendingDocument = nil
            DrawingStore.shared.saveInkDocument(pending, documentKey: currentKey, pageIndex: 0)
        }
    }
}

// MARK: - Unified Embedded Custom Vector Ink Note Area

struct StudyUINoteCanvasView: View {
    let docID: String
    let nodeID: String
    let title: String?
    let placeholder: String?
    let height: CGFloat
    let pencilOnly: Bool

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var toolStore = StudyInkToolStore.shared
    @State private var canvasRef: StudyInkCanvasView?
    @State private var hasDrawing: Bool = false
    @State private var canUndo: Bool = false
    @State private var canRedo: Bool = false

    private var storageKey: String { "\(docID)__ui_\(nodeID)" }

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)
        let hairline = StudyDesign.hairline(colorScheme)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "pencil.tip")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent.opacity(0.9))
                Text(title ?? "课堂笔记")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasDrawing || canUndo || canRedo {
                    StudyIconButton(
                        systemImage: "arrow.uturn.backward",
                        accessibilityLabel: "撤销笔迹"
                    ) {
                        _ = canvasRef?.performUndo()
                    }
                    .disabled(!canUndo)
                    .opacity(canUndo ? 1.0 : 0.4)

                    StudyIconButton(
                        systemImage: "arrow.uturn.forward",
                        accessibilityLabel: "重做笔迹"
                    ) {
                        _ = canvasRef?.performRedo()
                    }
                    .disabled(!canRedo)
                    .opacity(canRedo ? 1.0 : 0.4)

                    StudyIconButton(
                        systemImage: "trash",
                        isDestructive: true,
                        accessibilityLabel: "清空笔记"
                    ) {
                        canvasRef?.clearAll()
                        hasDrawing = false
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                DotGridBackground(
                    spacing: 18,
                    dotSize: 1.25,
                    dotOpacity: colorScheme == .dark ? 0.11 : 0.09,
                    backgroundColor: nil
                )

                if !hasDrawing, let placeholder, !placeholder.isEmpty {
                    Text(placeholder)
                        .font(.caption)
                        .foregroundStyle(.secondary.opacity(0.65))
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                }

                StudyUINoteInkCanvasRepresentable(
                    storageKey: storageKey,
                    pencilOnly: pencilOnly,
                    toolStore: toolStore,
                    onCanvasReady: { canvasRef = $0 },
                    onDrawingChanged: { nonEmpty in
                        if hasDrawing != nonEmpty { hasDrawing = nonEmpty }
                    },
                    onUndoStateChanged: { undoAvail, redoAvail in
                        canUndo = undoAvail
                        canRedo = redoAvail
                    }
                )
            }
            .frame(height: max(96, height))
            .background(
                StudyDesign.paperSurface(colorScheme),
                in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                    .strokeBorder(hairline, lineWidth: StudyDesign.hairlineWidth)
            )
            .clipShape(RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous))
        }
        .padding(.top, 4)
    }
}

// MARK: - Responsive Split Dual-Column Node (Segmented Switcher when Width < 520pt)

private struct StudyUISplitWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

struct StudyUISplitNodeView: View {
    private enum Pane: String, CaseIterable, Identifiable {
        case left = "原文材料"
        case right = "题答精析"
        var id: String { rawValue }
    }

    let node: StudyUINode
    @Binding var activeAnchor: String?
    let docID: String
    let pencilOnly: Bool
    let expandAllTrigger: Bool?
    let pageState: StudyUIPageStateStore?
    let onJumpToPage: ((Int) -> Void)?
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var splitRatio: CGFloat
    @State private var measuredWidth: CGFloat = 0
    @State private var selectedPane: Pane = .left

    init(
        node: StudyUINode,
        activeAnchor: Binding<String?>,
        docID: String,
        pencilOnly: Bool,
        expandAllTrigger: Bool?,
        pageState: StudyUIPageStateStore?,
        onJumpToPage: ((Int) -> Void)? = nil,
        onActionToast: ((String) -> Void)?
    ) {
        self.node = node
        self._activeAnchor = activeAnchor
        self.docID = docID
        self.pencilOnly = pencilOnly
        self.expandAllTrigger = expandAllTrigger
        self.pageState = pageState
        self.onJumpToPage = onJumpToPage
        self.onActionToast = onActionToast
        _splitRatio = State(initialValue: CGFloat(min(max(0.32, node.ratio ?? 0.46), 0.65)))
    }

    private var useCompactSegmented: Bool {
        if sizeClass == .compact { return true }
        return measuredWidth > 0 && measuredWidth < 520
    }

    var body: some View {
        let leftNodes = node.left ?? []
        let rightNodes = node.right ?? []
        let divider = StudyDesign.hairline(colorScheme)

        Group {
            if useCompactSegmented {
                VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                    StudySegmentedPill(
                        items: Pane.allCases,
                        selection: $selectedPane,
                        title: { $0.rawValue }
                    )

                    if selectedPane == .left {
                        paneColumn(leftNodes)
                    } else {
                        paneColumn(rightNodes)
                    }
                }
                .onChange(of: activeAnchor) { _, newAnchor in
                    guard let newAnchor, !newAnchor.isEmpty,
                          findNode(withAnchor: newAnchor, in: rightNodes) != nil else { return }
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedPane = .right
                    }
                }
            } else {
                GeometryReader { geo in
                    let clampedRatio = min(max(0.32, splitRatio), 0.65)
                    let handleWidth: CGFloat = 14
                    let availableWidth = max(100, geo.size.width - handleWidth)
                    let leftWidth = availableWidth * clampedRatio

                    HStack(alignment: .top, spacing: 0) {
                        ScrollView {
                            paneColumn(leftNodes).padding(.trailing, 10).padding(.bottom, 32)
                        }
                        .frame(width: leftWidth)

                        ZStack {
                            Color.clear
                            Capsule().fill(divider).frame(width: 2.5, height: 42)
                        }
                        .frame(width: handleWidth)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    let proposed = (leftWidth + value.translation.width) / availableWidth
                                    splitRatio = min(max(0.32, proposed), 0.65)
                                }
                        )

                        ScrollViewReader { proxy in
                            ScrollView {
                                paneColumn(rightNodes).padding(.leading, 10).padding(.bottom, 48)
                            }
                            .onChange(of: activeAnchor) { _, newAnchor in
                                guard let newAnchor, !newAnchor.isEmpty,
                                      let target = findNode(withAnchor: newAnchor, in: rightNodes) else { return }
                                withAnimation(.snappy(duration: 0.25)) {
                                    proxy.scrollTo(target.id, anchor: .top)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(minHeight: 540)
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: StudyUISplitWidthPreferenceKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(StudyUISplitWidthPreferenceKey.self) { newWidth in
            if abs(measuredWidth - newWidth) > 1 {
                measuredWidth = newWidth
            }
        }
    }

    private func paneColumn(_ nodes: [StudyUINode]) -> some View {
        VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            ForEach(nodes) { child in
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
                .id(child.id)
            }
        }
    }

    private func findNode(withAnchor anchor: String, in nodes: [StudyUINode]) -> StudyUINode? {
        for item in nodes {
            if item.anchorID == anchor { return item }
            if let children = item.children, let found = findNode(withAnchor: anchor, in: children) {
                return found
            }
        }
        return nil
    }
}

// MARK: - Core Leaf & Container Widgets

struct StudyUICardNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    let docID: String
    let pencilOnly: Bool
    let expandAllTrigger: Bool?
    let pageState: StudyUIPageStateStore?
    let onJumpToPage: ((Int) -> Void)?
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))
        let accent = StudyDesign.accent(colorScheme)
        let hairline = StudyDesign.hairline(colorScheme)

        VStack(alignment: studyUIHorizontalAlign(node.style), spacing: CGFloat(node.style?.spacing ?? 10)) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 16 * studyUIFontScale(node.style), weight: .semibold, design: .serif))
                    .foregroundStyle(.primary)
            }
            ForEach(node.children ?? []) { child in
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
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(highlighted ? accent : hairline, lineWidth: highlighted ? 1.5 : StudyDesign.hairlineWidth)
        )
    }
}

struct StudyUIBadgeNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    let onExecute: ([StudyUIAction]) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let accent = StudyDesign.accent(colorScheme)
        let isInteractive = !(node.anchorID ?? "").isEmpty || !(node.actions ?? []).isEmpty

        HStack(spacing: 4) {
            if let icon = node.icon, !icon.isEmpty {
                Image(systemName: icon).font(.caption2.weight(.semibold))
            }
            Text(node.text ?? node.title ?? "").font(.caption.weight(.medium))
        }
        .foregroundStyle(highlighted ? Color.white : StudyUIPalette.color(for: node.style?.colorToken ?? .accent, scheme: colorScheme))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(highlighted ? accent : StudyDesign.mutedFill(colorScheme), in: Capsule())
        .frame(minHeight: isInteractive ? StudyDesign.minTapTarget : 30)
        .contentShape(Rectangle())
        .onTapGesture {
            if let anchor = node.anchorID, !anchor.isEmpty {
                withAnimation(.snappy(duration: 0.2)) { activeAnchor = (activeAnchor == anchor) ? nil : anchor }
            }
            if let actions = node.actions, !actions.isEmpty { onExecute(actions) }
        }
    }
}

struct StudyUITextNodeView: View {
    let node: StudyUINode

    var body: some View {
        let content = node.text ?? ""
        let scale = studyUIFontScale(node.style)
        let spacing = studyUILineSpacing(node.style)
        switch node.textStyle ?? .body {
        case .title:
            Text(content)
                .font(.system(size: 20 * scale, weight: .semibold, design: .serif))
                .foregroundStyle(.primary)
                .lineSpacing(spacing * 0.7)
        case .serifQuote:
            Text(content)
                .font(.system(size: 16 * scale, design: .serif))
                .italic()
                .foregroundStyle(.secondary)
                .lineSpacing(spacing)
        case .body:
            Text(content)
                .font(.system(size: 15 * scale))
                .foregroundStyle(.primary.opacity(0.90))
                .lineSpacing(spacing)
        }
    }
}

struct StudyUIQuoteNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let accent = StudyDesign.accent(colorScheme)
        let hairline = StudyDesign.hairline(colorScheme)

        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(highlighted ? accent : hairline)
                .frame(width: 2.5)
            Text(node.text ?? "")
                .font(.system(size: 15 * studyUIFontScale(node.style), design: .serif))
                .foregroundStyle(.primary.opacity(highlighted ? 1.0 : 0.88))
                .lineSpacing(studyUILineSpacing(node.style))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, highlighted ? 8 : 0)
        .background(
            highlighted ? accent.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard let anchor = node.anchorID, !anchor.isEmpty else { return }
            withAnimation(.snappy(duration: 0.2)) { activeAnchor = (activeAnchor == anchor) ? nil : anchor }
        }
    }
}

struct StudyUIHighlightNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let accent = StudyDesign.accent(colorScheme)

        Button {
            guard let anchor = node.anchorID, !anchor.isEmpty else { return }
            withAnimation(.snappy(duration: 0.2)) { activeAnchor = (activeAnchor == anchor) ? nil : anchor }
        } label: {
            Text(node.text ?? "")
                .font(.footnote.weight(.medium))
                .foregroundStyle(highlighted ? Color.white : accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: StudyDesign.minTapTarget)
                .background(highlighted ? accent : accent.opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct StudyUICollapseNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    let docID: String
    let pencilOnly: Bool
    let expandAllTrigger: Bool?
    let pageState: StudyUIPageStateStore?
    let onJumpToPage: ((Int) -> Void)?
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isExpanded: Bool

    init(
        node: StudyUINode,
        activeAnchor: Binding<String?>,
        docID: String,
        pencilOnly: Bool,
        expandAllTrigger: Bool?,
        pageState: StudyUIPageStateStore?,
        onJumpToPage: ((Int) -> Void)? = nil,
        onActionToast: ((String) -> Void)?
    ) {
        self.node = node
        self._activeAnchor = activeAnchor
        self.docID = docID
        self.pencilOnly = pencilOnly
        self.expandAllTrigger = expandAllTrigger
        self.pageState = pageState
        self.onJumpToPage = onJumpToPage
        self.onActionToast = onActionToast
        _isExpanded = State(initialValue: node.isExpandedByDefault ?? false)
    }

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let divider = StudyDesign.hairline(colorScheme)
        let accent = StudyDesign.accent(colorScheme)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    isExpanded.toggle()
                    if let anchor = node.anchorID, !anchor.isEmpty {
                        activeAnchor = isExpanded ? anchor : nil
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(node.title ?? "展开解析")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(highlighted ? accent : .primary)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .frame(minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Rectangle().fill(divider).frame(height: StudyDesign.hairlineWidth)
                VStack(alignment: .leading, spacing: 10) {
                    if let body = node.text, !body.isEmpty {
                        Text(body)
                            .font(.system(size: 14.5 * studyUIFontScale(node.style)))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineSpacing(studyUILineSpacing(node.style))
                    }
                    ForEach(node.children ?? []) { child in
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
                }
                .padding(14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                .strokeBorder(highlighted ? accent : divider, lineWidth: highlighted ? 1.5 : StudyDesign.hairlineWidth)
        )
        .onChange(of: activeAnchor) { _, newAnchor in
            guard let anchor = node.anchorID, !anchor.isEmpty, newAnchor == anchor, !isExpanded else { return }
            withAnimation(.snappy(duration: 0.22)) { isExpanded = true }
        }
        .onChange(of: expandAllTrigger) { _, newValue in
            guard let newValue else { return }
            withAnimation(.snappy(duration: 0.2)) { isExpanded = newValue }
        }
    }
}

struct StudyUIQuizNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedOptionKey: String?

    var body: some View {
        let answer = node.answerKey ?? ""
        let divider = StudyDesign.hairline(colorScheme)
        let accent = StudyDesign.accent(colorScheme)
        let cardBg = StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme)
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))

        VStack(alignment: .leading, spacing: 10) {
            if let prompt = node.text, !prompt.isEmpty {
                Text(prompt)
                    .font(.system(size: 15 * studyUIFontScale(node.style), weight: .medium, design: .serif))
                    .foregroundStyle(.primary)
                    .lineSpacing(studyUILineSpacing(node.style))
            }
            ForEach(node.options ?? []) { option in
                let isSelected = selectedOptionKey == option.key
                let isCorrect = option.key == answer
                let stroke: Color = selectedOptionKey == nil ? divider : (isCorrect ? StudyDesign.success : (isSelected ? StudyDesign.danger : divider))
                let bg: Color = selectedOptionKey == nil ? cardBg : (isCorrect ? StudyDesign.success.opacity(0.08) : (isSelected ? StudyDesign.danger.opacity(0.08) : cardBg))
                Button {
                    withAnimation(.snappy(duration: 0.18)) { selectedOptionKey = option.key }
                } label: {
                    HStack(spacing: 10) {
                        Text("\(option.key).")
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(isCorrect && selectedOptionKey != nil ? StudyDesign.success : (isSelected ? StudyDesign.danger : accent))
                        Text(option.text).font(.subheadline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: StudyDesign.minTapTarget)
                    .background(bg, in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous).strokeBorder(stroke, lineWidth: 0.9))
                }
                .buttonStyle(.plain)
            }
            if selectedOptionKey != nil, let explanation = node.explanation, !explanation.isEmpty {
                Text("答案 \(answer) · \(explanation)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(studyUILineSpacing(node.style) * 0.7)
                    .padding(.top, 2)
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(cardBg, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(highlighted ? accent : divider, lineWidth: highlighted ? 1.5 : StudyDesign.hairlineWidth)
        )
    }
}

// MARK: - Rich SDUI Study Widgets (Reactive via @Observable StudyUIPageStateStore)

struct StudyUITabsNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    let docID: String
    let pencilOnly: Bool
    let expandAllTrigger: Bool?
    let pageState: StudyUIPageStateStore?
    let onJumpToPage: ((Int) -> Void)?
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var localActiveKey: String?

    var body: some View {
        let options = node.options ?? []
        let bindKey = node.bind ?? node.id
        let activeKey = pageState?.values[bindKey]?.asString ?? localActiveKey ?? options.first?.key ?? ""

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(options) { opt in
                    let isSelected = activeKey == opt.key
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            localActiveKey = opt.key
                            pageState?.set(bindKey, value: .string(opt.key))
                        }
                    } label: {
                        Text(opt.text)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                            .background(
                                isSelected ? StudyDesign.elevatedSurface(colorScheme) : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(StudyDesign.mutedFill(colorScheme), in: Capsule())

            if let children = node.children, !children.isEmpty {
                ForEach(children) { child in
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
            }
        }
    }
}

struct StudyUICalloutNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    let docID: String
    let pencilOnly: Bool
    let expandAllTrigger: Bool?
    let pageState: StudyUIPageStateStore?
    let onJumpToPage: ((Int) -> Void)?
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent: Color = {
            switch node.kind {
            case .warning: return StudyDesign.warning
            case .tip: return StudyDesign.success
            case .keyPoint: return StudyDesign.accent(colorScheme)
            default: return StudyUIPalette.color(for: node.style?.colorToken ?? .accent, scheme: colorScheme)
            }
        }()
        let iconName: String = node.icon ?? {
            switch node.kind {
            case .warning: return "exclamationmark.triangle"
            case .tip: return "lightbulb"
            case .keyPoint: return "bookmark"
            default: return "info.circle"
            }
        }()

        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                if let title = node.title, !title.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: iconName).font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    }
                }
                if let text = node.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 14.5 * studyUIFontScale(node.style)))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(studyUILineSpacing(node.style))
                }
                ForEach(node.children ?? []) { child in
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
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(
            accent.opacity(colorScheme == .dark ? 0.12 : 0.06),
            in: RoundedRectangle(cornerRadius: CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius)), style: .continuous)
        )
    }
}

struct StudyUIChecklistNodeView: View {
    let node: StudyUINode
    let pageState: StudyUIPageStateStore?

    @Environment(\.colorScheme) private var colorScheme
    @State private var localCheckedIDs: Set<String>

    init(node: StudyUINode, pageState: StudyUIPageStateStore?) {
        self.node = node
        self.pageState = pageState
        let seeded = (node.items ?? []).compactMap { ($0.checked == true) ? $0.id : nil }
        _localCheckedIDs = State(initialValue: Set(seeded))
    }

    var body: some View {
        let listItems = node.items ?? []
        let bindKey = node.bind ?? "checklist_\(node.id)"
        let storedIDs: Set<String> = pageState?.values[bindKey].map { Set($0.asStringArray) } ?? localCheckedIDs
        let divider = StudyDesign.hairline(colorScheme)
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))

        VStack(alignment: .leading, spacing: 2) {
            if let title = node.title, !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).padding(.bottom, 6)
            }
            ForEach(listItems) { item in
                let checked = storedIDs.contains(item.id)
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        var next = storedIDs
                        if checked { next.remove(item.id) } else { next.insert(item.id) }
                        localCheckedIDs = next
                        pageState?.set(bindKey, value: .stringArray(Array(next).sorted()))
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(checked ? StudyDesign.success : .secondary.opacity(0.7))
                        Text(item.text)
                            .font(.subheadline)
                            .strikethrough(checked)
                            .foregroundStyle(checked ? .secondary : .primary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .frame(minHeight: StudyDesign.minTapTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item.id != listItems.last?.id {
                    Rectangle().fill(divider).frame(height: StudyDesign.hairlineWidth)
                }
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(divider, lineWidth: StudyDesign.hairlineWidth)
        )
    }
}

struct StudyUIFlashcardNodeView: View {
    let node: StudyUINode
    let pageState: StudyUIPageStateStore?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isFlipped: Bool = false
    @State private var localMastered: Bool = false

    var body: some View {
        let masteryKey = node.bind ?? "mastered_\(node.id)"
        let mastered = pageState?.values[masteryKey]?.asBool ?? localMastered
        let divider = StudyDesign.hairline(colorScheme)
        let accent = StudyDesign.accent(colorScheme)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(node.title ?? "闪卡").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        localMastered = !mastered
                        pageState?.set(masteryKey, value: .bool(!mastered))
                    }
                } label: {
                    Label(mastered ? "已掌握" : "待巩固", systemImage: mastered ? "checkmark.circle.fill" : "circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(mastered ? StudyDesign.success : .secondary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .background(StudyDesign.mutedFill(colorScheme), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Text(isFlipped ? (node.back ?? node.text ?? "") : (node.front ?? node.text ?? ""))
                .font(.system(size: isFlipped ? 15 * studyUIFontScale(node.style) : 17 * studyUIFontScale(node.style), weight: isFlipped ? .regular : .semibold, design: .serif))
                .foregroundStyle(.primary)
                .lineSpacing(studyUILineSpacing(node.style))
                .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)

            Text(!isFlipped ? (node.hint ?? "点击翻转查看答案") : "点击翻回正面")
                .font(.caption)
                .foregroundStyle((!isFlipped && node.hint != nil) ? AnyShapeStyle(.secondary) : AnyShapeStyle(accent))
        }
        .padding(16)
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                .strokeBorder(isFlipped ? accent.opacity(0.6) : divider, lineWidth: isFlipped ? 1.2 : StudyDesign.hairlineWidth)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.22)) { isFlipped.toggle() }
        }
    }
}

struct StudyUIClozeNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme
    @State private var revealedBlanks: Set<Int> = []

    private struct ClozeSegment: Identifiable {
        let index: Int
        let content: String
        let isBlank: Bool
        var id: Int { index }
    }

    private func parseSegments(from text: String) -> [ClozeSegment] {
        var result: [ClozeSegment] = []
        var remaining = text[...]
        var idx = 0
        while let open = remaining.range(of: "{{"), let close = remaining[open.upperBound...].range(of: "}}") {
            let prefix = String(remaining[..<open.lowerBound])
            if !prefix.isEmpty { result.append(ClozeSegment(index: idx, content: prefix, isBlank: false)); idx += 1 }
            let blank = String(remaining[open.upperBound..<close.lowerBound])
            result.append(ClozeSegment(index: idx, content: blank, isBlank: true)); idx += 1
            remaining = remaining[close.upperBound...]
        }
        let tail = String(remaining)
        if !tail.isEmpty { result.append(ClozeSegment(index: idx, content: tail, isBlank: false)) }
        return result
    }

    var body: some View {
        let segments = parseSegments(from: node.text ?? "")
        let allIndices = segments.compactMap { $0.isBlank ? $0.index : nil }
        let allRevealed = !allIndices.isEmpty && allIndices.allSatisfy { revealedBlanks.contains($0) }
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))
        let accent = StudyDesign.accent(colorScheme)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(node.title ?? "填空默写").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Spacer()
                if !allIndices.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { revealedBlanks = allRevealed ? [] : Set(allIndices) }
                    } label: {
                        Text(allRevealed ? "全部遮住" : "显示全部")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(accent)
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(segments) { seg in
                    if seg.isBlank {
                        let shown = revealedBlanks.contains(seg.index)
                        Button {
                            withAnimation(.snappy(duration: 0.16)) {
                                if shown { revealedBlanks.remove(seg.index) } else { revealedBlanks.insert(seg.index) }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: shown ? "eye" : "eye.slash").font(.caption).foregroundStyle(shown ? accent : .secondary)
                                Text(shown ? seg.content : "点击显示答案（\(seg.content.count) 字）")
                                    .font(.system(size: 14.5 * studyUIFontScale(node.style), weight: shown ? .medium : .regular))
                                    .foregroundStyle(shown ? accent : .secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .background(
                                shown ? accent.opacity(0.08) : StudyDesign.mutedFill(colorScheme),
                                in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    } else if !seg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(seg.content)
                            .font(.system(size: 15 * studyUIFontScale(node.style), design: .serif))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineSpacing(studyUILineSpacing(node.style))
                    }
                }
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }
}

struct StudyUITableNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let divider = StudyDesign.hairline(colorScheme)
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))

        VStack(alignment: .leading, spacing: 0) {
            if let title = node.title, !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).padding(.bottom, 8)
            }
            if let pairs = node.pairs, !pairs.isEmpty {
                ForEach(Array(pairs.enumerated()), id: \.offset) { idx, pair in
                    HStack(alignment: .top, spacing: 12) {
                        Text(pair.key).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                        Text(pair.value).font(.subheadline).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 9)
                    if idx < pairs.count - 1 { Rectangle().fill(divider).frame(height: StudyDesign.hairlineWidth) }
                }
            } else {
                if let headers = node.headers, !headers.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                            Text(h).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 8)
                    Rectangle().fill(divider).frame(height: 1.0)
                }
                ForEach(Array((node.rows ?? []).enumerated()), id: \.offset) { rIdx, row in
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell).font(.subheadline).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 8)
                    if rIdx < (node.rows?.count ?? 0) - 1 { Rectangle().fill(divider).frame(height: StudyDesign.hairlineWidth) }
                }
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(divider, lineWidth: StudyDesign.hairlineWidth)
        )
    }
}

struct StudyUIProgressBarNodeView: View {
    let node: StudyUINode
    let pageState: StudyUIPageStateStore?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let minV = node.minValue ?? 0
        let maxV = max(minV + 1, node.maxValue ?? 100)
        let rawVal = node.bind.flatMap { pageState?.values[$0]?.asDouble } ?? node.value ?? 0
        let clamped = min(max(minV, rawVal), maxV)
        let fraction = (clamped - minV) / (maxV - minV)
        let unit = node.unit ?? "%"
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))
        let accent = StudyDesign.accent(colorScheme)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(node.title ?? "复习进度").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                Spacer()
                Text("\(Int(clamped))\(unit)").font(.footnote.monospacedDigit().weight(.semibold)).foregroundStyle(accent)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(StudyDesign.mutedFill(colorScheme))
                    Capsule().fill(accent).frame(width: max(6, geo.size.width * fraction))
                }
            }
            .frame(height: 8)
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }
}

struct StudyUIStepperNodeView: View {
    let node: StudyUINode
    let pageState: StudyUIPageStateStore?
    @Environment(\.colorScheme) private var colorScheme
    @State private var localValue: Double?

    var body: some View {
        let bindKey = node.bind ?? "counter_\(node.id)"
        let minV = node.minValue ?? 0
        let maxV = node.maxValue ?? 20
        let step = node.stepSize ?? 1
        let current = pageState?.values[bindKey]?.asDouble ?? localValue ?? node.value ?? minV
        let unit = node.unit ?? ""
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))

        HStack(spacing: 12) {
            Text(node.title ?? "自评计分").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            Spacer()
            Button {
                let next = max(minV, current - step)
                localValue = next
                pageState?.set(bindKey, value: .number(next))
            } label: {
                Image(systemName: "minus").font(.subheadline.weight(.semibold))
                    .frame(width: StudyDesign.minTapTarget, height: StudyDesign.minTapTarget)
                    .background(StudyDesign.mutedFill(colorScheme), in: Circle())
            }
            .buttonStyle(.plain)

            Text("\(Int(current))\(unit)").font(.headline.monospacedDigit()).frame(minWidth: 48)

            Button {
                let next = min(maxV, current + step)
                localValue = next
                pageState?.set(bindKey, value: .number(next))
            } label: {
                Image(systemName: "plus").font(.subheadline.weight(.semibold))
                    .frame(width: StudyDesign.minTapTarget, height: StudyDesign.minTapTarget)
                    .background(StudyDesign.mutedFill(colorScheme), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, CGFloat(node.style?.padding ?? 14))
        .padding(.vertical, 8)
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }
}

struct StudyUIStepsNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let items = node.steps ?? []
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))
        let accent = StudyDesign.accent(colorScheme)

        VStack(alignment: .leading, spacing: 12) {
            if let title = node.title, !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { idx, step in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(idx + 1)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(accent)
                        .frame(width: 24, height: 24)
                        .background(accent.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(step.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            if let tag = step.tag, !tag.isEmpty {
                                Text(tag).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(StudyDesign.mutedFill(colorScheme), in: Capsule())
                            }
                        }
                        if let detail = step.detail, !detail.isEmpty {
                            Text(detail).font(.subheadline).foregroundStyle(.secondary).lineSpacing(studyUILineSpacing(node.style) * 0.75)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }
}

private final class StudyVectorMathPDFCanvasView: UIView {
    private var pdfDocument: CGPDFDocument?
    private var lastData: Data?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    func update(pdfData: Data) {
        if lastData == pdfData { return }
        lastData = pdfData
        if let provider = CGDataProvider(data: pdfData as CFData) {
            pdfDocument = CGPDFDocument(provider)
        } else {
            pdfDocument = nil
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let cg = UIGraphicsGetCurrentContext(),
              let page = pdfDocument?.page(at: 1) else {
            return
        }
        cg.clear(bounds)
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0, bounds.width > 0, bounds.height > 0 else { return }

        cg.saveGState()
        cg.translateBy(x: 0, y: bounds.height)
        cg.scaleBy(x: 1, y: -1)
        let transform = page.getDrawingTransform(
            .mediaBox,
            rect: bounds,
            rotate: 0,
            preserveAspectRatio: true
        )
        cg.concatenate(transform)
        cg.drawPDFPage(page)
        cg.restoreGState()
    }
}

private struct StudyVectorMathPDFView: UIViewRepresentable {
    let pdfData: Data

    func makeUIView(context: Context) -> StudyVectorMathPDFCanvasView {
        let view = StudyVectorMathPDFCanvasView(frame: .zero)
        view.update(pdfData: pdfData)
        return view
    }

    func updateUIView(_ uiView: StudyVectorMathPDFCanvasView, context: Context) {
        uiView.update(pdfData: pdfData)
    }
}

struct StudyUIFormulaNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let rawText = node.text ?? ""
        let radius = CGFloat(node.style?.cornerRadius ?? Double(StudyDesign.cardRadius))
        let fontSize = 17 * studyUIFontScale(node.style)
        let picture = StudyMathTypesetter.render(
            latex: rawText,
            fontSize: fontSize,
            isDark: colorScheme == .dark
        )

        VStack(alignment: .leading, spacing: 6) {
            if let title = node.title, !title.isEmpty {
                HStack(spacing: 6) {
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if picture.usedFallback {
                        Text("源码")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(StudyDesign.warning.opacity(0.85))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(StudyDesign.warning.opacity(0.10), in: Capsule())
                    }
                }
            }

            Group {
                if picture.usedFallback || picture.pdfData.isEmpty {
                    Text(rawText)
                        .font(.system(size: 16 * studyUIFontScale(node.style), weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    StudyVectorMathPDFView(pdfData: picture.pdfData)
                        .aspectRatio(
                            max(0.1, picture.size.width / max(1.0, picture.size.height)),
                            contentMode: .fit
                        )
                        .frame(
                            maxWidth: min(max(picture.size.width, 24), 1200),
                            maxHeight: max(picture.size.height, 28)
                        )
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(
                picture.usedFallback ? StudyDesign.warning.opacity(colorScheme == .dark ? 0.08 : 0.05) : StudyDesign.mutedFill(colorScheme),
                in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rawText)

            if let caption = node.caption, !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(
            StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
    }
}

struct StudyUIImageNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)
        VStack(alignment: .leading, spacing: 6) {
            if let sys = node.systemName, !sys.isEmpty {
                Image(systemName: sys)
                    .font(.largeTitle)
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(
                        StudyDesign.mutedFill(colorScheme),
                        in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    )
            } else if let urlStr = node.url, let remote = URL(string: urlStr),
                      let scheme = remote.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                AsyncImage(url: remote) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit()
                            .frame(maxHeight: CGFloat(node.maxHeight ?? 240))
                            .clipShape(RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                    case .failure:
                        Label("图片加载失败", systemImage: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    default:
                        ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
            }
            if let caption = node.caption, !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct StudyUIButtonView: View {
    let title: String
    let icon: String?
    let variant: String
    let actions: [StudyUIAction]
    let onExecute: ([StudyUIAction]) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isPrimary = variant == "primary"
        let isSubtle = variant == "subtle"
        let accent = StudyDesign.accent(colorScheme)

        Button { onExecute(actions) } label: {
            HStack(spacing: 6) {
                if let icon, !icon.isEmpty {
                    Image(systemName: icon).font(.subheadline.weight(.medium))
                }
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isPrimary ? Color.white : (isSubtle ? .secondary : .primary))
            .padding(.horizontal, 18)
            .frame(minHeight: StudyDesign.minTapTarget)
            .background(
                isPrimary ? accent : (isSubtle ? Color.clear : StudyDesign.mutedFill(colorScheme)),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isPrimary ? Color.clear : StudyDesign.hairline(colorScheme),
                    lineWidth: isSubtle ? 0 : StudyDesign.hairlineWidth
                )
            )
        }
        .buttonStyle(.plain)
    }
}

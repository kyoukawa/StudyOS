import Foundation
@preconcurrency import PencilKit
import SwiftUI

// MARK: - X iOS Minimalist Rounded Palette (60-30-10 Low-Saturation, WCAG AA)

enum StudyUIPalette {
    static let hairline = Color(red: 0xD8 / 255.0, green: 0xDE / 255.0, blue: 0xE4 / 255.0)
    static let accent = Color(red: 0x2F / 255.0, green: 0x5D / 255.0, blue: 0x8A / 255.0)
    static let success = Color(red: 0x1F / 255.0, green: 0x6F / 255.0, blue: 0x4A / 255.0)
    static let warning = Color(red: 0x9A / 255.0, green: 0x5B / 255.0, blue: 0x13 / 255.0)
    static let danger = Color(red: 0xB4 / 255.0, green: 0x23 / 255.0, blue: 0x18 / 255.0)
    static let paperLight = Color(red: 0xFA / 255.0, green: 0xFA / 255.0, blue: 0xF8 / 255.0)
    static let mutedLight = Color(red: 0xF1 / 255.0, green: 0xF3 / 255.0, blue: 0xF5 / 255.0)

    static func dividerColor(scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.12) : hairline
    }

    static func color(for token: StudyUIColorToken?, scheme: ColorScheme) -> Color {
        switch token {
        case .background: return Color(.systemGroupedBackground)
        case .surface: return scheme == .dark ? Color.white.opacity(0.05) : paperLight
        case .muted: return scheme == .dark ? Color.white.opacity(0.07) : mutedLight
        case .accent: return accent
        case .success: return success
        case .warning: return warning
        case .danger: return danger
        case .ink: return .primary
        case .secondary: return .secondary
        case .clear: return .clear
        case .none: return scheme == .dark ? Color.white.opacity(0.05) : paperLight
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

// MARK: - Unified Embedded PencilKit Note Area (Reuses DotGridBackground + SidecarDotGridCanvas)

struct StudyUINoteCanvasView: View {
    let docID: String
    let nodeID: String
    let title: String?
    let placeholder: String?
    let height: CGFloat
    let pencilOnly: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.studyUISharedToolPicker) private var sharedToolPicker
    @State private var canvasRef: PKCanvasView?
    @State private var hasDrawing: Bool = false

    private var storageKey: String { "\(docID)__ui_\(nodeID)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "pencil.tip")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(StudyUIPalette.accent.opacity(0.9))
                Text(title ?? "课堂笔记")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasDrawing {
                    Button { canvasRef?.undoManager?.undo() } label: {
                        Image(systemName: "arrow.uturn.backward").font(.caption.weight(.medium)).frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("撤销笔迹")

                    Button { canvasRef?.undoManager?.redo() } label: {
                        Image(systemName: "arrow.uturn.forward").font(.caption.weight(.medium)).frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("重做笔迹")

                    Button {
                        canvasRef?.drawing = PKDrawing()
                        canvasRef?.undoManager?.removeAllActions()
                        hasDrawing = false
                        DrawingStore.shared.saveDrawing(PKDrawing(), documentKey: storageKey, pageIndex: 0)
                    } label: {
                        Image(systemName: "trash").font(.caption).frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空笔记")
                }
            }

            ZStack(alignment: .topLeading) {
                DotGridBackground(spacing: 18, dotSize: 1.25, dotOpacity: colorScheme == .dark ? 0.11 : 0.09, backgroundColor: nil)

                if !hasDrawing, let placeholder, !placeholder.isEmpty {
                    Text(placeholder)
                        .font(.caption)
                        .foregroundStyle(.secondary.opacity(0.65))
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                }

                SidecarDotGridCanvas(
                    pencilOnly: pencilOnly,
                    loadKey: storageKey,
                    sharedToolPicker: sharedToolPicker,
                    showToolPicker: sharedToolPicker != nil,
                    loadDrawing: { DrawingStore.shared.loadDrawing(documentKey: storageKey, pageIndex: 0) },
                    saveDrawing: { DrawingStore.shared.saveDrawing($0, documentKey: storageKey, pageIndex: 0) },
                    onCanvasReady: { canvasRef = $0 },
                    onDrawingChanged: { nonEmpty in
                        if hasDrawing != nonEmpty { hasDrawing = nonEmpty }
                    }
                )
            }
            .frame(height: max(96, height))
            .background(
                colorScheme == .dark ? Color.white.opacity(0.03) : Color.white.opacity(0.75),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: 0.75)
            )
        }
        .padding(.top, 4)
    }
}

// MARK: - Split Dual-Column Node

struct StudyUISplitNodeView: View {
    let node: StudyUINode
    @Binding var activeAnchor: String?
    let docID: String
    let pencilOnly: Bool
    let expandAllTrigger: Bool?
    let pageState: StudyUIPageStateStore?
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var splitRatio: CGFloat

    init(
        node: StudyUINode,
        activeAnchor: Binding<String?>,
        docID: String,
        pencilOnly: Bool,
        expandAllTrigger: Bool?,
        pageState: StudyUIPageStateStore?,
        onActionToast: ((String) -> Void)?
    ) {
        self.node = node
        self._activeAnchor = activeAnchor
        self.docID = docID
        self.pencilOnly = pencilOnly
        self.expandAllTrigger = expandAllTrigger
        self.pageState = pageState
        self.onActionToast = onActionToast
        _splitRatio = State(initialValue: CGFloat(min(max(0.32, node.ratio ?? 0.46), 0.65)))
    }

    var body: some View {
        let leftNodes = node.left ?? []
        let rightNodes = node.right ?? []
        let divider = StudyUIPalette.dividerColor(scheme: colorScheme)

        if sizeClass == .compact {
            VStack(alignment: .leading, spacing: 12) {
                paneColumn(leftNodes)
                Rectangle().fill(divider).frame(height: 0.75)
                paneColumn(rightNodes)
            }
        } else {
            GeometryReader { geo in
                let clampedRatio = min(max(0.32, splitRatio), 0.65)
                let handleWidth: CGFloat = 12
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

    private func paneColumn(_ nodes: [StudyUINode]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(nodes) { child in
                DynamicNodeView(node: child, activeAnchor: $activeAnchor, docID: docID, pencilOnly: pencilOnly, expandAllTrigger: expandAllTrigger, pageState: pageState, onActionToast: onActionToast)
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
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let radius = CGFloat(node.style?.cornerRadius ?? 14)
        VStack(alignment: studyUIHorizontalAlign(node.style), spacing: CGFloat(node.style?.spacing ?? 10)) {
            if let title = node.title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 16 * studyUIFontScale(node.style), weight: .semibold, design: .serif))
                    .foregroundStyle(.primary)
            }
            ForEach(node.children ?? []) { child in
                DynamicNodeView(node: child, activeAnchor: $activeAnchor, docID: docID, pencilOnly: pencilOnly, expandAllTrigger: expandAllTrigger, pageState: pageState, onActionToast: onActionToast)
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(highlighted ? StudyUIPalette.accent : StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: highlighted ? 1.5 : 0.75)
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
        HStack(spacing: 4) {
            if let icon = node.icon, !icon.isEmpty {
                Image(systemName: icon).font(.caption2.weight(.semibold))
            }
            Text(node.text ?? node.title ?? "").font(.caption.weight(.medium))
        }
        .foregroundStyle(highlighted ? Color.white : StudyUIPalette.color(for: node.style?.colorToken ?? .accent, scheme: colorScheme))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(highlighted ? StudyUIPalette.accent : StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Capsule())
        .contentShape(Capsule())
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
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(highlighted ? StudyUIPalette.accent : StudyUIPalette.dividerColor(scheme: colorScheme))
                .frame(width: 2.5)
            Text(node.text ?? "")
                .font(.system(size: 15 * studyUIFontScale(node.style), design: .serif))
                .foregroundStyle(.primary.opacity(highlighted ? 1.0 : 0.88))
                .lineSpacing(studyUILineSpacing(node.style))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, highlighted ? 8 : 0)
        .background(highlighted ? StudyUIPalette.accent.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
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

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        Button {
            guard let anchor = node.anchorID, !anchor.isEmpty else { return }
            withAnimation(.snappy(duration: 0.2)) { activeAnchor = (activeAnchor == anchor) ? nil : anchor }
        } label: {
            Text(node.text ?? "")
                .font(.footnote.weight(.medium))
                .foregroundStyle(highlighted ? Color.white : StudyUIPalette.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 32)
                .background(highlighted ? StudyUIPalette.accent : StudyUIPalette.accent.opacity(0.10), in: Capsule())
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
        onActionToast: ((String) -> Void)?
    ) {
        self.node = node
        self._activeAnchor = activeAnchor
        self.docID = docID
        self.pencilOnly = pencilOnly
        self.expandAllTrigger = expandAllTrigger
        self.pageState = pageState
        self.onActionToast = onActionToast
        _isExpanded = State(initialValue: node.isExpandedByDefault ?? false)
    }

    var body: some View {
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let divider = StudyUIPalette.dividerColor(scheme: colorScheme)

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
                        .foregroundStyle(highlighted ? StudyUIPalette.accent : .primary)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Rectangle().fill(divider).frame(height: 0.75)
                VStack(alignment: .leading, spacing: 10) {
                    if let body = node.text, !body.isEmpty {
                        Text(body)
                            .font(.system(size: 14.5 * studyUIFontScale(node.style)))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineSpacing(studyUILineSpacing(node.style))
                    }
                    ForEach(node.children ?? []) { child in
                        DynamicNodeView(node: child, activeAnchor: $activeAnchor, docID: docID, pencilOnly: pencilOnly, expandAllTrigger: expandAllTrigger, pageState: pageState, onActionToast: onActionToast)
                    }
                }
                .padding(14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(highlighted ? StudyUIPalette.accent : divider, lineWidth: highlighted ? 1.5 : 0.75)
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
        let divider = StudyUIPalette.dividerColor(scheme: colorScheme)
        let cardBg = StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme)
        let highlighted = node.anchorID.map { !$0.isEmpty && activeAnchor == $0 } ?? false
        let radius = CGFloat(node.style?.cornerRadius ?? 14)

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
                let stroke: Color = selectedOptionKey == nil ? divider : (isCorrect ? StudyUIPalette.success : (isSelected ? StudyUIPalette.danger : divider))
                let bg: Color = selectedOptionKey == nil ? cardBg : (isCorrect ? StudyUIPalette.success.opacity(0.08) : (isSelected ? StudyUIPalette.danger.opacity(0.08) : cardBg))
                Button {
                    withAnimation(.snappy(duration: 0.18)) { selectedOptionKey = option.key }
                } label: {
                    HStack(spacing: 10) {
                        Text("\(option.key).")
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(isCorrect && selectedOptionKey != nil ? StudyUIPalette.success : (isSelected ? StudyUIPalette.danger : StudyUIPalette.accent))
                        Text(option.text).font(.subheadline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(stroke, lineWidth: 0.9))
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
                .strokeBorder(highlighted ? StudyUIPalette.accent : divider, lineWidth: highlighted ? 1.5 : 0.75)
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
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(
                                isSelected ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white) : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Capsule())

            if let children = node.children, !children.isEmpty {
                ForEach(children) { child in
                    DynamicNodeView(node: child, activeAnchor: $activeAnchor, docID: docID, pencilOnly: pencilOnly, expandAllTrigger: expandAllTrigger, pageState: pageState, onActionToast: onActionToast)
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
    let onActionToast: ((String) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent: Color = {
            switch node.kind {
            case .warning: return StudyUIPalette.warning
            case .tip: return StudyUIPalette.success
            case .keyPoint: return StudyUIPalette.accent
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
                    DynamicNodeView(node: child, activeAnchor: $activeAnchor, docID: docID, pencilOnly: pencilOnly, expandAllTrigger: expandAllTrigger, pageState: pageState, onActionToast: onActionToast)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(accent.opacity(colorScheme == .dark ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: CGFloat(node.style?.cornerRadius ?? 12), style: .continuous))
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
        let divider = StudyUIPalette.dividerColor(scheme: colorScheme)
        let radius = CGFloat(node.style?.cornerRadius ?? 14)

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
                            .foregroundStyle(checked ? StudyUIPalette.success : .secondary.opacity(0.7))
                        Text(item.text)
                            .font(.subheadline)
                            .strikethrough(checked)
                            .foregroundStyle(checked ? .secondary : .primary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item.id != listItems.last?.id {
                    Rectangle().fill(divider).frame(height: 0.75)
                }
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(divider, lineWidth: 0.75))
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
        let divider = StudyUIPalette.dividerColor(scheme: colorScheme)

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
                        .foregroundStyle(mastered ? StudyUIPalette.success : .secondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Capsule())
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
                .foregroundStyle((!isFlipped && node.hint != nil) ? AnyShapeStyle(.secondary) : AnyShapeStyle(StudyUIPalette.accent))
        }
        .padding(16)
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isFlipped ? StudyUIPalette.accent.opacity(0.6) : divider, lineWidth: isFlipped ? 1.2 : 0.75)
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
        let radius = CGFloat(node.style?.cornerRadius ?? 14)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(node.title ?? "填空默写").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Spacer()
                if !allIndices.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { revealedBlanks = allRevealed ? [] : Set(allIndices) }
                    } label: {
                        Text(allRevealed ? "全部遮住" : "显示全部").font(.caption.weight(.medium)).foregroundStyle(StudyUIPalette.accent).frame(minHeight: 32)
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
                                Image(systemName: shown ? "eye" : "eye.slash").font(.caption).foregroundStyle(shown ? StudyUIPalette.accent : .secondary)
                                Text(shown ? seg.content : "点击显示答案（\(seg.content.count) 字）")
                                    .font(.system(size: 14.5 * studyUIFontScale(node.style), weight: shown ? .medium : .regular))
                                    .foregroundStyle(shown ? StudyUIPalette.accent : .secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 40)
                            .background(shown ? StudyUIPalette.accent.opacity(0.08) : StudyUIPalette.color(for: .muted, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 8))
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
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: 0.75))
    }
}

struct StudyUITableNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let divider = StudyUIPalette.dividerColor(scheme: colorScheme)
        let radius = CGFloat(node.style?.cornerRadius ?? 14)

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
                    if idx < pairs.count - 1 { Rectangle().fill(divider).frame(height: 0.75) }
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
                    if rIdx < (node.rows?.count ?? 0) - 1 { Rectangle().fill(divider).frame(height: 0.75) }
                }
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(divider, lineWidth: 0.75))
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
        let radius = CGFloat(node.style?.cornerRadius ?? 14)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(node.title ?? "复习进度").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                Spacer()
                Text("\(Int(clamped))\(unit)").font(.footnote.monospacedDigit().weight(.semibold)).foregroundStyle(StudyUIPalette.accent)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(StudyUIPalette.color(for: .muted, scheme: colorScheme))
                    Capsule().fill(StudyUIPalette.accent).frame(width: max(6, geo.size.width * fraction))
                }
            }
            .frame(height: 8)
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: 0.75))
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
        let radius = CGFloat(node.style?.cornerRadius ?? 14)

        HStack(spacing: 12) {
            Text(node.title ?? "自评计分").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            Spacer()
            Button {
                let next = max(minV, current - step)
                localValue = next
                pageState?.set(bindKey, value: .number(next))
            } label: {
                Image(systemName: "minus").font(.subheadline.weight(.semibold)).frame(width: 44, height: 44)
                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Circle())
            }
            .buttonStyle(.plain)

            Text("\(Int(current))\(unit)").font(.headline.monospacedDigit()).frame(minWidth: 48)

            Button {
                let next = min(maxV, current + step)
                localValue = next
                pageState?.set(bindKey, value: .number(next))
            } label: {
                Image(systemName: "plus").font(.subheadline.weight(.semibold)).frame(width: 44, height: 44)
                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, CGFloat(node.style?.padding ?? 14))
        .padding(.vertical, 8)
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: 0.75))
    }
}

struct StudyUIStepsNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let items = node.steps ?? []
        let radius = CGFloat(node.style?.cornerRadius ?? 14)

        VStack(alignment: .leading, spacing: 12) {
            if let title = node.title, !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { idx, step in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(idx + 1)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(StudyUIPalette.accent)
                        .frame(width: 24, height: 24)
                        .background(StudyUIPalette.accent.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(step.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            if let tag = step.tag, !tag.isEmpty {
                                Text(tag).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: Capsule())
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
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: 0.75))
    }
}

struct StudyUIFormulaNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let radius = CGFloat(node.style?.cornerRadius ?? 14)
        VStack(alignment: .leading, spacing: 6) {
            if let title = node.title, !title.isEmpty {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(node.text ?? "")
                .font(.system(size: 16 * studyUIFontScale(node.style), weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 10))
            if let caption = node.caption, !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(CGFloat(node.style?.padding ?? 14))
        .background(StudyUIPalette.color(for: node.style?.colorToken ?? .surface, scheme: colorScheme), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: 0.75))
    }
}

struct StudyUIImageNodeView: View {
    let node: StudyUINode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sys = node.systemName, !sys.isEmpty {
                Image(systemName: sys)
                    .font(.largeTitle)
                    .foregroundStyle(StudyUIPalette.accent)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(StudyUIPalette.color(for: .muted, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 10))
            } else if let urlStr = node.url, let remote = URL(string: urlStr),
                      let scheme = remote.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                AsyncImage(url: remote) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit()
                            .frame(maxHeight: CGFloat(node.maxHeight ?? 240))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    case .failure:
                        Label("图片加载失败", systemImage: "photo").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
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
        Button { onExecute(actions) } label: {
            HStack(spacing: 6) {
                if let icon, !icon.isEmpty {
                    Image(systemName: icon).font(.subheadline.weight(.medium))
                }
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isPrimary ? Color.white : (isSubtle ? .secondary : .primary))
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(isPrimary ? StudyUIPalette.accent : StudyUIPalette.color(for: isSubtle ? .clear : .muted, scheme: colorScheme), in: Capsule())
            .overlay(Capsule().strokeBorder(isPrimary ? Color.clear : StudyUIPalette.dividerColor(scheme: colorScheme), lineWidth: isSubtle ? 0 : 0.75))
        }
        .buttonStyle(.plain)
    }
}

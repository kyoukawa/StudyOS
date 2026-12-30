import PDFKit
import SwiftUI
import UIKit

/// Practical exam-solving dual-PDF reference pane supporting:
/// - Mode A (`同卷`): Same document locked on a different page (with optional `P+1 联动` auto-tracking)
/// - Mode B (`他卷`): Cross-document comparison picker across open tabs, recents, and library PDFs
///
/// Mounts `StudyOSPageOverlayView` directly on the secondary `PDFView` so users can zoom, scroll,
/// and write custom vector ink annotations right inside the reference pane.
struct DualReferencePDFView: View {
    let primaryDocument: DocumentNode
    let primaryPageIndex: Int
    let openTabs: [DocumentNode]
    let recents: [RecentEntry]
    let rootNodes: [DocumentNode]
    @Binding var pencilOnly: Bool
    @ObservedObject var toolStore: StudyInkToolStore
    let onClose: () -> Void

    enum ReferenceMode: String, CaseIterable, Identifiable, Hashable {
        case sameDocument
        case otherDocument

        var id: String { rawValue }

        var title: String {
            switch self {
            case .sameDocument: return "同卷"
            case .otherDocument: return "他卷"
            }
        }

        var systemImage: String {
            switch self {
            case .sameDocument: return "doc.on.doc"
            case .otherDocument: return "rectangle.split.2x1"
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var controller = DualReferencePDFController()

    @State private var mode: ReferenceMode = .sameDocument
    @State private var followNextPage: Bool = true
    @State private var selectedOtherDocumentID: String?
    @State private var requestedPageIndex: Int = 0
    @State private var showPageJumpPopover: Bool = false
    @State private var pageJumpInput: String = "1"
    @State private var canUndo: Bool = false
    @State private var canRedo: Bool = false
    @State private var isLoading: Bool = false
    @State private var loadError: String?

    private var allLibraryPDFs: [DocumentNode] {
        var collected: [DocumentNode] = []
        var seenIDs: Set<String> = []

        func walk(_ nodes: [DocumentNode]) {
            for node in nodes {
                if node.isDirectory {
                    if let children = node.children {
                        walk(children)
                    }
                } else if node.kind == .pdf, seenIDs.insert(node.id).inserted {
                    collected.append(node)
                }
            }
        }

        walk(rootNodes)
        return collected
    }

    private var openTabPDFs: [DocumentNode] {
        var seenIDs: Set<String> = []
        return openTabs.filter { node in
            node.kind == .pdf && seenIDs.insert(node.id).inserted
        }
    }

    private var otherOpenTabPDFs: [DocumentNode] {
        openTabPDFs.filter { $0.id != primaryDocument.id }
    }

    private var recentPDFs: [DocumentNode] {
        let lookupNodes = openTabPDFs + allLibraryPDFs
        var byKey: [String: DocumentNode] = [:]
        var byPath: [String: DocumentNode] = [:]
        for node in lookupNodes {
            if byKey[node.logicalKey] == nil {
                byKey[node.logicalKey] = node
            }
            if byPath[node.relativePath] == nil {
                byPath[node.relativePath] = node
            }
        }

        let sortedRecents = recents
            .filter { $0.kindRaw == DocumentKind.pdf.rawValue }
            .sorted { $0.lastOpenedAt > $1.lastOpenedAt }

        var results: [DocumentNode] = []
        var seenIDs: Set<String> = []
        for entry in sortedRecents {
            let matched = entry.documentKey.flatMap { byKey[$0] } ?? byPath[entry.relativePath]
            guard let node = matched,
                  node.id != primaryDocument.id,
                  seenIDs.insert(node.id).inserted else {
                continue
            }
            results.append(node)
        }
        return results
    }

    private var otherLibraryPDFs: [DocumentNode] {
        let excludedIDs = Set(
            [primaryDocument.id]
            + otherOpenTabPDFs.map(\.id)
            + recentPDFs.map(\.id)
        )
        return allLibraryPDFs
            .filter { !excludedIDs.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.subject.rawValue != rhs.subject.rawValue {
                    return lhs.subject.rawValue < rhs.subject.rawValue
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private var hasAnyOtherPDF: Bool {
        !otherOpenTabPDFs.isEmpty || !recentPDFs.isEmpty || !otherLibraryPDFs.isEmpty
    }

    private var resolvedOtherDocument: DocumentNode? {
        if let selectedID = selectedOtherDocumentID {
            if let hit = otherOpenTabPDFs.first(where: { $0.id == selectedID }) { return hit }
            if let hit = recentPDFs.first(where: { $0.id == selectedID }) { return hit }
            if let hit = otherLibraryPDFs.first(where: { $0.id == selectedID }) { return hit }
        }
        return otherOpenTabPDFs.first ?? recentPDFs.first ?? otherLibraryPDFs.first
    }

    private var activeDocument: DocumentNode? {
        switch mode {
        case .sameDocument:
            return primaryDocument
        case .otherDocument:
            return resolvedOtherDocument
        }
    }

    private var displayPageNumber: Int {
        guard controller.totalPages > 0 else { return 0 }
        return min(max(1, controller.currentPageIndex + 1), controller.totalPages)
    }

    private var canStepBackward: Bool {
        controller.totalPages > 0 && controller.currentPageIndex > 0
    }

    private var canStepForward: Bool {
        controller.totalPages > 0 && controller.currentPageIndex < controller.totalPages - 1
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)

            navigationBar

            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)

            contentArea
        }
        .background(StudyDesign.paperSurface(colorScheme))
        .onAppear {
            syncInitialState()
        }
        .onChange(of: primaryPageIndex) { _, newPrimaryPage in
            guard mode == .sameDocument, followNextPage else { return }
            let target = linkedNextPageIndex(for: newPrimaryPage, totalPages: controller.totalPages)
            if target != controller.currentPageIndex {
                requestedPageIndex = target
                controller.goToPage(target)
            }
        }
        .onChange(of: primaryDocument.id) { _, _ in
            if mode == .sameDocument {
                let target = followNextPage
                    ? linkedNextPageIndex(for: primaryPageIndex, totalPages: controller.totalPages)
                    : 0
                requestedPageIndex = target
            } else if selectedOtherDocumentID == primaryDocument.id {
                selectedOtherDocumentID = otherOpenTabPDFs.first?.id
                    ?? recentPDFs.first?.id
                    ?? otherLibraryPDFs.first?.id
            }
        }
        .onChange(of: mode) { _, newMode in
            switch newMode {
            case .sameDocument:
                if followNextPage {
                    let target = linkedNextPageIndex(for: primaryPageIndex, totalPages: controller.totalPages)
                    requestedPageIndex = target
                } else {
                    requestedPageIndex = controller.currentPageIndex
                }
            case .otherDocument:
                if selectedOtherDocumentID == nil {
                    selectedOtherDocumentID = resolvedOtherDocument?.id
                }
                if let other = resolvedOtherDocument {
                    requestedPageIndex = savedPageIndex(for: other)
                }
            }
        }
        .onChange(of: controller.totalPages) { _, newTotal in
            guard mode == .sameDocument, followNextPage, newTotal > 0 else { return }
            let target = linkedNextPageIndex(for: primaryPageIndex, totalPages: newTotal)
            if target != controller.currentPageIndex {
                requestedPageIndex = target
                controller.goToPage(target)
            }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: StudyDesign.spacingS) {
            StudySegmentedPill(
                items: ReferenceMode.allCases,
                selection: $mode,
                title: { $0.title },
                systemImage: { $0.systemImage }
            )
            .fixedSize(horizontal: true, vertical: false)

            documentTitleOrPicker
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 0) {
                StudyIconButton(
                    systemImage: "arrow.uturn.backward",
                    accessibilityLabel: "撤销对照页笔迹",
                    size: 32
                ) {
                    controller.undo()
                }
                .disabled(!canUndo)
                .opacity(canUndo ? 1.0 : 0.35)

                StudyIconButton(
                    systemImage: "arrow.uturn.forward",
                    accessibilityLabel: "重做对照页笔迹",
                    size: 32
                ) {
                    controller.redo()
                }
                .disabled(!canRedo)
                .opacity(canRedo ? 1.0 : 0.35)

                StudyIconButton(
                    systemImage: "xmark",
                    accessibilityLabel: "关闭对照",
                    size: 32,
                    action: onClose
                )
            }
        }
        .padding(.horizontal, StudyDesign.spacingS)
        .padding(.vertical, StudyDesign.spacingXS)
        .background(StudyDesign.elevatedSurface(colorScheme))
    }

    @ViewBuilder
    private var documentTitleOrPicker: some View {
        switch mode {
        case .sameDocument:
            HStack(spacing: StudyDesign.spacingXS) {
                Text(primaryDocument.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minHeight: StudyDesign.minTapTarget, alignment: .leading)
            .accessibilityLabel("当前对照文档：\(primaryDocument.name)")

        case .otherDocument:
            Menu {
                if !otherOpenTabPDFs.isEmpty {
                    Section("已打开标签") {
                        ForEach(otherOpenTabPDFs) { doc in
                            documentMenuButton(for: doc)
                        }
                    }
                }

                if !recentPDFs.isEmpty {
                    Section("最近打开") {
                        ForEach(recentPDFs) { doc in
                            documentMenuButton(for: doc)
                        }
                    }
                }

                if !otherLibraryPDFs.isEmpty {
                    Section("资料库 PDF") {
                        ForEach(otherLibraryPDFs) { doc in
                            documentMenuButton(for: doc)
                        }
                    }
                }

                if !hasAnyOtherPDF {
                    Text("暂无其他 PDF 文档")
                }
            } label: {
                HStack(spacing: StudyDesign.spacingXS) {
                    Image(systemName: "doc.richtext")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(StudyDesign.accent(colorScheme))
                    Text(resolvedOtherDocument?.name ?? "选择对照 PDF")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, StudyDesign.spacingS)
                .frame(minHeight: StudyDesign.minTapTarget)
                .background(
                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        .fill(StudyDesign.mutedFill(colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(!hasAnyOtherPDF)
            .accessibilityLabel("选择对照 PDF 文档")
        }
    }

    private func documentMenuButton(for doc: DocumentNode) -> some View {
        Button {
            selectedOtherDocumentID = doc.id
            requestedPageIndex = savedPageIndex(for: doc)
        } label: {
            Label {
                Text(doc.name)
            } icon: {
                if resolvedOtherDocument?.id == doc.id {
                    Image(systemName: "checkmark")
                } else {
                    Image(systemName: "doc.richtext")
                }
            }
        }
    }

    // MARK: - Navigation Bar

    private var navigationBar: some View {
        HStack(spacing: StudyDesign.spacingXS) {
            HStack(spacing: 0) {
                Button {
                    stepPage(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canStepBackward ? Color.primary : Color(.tertiaryLabel))
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canStepBackward || activeDocument == nil)
                .accessibilityLabel("对照页上一页")

                Button {
                    pageJumpInput = "\(max(1, displayPageNumber))"
                    showPageJumpPopover = true
                } label: {
                    Text(controller.totalPages > 0 ? "\(displayPageNumber)/\(controller.totalPages)" : "—/—")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, StudyDesign.spacingS)
                        .frame(minWidth: 58, minHeight: StudyDesign.minTapTarget)
                        .background(
                            Capsule(style: .continuous)
                                .fill(StudyDesign.mutedFill(colorScheme))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(controller.totalPages <= 0 || activeDocument == nil)
                .accessibilityLabel("对照页码，点击跳转")
                .popover(isPresented: $showPageJumpPopover, arrowEdge: .top) {
                    pageJumpPopover
                }

                Button {
                    stepPage(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canStepForward ? Color.primary : Color(.tertiaryLabel))
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canStepForward || activeDocument == nil)
                .accessibilityLabel("对照页下一页")
            }

            Spacer(minLength: StudyDesign.spacingXS)

            if mode == .sameDocument {
                followNextPageButton
            } else if let other = resolvedOtherDocument, other.subject != .other {
                Text(other.subject.shortName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(StudyDesign.accent(colorScheme))
                    .padding(.horizontal, StudyDesign.spacingS)
                    .padding(.vertical, StudyDesign.spacingXS)
                    .background(
                        Capsule(style: .continuous)
                            .fill(StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.10))
                    )
            }

            StudyIconButton(
                systemImage: controller.isContinuousScroll ? "rectangle.portrait" : "rectangle.split.1x2",
                accessibilityLabel: controller.isContinuousScroll ? "切换单页翻阅" : "切换连续滚动",
                size: 32
            ) {
                controller.toggleScrollMode()
            }
            .disabled(activeDocument == nil)

            StudyIconButton(
                systemImage: "arrow.up.left.and.arrow.down.right",
                accessibilityLabel: "适配对照页宽度",
                size: 32
            ) {
                controller.zoomToFit()
            }
            .disabled(activeDocument == nil)
        }
        .padding(.horizontal, StudyDesign.spacingXS)
        .background(StudyDesign.elevatedSurface(colorScheme).opacity(0.85))
    }

    private var followNextPageButton: some View {
        let accent = StudyDesign.accent(colorScheme)
        return Button {
            followNextPage.toggle()
            if followNextPage {
                let target = linkedNextPageIndex(for: primaryPageIndex, totalPages: controller.totalPages)
                requestedPageIndex = target
                controller.goToPage(target)
            }
        } label: {
            HStack(spacing: StudyDesign.spacingXS) {
                Image(systemName: followNextPage ? "link" : "lock")
                    .font(.caption.weight(.semibold))
                Text("P+1 联动")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(followNextPage ? accent : Color.secondary)
            .padding(.horizontal, StudyDesign.spacingM)
            .frame(minHeight: 32)
            .background(
                Capsule(style: .continuous)
                    .fill(followNextPage ? accent.opacity(colorScheme == .dark ? 0.22 : 0.12) : StudyDesign.mutedFill(colorScheme))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                followNextPage ? accent.opacity(0.45) : StudyDesign.hairline(colorScheme),
                                lineWidth: StudyDesign.hairlineWidth
                            )
                    )
            )
            .frame(minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(followNextPage ? "已开启 P+1 联动，点击锁定当前页" : "已锁定当前页，点击开启 P+1 联动")
    }

    private var pageJumpPopover: some View {
        let total = max(1, controller.totalPages)
        return VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            Text("跳转对照页")
                .font(.headline)

            HStack(spacing: StudyDesign.spacingS) {
                TextField("页码", text: $pageJumpInput)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 72)
                    .onSubmit {
                        commitPageJumpInput()
                    }

                Text("/ \(total) 页")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button("前往") {
                    commitPageJumpInput()
                }
                .buttonStyle(.borderedProminent)
                .tint(StudyDesign.accent(colorScheme))
                .frame(minHeight: StudyDesign.minTapTarget)
            }

            if total > 1 {
                Slider(
                    value: Binding(
                        get: { Double(displayPageNumber) },
                        set: { newValue in
                            let idx = min(max(0, Int(newValue.rounded()) - 1), total - 1)
                            pageJumpInput = "\(idx + 1)"
                            jumpManually(to: idx)
                        }
                    ),
                    in: 1...Double(total),
                    step: 1
                )
                .tint(StudyDesign.accent(colorScheme))
            }

            HStack(spacing: StudyDesign.spacingS) {
                quickJumpChip(title: "首页") {
                    jumpManually(to: 0)
                    showPageJumpPopover = false
                }
                if mode == .sameDocument {
                    quickJumpChip(title: "主卷 P.\(primaryPageIndex + 1)") {
                        jumpManually(to: min(max(0, primaryPageIndex), total - 1))
                        showPageJumpPopover = false
                    }
                    quickJumpChip(title: "P+1") {
                        let target = linkedNextPageIndex(for: primaryPageIndex, totalPages: total)
                        jumpManually(to: target)
                        showPageJumpPopover = false
                    }
                }
                quickJumpChip(title: "尾页") {
                    jumpManually(to: total - 1)
                    showPageJumpPopover = false
                }
            }
        }
        .padding(StudyDesign.spacingL)
        .frame(minWidth: 260)
    }

    private func quickJumpChip(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, StudyDesign.spacingS)
                .frame(minHeight: StudyDesign.minTapTarget)
                .background(
                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        .fill(StudyDesign.mutedFill(colorScheme))
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content Area

    @ViewBuilder
    private var contentArea: some View {
        if let doc = activeDocument {
            ZStack {
                DualReferencePDFRepresentable(
                    documentNode: doc,
                    requestedPageIndex: requestedPageIndex,
                    pencilOnly: pencilOnly,
                    activeTool: toolStore.activeTool,
                    toolStore: toolStore,
                    controller: controller,
                    onPageChanged: { index, total in
                        DispatchQueue.main.async {
                            if controller.currentPageIndex != index {
                                controller.currentPageIndex = index
                            }
                            if controller.totalPages != total {
                                controller.totalPages = total
                            }
                        }
                    },
                    onUndoStateChanged: { newCanUndo, newCanRedo in
                        DispatchQueue.main.async {
                            if canUndo != newCanUndo { canUndo = newCanUndo }
                            if canRedo != newCanRedo { canRedo = newCanRedo }
                        }
                    },
                    onLoadingStateChanged: { loading, errorText in
                        DispatchQueue.main.async {
                            isLoading = loading
                            loadError = errorText
                        }
                    }
                )

                if isLoading {
                    VStack(spacing: StudyDesign.spacingS) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在加载对照文档…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(StudyDesign.spacingL)
                    .studyOSGlassCard(cornerRadius: StudyDesign.cardRadius)
                } else if let loadError {
                    VStack(spacing: StudyDesign.spacingM) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(StudyDesign.warning)
                        Text(loadError)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            controller.reload()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(StudyDesign.accent(colorScheme))
                        .frame(minHeight: StudyDesign.minTapTarget)
                    }
                    .padding(StudyDesign.spacingXL)
                    .studyOSGlassCard(cornerRadius: StudyDesign.cardRadius)
                    .padding(StudyDesign.spacingL)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyOtherDocumentView
        }
    }

    private var emptyOtherDocumentView: some View {
        VStack(spacing: StudyDesign.spacingM) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)

            Text("暂无其他可对照的 PDF")
                .font(.headline)
                .foregroundStyle(.primary)

            Text("打开或导入答案卷、讲义或另一份试卷后，即可在这里双卷对照并同步批注。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, StudyDesign.spacingXL)

            Button {
                mode = .sameDocument
            } label: {
                Label("切回同卷对照", systemImage: "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, StudyDesign.spacingL)
                    .frame(minHeight: StudyDesign.minTapTarget)
            }
            .buttonStyle(.borderedProminent)
            .tint(StudyDesign.accent(colorScheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StudyDesign.paperSurface(colorScheme))
    }

    // MARK: - Navigation Helpers

    private func syncInitialState() {
        requestedPageIndex = followNextPage
            ? linkedNextPageIndex(for: primaryPageIndex, totalPages: controller.totalPages)
            : max(0, primaryPageIndex)
        if selectedOtherDocumentID == nil {
            selectedOtherDocumentID = otherOpenTabPDFs.first?.id
                ?? recentPDFs.first?.id
                ?? otherLibraryPDFs.first?.id
        }
    }

    private func linkedNextPageIndex(for primaryIndex: Int, totalPages: Int) -> Int {
        let next = max(0, primaryIndex) + 1
        guard totalPages > 0 else { return max(0, primaryIndex) }
        return min(next, max(0, totalPages - 1))
    }

    private func savedPageIndex(for doc: DocumentNode) -> Int {
        if let entry = recents.first(where: { $0.documentKey == doc.logicalKey || $0.relativePath == doc.relativePath }) {
            return max(0, entry.lastPageIndex)
        }
        return 0
    }

    private func stepPage(by delta: Int) {
        let total = controller.totalPages
        guard total > 0 else { return }
        let target = min(max(0, controller.currentPageIndex + delta), total - 1)
        jumpManually(to: target)
    }

    private func jumpManually(to pageIndex: Int) {
        if mode == .sameDocument, followNextPage {
            followNextPage = false
        }
        requestedPageIndex = pageIndex
        controller.goToPage(pageIndex)
    }

    private func commitPageJumpInput() {
        guard let entered = Int(pageJumpInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              controller.totalPages > 0 else {
            return
        }
        let target = min(max(0, entered - 1), controller.totalPages - 1)
        jumpManually(to: target)
        showPageJumpPopover = false
    }
}

// MARK: - Secondary PDF Controller

@MainActor
final class DualReferencePDFController: ObservableObject {
    @Published var currentPageIndex: Int = 0
    @Published var totalPages: Int = 0
    @Published var isContinuousScroll: Bool = true

    var onGoToPage: ((Int) -> Void)?
    var onZoomToFit: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onReload: (() -> Void)?

    func goToPage(_ index: Int) {
        onGoToPage?(index)
    }

    func zoomToFit() {
        onZoomToFit?()
    }

    func undo() {
        onUndo?()
    }

    func redo() {
        onRedo?()
    }

    func reload() {
        onReload?()
    }

    func toggleScrollMode() {
        isContinuousScroll.toggle()
    }
}

// MARK: - Secondary PDFView + StudyOSPageOverlayView Representable

private struct DualReferencePDFRepresentable: UIViewRepresentable {
    let documentNode: DocumentNode
    let requestedPageIndex: Int
    let pencilOnly: Bool
    let activeTool: StudyActiveTool
    let toolStore: StudyInkToolStore
    let controller: DualReferencePDFController
    let onPageChanged: (Int, Int) -> Void
    let onUndoStateChanged: (Bool, Bool) -> Void
    let onLoadingStateChanged: (Bool, String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        let isContinuous = controller.isContinuousScroll
        pdfView.displayMode = isContinuous ? .singlePageContinuous : .singlePage
        pdfView.displayDirection = isContinuous ? .vertical : .horizontal
        pdfView.displaysAsBook = false
        pdfView.displayBox = .cropBox
        pdfView.usePageViewController(false)
        pdfView.autoScales = true
        pdfView.backgroundColor = UIColor.secondarySystemBackground
        pdfView.isInMarkupMode = false

        // Attach overlay provider BEFORE assigning pdfView.document
        pdfView.pageOverlayViewProvider = context.coordinator

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        doubleTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        doubleTap.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(doubleTap)

        let twoFingerUndo = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTwoFingerUndo(_:))
        )
        twoFingerUndo.numberOfTouchesRequired = 2
        twoFingerUndo.numberOfTapsRequired = 1
        twoFingerUndo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerUndo.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(twoFingerUndo)

        let threeFingerRedo = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleThreeFingerRedo(_:))
        )
        threeFingerRedo.numberOfTouchesRequired = 3
        threeFingerRedo.numberOfTapsRequired = 1
        threeFingerRedo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        threeFingerRedo.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(threeFingerRedo)

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = context.coordinator
        pdfView.addInteraction(pencilInteraction)

        if let scrollView = Self.findPDFScrollView(in: pdfView) {
            Self.configureScrollView(scrollView, pencilOnly: pencilOnly)
            if let pinch = scrollView.pinchGestureRecognizer {
                twoFingerUndo.require(toFail: pinch)
                threeFingerRedo.require(toFail: pinch)
            }
        }

        let coordinator = context.coordinator
        coordinator.pdfView = pdfView
        coordinator.lastIsContinuousScroll = isContinuous
        coordinator.lastPencilOnly = pencilOnly
        coordinator.lastActiveTool = activeTool

        controller.onGoToPage = { [weak coordinator] index in
            coordinator?.goToPage(index)
        }
        controller.onZoomToFit = { [weak coordinator] in
            coordinator?.zoomToFit()
        }
        controller.onUndo = { [weak coordinator] in
            coordinator?.performUndoOnCurrentPage()
        }
        controller.onRedo = { [weak coordinator] in
            coordinator?.performRedoOnCurrentPage()
        }
        controller.onReload = { [weak coordinator] in
            coordinator?.reloadCurrentDocument()
        }

        coordinator.setupObservers(pdfView: pdfView)
        coordinator.loadDocument(node: documentNode, initialPage: requestedPageIndex)
        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        let desiredContinuous = controller.isContinuousScroll
        if coordinator.lastIsContinuousScroll != desiredContinuous {
            let preservePage = coordinator.currentPageIndex
            coordinator.flushAllPendingSaves()
            coordinator.lastIsContinuousScroll = desiredContinuous
            pdfView.displayMode = desiredContinuous ? .singlePageContinuous : .singlePage
            pdfView.displayDirection = desiredContinuous ? .vertical : .horizontal
            pdfView.autoScales = true
            coordinator.updateScaleLimits(for: pdfView)
            if let page = pdfView.document?.page(at: preservePage) {
                pdfView.go(to: page)
            }
        }

        if coordinator.lastPencilOnly != pencilOnly {
            coordinator.lastPencilOnly = pencilOnly
            coordinator.applyDrawingPolicy(pencilOnly: pencilOnly)
            if let scrollView = Self.findPDFScrollView(in: pdfView) {
                Self.configureScrollView(scrollView, pencilOnly: pencilOnly)
            }
        }

        if coordinator.lastActiveTool != activeTool {
            coordinator.lastActiveTool = activeTool
            coordinator.applyActiveTool(activeTool)
        }

        let keyChanged = coordinator.currentDocumentKey != documentNode.logicalKey
        let fingerprintChanged = coordinator.currentFingerprint != documentNode.contentFingerprint
        if keyChanged || fingerprintChanged {
            coordinator.loadDocument(node: documentNode, initialPage: requestedPageIndex)
        } else if requestedPageIndex != coordinator.lastRequestedPageIndex
                    && requestedPageIndex != coordinator.currentPageIndex {
            coordinator.goToPage(requestedPageIndex)
        }
        coordinator.lastRequestedPageIndex = requestedPageIndex

        if coordinator.needsScaleLimitsUpdate(for: pdfView) {
            coordinator.updateScaleLimits(for: pdfView)
        }
    }

    static func dismantleUIView(_ pdfView: PDFView, coordinator: Coordinator) {
        coordinator.flushAllPendingSaves()
        coordinator.teardownObservers()
        coordinator.parent.controller.onGoToPage = nil
        coordinator.parent.controller.onZoomToFit = nil
        coordinator.parent.controller.onUndo = nil
        coordinator.parent.controller.onRedo = nil
        coordinator.parent.controller.onReload = nil
        pdfView.pageOverlayViewProvider = nil
    }

    static func configureScrollView(_ scrollView: UIScrollView, pencilOnly: Bool) {
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.panGestureRecognizer.minimumNumberOfTouches = pencilOnly ? 1 : 2
        scrollView.panGestureRecognizer.allowedTouchTypes = pencilOnly
            ? [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            : [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
    }

    static func findPDFScrollView(in pdfView: PDFView) -> UIScrollView? {
        func search(_ view: UIView) -> UIScrollView? {
            if let scrollView = view as? UIScrollView {
                return scrollView
            }
            for subview in view.subviews {
                if let found = search(subview) {
                    return found
                }
            }
            return nil
        }
        return search(pdfView)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, PDFPageOverlayViewProvider, UIPencilInteractionDelegate {
        var parent: DualReferencePDFRepresentable
        weak var pdfView: PDFView?

        private(set) var currentDocumentKey: String = ""
        private(set) var currentFingerprint: String = ""
        private(set) var currentPageIndex: Int = 0
        var lastRequestedPageIndex: Int = 0
        var lastIsContinuousScroll: Bool = true
        var lastPencilOnly: Bool = true
        var lastActiveTool: StudyActiveTool = .pen(brush: .ballpoint, colorRGBA: .black, width: 1.8)

        private var currentNode: DocumentNode?
        private var lastScaleBoundsSize: CGSize = .zero
        private var lastScaleDisplayMode: PDFDisplayMode?
        private var loadGeneration: Int = 0
        private var loadTask: Task<Void, Never>?
        private var observers: [NSObjectProtocol] = []

        private var overlayByPageIndex: [Int: StudyOSPageOverlayView] = [:]
        private var loadingPages: Set<Int> = []
        private var dirtyPages: Set<Int> = []
        private var pendingSaveWorkItems: [Int: DispatchWorkItem] = [:]
        private var pendingPageTextWorkItem: DispatchWorkItem?
        private var cachedPageTextByIndex: [Int: String] = [:]

        init(parent: DualReferencePDFRepresentable) {
            self.parent = parent
            self.lastActiveTool = parent.activeTool
        }

        deinit {
            teardownObservers()
        }

        // MARK: - Observers

        func setupObservers(pdfView: PDFView) {
            let center = NotificationCenter.default
            observers.append(
                center.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
                    self?.handlePageChanged()
                }
            )
            observers.append(
                center.addObserver(forName: .PDFViewVisiblePagesChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                    guard let self, let pdfView else { return }
                    if self.needsScaleLimitsUpdate(for: pdfView) {
                        self.updateScaleLimits(for: pdfView)
                    }
                }
            )
        }

        func teardownObservers() {
            loadTask?.cancel()
            loadTask = nil
            pendingPageTextWorkItem?.cancel()
            pendingPageTextWorkItem = nil
            pendingSaveWorkItems.values.forEach { $0.cancel() }
            pendingSaveWorkItems.removeAll()
            let center = NotificationCenter.default
            observers.forEach { center.removeObserver($0) }
            observers.removeAll()
        }

        // MARK: - Document Loading (Generation-Guarded Async)

        func loadDocument(node: DocumentNode, initialPage: Int) {
            flushAllPendingSaves()
            loadTask?.cancel()
            loadGeneration &+= 1
            let generation = loadGeneration

            overlayByPageIndex.removeAll()
            loadingPages.removeAll()
            dirtyPages.removeAll()
            cachedPageTextByIndex.removeAll()
            pendingPageTextWorkItem?.cancel()
            pendingPageTextWorkItem = nil

            currentNode = node
            currentDocumentKey = node.logicalKey
            currentFingerprint = node.contentFingerprint
            lastRequestedPageIndex = initialPage
            parent.onLoadingStateChanged(true, nil)
            parent.onUndoStateChanged(false, false)

            let docURL = node.url
            loadTask = Task { @MainActor [weak self] in
                let loadedDoc = await Task.detached(priority: .userInitiated) { () -> PDFDocument? in
                    guard !Task.isCancelled else { return nil }
                    if let data = LibraryWatcher.coordinatedReadData(from: docURL) {
                        return PDFDocument(data: data)
                    }
                    return PDFDocument(url: docURL)
                }.value

                guard let self,
                      !Task.isCancelled,
                      self.loadGeneration == generation,
                      let pdfView = self.pdfView else {
                    return
                }

                guard let doc = loadedDoc else {
                    pdfView.document = nil
                    self.currentPageIndex = 0
                    self.parent.onPageChanged(0, 0)
                    self.parent.onLoadingStateChanged(false, "无法读取对照 PDF 文件")
                    return
                }

                // Guarantee overlay provider is set BEFORE assigning pdfView.document
                pdfView.pageOverlayViewProvider = self
                pdfView.document = doc

                if let scrollView = DualReferencePDFRepresentable.findPDFScrollView(in: pdfView) {
                    DualReferencePDFRepresentable.configureScrollView(scrollView, pencilOnly: self.parent.pencilOnly)
                }

                let count = doc.pageCount
                let safeIndex = min(max(0, initialPage), max(0, count - 1))
                self.currentPageIndex = safeIndex
                self.updateScaleLimits(for: pdfView)
                if let page = doc.page(at: safeIndex) {
                    pdfView.go(to: page)
                }
                self.parent.onPageChanged(safeIndex, count)
                self.parent.onLoadingStateChanged(false, nil)
                self.notifyUndoStateForCurrentPage()
            }
        }

        func reloadCurrentDocument() {
            guard let node = currentNode else { return }
            loadDocument(node: node, initialPage: currentPageIndex)
        }

        // MARK: - Navigation & Zoom

        func goToPage(_ index: Int) {
            guard let pdfView,
                  let doc = pdfView.document,
                  doc.pageCount > 0 else {
                return
            }
            let safeIndex = min(max(0, index), doc.pageCount - 1)
            guard let page = doc.page(at: safeIndex) else { return }
            flushAllPendingSaves()
            pdfView.go(to: page)
            if currentPageIndex != safeIndex {
                currentPageIndex = safeIndex
            }
            parent.onPageChanged(safeIndex, doc.pageCount)
            notifyUndoStateForCurrentPage()
        }

        func zoomToFit() {
            guard let pdfView else { return }
            updateScaleLimits(for: pdfView)
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }
            UIView.animate(withDuration: 0.25) {
                pdfView.scaleFactor = fitScale
            }
        }

        func needsScaleLimitsUpdate(for pdfView: PDFView) -> Bool {
            let size = pdfView.bounds.size
            guard size.width > 10, size.height > 10 else { return false }
            let sizeChanged = abs(size.width - lastScaleBoundsSize.width) > 1.0
                || abs(size.height - lastScaleBoundsSize.height) > 1.0
            return sizeChanged || lastScaleDisplayMode != pdfView.displayMode
        }

        func updateScaleLimits(for pdfView: PDFView) {
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }
            lastScaleBoundsSize = pdfView.bounds.size
            lastScaleDisplayMode = pdfView.displayMode
            let targetMin = min(6.0, max(0.5, fitScale * 0.75))
            if abs(pdfView.minScaleFactor - targetMin) > 0.001 {
                pdfView.minScaleFactor = targetMin
            }
            if abs(pdfView.maxScaleFactor - 6.0) > 0.001 {
                pdfView.maxScaleFactor = 6.0
            }
        }

        // MARK: - Tooling & Policy

        func applyDrawingPolicy(pencilOnly: Bool) {
            for overlay in overlayByPageIndex.values {
                overlay.applyDrawingPolicy(pencilOnly: pencilOnly)
            }
        }

        func applyActiveTool(_ tool: StudyActiveTool) {
            for overlay in overlayByPageIndex.values {
                overlay.activeTool = tool
            }
        }

        // MARK: - Undo / Redo & Gestures

        func performUndoOnCurrentPage() {
            guard let overlay = overlayByPageIndex[currentPageIndex], overlay.performUndo() else { return }
            dirtyPages.insert(currentPageIndex)
            scheduleDebouncedSave(forPageIndex: currentPageIndex)
            notifyUndoStateForCurrentPage()
        }

        func performRedoOnCurrentPage() {
            guard let overlay = overlayByPageIndex[currentPageIndex], overlay.performRedo() else { return }
            dirtyPages.insert(currentPageIndex)
            scheduleDebouncedSave(forPageIndex: currentPageIndex)
            notifyUndoStateForCurrentPage()
        }

        private func notifyUndoStateForCurrentPage() {
            if let overlay = overlayByPageIndex[currentPageIndex] {
                parent.onUndoStateChanged(overlay.canUndo, overlay.canRedo)
            } else {
                parent.onUndoStateChanged(false, false)
            }
        }

        @objc func handleTwoFingerUndo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            performUndoOnCurrentPage()
        }

        @objc func handleThreeFingerRedo(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            performRedoOnCurrentPage()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let pdfView else { return }
            updateScaleLimits(for: pdfView)
            let fitScale = pdfView.scaleFactorForSizeToFit
            guard fitScale > 0 else { return }

            let tapPoint = recognizer.location(in: pdfView)
            let isZoomedOut = pdfView.scaleFactor <= fitScale * 1.15
            let targetScale = isZoomedOut ? min(pdfView.maxScaleFactor, fitScale * 2.2) : fitScale

            let tappedPage = pdfView.page(for: tapPoint, nearest: true)
            let pagePoint = tappedPage.map { pdfView.convert(tapPoint, to: $0) }
            let scrollView = DualReferencePDFRepresentable.findPDFScrollView(in: pdfView)

            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                pdfView.scaleFactor = targetScale
                pdfView.layoutIfNeeded()

                if isZoomedOut,
                   let page = tappedPage,
                   let pagePoint,
                   let scrollView {
                    let newPoint = pdfView.convert(pagePoint, from: page)
                    let dx = newPoint.x - pdfView.bounds.midX
                    let dy = newPoint.y - pdfView.bounds.midY
                    let inset = scrollView.adjustedContentInset
                    let minX = -inset.left
                    let minY = -inset.top
                    let maxX = max(minX, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
                    let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
                    let clampedX = min(max(minX, scrollView.contentOffset.x + dx), maxX)
                    let clampedY = min(max(minY, scrollView.contentOffset.y + dy), maxY)
                    scrollView.setContentOffset(CGPoint(x: clampedX, y: clampedY), animated: false)
                }
            }
        }

        // MARK: - UIPencilInteractionDelegate

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            if UIPencilInteraction.preferredTapAction != .ignore {
                let store = parent.toolStore
                Task { @MainActor in
                    store.togglePenEraserForPencilAction()
                }
            }
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            pencilInteractionDidTap(interaction)
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            guard squeeze.phase == .ended else { return }
            switch UIPencilInteraction.preferredSqueezeAction {
            case .switchEraser, .switchPrevious:
                let store = parent.toolStore
                Task { @MainActor in
                    store.togglePenEraserForPencilAction()
                }
            default:
                break
            }
        }

        // MARK: - PDFPageOverlayViewProvider

        func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            guard let doc = view.document else { return nil }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return nil }

            if let existing = overlayByPageIndex[pageIndex] {
                existing.applyDrawingPolicy(pencilOnly: parent.pencilOnly)
                existing.activeTool = lastActiveTool
                return existing
            }

            let overlay = StudyOSPageOverlayView(frame: page.bounds(for: .cropBox))
            overlay.applyDrawingPolicy(pencilOnly: parent.pencilOnly)
            overlay.activeTool = lastActiveTool
            configureCallbacks(for: overlay, pageIndex: pageIndex)

            overlayByPageIndex[pageIndex] = overlay
            return overlay
        }

        func pdfView(_ view: PDFView, willDisplayOverlayView overlayView: UIView, for page: PDFPage) {
            guard let overlay = overlayView as? StudyOSPageOverlayView,
                  let doc = view.document else {
                return
            }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return }

            overlayByPageIndex[pageIndex] = overlay
            overlay.applyDrawingPolicy(pencilOnly: parent.pencilOnly)
            overlay.activeTool = lastActiveTool
            configureCallbacks(for: overlay, pageIndex: pageIndex)

            if !dirtyPages.contains(pageIndex) {
                loadingPages.insert(pageIndex)
                let loaded = loadInkDocumentSync(documentKey: currentDocumentKey, pageIndex: pageIndex)
                overlay.loadDocument(loaded)
                loadingPages.remove(pageIndex)
            }

            if pageIndex == currentPageIndex {
                notifyUndoStateForCurrentPage()
            }
        }

        func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
            guard let doc = view.document else { return }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { return }

            flushSave(forPageIndex: pageIndex)

            let visibleIndices = view.visiblePages.compactMap { p -> Int? in
                let idx = doc.index(for: p)
                return idx == NSNotFound ? nil : idx
            }
            let minVisible = (visibleIndices.min() ?? currentPageIndex) - 2
            let maxVisible = (visibleIndices.max() ?? currentPageIndex) + 2
            let keysToEvict = overlayByPageIndex.keys.filter { idx in
                idx != currentPageIndex && (idx < minVisible || idx > maxVisible) && !dirtyPages.contains(idx)
            }
            for idx in keysToEvict {
                pendingSaveWorkItems[idx]?.cancel()
                pendingSaveWorkItems.removeValue(forKey: idx)
                overlayByPageIndex.removeValue(forKey: idx)
            }
        }

        private func configureCallbacks(for overlay: StudyOSPageOverlayView, pageIndex: Int) {
            overlay.onDocumentChanged = { [weak self] _, _ in
                guard let self,
                      !self.loadingPages.contains(pageIndex),
                      !self.currentDocumentKey.isEmpty else {
                    return
                }
                self.dirtyPages.insert(pageIndex)
                self.scheduleDebouncedSave(forPageIndex: pageIndex)
            }
            overlay.onUndoStateChanged = { [weak self] canUndo, canRedo in
                guard let self, pageIndex == self.currentPageIndex else { return }
                self.parent.onUndoStateChanged(canUndo, canRedo)
            }
        }

        // MARK: - Ink Persistence

        private func loadInkDocumentSync(documentKey: String, pageIndex: Int) -> StudyInkDocument {
            guard !documentKey.isEmpty, Thread.isMainThread else { return StudyInkDocument() }
            return MainActor.assumeIsolated {
                DrawingStore.shared.loadInkDocument(documentKey: documentKey, pageIndex: pageIndex)
            }
        }

        private func scheduleDebouncedSave(forPageIndex pageIndex: Int) {
            pendingSaveWorkItems[pageIndex]?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.flushSave(forPageIndex: pageIndex)
            }
            pendingSaveWorkItems[pageIndex] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        func flushSave(forPageIndex pageIndex: Int) {
            pendingSaveWorkItems[pageIndex]?.cancel()
            pendingSaveWorkItems.removeValue(forKey: pageIndex)

            guard dirtyPages.contains(pageIndex),
                  !loadingPages.contains(pageIndex),
                  !currentDocumentKey.isEmpty,
                  let overlay = overlayByPageIndex[pageIndex] else {
                return
            }

            dirtyPages.remove(pageIndex)
            let inkDoc = overlay.currentDocument
            let key = currentDocumentKey
            let fingerprint = currentFingerprint
            let anchorText = cachedPageTextByIndex[pageIndex] ?? ""
            let pdfURL = currentNode?.url

            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    DrawingStore.shared.saveInkDocument(
                        inkDoc,
                        documentKey: key,
                        pageIndex: pageIndex,
                        anchorText: anchorText,
                        contentFingerprint: fingerprint,
                        pdfURL: pdfURL
                    )
                }
            } else {
                Task { @MainActor in
                    DrawingStore.shared.saveInkDocument(
                        inkDoc,
                        documentKey: key,
                        pageIndex: pageIndex,
                        anchorText: anchorText,
                        contentFingerprint: fingerprint,
                        pdfURL: pdfURL
                    )
                }
            }
        }

        func flushAllPendingSaves() {
            let pages = dirtyPages.union(pendingSaveWorkItems.keys)
            for idx in pages {
                flushSave(forPageIndex: idx)
            }
            pendingSaveWorkItems.values.forEach { $0.cancel() }
            pendingSaveWorkItems.removeAll()
        }

        // MARK: - Page Change Tracking

        private func handlePageChanged() {
            guard let pdfView,
                  let doc = pdfView.document,
                  let page = pdfView.currentPage else {
                return
            }
            let newIndex = doc.index(for: page)
            guard newIndex != NSNotFound else { return }

            if newIndex != currentPageIndex {
                currentPageIndex = newIndex
                notifyUndoStateForCurrentPage()
                cachePageTextIfNeeded(for: newIndex, in: doc)
            }
            parent.onPageChanged(newIndex, doc.pageCount)
        }

        private func cachePageTextIfNeeded(for pageIndex: Int, in doc: PDFDocument) {
            guard cachedPageTextByIndex[pageIndex] == nil,
                  let page = doc.page(at: pageIndex) else {
                return
            }
            pendingPageTextWorkItem?.cancel()
            let docKey = currentDocumentKey
            let work = DispatchWorkItem { [weak self] in
                let text = page.string ?? ""
                DispatchQueue.main.async {
                    guard let self, self.currentDocumentKey == docKey else { return }
                    self.cachedPageTextByIndex[pageIndex] = text
                }
            }
            pendingPageTextWorkItem = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15, execute: work)
        }
    }
}

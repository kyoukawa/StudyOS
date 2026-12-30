import PDFKit
import SwiftUI
import UIKit

// MARK: - PDF Outline Tree Model

struct PDFOutlineNode: Identifiable, Hashable {
    let id: String
    let label: String
    let pageIndex: Int?
    let destination: PDFDestination?
    let children: [PDFOutlineNode]?

    static func == (lhs: PDFOutlineNode, rhs: PDFOutlineNode) -> Bool {
        lhs.id == rhs.id && lhs.label == rhs.label && lhs.pageIndex == rhs.pageIndex
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(label)
        hasher.combine(pageIndex)
    }

    static func buildTree(from document: PDFDocument) -> [PDFOutlineNode] {
        guard let root = document.outlineRoot, root.numberOfChildren > 0 else {
            return []
        }
        return (0..<root.numberOfChildren).compactMap { index in
            guard let child = root.child(at: index) else { return nil }
            return convert(child, path: "\(index)", document: document)
        }
    }

    private static func convert(_ outline: PDFOutline, path: String, document: PDFDocument) -> PDFOutlineNode {
        let destination = outline.destination ?? (outline.action as? PDFActionGoTo)?.destination
        let pageIndex: Int? = destination?.page.flatMap { page in
            let idx = document.index(for: page)
            return idx == NSNotFound ? nil : idx
        }

        let rawLabel = (outline.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let label = rawLabel.isEmpty
            ? (pageIndex.map { "第 \($0 + 1) 页" } ?? "未命名章节")
            : rawLabel

        var childNodes: [PDFOutlineNode] = []
        if outline.numberOfChildren > 0 {
            childNodes.reserveCapacity(outline.numberOfChildren)
            for idx in 0..<outline.numberOfChildren {
                if let child = outline.child(at: idx) {
                    childNodes.append(convert(child, path: "\(path).\(idx)", document: document))
                }
            }
        }

        return PDFOutlineNode(
            id: path,
            label: label,
            pageIndex: pageIndex,
            destination: destination,
            children: childNodes.isEmpty ? nil : childNodes
        )
    }
}

// MARK: - Unified 3-in-1 Navigation Sheet

enum PDFNavigationTab: String, CaseIterable, Identifiable {
    case outline = "目录"
    case thumbnails = "缩略图"
    case search = "搜题"
    case viewOptions = "视图"

    var id: String { rawValue }
}

struct PDFUnifiedNavigationSheet: View {
    var initialTab: PDFNavigationTab = .outline
    let document: PDFDocument?
    let documentKey: String
    var documentNode: DocumentNode? = nil
    let outlineNodes: [PDFOutlineNode]
    let texOutline: [TeXOutlineItem]
    let totalPages: Int
    let currentPageIndex: Int
    @ObservedObject var pdfController: PDFReaderController
    let onSelectDestination: (PDFDestination) -> Void
    let onSelectPage: (Int) -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var cache = PDFThumbnailCache()
    @State private var selectedTab: PDFNavigationTab
    @State private var annotatedPages: Set<Int> = []
    @State private var onlyAnnotatedThumbnails: Bool = false
    @State private var pageJumpInput: String = ""
    @State private var sliderPage: Double = 1

    private let columns = [
        GridItem(.adaptive(minimum: 116, maximum: 156), spacing: StudyDesign.spacingL)
    ]

    init(
        initialTab: PDFNavigationTab = .outline,
        document: PDFDocument?,
        documentKey: String,
        documentNode: DocumentNode? = nil,
        outlineNodes: [PDFOutlineNode],
        texOutline: [TeXOutlineItem],
        totalPages: Int,
        currentPageIndex: Int,
        pdfController: PDFReaderController,
        onSelectDestination: @escaping (PDFDestination) -> Void,
        onSelectPage: @escaping (Int) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.initialTab = initialTab
        self.document = document
        self.documentKey = documentKey
        self.documentNode = documentNode
        self.outlineNodes = outlineNodes
        self.texOutline = texOutline
        self.totalPages = totalPages
        self.currentPageIndex = currentPageIndex
        self.pdfController = pdfController
        self.onSelectDestination = onSelectDestination
        self.onSelectPage = onSelectPage
        self.onDismiss = onDismiss
        _selectedTab = State(initialValue: initialTab)
        _pageJumpInput = State(initialValue: "\(max(1, currentPageIndex + 1))")
        _sliderPage = State(initialValue: Double(max(1, currentPageIndex + 1)))
    }

    private var safeTotalPages: Int {
        max(1, totalPages > 0 ? totalPages : (document?.pageCount ?? 1))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                StudySegmentedPill(
                    items: PDFNavigationTab.allCases,
                    selection: $selectedTab,
                    title: { $0.rawValue },
                    systemImage: { tab in
                        switch tab {
                        case .outline: return "list.bullet.indent"
                        case .thumbnails: return "square.grid.2x2"
                        case .search: return "magnifyingglass"
                        case .viewOptions: return "slider.horizontal.3"
                        }
                    }
                )
                .padding(.horizontal, StudyDesign.spacingL)
                .padding(.vertical, StudyDesign.spacingM)

                Rectangle()
                    .fill(StudyDesign.hairline(colorScheme))
                    .frame(height: StudyDesign.hairlineWidth)

                Group {
                    switch selectedTab {
                    case .outline:
                        PDFOutlineListContent(
                            outlineNodes: outlineNodes,
                            texOutline: texOutline,
                            totalPages: safeTotalPages,
                            currentPageIndex: currentPageIndex,
                            annotatedPages: annotatedPages,
                            onSelectDestination: onSelectDestination,
                            onSelectPage: onSelectPage,
                            onDismiss: onDismiss
                        )
                    case .thumbnails:
                        thumbnailsTabContent
                    case .search:
                        PDFSearchTabContent(
                            document: document,
                            documentKey: documentKey,
                            documentNode: documentNode,
                            currentPageIndex: currentPageIndex,
                            onSelectHit: { hit in
                                pdfController.highlightSearchHit(pageIndex: hit.pageIndex, wordBox: hit.wordBox)
                                onSelectPage(hit.pageIndex)
                                onDismiss()
                            }
                        )
                    case .viewOptions:
                        viewOptionsTabContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(StudyOSGlassCanvasBackground())
            .navigationTitle("导航与视图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    StudyIconButton(
                        systemImage: "xmark",
                        accessibilityLabel: "完成",
                        action: onDismiss
                    )
                }
            }
            .task(id: documentKey) {
                annotatedPages = DrawingStore.shared.annotatedPageIndices(for: documentKey)
            }
            .onAppear {
                pageJumpInput = "\(min(safeTotalPages, max(1, currentPageIndex + 1)))"
                sliderPage = Double(min(safeTotalPages, max(1, currentPageIndex + 1)))
            }
        }
        .presentationCornerRadius(StudyDesign.panelRadius)
    }

    @ViewBuilder
    private var thumbnailsTabContent: some View {
        if let document, document.pageCount > 0 {
            let indices: [Int] = {
                if onlyAnnotatedThumbnails {
                    return annotatedPages.filter { $0 >= 0 && $0 < document.pageCount }.sorted()
                }
                return Array(0..<document.pageCount)
            }()

            VStack(spacing: 0) {
                if !annotatedPages.isEmpty {
                    HStack(spacing: StudyDesign.spacingS) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(StudyDesign.accent(colorScheme))
                                .frame(width: 7, height: 7)
                            Text("\(annotatedPages.count) 页含批注")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                onlyAnnotatedThumbnails.toggle()
                            }
                        } label: {
                            Text(onlyAnnotatedThumbnails ? "显示全部页" : "仅看批注页")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(onlyAnnotatedThumbnails ? Color.white : StudyDesign.accent(colorScheme))
                                .padding(.horizontal, StudyDesign.spacingM)
                                .padding(.vertical, 6)
                                .background(
                                    onlyAnnotatedThumbnails
                                        ? StudyDesign.accent(colorScheme)
                                        : StudyDesign.mutedFill(colorScheme),
                                    in: Capsule(style: .continuous)
                                )
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, StudyDesign.spacingL)
                    .padding(.vertical, StudyDesign.spacingXS)

                    Rectangle()
                        .fill(StudyDesign.hairline(colorScheme))
                        .frame(height: StudyDesign.hairlineWidth)
                }

                if indices.isEmpty {
                    ContentUnavailableView(
                        "暂无批注页",
                        systemImage: "pencil.tip",
                        description: Text("在页面上书写后，此处会显示带蓝点标记的缩略图。")
                    )
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: StudyDesign.spacingL) {
                                ForEach(indices, id: \.self) { index in
                                    PDFThumbnailGridCell(
                                        document: document,
                                        pageIndex: index,
                                        isCurrent: index == currentPageIndex,
                                        hasAnnotations: annotatedPages.contains(index),
                                        cache: cache,
                                        onTap: {
                                            onSelectPage(index)
                                            onDismiss()
                                        }
                                    )
                                    .id(index)
                                }
                            }
                            .padding(StudyDesign.spacingL)
                        }
                        .onAppear {
                            if indices.contains(currentPageIndex) {
                                DispatchQueue.main.async {
                                    proxy.scrollTo(currentPageIndex, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "暂无页面",
                systemImage: "square.grid.2x2",
                description: Text("当前 PDF 未加载或页数为 0。")
            )
        }
    }

    private var viewOptionsTabContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StudyDesign.spacingL) {
                // Scroll mode section
                VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                    Label("翻页与滚动模式", systemImage: "rectangle.portrait.on.rectangle.portrait")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    HStack(spacing: StudyDesign.spacingM) {
                        viewModeButton(
                            title: "连续滚动",
                            subtitle: "纵向平滑浏览多页",
                            systemImage: "scroll",
                            isSelected: pdfController.isContinuousScroll
                        ) {
                            if !pdfController.isContinuousScroll {
                                pdfController.toggleScrollMode()
                            }
                        }

                        viewModeButton(
                            title: "单页翻页",
                            subtitle: "逐页聚焦做题",
                            systemImage: "doc.plaintext",
                            isSelected: !pdfController.isContinuousScroll
                        ) {
                            if pdfController.isContinuousScroll {
                                pdfController.toggleScrollMode()
                            }
                        }
                    }
                }
                .padding(StudyDesign.spacingL)
                .background(
                    StudyDesign.elevatedSurface(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )

                // Zoom section
                VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                    Label("视图缩放", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    Button {
                        pdfController.zoomToFit()
                        onDismiss()
                    } label: {
                        HStack {
                            Label("适合屏幕宽度", systemImage: "aspectratio")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Image(systemName: "arrow.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, StudyDesign.spacingM)
                        .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                        .background(
                            StudyDesign.mutedFill(colorScheme),
                            in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                        )
                    }
                    .buttonStyle(.plain)

                    Rectangle()
                        .fill(StudyDesign.hairline(colorScheme))
                        .frame(height: StudyDesign.hairlineWidth)

                    Toggle(isOn: $pdfController.isZoomLocked) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("锁定当前缩放比例")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("防手掌误缩，不影响滑动与书写")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(StudyDesign.accent(colorScheme))
                    .frame(minHeight: StudyDesign.minTapTarget)
                }
                .padding(StudyDesign.spacingL)
                .background(
                    StudyDesign.elevatedSurface(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )

                // Page jump section
                VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
                    HStack {
                        Label("页码跳转", systemImage: "number")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("当前第 \(currentPageIndex + 1) / \(safeTotalPages) 页")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if safeTotalPages > 1 {
                        Slider(
                            value: $sliderPage,
                            in: 1...Double(safeTotalPages),
                            step: 1
                        )
                        .tint(StudyDesign.accent(colorScheme))
                        .onChange(of: sliderPage) { _, newValue in
                            let target = max(0, min(safeTotalPages - 1, Int(newValue.rounded()) - 1))
                            pageJumpInput = "\(target + 1)"
                        }
                    }

                    HStack(spacing: StudyDesign.spacingS) {
                        TextField("输入页码", text: $pageJumpInput)
                            .keyboardType(.numberPad)
                            .font(.subheadline.monospacedDigit())
                            .padding(.horizontal, StudyDesign.spacingM)
                            .frame(minHeight: StudyDesign.minTapTarget)
                            .background(
                                StudyDesign.mutedFill(colorScheme),
                                in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                            )

                        Button {
                            jumpToInputPage()
                        } label: {
                            Text("跳转")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, StudyDesign.spacingL)
                                .frame(minHeight: StudyDesign.minTapTarget)
                                .background(
                                    StudyDesign.accent(colorScheme),
                                    in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: StudyDesign.spacingS) {
                        quickJumpButton("首页", disabled: currentPageIndex <= 0) {
                            onSelectPage(0)
                            onDismiss()
                        }
                        quickJumpButton("上一页", disabled: currentPageIndex <= 0) {
                            onSelectPage(max(0, currentPageIndex - 1))
                            onDismiss()
                        }
                        quickJumpButton("下一页", disabled: currentPageIndex >= safeTotalPages - 1) {
                            onSelectPage(min(safeTotalPages - 1, currentPageIndex + 1))
                            onDismiss()
                        }
                        quickJumpButton("末页", disabled: currentPageIndex >= safeTotalPages - 1) {
                            onSelectPage(safeTotalPages - 1)
                            onDismiss()
                        }
                    }
                }
                .padding(StudyDesign.spacingL)
                .background(
                    StudyDesign.elevatedSurface(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )
            }
            .padding(StudyDesign.spacingL)
        }
    }

    private func viewModeButton(
        title: String,
        subtitle: String,
        systemImage: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let accent = StudyDesign.accent(colorScheme)
        return Button(action: action) {
            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                Image(systemName: systemImage)
                    .font(.headline)
                    .foregroundStyle(isSelected ? accent : .secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? accent : .primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .padding(StudyDesign.spacingM)
            .background(
                isSelected ? accent.opacity(colorScheme == .dark ? 0.18 : 0.10) : StudyDesign.mutedFill(colorScheme),
                in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.65) : StudyDesign.hairline(colorScheme),
                        lineWidth: isSelected ? 1.25 : StudyDesign.hairlineWidth
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func quickJumpButton(_ title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.5) : Color.primary)
                .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                .background(
                    StudyDesign.mutedFill(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func jumpToInputPage() {
        let parsed = Int(pageJumpInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? Int(sliderPage.rounded())
        let targetIndex = max(0, min(safeTotalPages - 1, parsed - 1))
        onSelectPage(targetIndex)
        onDismiss()
    }
}

// MARK: - Offline Hybrid Search Tab (PDF Text + Vision OCR + Handwriting)

private struct PDFSearchTabContent: View {
    let document: PDFDocument?
    let documentKey: String
    let documentNode: DocumentNode?
    let currentPageIndex: Int
    let onSelectHit: (StudyOCRSearchHit) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var queryText: String = ""
    @State private var hits: [StudyOCRSearchHit] = []
    @State private var isIndexing: Bool = false
    @State private var indexedCount: Int = 0
    @State private var totalPageCount: Int = 0
    @State private var indexTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?

    private var sourcePDFURL: URL? {
        documentNode?.url ?? document?.documentURL
    }

    private var contentFingerprint: String {
        documentNode?.contentFingerprint ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: StudyDesign.spacingS) {
                HStack(spacing: StudyDesign.spacingS) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    TextField("搜索题干、公式或手写批注", text: $queryText)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit {
                            runSearchImmediately(queryText)
                        }

                    if !queryText.isEmpty {
                        Button {
                            queryText = ""
                            hits = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索词")
                    }
                }
                .padding(.leading, StudyDesign.spacingM)
                .padding(.trailing, queryText.isEmpty ? StudyDesign.spacingM : 0)
                .frame(minHeight: StudyDesign.minTapTarget)
                .background(
                    StudyDesign.elevatedSurface(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )

                if isIndexing && totalPageCount > 0 {
                    HStack(spacing: StudyDesign.spacingS) {
                        ProgressView(value: Double(indexedCount), total: Double(max(1, totalPageCount)))
                            .progressViewStyle(.linear)
                            .tint(StudyDesign.accent(colorScheme))

                        Text("索引 \(indexedCount)/\(totalPageCount)")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, StudyDesign.spacingXS)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, StudyDesign.spacingL)
            .padding(.vertical, StudyDesign.spacingM)

            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)

            Group {
                if queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView(
                        "输入关键词搜题",
                        systemImage: "magnifyingglass",
                        description: Text("离线检索 PDF 正文、扫描卷 OCR 与手写批注。")
                    )
                } else if hits.isEmpty {
                    ContentUnavailableView(
                        isIndexing ? "正在建立页面索引…" : "未找到匹配结果",
                        systemImage: isIndexing ? "text.magnifyingglass" : "doc.text.magnifyingglass",
                        description: Text(isIndexing ? "已优先扫描当前页附近，完成后将自动刷新。" : "尝试更短的关键词或换个表述。")
                    )
                } else {
                    List(hits) { hit in
                        Button {
                            onSelectHit(hit)
                        } label: {
                            HStack(alignment: .top, spacing: StudyDesign.spacingS) {
                                Text("P.\(hit.pageIndex + 1)")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(StudyDesign.accent(colorScheme))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        StudyDesign.mutedFill(colorScheme),
                                        in: Capsule(style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(hit.snippet)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    if hit.source == .ink || hit.source == .ocr {
                                        Text(hit.source == .ink ? "手写" : "OCR")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .overlay(
                                                Capsule(style: .continuous)
                                                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                                            )
                                    }
                                }

                                Spacer(minLength: StudyDesign.spacingXS)
                            }
                            .padding(.vertical, StudyDesign.spacingXS)
                            .frame(minHeight: StudyDesign.minTapTarget, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(StudyOSGlassListRowSurface())
                    }
                    .listStyle(.insetGrouped)
                    .listRowSeparatorTint(StudyDesign.hairline(colorScheme))
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: documentKey) {
            startBackgroundIndexing()
            runSearchImmediately(queryText)
        }
        .onChange(of: queryText) { _, newValue in
            scheduleDebouncedSearch(newValue)
        }
        .onDisappear {
            indexTask?.cancel()
            searchTask?.cancel()
        }
    }

    private func startBackgroundIndexing() {
        indexTask?.cancel()
        guard let pdfURL = sourcePDFURL, !documentKey.isEmpty else {
            isIndexing = false
            return
        }
        let docKey = documentKey
        let fp = contentFingerprint
        let title = documentNode?.name
        let subject = documentNode?.subject.shortName
        let priority = currentPageIndex

        isIndexing = true
        indexedCount = 0
        totalPageCount = max(0, document?.pageCount ?? 0)

        indexTask = Task { @MainActor in
            await StudyOCRIndexService.shared.indexAllPages(
                sourcePDFURL: pdfURL,
                documentKey: docKey,
                contentFingerprint: fp,
                priorityPageIndex: priority,
                documentTitle: title,
                subject: subject,
                onProgress: { done, total in
                    Task { @MainActor in
                        indexedCount = done
                        totalPageCount = total
                    }
                }
            )
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                isIndexing = false
            }
            if !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                runSearchImmediately(queryText)
            }
        }
    }

    private func scheduleDebouncedSearch(_ rawQuery: String) {
        searchTask?.cancel()
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hits = []
            return
        }
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            runSearchImmediately(trimmed)
        }
    }

    private func runSearchImmediately(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !documentKey.isEmpty else {
            hits = []
            return
        }
        hits = StudyOCRIndexService.shared.search(
            query: trimmed,
            documentKey: documentKey,
            contentFingerprint: contentFingerprint
        )
    }
}

// MARK: - Shared Outline List Content

private struct PDFOutlineListContent: View {
    @Environment(\.colorScheme) private var colorScheme
    let outlineNodes: [PDFOutlineNode]
    let texOutline: [TeXOutlineItem]
    let totalPages: Int
    let currentPageIndex: Int
    var annotatedPages: Set<Int> = []
    let onSelectDestination: (PDFDestination) -> Void
    let onSelectPage: (Int) -> Void
    let onDismiss: () -> Void

    var body: some View {
        Group {
            if !outlineNodes.isEmpty {
                List {
                    OutlineGroup(outlineNodes, children: \.children) { node in
                        outlineRow(for: node)
                            .listRowBackground(StudyOSGlassListRowSurface())
                    }
                }
                .listStyle(.insetGrouped)
                .listRowSeparatorTint(StudyDesign.hairline(colorScheme))
                .scrollContentBackground(.hidden)
            } else if !texOutline.isEmpty {
                List(texOutline) { item in
                    Button {
                        let safeTotal = max(1, totalPages)
                        let target = min(
                            max(0, totalPages - 1),
                            Int((Double(safeTotal) * item.estimatedFraction).rounded())
                        )
                        onSelectPage(target)
                        onDismiss()
                    } label: {
                        HStack(spacing: StudyDesign.spacingS) {
                            Text(item.displayPrefix)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Text(item.title)
                                .font(item.level == 1 ? .subheadline.weight(.semibold) : .footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Spacer(minLength: StudyDesign.spacingXS)
                        }
                        .padding(.leading, CGFloat(max(0, item.level - 1) * 14))
                        .frame(minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(StudyOSGlassListRowSurface())
                }
                .listStyle(.insetGrouped)
                .listRowSeparatorTint(StudyDesign.hairline(colorScheme))
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView(
                    "暂无目录",
                    systemImage: "list.bullet.indent",
                    description: Text("当前 PDF 未包含大纲目录。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func outlineRow(for node: PDFOutlineNode) -> some View {
        let accent = StudyDesign.accent(colorScheme)
        let isCurrent = node.pageIndex == currentPageIndex
        let isAnnotated = node.pageIndex.map { annotatedPages.contains($0) } ?? false
        let canJump = node.destination != nil || node.pageIndex != nil

        let rowContent = HStack(spacing: StudyDesign.spacingS) {
            Text(node.label)
                .font(node.children != nil ? .subheadline.weight(.semibold) : .subheadline)
                .foregroundStyle(isCurrent ? accent : Color.primary)
                .lineLimit(2)

            Spacer(minLength: StudyDesign.spacingS)

            if isAnnotated {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("含手写批注")
            }

            if let idx = node.pageIndex {
                Text("\(idx + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                    .padding(.horizontal, StudyDesign.spacingS)
                    .padding(.vertical, 2)
                    .background(
                        isCurrent ? accent : StudyDesign.mutedFill(colorScheme),
                        in: Capsule(style: .continuous)
                    )
            }
        }
        .padding(.horizontal, StudyDesign.spacingS)
        .padding(.vertical, StudyDesign.spacingXS)
        .frame(minHeight: StudyDesign.minTapTarget)
        .studyOSGlassSelection(isSelected: isCurrent, cornerRadius: StudyDesign.controlRadius)
        .contentShape(Rectangle())

        if canJump {
            Button {
                if let dest = node.destination {
                    onSelectDestination(dest)
                } else if let idx = node.pageIndex {
                    onSelectPage(idx)
                }
                onDismiss()
            } label: {
                rowContent
            }
            .buttonStyle(.plain)
        } else {
            rowContent
        }
    }
}

// MARK: - Outline Sheet (Backward Compatible)

struct PDFOutlineSheetView: View {
    let outlineNodes: [PDFOutlineNode]
    let texOutline: [TeXOutlineItem]
    let totalPages: Int
    let currentPageIndex: Int
    let onSelectDestination: (PDFDestination) -> Void
    let onSelectPage: (Int) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            PDFOutlineListContent(
                outlineNodes: outlineNodes,
                texOutline: texOutline,
                totalPages: totalPages,
                currentPageIndex: currentPageIndex,
                onSelectDestination: onSelectDestination,
                onSelectPage: onSelectPage,
                onDismiss: onDismiss
            )
            .studyOSGlassSheetStyle()
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    StudyIconButton(
                        systemImage: "xmark",
                        accessibilityLabel: "完成",
                        action: onDismiss
                    )
                }
            }
        }
    }
}

// MARK: - Native Horizontal Thumbnail Bar

struct NativePDFThumbnailBar: UIViewRepresentable {
    let pdfView: PDFView?
    let documentToken: UUID

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PDFThumbnailView {
        let thumbnailView = PDFThumbnailView()
        thumbnailView.layoutMode = .horizontal
        thumbnailView.thumbnailSize = CGSize(width: 44, height: 58)
        thumbnailView.backgroundColor = .clear
        thumbnailView.contentInset = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        thumbnailView.pdfView = pdfView
        context.coordinator.lastToken = documentToken
        return thumbnailView
    }

    func updateUIView(_ thumbnailView: PDFThumbnailView, context: Context) {
        if thumbnailView.pdfView !== pdfView || context.coordinator.lastToken != documentToken {
            thumbnailView.pdfView = nil
            thumbnailView.pdfView = pdfView
            context.coordinator.lastToken = documentToken
        }
    }

    final class Coordinator {
        var lastToken: UUID?
    }
}

// MARK: - Thumbnail Grid Sheet (Backward Compatible)

private enum PDFThumbnailRenderLock {
    static let lock = NSLock()
}

private final class PDFThumbnailCache: ObservableObject {
    private let cache = NSCache<NSNumber, UIImage>()

    init() {
        cache.countLimit = 120
    }

    func image(for pageIndex: Int) -> UIImage? {
        cache.object(forKey: NSNumber(value: pageIndex))
    }

    func setImage(_ image: UIImage, for pageIndex: Int) {
        cache.setObject(image, forKey: NSNumber(value: pageIndex))
    }
}

struct PDFThumbnailGridSheet: View {
    let document: PDFDocument?
    let currentPageIndex: Int
    let onSelectPage: (Int) -> Void
    let onDismiss: () -> Void

    @StateObject private var cache = PDFThumbnailCache()

    private let columns = [
        GridItem(.adaptive(minimum: 120, maximum: 160), spacing: StudyDesign.spacingL)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if let document, document.pageCount > 0 {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: StudyDesign.spacingL) {
                                ForEach(0..<document.pageCount, id: \.self) { index in
                                    PDFThumbnailGridCell(
                                        document: document,
                                        pageIndex: index,
                                        isCurrent: index == currentPageIndex,
                                        cache: cache,
                                        onTap: {
                                            onSelectPage(index)
                                            onDismiss()
                                        }
                                    )
                                    .id(index)
                                }
                            }
                            .padding(StudyDesign.spacingL)
                        }
                        .onAppear {
                            if currentPageIndex >= 0 && currentPageIndex < document.pageCount {
                                DispatchQueue.main.async {
                                    proxy.scrollTo(currentPageIndex, anchor: .center)
                                }
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "暂无页面",
                        systemImage: "square.grid.2x2",
                        description: Text("当前 PDF 未加载或页数为 0。")
                    )
                }
            }
            .studyOSGlassSheetStyle()
            .navigationTitle("缩略图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    StudyIconButton(
                        systemImage: "xmark",
                        accessibilityLabel: "完成",
                        action: onDismiss
                    )
                }
            }
        }
    }
}

private struct PDFThumbnailGridCell: View {
    @Environment(\.colorScheme) private var colorScheme
    let document: PDFDocument?
    let pageIndex: Int
    let isCurrent: Bool
    var hasAnnotations: Bool = false
    @ObservedObject var cache: PDFThumbnailCache
    let onTap: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)
        Button(action: onTap) {
            VStack(spacing: StudyDesign.spacingS) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius + 2, style: .continuous)
                            .fill(Color.white)
                            .shadow(color: Color.black.opacity(0.08), radius: 5, y: 2)

                        if let image = thumbnail ?? cache.image(for: pageIndex) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: StudyDesign.controlRadius - 1, style: .continuous))
                                .padding(StudyDesign.spacingXS)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .overlay(
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius + 2, style: .continuous)
                            .strokeBorder(
                                isCurrent ? accent : StudyDesign.hairline(colorScheme),
                                lineWidth: isCurrent ? 2.2 : StudyDesign.hairlineWidth
                            )
                    )

                    if hasAnnotations {
                        Circle()
                            .fill(accent)
                            .frame(width: 10, height: 10)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: 1.5)
                            )
                            .shadow(color: accent.opacity(0.35), radius: 3, y: 1)
                            .padding(StudyDesign.spacingS)
                            .accessibilityLabel("含手写批注")
                    }
                }

                HStack(spacing: StudyDesign.spacingXS) {
                    if hasAnnotations {
                        Circle()
                            .fill(accent)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                    }
                    Text("\(pageIndex + 1)")
                        .font(.caption.monospacedDigit().weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.white : Color.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background {
                    if isCurrent {
                        Capsule(style: .continuous).fill(accent)
                    } else {
                        Capsule(style: .continuous).fill(.ultraThinMaterial)
                    }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isCurrent ? Color.clear : StudyDesign.hairline(colorScheme),
                            lineWidth: StudyDesign.hairlineWidth
                        )
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: pageIndex) {
            if let existing = cache.image(for: pageIndex) {
                thumbnail = existing
                return
            }
            guard let page = document?.page(at: pageIndex) else { return }
            let targetSize = CGSize(width: 240, height: 320)
            let rendered = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard !Task.isCancelled else { return nil }
                return PDFThumbnailRenderLock.lock.withLock {
                    guard !Task.isCancelled else { return nil }
                    return page.thumbnail(of: targetSize, for: .cropBox)
                }
            }.value
            guard !Task.isCancelled, let rendered else { return }
            cache.setImage(rendered, for: pageIndex)
            thumbnail = rendered
        }
    }
}

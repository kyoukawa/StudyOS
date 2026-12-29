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

// MARK: - Outline Sheet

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
            Group {
                if !outlineNodes.isEmpty {
                    List {
                        OutlineGroup(outlineNodes, children: \.children) { node in
                            outlineRow(for: node)
                                .listRowBackground(StudyOSGlassListRowSurface())
                        }
                    }
                    .listStyle(.insetGrouped)
                    .listRowSeparatorTint(Color.primary.opacity(0.08))
                    .studyOSGlassSheetStyle()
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
                            HStack(spacing: 8) {
                                Text(item.displayPrefix)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Text(item.title)
                                    .font(item.level == 1 ? .subheadline.weight(.semibold) : .footnote)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                            }
                            .padding(.leading, CGFloat(max(0, item.level - 1) * 14))
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(StudyOSGlassListRowSurface())
                    }
                    .listStyle(.insetGrouped)
                    .listRowSeparatorTint(Color.primary.opacity(0.08))
                    .studyOSGlassSheetStyle()
                } else {
                    ContentUnavailableView(
                        "暂无目录",
                        systemImage: "list.bullet.indent",
                        description: Text("当前 PDF 未包含大纲目录。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(StudyOSGlassCanvasBackground())
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onDismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func outlineRow(for node: PDFOutlineNode) -> some View {
        let isCurrent = node.pageIndex == currentPageIndex
        let canJump = node.destination != nil || node.pageIndex != nil

        let rowContent = HStack(spacing: 8) {
            Text(node.label)
                .font(node.children != nil ? .subheadline.weight(.semibold) : .subheadline)
                .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                .lineLimit(2)

            Spacer(minLength: 8)

            if let idx = node.pageIndex {
                Text("\(idx + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        isCurrent ? Color.accentColor : Color.primary.opacity(0.06),
                        in: Capsule(style: .continuous)
                    )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .studyOSGlassSelection(isSelected: isCurrent, cornerRadius: 10)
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

// MARK: - Thumbnail Grid Sheet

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
        GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 16)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if let document, document.pageCount > 0 {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 16) {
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
                            .padding(16)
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
                    Button("完成") {
                        onDismiss()
                    }
                }
            }
        }
    }
}

private struct PDFThumbnailGridCell: View {
    let document: PDFDocument?
    let pageIndex: Int
    let isCurrent: Bool
    @ObservedObject var cache: PDFThumbnailCache
    let onTap: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.08), radius: 5, y: 2)

                    if let image = thumbnail ?? cache.image(for: pageIndex) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .padding(4)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isCurrent ? Color.accentColor : Color.white.opacity(0.65),
                            lineWidth: isCurrent ? 2.2 : 0.75
                        )
                )

                Text("\(pageIndex + 1)")
                    .font(.caption.monospacedDigit().weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2)
                    .background {
                        if isCurrent {
                            Capsule(style: .continuous).fill(Color.accentColor)
                        } else {
                            Capsule(style: .continuous).fill(.ultraThinMaterial)
                        }
                    }
            }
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

import PDFKit
import SwiftUI
import UIKit

// MARK: - Off-Main-Thread PDF First-Page Thumbnail Service

final class DocumentThumbnailService: @unchecked Sendable {
    static let shared = DocumentThumbnailService()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    func cacheKey(for node: DocumentNode, maxPixelSize: CGSize) -> String {
        "\(node.logicalKey)|\(node.contentFingerprint)|\(Int(maxPixelSize.width))x\(Int(maxPixelSize.height))"
    }

    func cachedThumbnail(for node: DocumentNode, maxPixelSize: CGSize = CGSize(width: 280, height: 372)) -> UIImage? {
        cache.object(forKey: cacheKey(for: node, maxPixelSize: maxPixelSize) as NSString)
    }

    func loadThumbnail(for node: DocumentNode, maxPixelSize: CGSize = CGSize(width: 280, height: 372)) async -> UIImage? {
        guard node.kind == .pdf else { return nil }
        let key = cacheKey(for: node, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }

        let task: Task<UIImage?, Never> = {
            lock.lock()
            defer { lock.unlock() }
            if let existing = inFlight[key] {
                return existing
            }
            let url = node.url
            let newTask = Task.detached(priority: .utility) { () -> UIImage? in
                Self.renderPDFFirstPageOffMainThread(url: url, maxPixelSize: maxPixelSize)
            }
            inFlight[key] = newTask
            return newTask
        }()

        let rendered = await task.value
        lock.lock()
        inFlight.removeValue(forKey: key)
        lock.unlock()

        if let rendered {
            let cost = Int(rendered.size.width * rendered.size.height * rendered.scale * rendered.scale * 4)
            cache.setObject(rendered, forKey: key as NSString, cost: max(1, cost))
        }
        return rendered
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    nonisolated static func renderPDFFirstPageOffMainThread(
        url: URL,
        maxPixelSize: CGSize
    ) -> UIImage? {
        autoreleasepool {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }

            let doc: PDFDocument?
            if let data = LibraryWatcher.coordinatedReadData(from: url) {
                doc = PDFDocument(data: data)
            } else {
                doc = PDFDocument(url: url)
            }
            guard let page = doc?.page(at: 0) else { return nil }

            let crop = page.bounds(for: .cropBox)
            guard crop.width > 1, crop.height > 1 else { return nil }

            let rot = ((page.rotation % 360) + 360) % 360
            let isSwapped = (rot == 90 || rot == 270)
            let logicalSize = isSwapped
                ? CGSize(width: crop.height, height: crop.width)
                : crop.size

            let scale = min(maxPixelSize.width / logicalSize.width, maxPixelSize.height / logicalSize.height)
            let targetSize = CGSize(
                width: max(24, (logicalSize.width * scale).rounded()),
                height: max(24, (logicalSize.height * scale).rounded())
            )

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                cg.setFillColor(UIColor(red: 0xFA / 255.0, green: 0xF9 / 255.0, blue: 0xF5 / 255.0, alpha: 1.0).cgColor)
                cg.fill(CGRect(origin: .zero, size: targetSize))

                cg.saveGState()
                cg.translateBy(x: 0, y: targetSize.height)
                cg.scaleBy(x: 1, y: -1)
                if let cgPage = page.pageRef {
                    let transform = cgPage.getDrawingTransform(
                        .cropBox,
                        rect: CGRect(origin: .zero, size: targetSize),
                        rotate: 0,
                        preserveAspectRatio: true
                    )
                    cg.concatenate(transform)
                    cg.drawPDFPage(cgPage)
                } else {
                    cg.scaleBy(x: scale, y: scale)
                    cg.translateBy(x: -crop.origin.x, y: -crop.origin.y)
                    page.draw(with: .cropBox, to: cg)
                }
                cg.restoreGState()
            }
        }
    }
}

// MARK: - Formatting Helpers

enum LibraryDateFormatter {
    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "MM/dd HH:mm"
        return df
    }()

    static func compactTimestamp(for date: Date?) -> String {
        guard let date else { return "—" }
        return formatter.string(from: date)
    }

    static func cleanTitle(for node: DocumentNode) -> String {
        let raw = node.name
        if node.isDirectory { return raw }
        for ext in [".pdf", ".md", ".markdown", ".html", ".htm", ".tex"] {
            if raw.lowercased().hasSuffix(ext) && raw.count > ext.count {
                return String(raw.dropLast(ext.count))
            }
        }
        return raw
    }
}

// MARK: - Sculpted Goodnotes-Style Folder Shape & Tile

struct LibraryFolderShape: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(14, rect.width * 0.11)
        let tabWidth = rect.width * 0.42
        let tabHeight = rect.height * 0.15
        let slopeWidth = rect.width * 0.08

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + r, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: rect.minX + tabWidth - r * 0.5, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + tabWidth + slopeWidth * 0.35, y: rect.minY + tabHeight * 0.35),
            control: CGPoint(x: rect.minX + tabWidth + slopeWidth * 0.1, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: rect.minX + tabWidth + slopeWidth, y: rect.minY + tabHeight))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY + tabHeight))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + tabHeight + r),
            control: CGPoint(x: rect.maxX, y: rect.minY + tabHeight)
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - r, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - r),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        p.closeSubpath()
        return p
    }
}

struct LibraryFolderTile: View {
    @Environment(\.colorScheme) private var colorScheme
    let node: DocumentNode
    let colorPreset: LibraryFolderColorPreset
    let iconSymbol: String
    let isFavorite: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let compact: Bool
    let onOpen: () -> Void
    let onToggleFavorite: () -> Void
    let onChangeColor: (LibraryFolderColorPreset) -> Void
    var onChangeIcon: ((LibraryFolderIconPreset) -> Void)? = nil
    var onEditAppearance: (() -> Void)? = nil

    private var childCount: Int {
        node.children?.count ?? 0
    }

    var body: some View {
        let baseColor = colorPreset.bodyColor(colorScheme)
        let glyph = iconSymbol
        let iconWidth: CGFloat = compact ? 104 : 124
        let iconHeight: CGFloat = compact ? 84 : 98

        VStack(spacing: StudyDesign.spacingS) {
            ZStack(alignment: .topTrailing) {
                Button(action: onOpen) {
                    ZStack {
                        // Subtle rear folder flap tint
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(baseColor.opacity(colorScheme == .dark ? 0.52 : 0.72))
                            .frame(width: iconWidth, height: iconHeight * 0.86)
                            .offset(y: -4)

                        // Foreground sculpted folder body
                        LibraryFolderShape()
                            .fill(
                                LinearGradient(
                                    colors: [baseColor.opacity(0.92), baseColor],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .overlay(
                                LibraryFolderShape()
                                    .stroke(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.24), lineWidth: StudyDesign.hairlineWidth)
                            )
                            .frame(width: iconWidth, height: iconHeight)
                            .shadow(
                                color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
                                radius: 6,
                                x: 0,
                                y: 3
                            )

                        // Centered subtle category glyph
                        Image(systemName: glyph)
                            .font(.system(size: compact ? 22 : 26, weight: .medium))
                            .foregroundStyle(Color.white.opacity(colorScheme == .dark ? 0.92 : 0.90))
                            .shadow(color: Color.black.opacity(0.14), radius: 1, x: 0, y: 1)
                            .offset(y: 6)

                        if isSelecting {
                            selectionCheckBadge(isSelected: isSelected)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .padding(8)
                        }
                    }
                    .frame(width: iconWidth, height: iconHeight + 6)
                }
                .buttonStyle(.plain)

                if !isSelecting {
                    Button(action: onToggleFavorite) {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isFavorite ? StudyDesign.highlightAmber : Color.white.opacity(0.82))
                            .padding(6)
                            .background(
                                Circle()
                                    .fill(Color.black.opacity(isFavorite ? 0.22 : 0.14))
                            )
                            .frame(minWidth: 32, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: -2, y: 12)
                    .accessibilityLabel(isFavorite ? "取消收藏文件夹 \(node.name)" : "收藏文件夹 \(node.name)")
                }
            }

            VStack(spacing: 2) {
                Text(node.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("\(childCount) 项 · \(LibraryDateFormatter.compactTimestamp(for: node.modifiedAt))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: iconWidth + 14)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background {
            if isSelecting && isSelected {
                RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                    .fill(StudyDesign.accent(colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.10))
            }
        }
        .contextMenu {
            Button(action: onOpen) {
                Label("打开文件夹", systemImage: "folder")
            }
            Button(action: onToggleFavorite) {
                Label(isFavorite ? "取消收藏" : "添加到收藏夹", systemImage: isFavorite ? "star.slash" : "star")
            }
            if let onEditAppearance {
                Button(action: onEditAppearance) {
                    Label("自定义图标与颜色…", systemImage: "paintbrush")
                }
            }
            if let onChangeIcon {
                Menu("文件夹图标") {
                    ForEach(LibraryFolderIconPreset.allCases) { preset in
                        Button {
                            onChangeIcon(preset)
                        } label: {
                            Label(preset.title, systemImage: preset.systemImage)
                        }
                    }
                    if let onEditAppearance {
                        Divider()
                        Button(action: onEditAppearance) {
                            Label("浏览全部图标…", systemImage: "square.grid.2x2")
                        }
                    }
                }
            }
            Menu("文件夹颜色") {
                ForEach(LibraryFolderColorPreset.allCases) { preset in
                    Button {
                        onChangeColor(preset)
                    } label: {
                        Label(
                            preset.title,
                            systemImage: preset == colorPreset ? "checkmark.circle.fill" : "circle.fill"
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Document Cover / First-Page PDF Thumbnail Card

struct LibraryDocumentCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let node: DocumentNode
    let isFavorite: Bool
    let isActiveDocument: Bool
    let paneBadge: String?
    let statusDot: StudyStatusDot.State?
    let isSelecting: Bool
    let isSelected: Bool
    let compact: Bool
    let onOpen: () -> Void
    let onOpenInSplit: (() -> Void)?
    let onToggleFavorite: () -> Void
    var accentColorPreset: LibraryFolderColorPreset? = nil
    var customIconSymbol: String? = nil
    var onEditAppearance: (() -> Void)? = nil

    @State private var thumbnailImage: UIImage?

    var body: some View {
        let cardWidth: CGFloat = compact ? 104 : 124
        let cardHeight: CGFloat = compact ? 138 : 164
        let accent = StudyDesign.accent(colorScheme)
        let effectiveColor = (accentColorPreset ?? LibraryFolderColorPreset.defaultPreset(for: node.subject)).bodyColor(colorScheme)
        let coverIcon = customIconSymbol ?? node.kind.iconName

        VStack(spacing: StudyDesign.spacingS) {
            ZStack(alignment: .topTrailing) {
                Button(action: onOpen) {
                    ZStack {
                        if let thumb = thumbnailImage {
                            Image(uiImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: cardWidth, height: cardHeight)
                                .clipped()

                            if let customIconSymbol, !isSelecting {
                                ZStack {
                                    Circle()
                                        .fill(effectiveColor.opacity(colorScheme == .dark ? 0.92 : 0.90))
                                        .frame(width: 26, height: 26)
                                    Circle()
                                        .strokeBorder(StudyDesign.elevatedSurface(colorScheme), lineWidth: 1.2)
                                        .frame(width: 26, height: 26)
                                    Image(systemName: customIconSymbol)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                }
                                .shadow(color: Color.black.opacity(0.22), radius: 3, x: 0, y: 1.5)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .padding(7)
                            }
                        } else {
                            notebookCoverFallback(
                                width: cardWidth,
                                height: cardHeight,
                                spineColor: effectiveColor,
                                iconSymbol: coverIcon,
                                hasCustomIcon: customIconSymbol != nil
                            )
                        }

                        if let paneBadge {
                            Text(paneBadge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(accent.opacity(0.92), in: Capsule(style: .continuous))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(6)
                        }

                        if let statusDot {
                            StudyStatusDot(state: statusDot, size: 7)
                                .padding(6)
                                .background(.ultraThinMaterial, in: Circle())
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                                .padding(6)
                        }

                        if isSelecting {
                            selectionCheckBadge(isSelected: isSelected)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .padding(8)
                        }
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                            .strokeBorder(
                                isActiveDocument ? accent : StudyDesign.hairline(colorScheme),
                                lineWidth: isActiveDocument ? 1.75 : StudyDesign.hairlineWidth
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.08),
                        radius: 6,
                        x: 0,
                        y: 3
                    )
                }
                .buttonStyle(.plain)

                if !isSelecting {
                    Button(action: onToggleFavorite) {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isFavorite ? StudyDesign.highlightAmber : Color.primary.opacity(0.65))
                            .padding(5)
                            .background(.thinMaterial, in: Circle())
                            .frame(minWidth: 32, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(2)
                    .accessibilityLabel(isFavorite ? "取消收藏 \(node.name)" : "收藏 \(node.name)")
                }
            }

            VStack(spacing: 2) {
                Text(LibraryDateFormatter.cleanTitle(for: node))
                    .font(.caption.weight(isActiveDocument ? .semibold : .medium))
                    .foregroundStyle(isActiveDocument ? accent : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(LibraryDateFormatter.compactTimestamp(for: node.modifiedAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: cardWidth + 14)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background {
            if isSelecting && isSelected {
                RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                    .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.10))
            }
        }
        .task(id: "\(node.id)-\(node.contentFingerprint)") {
            guard node.kind == .pdf else { return }
            if let cached = DocumentThumbnailService.shared.cachedThumbnail(for: node) {
                thumbnailImage = cached
                return
            }
            thumbnailImage = await DocumentThumbnailService.shared.loadThumbnail(for: node)
        }
        .contextMenu {
            Button(action: onOpen) {
                Label("打开文稿", systemImage: "doc.text")
            }
            if let onOpenInSplit {
                Button(action: onOpenInSplit) {
                    Label("并排分屏打开", systemImage: "rectangle.split.2x1")
                }
            }
            Button(action: onToggleFavorite) {
                Label(isFavorite ? "取消收藏" : "添加到收藏夹", systemImage: isFavorite ? "star.slash" : "star")
            }
            if let onEditAppearance {
                Button(action: onEditAppearance) {
                    Label("自定义图标与颜色…", systemImage: "paintbrush")
                }
            }
        }
    }

    private func notebookCoverFallback(
        width: CGFloat,
        height: CGFloat,
        spineColor: Color,
        iconSymbol: String,
        hasCustomIcon: Bool
    ) -> some View {
        ZStack(alignment: .leading) {
            StudyDesign.elevatedSurface(colorScheme)

            Rectangle()
                .fill(spineColor)
                .frame(width: 10)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    if hasCustomIcon {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(spineColor.opacity(colorScheme == .dark ? 0.24 : 0.14))
                                .frame(width: 24, height: 24)
                            Image(systemName: iconSymbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(spineColor)
                        }
                    } else {
                        Image(systemName: iconSymbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(spineColor)
                    }
                    Text(node.kind.rawValue.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(LibraryDateFormatter.cleanTitle(for: node))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.84))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                if node.subject != .other {
                    Text(node.subject.shortName)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(spineColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(spineColor.opacity(0.12), in: Capsule(style: .continuous))
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.vertical, 12)
        }
        .frame(width: width, height: height)
    }
}

// MARK: - List Row Representation

struct LibraryListItemRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let node: DocumentNode
    let folderColor: LibraryFolderColorPreset
    var folderIconSymbol: String? = nil
    let isFavorite: Bool
    let isActiveDocument: Bool
    let paneBadge: String?
    let statusDot: StudyStatusDot.State?
    let isSelecting: Bool
    let isSelected: Bool
    let onOpen: () -> Void
    let onOpenInSplit: (() -> Void)?
    let onToggleFavorite: () -> Void
    var onEditAppearance: (() -> Void)? = nil

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)
        let tintColor = folderColor.bodyColor(colorScheme)
        let resolvedIcon = folderIconSymbol ?? (
            node.isDirectory
                ? LibraryFolderColorPreset.categoryGlyph(for: node.subject, folderName: node.name)
                : node.kind.iconName
        )

        HStack(spacing: StudyDesign.spacingS) {
            if isSelecting {
                selectionCheckBadge(isSelected: isSelected)
            }

            Button(action: onOpen) {
                HStack(spacing: StudyDesign.spacingS) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tintColor.opacity(colorScheme == .dark ? 0.24 : 0.14))
                            .frame(width: 34, height: 34)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(tintColor.opacity(colorScheme == .dark ? 0.30 : 0.18), lineWidth: StudyDesign.hairlineWidth)
                            )
                        Image(systemName: resolvedIcon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tintColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(LibraryDateFormatter.cleanTitle(for: node))
                            .font(.subheadline.weight(isActiveDocument ? .semibold : .medium))
                            .foregroundStyle(isActiveDocument ? accent : .primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(LibraryDateFormatter.compactTimestamp(for: node.modifiedAt))
                            if node.isDirectory {
                                Text("· \(node.children?.count ?? 0) 项")
                            } else if !node.formattedSize.isEmpty {
                                Text("· \(node.formattedSize)")
                            }
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: StudyDesign.spacingXS)

                    if let paneBadge {
                        Text(paneBadge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                    }

                    if let statusDot {
                        StudyStatusDot(state: statusDot, size: 6)
                    }
                }
                .frame(minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isSelecting {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isFavorite ? StudyDesign.highlightAmber : Color.secondary.opacity(0.65))
                        .frame(width: 34, height: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite ? "取消收藏 \(node.name)" : "收藏 \(node.name)")

                if !node.isDirectory, let onOpenInSplit {
                    StudyIconButton(
                        systemImage: "rectangle.split.2x1",
                        accessibilityLabel: "并排打开 \(node.name)",
                        size: 28,
                        action: onOpenInSplit
                    )
                }
            }
        }
        .padding(.horizontal, StudyDesign.spacingS)
        .padding(.vertical, 4)
        .background {
            if isSelecting && isSelected {
                RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.10))
            } else if isActiveDocument {
                RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.08))
            }
        }
        .contextMenu {
            Button(action: onOpen) {
                Label(node.isDirectory ? "打开文件夹" : "打开文稿", systemImage: node.isDirectory ? "folder" : "doc.text")
            }
            if !node.isDirectory, let onOpenInSplit {
                Button(action: onOpenInSplit) {
                    Label("并排分屏打开", systemImage: "rectangle.split.2x1")
                }
            }
            Button(action: onToggleFavorite) {
                Label(isFavorite ? "取消收藏" : "添加到收藏夹", systemImage: isFavorite ? "star.slash" : "star")
            }
            if let onEditAppearance {
                Button(action: onEditAppearance) {
                    Label("自定义图标与颜色…", systemImage: "paintbrush")
                }
            }
        }
    }
}

// MARK: - Item Appearance Customization Sheet (Color + Categorized Searchable SF Symbol Picker)

typealias LibraryFolderAppearanceSheet = LibraryItemAppearanceSheet

struct LibraryItemAppearanceSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspaceStore: WorkspaceStore
    let item: DocumentNode

    @State private var searchQuery: String = ""
    @State private var selectedCategory: LibraryIconCategory? = nil

    init(workspaceStore: WorkspaceStore, item: DocumentNode) {
        self._workspaceStore = ObservedObject(wrappedValue: workspaceStore)
        self.item = item
    }

    init(workspaceStore: WorkspaceStore, folder: DocumentNode) {
        self.init(workspaceStore: workspaceStore, item: folder)
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredItems: [LibrarySymbolItem] {
        LibraryIconCatalog.search(query: trimmedQuery, category: selectedCategory)
    }

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)
        let currentColor = workspaceStore.itemColorPreset(for: item)
        let currentIconSymbol = workspaceStore.itemIconSymbol(for: item)
        let baseColor = currentColor.bodyColor(colorScheme)

        NavigationStack {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: StudyDesign.spacingXL) {
                    previewHeader(
                        currentColor: currentColor,
                        currentIconSymbol: currentIconSymbol,
                        baseColor: baseColor
                    )

                    colorPaletteSection(currentColor: currentColor, accent: accent)

                    iconPickerSection(
                        currentIconSymbol: currentIconSymbol,
                        baseColor: baseColor,
                        accent: accent
                    )

                    resetAppearanceButton
                }
                .padding(StudyDesign.spacingL)
            }
            .background(StudyDesign.paperSurface(colorScheme).ignoresSafeArea())
            .navigationTitle(item.isDirectory ? "自定义文件夹外观" : "自定义文稿外观")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
    }

    private func previewHeader(
        currentColor: LibraryFolderColorPreset,
        currentIconSymbol: String,
        baseColor: Color
    ) -> some View {
        let selectedMeta = LibraryIconCatalog.item(forSystemImage: currentIconSymbol)
        let isCustomizedIcon = workspaceStore.customIconSymbol(for: item) != nil

        return VStack(spacing: StudyDesign.spacingS) {
            if item.isDirectory {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(baseColor.opacity(colorScheme == .dark ? 0.52 : 0.72))
                        .frame(width: 124, height: 84)
                        .offset(y: -4)

                    LibraryFolderShape()
                        .fill(
                            LinearGradient(
                                colors: [baseColor.opacity(0.92), baseColor],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(
                            LibraryFolderShape()
                                .stroke(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.26), lineWidth: StudyDesign.hairlineWidth)
                        )
                        .frame(width: 124, height: 98)
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 8, x: 0, y: 4)

                    Image(systemName: currentIconSymbol)
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .shadow(color: Color.black.opacity(0.14), radius: 1, x: 0, y: 1)
                        .offset(y: 6)
                }
                .padding(.top, StudyDesign.spacingS)
            } else {
                HStack(spacing: StudyDesign.spacingL) {
                    // Mini document cover preview
                    ZStack(alignment: .leading) {
                        StudyDesign.elevatedSurface(colorScheme)
                        Rectangle()
                            .fill(baseColor)
                            .frame(width: 8)
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: currentIconSymbol)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(baseColor)
                            Spacer(minLength: 4)
                            Text(LibraryDateFormatter.cleanTitle(for: item))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.84))
                                .lineLimit(2)
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 8)
                        .padding(.vertical, 10)
                    }
                    .frame(width: 72, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                    )
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.08), radius: 6, x: 0, y: 3)

                    // List row badge preview
                    VStack(spacing: 6) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(baseColor.opacity(colorScheme == .dark ? 0.24 : 0.14))
                                .frame(width: 44, height: 44)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(baseColor.opacity(colorScheme == .dark ? 0.30 : 0.18), lineWidth: StudyDesign.hairlineWidth)
                                )
                            Image(systemName: currentIconSymbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(baseColor)
                        }
                        Text("列表角标")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, StudyDesign.spacingS)
            }

            VStack(spacing: 2) {
                Text(LibraryDateFormatter.cleanTitle(for: item))
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if isCustomizedIcon {
                    if let meta = selectedMeta {
                        Text("\(meta.title) · \(meta.systemImage) · \(currentColor.title)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("\(currentIconSymbol) · \(currentColor.title)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("默认图标 · \(currentColor.title)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func colorPaletteSection(currentColor: LibraryFolderColorPreset, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            Text(item.isDirectory ? "文件夹颜色" : "封面与图标色调")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5),
                spacing: 12
            ) {
                ForEach(LibraryFolderColorPreset.allCases) { preset in
                    let isSelected = preset == currentColor
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            workspaceStore.setItemColor(preset, for: item)
                        }
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .fill(preset.bodyColor(colorScheme))
                                    .frame(width: 30, height: 30)
                                if isSelected {
                                    Circle()
                                        .strokeBorder(accent, lineWidth: 2.2)
                                        .frame(width: 38, height: 38)
                                }
                            }
                            .frame(height: 40)
                            Text(preset.title)
                                .font(.caption2.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? accent : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func iconPickerSection(
        currentIconSymbol: String,
        baseColor: Color,
        accent: Color
    ) -> some View {
        let count = filteredItems.count

        return VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            HStack {
                Text("图标库")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(count) 个")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
            }

            // Keyword search bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("搜索图标（如 数学、化学、math、star…）", text: $searchQuery)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(
                StudyDesign.mutedFill(colorScheme),
                in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
            )

            // Horizontal category chip bar
            categoryFilterBar(accent: accent)

            // Categorized or filtered symbol grids
            if selectedCategory == nil && trimmedQuery.isEmpty {
                VStack(alignment: .leading, spacing: StudyDesign.spacingL) {
                    ForEach(LibraryIconCategory.allCases) { category in
                        VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
                            Label(category.title, systemImage: category.systemImage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            symbolGrid(
                                items: LibraryIconCatalog.items(in: category),
                                currentIconSymbol: currentIconSymbol,
                                baseColor: baseColor,
                                accent: accent
                            )
                        }
                    }
                }
            } else if !filteredItems.isEmpty {
                symbolGrid(
                    items: filteredItems,
                    currentIconSymbol: currentIconSymbol,
                    baseColor: baseColor,
                    accent: accent
                )
            } else {
                emptySearchResultsView(accent: accent)
            }
        }
    }

    private func categoryFilterBar(accent: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryChip(title: "全部", systemImage: "square.grid.2x2", category: nil, accent: accent)
                ForEach(LibraryIconCategory.allCases) { category in
                    categoryChip(
                        title: category.title,
                        systemImage: category.systemImage,
                        category: category,
                        accent: accent
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func categoryChip(
        title: String,
        systemImage: String,
        category: LibraryIconCategory?,
        accent: Color
    ) -> some View {
        let isSelected = selectedCategory == category
        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                selectedCategory = category
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.84))
            .padding(.horizontal, 11)
            .frame(minHeight: 32)
            .background(
                isSelected ? accent : StudyDesign.mutedFill(colorScheme),
                in: Capsule(style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func symbolGrid(
        items: [LibrarySymbolItem],
        currentIconSymbol: String,
        baseColor: Color,
        accent: Color
    ) -> some View {
        let columns = [GridItem(.adaptive(minimum: 64, maximum: 84), spacing: 8)]
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(items) { sym in
                let isSelected = currentIconSymbol == sym.systemImage
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        _ = workspaceStore.setItemIconSymbol(sym.systemImage, for: item)
                    }
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: sym.systemImage)
                            .font(.system(size: 18, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? baseColor : .primary)
                        Text(sym.title)
                            .font(.caption2.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? accent : .secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 58)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            .fill(isSelected ? baseColor.opacity(colorScheme == .dark ? 0.24 : 0.14) : StudyDesign.mutedFill(colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            .strokeBorder(isSelected ? baseColor.opacity(0.60) : .clear, lineWidth: 1.2)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(sym.title)，\(sym.systemImage)")
            }
        }
    }

    private func emptySearchResultsView(accent: Color) -> some View {
        let globalHits = selectedCategory != nil
            ? LibraryIconCatalog.search(query: trimmedQuery, category: nil)
            : []

        return VStack(spacing: StudyDesign.spacingS) {
            Image(systemName: "magnifyingglass")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("未找到匹配的图标")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            if !globalHits.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        selectedCategory = nil
                    }
                } label: {
                    Text("在全部分类中查看 \(globalHits.count) 个结果")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(accent.opacity(0.12), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, StudyDesign.spacingXL)
        .background(
            StudyDesign.mutedFill(colorScheme).opacity(0.6),
            in: RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
        )
    }

    private var resetAppearanceButton: some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) {
                workspaceStore.resetItemAppearance(for: item)
            }
        } label: {
            Label("恢复默认图标与颜色", systemImage: "arrow.counterclockwise")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                .background(
                    StudyDesign.mutedFill(colorScheme),
                    in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}

private func selectionCheckBadge(isSelected: Bool) -> some View {
    ZStack {
        Circle()
            .fill(isSelected ? StudySharedPalette.accentLight : Color.black.opacity(0.24))
            .frame(width: 22, height: 22)
        Circle()
            .strokeBorder(Color.white, lineWidth: 1.5)
            .frame(width: 22, height: 22)
        if isSelected {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - View & Sort Popover Menu

struct LibraryViewSortPopover: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var workspaceStore: WorkspaceStore
    @Binding var isSelecting: Bool
    let onDismiss: () -> Void

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)

        VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            HStack(spacing: StudyDesign.spacingS) {
                ForEach(LibraryLayoutMode.allCases) { mode in
                    let isSelected = workspaceStore.libraryLayoutMode == mode
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            workspaceStore.setLibraryLayoutMode(mode)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.systemImage)
                                .font(.caption.weight(.semibold))
                            Text(mode.title)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? accent : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .fill(isSelected ? accent.opacity(0.14) : StudyDesign.mutedFill(colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .strokeBorder(isSelected ? accent.opacity(0.35) : .clear, lineWidth: StudyDesign.hairlineWidth)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("排序方式")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)

                ForEach(LibrarySortField.allCases) { field in
                    let isCurrent = workspaceStore.librarySortField == field
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            workspaceStore.selectLibrarySortField(field)
                        }
                    } label: {
                        HStack {
                            Text(field.title)
                                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? accent : .primary)
                            Spacer()
                            if isCurrent {
                                Image(systemName: workspaceStore.librarySortOrder.chevronSymbol)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(accent)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(minHeight: 38)
                        .background(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .fill(isCurrent ? accent.opacity(0.10) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            Button {
                isSelecting.toggle()
                onDismiss()
            } label: {
                HStack {
                    Label(isSelecting ? "完成选取" : "选取项目", systemImage: isSelecting ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isSelecting ? accent : .primary)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(StudyDesign.spacingM)
        .frame(width: 244)
    }
}

// MARK: - Full-Screen Icon-Grid Library Browser Home (MainSplitView Empty Launch)

struct StudyLibraryBrowserView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @EnvironmentObject private var kbSyncService: KBSyncService
    @ObservedObject private var offlineQueue = OfflineUploadQueue.shared

    let onOpenDocument: (DocumentNode, Int?) -> Void
    let onOpenInSplit: (DocumentNode, Int?) -> Void
    let onShowFileImporter: () -> Void
    let onShowFolderImporter: () -> Void
    let onShowSettings: () -> Void
    let onTriggerSync: () -> Void

    @State private var activeFilter: SidebarTab = .documents
    @State private var folderPathIDs: [String] = []
    @State private var showSearchBar: Bool = false
    @State private var showViewSortPopover: Bool = false
    @State private var isSelecting: Bool = false
    @State private var selectedKeys: Set<String> = []
    @State private var editingAppearanceNode: DocumentNode? = nil

    private var currentFolderStack: [DocumentNode] {
        var stack: [DocumentNode] = []
        var level = workspaceStore.filteredNodes
        for id in folderPathIDs {
            if let match = level.first(where: { $0.id == id && $0.isDirectory }) {
                stack.append(match)
                level = match.children ?? []
            } else {
                break
            }
        }
        return stack
    }

    private var isAtRootHome: Bool {
        activeFilter == .documents
            && currentFolderStack.isEmpty
            && workspaceStore.selectedSubjectFilter == nil
            && workspaceStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func returnToRootHome() {
        withAnimation(.snappy(duration: 0.2)) {
            folderPathIDs.removeAll()
            activeFilter = .documents
            workspaceStore.selectedSubjectFilter = nil
            workspaceStore.searchQuery = ""
            showSearchBar = false
        }
    }

    private var displayedNodes: [DocumentNode] {
        switch activeFilter {
        case .favorites:
            return workspaceStore.filteredFavoriteNodes
        case .bookmarks:
            return []
        case .documents:
            let base: [DocumentNode]
            if !workspaceStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                base = flattenAllMatches(workspaceStore.filteredNodes)
            } else if let currentFolder = currentFolderStack.last {
                base = currentFolder.children ?? []
            } else {
                base = workspaceStore.filteredNodes
            }
            return workspaceStore.sortedLibraryNodes(base)
        }
    }

    private func flattenAllMatches(_ nodes: [DocumentNode]) -> [DocumentNode] {
        var result: [DocumentNode] = []
        for node in nodes {
            result.append(node)
            if let children = node.children {
                result.append(contentsOf: flattenAllMatches(children))
            }
        }
        return result
    }

    private var isCompactWidth: Bool {
        horizontalSizeClass == .compact
    }

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)

        VStack(spacing: 0) {
            libraryHeaderBar(accent: accent)

            if showSearchBar {
                searchInputBar
            }

            if activeFilter == .documents && !currentFolderStack.isEmpty && workspaceStore.searchQuery.isEmpty {
                breadcrumbBar(accent: accent)
            }

            subjectFilterBar(accent: accent)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: StudyDesign.spacingL) {
                    if activeFilter == .bookmarks {
                        bookmarksGridContent(accent: accent)
                    } else if displayedNodes.isEmpty {
                        emptyLibraryPlaceholder(accent: accent)
                    } else if workspaceStore.libraryLayoutMode == .grid {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: isCompactWidth ? 120 : 144), spacing: StudyDesign.spacingM)],
                            spacing: StudyDesign.spacingL
                        ) {
                            ForEach(displayedNodes) { node in
                                gridCell(for: node)
                            }
                        }
                        .padding(.horizontal, StudyDesign.spacingL)
                        .padding(.vertical, StudyDesign.spacingM)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(displayedNodes) { node in
                                listCell(for: node)
                            }
                        }
                        .padding(.horizontal, StudyDesign.spacingL)
                        .padding(.vertical, StudyDesign.spacingM)
                    }
                }
            }

            if isSelecting {
                multiSelectFooterBar(accent: accent)
            }
        }
        .background(StudyDesign.paperSurface(colorScheme).ignoresSafeArea())
        .sheet(item: $editingAppearanceNode) { item in
            LibraryItemAppearanceSheet(workspaceStore: workspaceStore, item: item)
        }
    }

    private func libraryHeaderBar(accent: Color) -> some View {
        HStack(spacing: StudyDesign.spacingS) {
            if !isAtRootHome {
                Button(action: returnToRootHome) {
                    HStack(spacing: 4) {
                        Image(systemName: "house.fill")
                            .font(.caption.weight(.semibold))
                        Text("回主页")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 34)
                    .background(accent.opacity(0.12), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("回主页")
            }

            StudySegmentedPill(
                items: SidebarTab.allCases,
                selection: $activeFilter,
                title: { tab in
                    switch tab {
                    case .documents: return "文稿"
                    case .favorites: return "收藏夹"
                    case .bookmarks: return "书签 (\(workspaceStore.bookmarks.count))"
                    }
                },
                systemImage: { tab in tab.systemImage },
                compact: isCompactWidth
            )
            .frame(maxWidth: isCompactWidth ? 260 : 320)

            Spacer(minLength: StudyDesign.spacingS)

            StudyIconButton(
                systemImage: "magnifyingglass",
                isActive: showSearchBar || !workspaceStore.searchQuery.isEmpty,
                accessibilityLabel: "搜索文稿",
                size: 34
            ) {
                withAnimation(.snappy(duration: 0.2)) {
                    showSearchBar.toggle()
                    if !showSearchBar {
                        workspaceStore.searchQuery = ""
                    }
                }
            }

            StudyIconButton(
                systemImage: workspaceStore.libraryLayoutMode == .grid ? "square.grid.2x2" : "list.bullet",
                isActive: showViewSortPopover || isSelecting,
                accessibilityLabel: "视图与排序选项",
                size: 34
            ) {
                showViewSortPopover = true
            }
            .popover(isPresented: $showViewSortPopover, arrowEdge: .top) {
                LibraryViewSortPopover(
                    workspaceStore: workspaceStore,
                    isSelecting: $isSelecting,
                    onDismiss: { showViewSortPopover = false }
                )
                .presentationCompactAdaptation(.popover)
                .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
            }

            StudyIconButton(
                systemImage: "plus",
                accessibilityLabel: "导入文件",
                size: 34,
                action: onShowFileImporter
            )

            if !isCompactWidth {
                StudyIconButton(
                    systemImage: "folder.badge.plus",
                    accessibilityLabel: "挂载文件夹",
                    size: 34,
                    action: onShowFolderImporter
                )

                StudyIconButton(
                    systemImage: "arrow.triangle.2.circlepath",
                    accessibilityLabel: "立即同步",
                    size: 34,
                    action: onTriggerSync
                )
            }
        }
        .padding(.horizontal, StudyDesign.spacingL)
        .padding(.vertical, StudyDesign.spacingS)
        .background(StudyDesign.elevatedSurface(colorScheme))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
    }

    private var searchInputBar: some View {
        HStack(spacing: StudyDesign.spacingS) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索文稿、文件夹或书签…", text: $workspaceStore.searchQuery)
                .textFieldStyle(.plain)
                .font(.subheadline)
            if !workspaceStore.searchQuery.isEmpty {
                Button {
                    workspaceStore.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, StudyDesign.spacingM)
        .padding(.vertical, 8)
        .background(StudyDesign.elevatedSurface(colorScheme), in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
        )
        .padding(.horizontal, StudyDesign.spacingL)
        .padding(.top, StudyDesign.spacingS)
    }

    private func breadcrumbBar(accent: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button(action: returnToRootHome) {
                    Label("回主页", systemImage: "house.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)

                ForEach(Array(currentFolderStack.enumerated()), id: \.element.id) { idx, folder in
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            folderPathIDs = Array(folderPathIDs.prefix(idx + 1))
                        }
                    } label: {
                        Text(folder.name)
                            .font(.caption.weight(idx == currentFolderStack.count - 1 ? .semibold : .medium))
                            .foregroundStyle(idx == currentFolderStack.count - 1 ? Color.primary : accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, StudyDesign.spacingL)
            .padding(.top, StudyDesign.spacingS)
        }
    }

    private func subjectFilterBar(accent: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                subjectChip(title: "全部", subject: nil, accent: accent)
                ForEach(SubjectTag.allCases.filter { $0 != .other }) { subject in
                    subjectChip(title: subject.shortName, subject: subject, accent: accent)
                }
            }
            .padding(.horizontal, StudyDesign.spacingL)
            .padding(.vertical, StudyDesign.spacingS)
        }
    }

    private func subjectChip(title: String, subject: SubjectTag?, accent: Color) -> some View {
        let isSelected = workspaceStore.selectedSubjectFilter == subject
        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                workspaceStore.selectedSubjectFilter = subject
                folderPathIDs.removeAll()
            }
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.82))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? accent : StudyDesign.mutedFill(colorScheme),
                    in: Capsule(style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func gridCell(for node: DocumentNode) -> some View {
        let isFav = workspaceStore.isFavorite(node)
        let isSelected = selectedKeys.contains(node.logicalKey)
        if node.isDirectory {
            LibraryFolderTile(
                node: node,
                colorPreset: workspaceStore.itemColorPreset(for: node),
                iconSymbol: workspaceStore.itemIconSymbol(for: node),
                isFavorite: isFav,
                isSelecting: isSelecting,
                isSelected: isSelected,
                compact: isCompactWidth,
                onOpen: {
                    if isSelecting {
                        toggleSelection(for: node)
                    } else {
                        withAnimation(.snappy(duration: 0.2)) {
                            activeFilter = .documents
                            folderPathIDs.append(node.id)
                        }
                    }
                },
                onToggleFavorite: {
                    withAnimation(.snappy(duration: 0.18)) {
                        _ = workspaceStore.toggleFavorite(node)
                    }
                },
                onChangeColor: { preset in
                    workspaceStore.setItemColor(preset, for: node)
                },
                onChangeIcon: { preset in
                    workspaceStore.setFolderIcon(preset, for: node)
                },
                onEditAppearance: {
                    editingAppearanceNode = node
                }
            )
        } else {
            LibraryDocumentCard(
                node: node,
                isFavorite: isFav,
                isActiveDocument: false,
                paneBadge: nil,
                statusDot: statusDot(for: node),
                isSelecting: isSelecting,
                isSelected: isSelected,
                compact: isCompactWidth,
                onOpen: {
                    if isSelecting {
                        toggleSelection(for: node)
                    } else {
                        onOpenDocument(node, nil)
                    }
                },
                onOpenInSplit: { onOpenInSplit(node, nil) },
                onToggleFavorite: {
                    withAnimation(.snappy(duration: 0.18)) {
                        _ = workspaceStore.toggleFavorite(node)
                    }
                },
                accentColorPreset: workspaceStore.itemColorPreset(for: node),
                customIconSymbol: workspaceStore.customIconSymbol(for: node),
                onEditAppearance: {
                    editingAppearanceNode = node
                }
            )
        }
    }

    private func listCell(for node: DocumentNode) -> some View {
        LibraryListItemRow(
            node: node,
            folderColor: workspaceStore.itemColorPreset(for: node),
            folderIconSymbol: workspaceStore.itemIconSymbol(for: node),
            isFavorite: workspaceStore.isFavorite(node),
            isActiveDocument: false,
            paneBadge: nil,
            statusDot: statusDot(for: node),
            isSelecting: isSelecting,
            isSelected: selectedKeys.contains(node.logicalKey),
            onOpen: {
                if isSelecting {
                    toggleSelection(for: node)
                } else if node.isDirectory {
                    withAnimation(.snappy(duration: 0.2)) {
                        activeFilter = .documents
                        folderPathIDs.append(node.id)
                    }
                } else {
                    onOpenDocument(node, nil)
                }
            },
            onOpenInSplit: node.isDirectory ? nil : { onOpenInSplit(node, nil) },
            onToggleFavorite: {
                withAnimation(.snappy(duration: 0.18)) {
                    _ = workspaceStore.toggleFavorite(node)
                }
            },
            onEditAppearance: { editingAppearanceNode = node }
        )
    }

    private func bookmarksGridContent(accent: Color) -> some View {
        Group {
            if workspaceStore.filteredBookmarks.isEmpty {
                ContentUnavailableView(
                    "暂无错题书签",
                    systemImage: "bookmark",
                    description: Text("阅读讲义时点击顶栏书签图标，重点错题页会集中显示在这里。")
                )
                .padding(.top, 60)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 240), spacing: StudyDesign.spacingM)],
                    spacing: StudyDesign.spacingM
                ) {
                    ForEach(workspaceStore.filteredBookmarks) { item in
                        Button {
                            if let node = workspaceStore.findDocumentNode(logicalKey: item.stableKey) {
                                onOpenDocument(node, item.pageIndex)
                            } else {
                                workspaceStore.openBookmark(item)
                            }
                        } label: {
                            HStack(spacing: StudyDesign.spacingM) {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.documentTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !item.note.isEmpty {
                                        Text(item.note)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(item.pageBadge)
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(accent.opacity(0.12), in: Capsule(style: .continuous))
                            }
                            .padding(StudyDesign.spacingM)
                            .background(StudyOSGlassListRowSurface())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(StudyDesign.spacingL)
            }
        }
    }

    private func emptyLibraryPlaceholder(accent: Color) -> some View {
        ContentUnavailableView {
            Label(
                activeFilter == .favorites ? "收藏夹为空" : "暂无文稿",
                systemImage: activeFilter == .favorites ? "star" : "books.vertical"
            )
        } description: {
            Text(
                activeFilter == .favorites
                    ? "点击文件夹或文稿右上角的星标，即可快速归入收藏夹。"
                    : "点击导入讲义或挂载学习文件夹，开始手写批注。"
            )
        } actions: {
            if activeFilter == .documents {
                HStack(spacing: StudyDesign.spacingM) {
                    Button("导入文件", action: onShowFileImporter)
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                    Button("挂载文件夹", action: onShowFolderImporter)
                        .buttonStyle(.bordered)
                    Button("设置", action: onShowSettings)
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(.top, 56)
    }

    private func multiSelectFooterBar(accent: Color) -> some View {
        HStack(spacing: StudyDesign.spacingM) {
            Text("已选 \(selectedKeys.count) 项")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            Button {
                workspaceStore.setFavorite(true, for: selectedKeys)
                selectedKeys.removeAll()
                isSelecting = false
            } label: {
                Label("星标收藏", systemImage: "star.fill")
                    .font(.caption.weight(.semibold))
            }
            .disabled(selectedKeys.isEmpty)

            Button {
                workspaceStore.setFavorite(false, for: selectedKeys)
                selectedKeys.removeAll()
                isSelecting = false
            } label: {
                Label("取消星标", systemImage: "star.slash")
                    .font(.caption.weight(.medium))
            }
            .disabled(selectedKeys.isEmpty)

            Button("完成") {
                selectedKeys.removeAll()
                isSelecting = false
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(accent)
        }
        .padding(.horizontal, StudyDesign.spacingL)
        .padding(.vertical, 10)
        .background(StudyDesign.elevatedSurface(colorScheme))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
    }

    private func toggleSelection(for node: DocumentNode) {
        if selectedKeys.contains(node.logicalKey) {
            selectedKeys.remove(node.logicalKey)
        } else {
            selectedKeys.insert(node.logicalKey)
        }
    }

    private func statusDot(for node: DocumentNode) -> StudyStatusDot.State? {
        guard !node.isDirectory else { return nil }
        let normPath = node.relativePath.precomposedStringWithCanonicalMapping
        if googleDriveSync.uploadingDocumentPaths.contains(normPath) { return .syncing }
        if offlineQueue.entriesByPath[normPath] != nil { return .pending }
        if node.isRecentlyUpdated { return .updated }
        return nil
    }
}

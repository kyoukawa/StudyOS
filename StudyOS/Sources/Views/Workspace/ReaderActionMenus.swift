import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - One-Tap AI Locator & Streamlined More Menu

struct AILocatorMenuButton: View {
    let onCopyReference: () -> Void
    let onCopyImage: () -> Void
    let onShowInteractiveCard: () -> Void
    let onShare: () -> Void
    var onExportVectorPDF: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Menu {
            Button(action: onCopyReference) {
                Label("复制页码定位", systemImage: "doc.on.clipboard")
            }
            Button(action: onCopyImage) {
                Label("复制带批注页图", systemImage: "photo.on.rectangle")
            }
            Button(action: onShowInteractiveCard) {
                Label("交互卡片", systemImage: "rectangle.on.rectangle.angled")
            }
            if let onExportVectorPDF {
                Button(action: onExportVectorPDF) {
                    Label("导出矢量批注 PDF", systemImage: "doc.richtext")
                }
            }
            Divider()
            Button(action: onShare) {
                Label("系统分享", systemImage: "square.and.arrow.up")
            }
        } label: {
            Image(systemName: "sparkles")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(StudyDesign.accent(colorScheme))
                .frame(width: 34, height: 34)
                .background(StudyDesign.mutedFill(colorScheme), in: Circle())
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        } primaryAction: {
            onCopyReference()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("复制当前页定位并同步笔迹")
        .help("单击复制页码定位并同步笔迹，长按复制页图或打开交互卡片")
    }
}

struct MoreMenuButton: View {
    let doc: DocumentNode
    let isBookmarked: Bool
    let isFocusActive: Bool
    let activeAuxiliaryMode: WorkspaceInspectorMode
    let showPairedTeXSource: Bool
    let pencilOnly: Bool
    let isContinuousScroll: Bool

    let onToggleBookmark: () -> Void
    let onStartFocus25: () -> Void
    let onStopFocus: () -> Void
    let onHideChrome: () -> Void
    let onToggleAuxiliary: (WorkspaceInspectorMode) -> Void
    let onToggleTeX: () -> Void
    let onToggleScrollMode: () -> Void
    let onTogglePencilOnly: () -> Void
    let onShowShiftPopover: () -> Void
    let onClearPage: () -> Void
    let onManualSync: () -> Void
    let onShowSettings: () -> Void
    var canRestoreClearedPage: Bool = false
    var onRestoreClearedPage: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Menu {
            Button(action: onToggleBookmark) {
                Label(
                    isBookmarked ? "取消收藏本页" : "收藏本页",
                    systemImage: isBookmarked ? "bookmark.slash" : "bookmark"
                )
            }

            if isFocusActive {
                Button(action: onStopFocus) {
                    Label("结束灵动岛专注", systemImage: "timer.circle.fill")
                }
            } else {
                Button(action: onStartFocus25) {
                    Label("25m 专注 · 灵动岛", systemImage: "timer")
                }
            }

            Button(action: onHideChrome) {
                Label("专注全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            if doc.kind == .pdf {
                Button {
                    onToggleAuxiliary(.companion)
                } label: {
                    Label(
                        activeAuxiliaryMode == .companion ? "收起交互学案" : "交互学案",
                        systemImage: "book.pages"
                    )
                }

                Button {
                    onToggleAuxiliary(.scratchpad)
                } label: {
                    Label(
                        activeAuxiliaryMode == .scratchpad ? "收起演算草稿" : "演算草稿",
                        systemImage: "square.and.pencil"
                    )
                }
            }

            Button {
                onToggleAuxiliary(.copilot)
            } label: {
                Label(
                    activeAuxiliaryMode == .copilot ? "收起 AI 助教" : "AI 助教",
                    systemImage: "bubble.left.and.text.bubble.right"
                )
            }

            if doc.hasPairedTeX {
                Button(action: onToggleTeX) {
                    Label(
                        showPairedTeXSource ? "返回 PDF 阅读" : "查看 .tex 源码",
                        systemImage: showPairedTeXSource ? "doc.richtext" : "curlybraces"
                    )
                }
            }

            if doc.kind == .pdf {
                Divider()

                Button(action: onToggleScrollMode) {
                    Label(
                        isContinuousScroll ? "单页翻页" : "连续滚动",
                        systemImage: isContinuousScroll ? "book.pages" : "arrow.up.and.down.text.horizontal"
                    )
                }

                Button(action: onTogglePencilOnly) {
                    Label(
                        pencilOnly ? "手指 + Pencil 书写" : "仅 Pencil 书写",
                        systemImage: pencilOnly ? "hand.draw" : "pencil.tip"
                    )
                }

                Button(action: onShowShiftPopover) {
                    Label("批注页码平移", systemImage: "arrow.left.arrow.right")
                }

                Button(role: .destructive, action: onClearPage) {
                    Label("清空本页批注", systemImage: "trash")
                }

                if canRestoreClearedPage, let onRestoreClearedPage {
                    Button(action: onRestoreClearedPage) {
                        Label("恢复刚清空的批注", systemImage: "arrow.uturn.backward.circle")
                    }
                }
            }

            Divider()

            Button(action: onManualSync) {
                Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
            }

            Button(action: onShowSettings) {
                Label("设置", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(StudyDesign.mutedFill(colorScheme), in: Circle())
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多操作")
        .help("更多操作")
    }
}

// MARK: - Popovers & Sheets

struct ShiftPagesPopover: View {
    @Environment(\.colorScheme) private var colorScheme
    let onShift: (Int) -> Void

    var body: some View {
        VStack(spacing: StudyDesign.spacingM) {
            VStack(spacing: StudyDesign.spacingXS) {
                Text("微调批注页码")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("当讲义插入或删除封面页后，整体平移已保存的手写批注。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
            }

            HStack(spacing: StudyDesign.spacingM) {
                Button {
                    onShift(-1)
                } label: {
                    Label("前移 -1 页", systemImage: "arrow.left")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, StudyDesign.spacingM)
                        .frame(minHeight: StudyDesign.minTapTarget)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(StudyDesign.accent(colorScheme))

                Button {
                    onShift(1)
                } label: {
                    Label("后移 +1 页", systemImage: "arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, StudyDesign.spacingM)
                        .frame(minHeight: StudyDesign.minTapTarget)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(StudyDesign.accent(colorScheme))
            }
        }
        .padding(StudyDesign.spacingL)
        .background(StudyDesign.elevatedSurface(colorScheme))
    }
}

struct BookmarkNoteSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: BookmarkItem
    @Binding var noteText: String
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("收藏位置") {
                    LabeledContent("文档", value: item.documentTitle)
                    LabeledContent("页码 / 类型", value: item.pageBadge)
                    LabeledContent("科目", value: item.subject.shortName)
                }
                .listRowBackground(StudyOSGlassListRowSurface())

                Section("备注 / 标签") {
                    TextField("例如：二轮必刷 · 受力分析漏画摩擦力", text: $noteText, axis: .vertical)
                        .lineLimit(2...5)
                        .frame(minHeight: StudyDesign.minTapTarget)
                }
                .listRowBackground(StudyOSGlassListRowSurface())
            }
            .listStyle(.insetGrouped)
            .listRowSeparatorTint(StudyDesign.hairline(colorScheme))
            .studyOSGlassSheetStyle()
            .navigationTitle("书签备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: onSave)
                        .fontWeight(.semibold)
                        .tint(StudyDesign.accent(colorScheme))
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                }
            }
        }
    }
}

// MARK: - Document Pickers

struct FolderDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void
        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick; self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first { onPick(first) } else { onCancel() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onCancel() }
    }
}

struct FileDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    static var supportedContentTypes: [UTType] {
        let candidates: [UTType?] = [
            .pdf, .html,
            UTType("net.daringfireball.markdown"),
            UTType(filenameExtension: "md"),
            UTType(filenameExtension: "markdown"),
            UTType("org.tug.tex"),
            UTType(filenameExtension: "tex"),
            .plainText
        ]
        var seen = Set<String>()
        return candidates.compactMap { $0 }.filter { seen.insert($0.identifier).inserted }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.supportedContentTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void
        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick; self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first { onPick(first) } else { onCancel() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onCancel() }
    }
}

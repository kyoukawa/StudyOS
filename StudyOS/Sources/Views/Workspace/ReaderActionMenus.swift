import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Gemini & More Toolbar Menus

struct GeminiMenuButton: View {
    let doc: DocumentNode
    let syncState: StudyStatusDot.State
    let onCopyReference: (String?, Bool) -> Void
    let onCopyImage: () -> Void
    let onCopyTeXSection: () -> Void
    let onShare: () -> Void
    let onCopyPromptTemplate: () -> Void
    let onCopyText: () -> Void
    let onCopyIUIPrompt: () -> Void
    let onShowInteractiveCard: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Menu {
            geminiMenuItems(
                doc: doc,
                onCopyReference: onCopyReference,
                onCopyImage: onCopyImage,
                onCopyTeXSection: onCopyTeXSection,
                onShare: onShare,
                onCopyPromptTemplate: onCopyPromptTemplate,
                onCopyText: onCopyText,
                onCopyIUIPrompt: onCopyIUIPrompt,
                onShowInteractiveCard: onShowInteractiveCard
            )
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(StudyDesign.accent(colorScheme))
                    .frame(width: 36, height: 36)
                    .background(StudyDesign.mutedFill(colorScheme), in: Circle())
                StudyStatusDot(state: syncState, size: 6)
                    .offset(x: -4, y: 4)
            }
            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        } primaryAction: {
            onCopyReference(nil, false)
        }
        .accessibilityLabel("AI 桥接与复制当前页定位")
        .help("发给 Gemini（单击复制当前文件相对路径与页码）")
    }
}

@ViewBuilder
private func geminiMenuItems(
    doc: DocumentNode,
    onCopyReference: @escaping (String?, Bool) -> Void,
    onCopyImage: @escaping () -> Void,
    onCopyTeXSection: @escaping () -> Void,
    onShare: @escaping () -> Void,
    onCopyPromptTemplate: @escaping () -> Void,
    onCopyText: @escaping () -> Void,
    onCopyIUIPrompt: @escaping () -> Void,
    onShowInteractiveCard: @escaping () -> Void
) -> some View {
    Button { onCopyReference(nil, false) } label: {
        Label("复制当前页定位（路径 + 页码）", systemImage: "doc.on.clipboard")
    }

    if doc.kind == .pdf {
        Button { onCopyReference("批改这页", false) } label: {
            Label("批改这页", systemImage: "checkmark.circle")
        }
        Button { onCopyReference("讲思路", false) } label: {
            Label("讲思路", systemImage: "lightbulb")
        }
        Button { onCopyReference("出变式", false) } label: {
            Label("出变式", systemImage: "arrow.triangle.branch")
        }
        Button { onCopyReference(nil, true) } label: {
            Label("引用连续页（上页 + 本页）", systemImage: "doc.on.doc.fill")
        }
        Divider()
    }

    Button(action: onCopyImage) {
        Label("复制当前页图（含批注）", systemImage: "doc.on.doc")
    }

    if doc.hasPairedTeX || doc.kind == .latex {
        Button(action: onCopyTeXSection) {
            Label("复制当前章节 .tex 源码", systemImage: "curlybraces")
        }
    }

    Button(action: onShare) {
        Label("分享到 Gemini / 其他 App", systemImage: "square.and.arrow.up")
    }

    Divider()

    Button(action: onCopyPromptTemplate) {
        Label("复制提问模板", systemImage: "text.quote")
    }
    Button(action: onCopyText) {
        Label("复制当前页文字", systemImage: "doc.plaintext")
    }

    Divider()

    Button(action: onCopyIUIPrompt) {
        Label("复制 IUI 讲解 Prompt", systemImage: "sparkles.rectangle.stack")
    }
    Button(action: onShowInteractiveCard) {
        Label("粘贴并渲染交互卡片", systemImage: "rectangle.on.rectangle.angled")
    }
}

struct MoreMenuButton: View {
    let doc: DocumentNode
    let showPairedTeXSource: Bool
    let hasTeXOutline: Bool
    let pencilOnly: Bool
    let isContinuousScroll: Bool
    let lastSyncTimestamp: Date?
    let onToggleTeX: () -> Void
    let onShowNavigator: () -> Void
    let onOpenScratchPage: () -> Void
    let onTogglePencilOnly: () -> Void
    let onToggleScrollMode: () -> Void
    let onZoomToFit: () -> Void
    let onShowShiftPopover: () -> Void
    let onClearPage: () -> Void
    let onHideChrome: () -> Void
    let onManualSync: () -> Void
    let onShowSettings: () -> Void
    let onCopyReference: (String?, Bool) -> Void
    let onCopyImage: () -> Void
    let onCopyTeXSection: () -> Void
    let onShare: () -> Void
    let onCopyPromptTemplate: () -> Void
    let onCopyText: () -> Void
    let onCopyIUIPrompt: () -> Void
    let onShowInteractiveCard: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Menu {
            Menu {
                geminiMenuItems(
                    doc: doc,
                    onCopyReference: onCopyReference,
                    onCopyImage: onCopyImage,
                    onCopyTeXSection: onCopyTeXSection,
                    onShare: onShare,
                    onCopyPromptTemplate: onCopyPromptTemplate,
                    onCopyText: onCopyText,
                    onCopyIUIPrompt: onCopyIUIPrompt,
                    onShowInteractiveCard: onShowInteractiveCard
                )
            } label: {
                Label("Gemini / 分享", systemImage: "sparkles")
            }

            if doc.hasPairedTeX {
                Button(action: onToggleTeX) {
                    Label(
                        showPairedTeXSource ? "切回 PDF 阅读" : "查看配对 .tex 源码",
                        systemImage: showPairedTeXSource ? "doc.richtext" : "curlybraces"
                    )
                }
            }

            if doc.kind == .pdf || hasTeXOutline {
                Button(action: onShowNavigator) {
                    Label("目录与缩略图", systemImage: "list.bullet.indent")
                }
            }

            if doc.kind == .pdf {
                Divider()
                Button(action: onTogglePencilOnly) {
                    Label(
                        pencilOnly ? "切换手指 + Pencil 书写" : "切换仅 Pencil 书写",
                        systemImage: pencilOnly ? "hand.draw" : "pencil.tip"
                    )
                }
                Button(action: onToggleScrollMode) {
                    Label(
                        isContinuousScroll ? "切换单页翻页" : "切换连续滚动",
                        systemImage: isContinuousScroll ? "book.pages" : "arrow.up.and.down.text.horizontal"
                    )
                }
                Button(action: onZoomToFit) {
                    Label("适应屏幕宽度", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Button(action: onOpenScratchPage) {
                    Label("插入点阵草稿页", systemImage: "note.text.badge.plus")
                }
                Button(action: onShowShiftPopover) {
                    Label("微调批注页码（±1页）", systemImage: "arrow.left.arrow.right")
                }
                Button(role: .destructive, action: onClearPage) {
                    Label("清空本页批注", systemImage: "trash")
                }
            }

            Divider()

            Button(action: onHideChrome) {
                Label("专注纯纸模式", systemImage: "arrow.up.left.and.arrow.down.right.and.arrow.up.right.and.arrow.down.left")
            }

            Button(action: onManualSync) {
                if let syncDate = lastSyncTimestamp {
                    Label("立即同步（\(syncDate.formatted(date: .omitted, time: .shortened))）", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                }
            }

            Button(action: onShowSettings) {
                Label("设置", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(StudyDesign.mutedFill(colorScheme), in: Circle())
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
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

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Gemini & More Toolbar Menus

struct GeminiMenuButton: View {
    let doc: DocumentNode
    let isUploading: Bool
    let isPending: Bool
    let onCopyReference: (String?, Bool) -> Void
    let onCopyImage: () -> Void
    let onCopyTeXSection: () -> Void
    let onShare: () -> Void
    let onCopyPromptTemplate: () -> Void
    let onCopyText: () -> Void
    let onCopyIUIPrompt: () -> Void
    let onShowInteractiveCard: () -> Void

    var body: some View {
        Menu {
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
        } label: {
            let dotColor: Color = isUploading
                ? Color(red: 0x4E / 255.0, green: 0x67 / 255.0, blue: 0x7D / 255.0)
                : (isPending ? Color.orange.opacity(0.85) : Color.green.opacity(0.75))
            ZStack(alignment: .topTrailing) {
                Image(systemName: "sparkles").padding(4)
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .offset(x: 2, y: 1)
                    .accessibilityLabel(isUploading ? "上传中" : (isPending ? "待补传" : "已同步"))
            }
        } primaryAction: {
            onCopyReference(nil, false)
        }
        .help("发给 Gemini（单击复制当前文件相对路径与页码）")
    }
}

struct MoreMenuButton: View {
    let doc: DocumentNode
    let showPairedTeXSource: Bool
    let hasTeXOutline: Bool
    let showToolPicker: Bool
    let pencilOnly: Bool
    let lastSyncTimestamp: Date?
    let onToggleTeX: () -> Void
    let onShowOutline: () -> Void
    let onOpenScratchPage: () -> Void
    let onToggleToolPicker: () -> Void
    let onTogglePencilOnly: () -> Void
    let onShowShiftPopover: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onClearPage: () -> Void
    let onHideChrome: () -> Void
    let onRescan: () -> Void

    var body: some View {
        Menu {
            if doc.hasPairedTeX {
                Button(action: onToggleTeX) {
                    Label(showPairedTeXSource ? "切回 PDF 阅读" : "查看配对 .tex 源码", systemImage: showPairedTeXSource ? "doc.richtext" : "curlybraces")
                }
            }
            if doc.kind == .pdf || hasTeXOutline {
                Button(action: onShowOutline) {
                    Label("目录", systemImage: "list.bullet.indent")
                }
            }
            if doc.kind == .pdf {
                Divider()
                Button(action: onOpenScratchPage) {
                    Label("插入点阵草稿页", systemImage: "note.text.badge.plus")
                }
                Button(action: onToggleToolPicker) {
                    Label(showToolPicker ? "隐藏 Pencil 工具盘" : "显示 Pencil 工具盘", systemImage: "pencil.tip.crop.circle")
                }
                Button(action: onTogglePencilOnly) {
                    Label(pencilOnly ? "切换手指+Pencil 书写" : "切换仅 Pencil 书写", systemImage: pencilOnly ? "hand.draw" : "pencil.tip")
                }
                Button(action: onShowShiftPopover) {
                    Label("微调批注页码（±1页）", systemImage: "arrow.left.arrow.right")
                }
                Button(action: onUndo) {
                    Label("撤销上一笔", systemImage: "arrow.uturn.backward")
                }
                Button(action: onRedo) {
                    Label("重做上一笔", systemImage: "arrow.uturn.forward")
                }
                Button(role: .destructive, action: onClearPage) {
                    Label("清空本页批注", systemImage: "trash")
                }
            }
            Divider()
            Button(action: onHideChrome) {
                Label("纯纸全屏模式", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            if let syncDate = lastSyncTimestamp {
                Button(action: onRescan) {
                    Label("刷新同步（\(syncDate.formatted(date: .omitted, time: .shortened))）", systemImage: "arrow.clockwise")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .help("更多操作")
    }
}

// MARK: - Popovers & Sheets

struct ShiftPagesPopover: View {
    let onShift: (Int) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("微调批注页码").font(.headline)
            HStack(spacing: 12) {
                Button("前移 -1 页") { onShift(-1) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                Button("后移 +1 页") { onShift(1) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
            }
        }
        .padding(16)
    }
}

struct BookmarkNoteSheet: View {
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
                }
                .listRowBackground(StudyOSGlassListRowSurface())
            }
            .listStyle(.insetGrouped)
            .listRowSeparatorTint(Color.primary.opacity(0.08))
            .studyOSGlassSheetStyle()
            .navigationTitle("书签备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: onSave) }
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

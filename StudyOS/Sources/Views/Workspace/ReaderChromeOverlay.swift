import SwiftUI
import UIKit

/// Floating Liquid Glass chrome (pure-paper compact top bar, ink preset capsule,
/// unified ReadOS inspector toggle pills, page-turn HUD, sync HUD, and toast).
struct ReaderChromeOverlay: View {
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @EnvironmentObject private var googleDriveSync: GoogleDriveSyncService
    @ObservedObject private var offlineQueue = OfflineUploadQueue.shared
    @ObservedObject var pdfController: PDFReaderController

    @Binding var isSidebarPresented: Bool
    @Binding var isChromeHidden: Bool
    @Binding var inspectorMode: WorkspaceInspectorMode
    let showThumbnailBar: Bool
    let showPairedTeXSource: Bool
    let toastMessage: String?

    let onShowOutline: () -> Void
    let onCopyReference: (DocumentNode, String?, Bool) -> Void
    let onCopyImage: () -> Void
    let onCopyTeXSection: () -> Void
    let onShare: () -> Void
    let onCopyPromptTemplate: () -> Void
    let onCopyText: () -> Void
    let onCopyIUIPrompt: () -> Void
    let onShowInteractiveCard: () -> Void
    let onShowToast: (String) -> Void

    private static let inkPresets: [(name: String, uiColor: UIColor, isHighlighter: Bool)] = [
        ("黑笔", .label, false),
        ("红笔", .systemRed, false),
        ("蓝笔", .systemBlue, false),
        ("灰笔", .systemGray, false),
        ("荧光黄", UIColor.systemYellow.withAlphaComponent(0.55), true)
    ]

    private var showPageTurnHUD: Bool {
        !isChromeHidden
            && workspaceStore.selectedDocument?.kind == .pdf
            && !showPairedTeXSource
            && workspaceStore.activeContext.totalPages > 0
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isChromeHidden {
                compactTopBar
            }

            if showPageTurnHUD {
                pageTurnHUD
            }

            if googleDriveSync.errorMessage != nil || (googleDriveSync.isManualSyncActive && (googleDriveSync.isSyncing || googleDriveSync.statusMessage != nil)) {
                VStack {
                    StudyOSSyncHUD(
                        isSyncing: googleDriveSync.isSyncing,
                        message: googleDriveSync.errorMessage ?? googleDriveSync.statusMessage ?? "正在同步…",
                        isError: googleDriveSync.errorMessage != nil,
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                googleDriveSync.statusMessage = nil
                                googleDriveSync.errorMessage = nil
                            }
                        }
                    )
                    .padding(.top, isChromeHidden ? 62 : 10)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let toastMessage {
                Text(toastMessage)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .studyOSGlassCapsule(prominent: true)
                    .padding(.bottom, showPageTurnHUD ? (showThumbnailBar ? 96 : 68) : 20)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
    }

    private var compactTopBar: some View {
        VStack {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                            isSidebarPresented.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.left").font(.callout.weight(.medium)).frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("展开或收起侧边栏")

                    if let doc = workspaceStore.selectedDocument {
                        let normPath = doc.relativePath.precomposedStringWithCanonicalMapping
                        GeminiMenuButton(
                            doc: doc,
                            isUploading: googleDriveSync.uploadingDocumentPaths.contains(normPath),
                            isPending: offlineQueue.entriesByPath[normPath] != nil,
                            onCopyReference: { intent, includePrev in onCopyReference(doc, intent, includePrev) },
                            onCopyImage: onCopyImage,
                            onCopyTeXSection: onCopyTeXSection,
                            onShare: onShare,
                            onCopyPromptTemplate: onCopyPromptTemplate,
                            onCopyText: onCopyText,
                            onCopyIUIPrompt: onCopyIUIPrompt,
                            onShowInteractiveCard: onShowInteractiveCard
                        )
                        .font(.callout.weight(.medium))
                        .frame(width: 34, height: 34)
                    }

                    if workspaceStore.selectedDocument?.kind == .pdf {
                        Button(action: onShowOutline) {
                            Image(systemName: "list.bullet").font(.callout.weight(.medium)).frame(width: 34, height: 34)
                        }
                        .accessibilityLabel("打开目录")

                        Divider().frame(height: 16)
                        inkPresetBar
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .studyOSGlassCapsule(prominent: true)

                Spacer(minLength: 8)

                if workspaceStore.selectedDocument?.kind == .pdf {
                    inspectorQuickPill
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isChromeHidden = false }
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary.opacity(0.9))
                        .frame(width: 36, height: 36)
                        .studyOSGlassCapsule()
                }
                .accessibilityLabel("显示工具栏")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            Spacer()
        }
    }

    private var inspectorQuickPill: some View {
        HStack(spacing: 2) {
            ForEach([WorkspaceInspectorMode.companion, .scratchpad, .copilot]) { mode in
                let isActive = inspectorMode == mode
                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        inspectorMode = isActive ? .none : mode
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.systemImage).font(.caption.weight(.semibold))
                        Text(mode.title).font(.caption.weight(.medium))
                    }
                    .foregroundStyle(isActive ? Color.white : Color.primary.opacity(0.84))
                    .padding(.horizontal, 9)
                    .frame(height: 30)
                    .background(isActive ? Color.accentColor : Color.clear, in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换\(mode.title)面板")
            }
        }
        .padding(3)
        .studyOSGlassCapsule(prominent: true)
    }

    private var inkPresetBar: some View {
        HStack(spacing: 5) {
            ForEach(Self.inkPresets, id: \.name) { preset in
                Button {
                    pdfController.selectPresetTool(color: preset.uiColor, isHighlighter: preset.isHighlighter)
                    onShowToast("已切换：\(preset.name)")
                } label: {
                    Circle()
                        .fill(Color(uiColor: preset.uiColor))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.75))
                        .frame(width: 24, height: 24)
                }
                .accessibilityLabel(preset.name)
            }

            Divider().frame(height: 14)

            ForEach([(0, "细"), (1, "中")], id: \.0) { tier, label in
                let isSelected = pdfController.selectedWidthTier == tier && !pdfController.isEraserActive && !pdfController.isLassoActive
                Button {
                    pdfController.setPenWidthTier(tier)
                } label: {
                    Text(label)
                        .font(.caption2.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(width: 22, height: 22)
                        .background(isSelected ? Color.primary.opacity(0.11) : Color.clear, in: Circle())
                }
                .accessibilityLabel("笔宽\(label)")
            }

            Button { pdfController.toggleLasso() } label: {
                Image(systemName: "lasso")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pdfController.isLassoActive ? Color.accentColor : .secondary)
                    .frame(width: 26, height: 26)
                    .background(pdfController.isLassoActive ? Color.accentColor.opacity(0.14) : Color.clear, in: Circle())
            }
            .accessibilityLabel(pdfController.isLassoActive ? "切回画笔" : "套索工具")

            Menu {
                Button {
                    pdfController.setEraserMode(.vector)
                    if !pdfController.isEraserActive { pdfController.toggleEraser() }
                } label: {
                    Label("整笔擦", systemImage: pdfController.eraserMode == .vector ? "checkmark" : "eraser")
                }
                Button {
                    pdfController.setEraserMode(.bitmap)
                    if !pdfController.isEraserActive { pdfController.toggleEraser() }
                } label: {
                    Label("局部像素擦", systemImage: pdfController.eraserMode == .bitmap ? "checkmark" : "eraser.line.dashed")
                }
            } label: {
                Image(systemName: pdfController.isEraserActive ? "eraser.fill" : "eraser")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pdfController.isEraserActive ? Color.accentColor : .secondary)
                    .frame(width: 26, height: 26)
                    .background(pdfController.isEraserActive ? Color.accentColor.opacity(0.14) : Color.clear, in: Circle())
            } primaryAction: {
                pdfController.toggleEraser()
            }
            .accessibilityLabel(pdfController.isEraserActive ? "切回画笔（长按切换擦除模式）" : "切换橡皮（长按切换整笔/局部）")
        }
    }

    @ViewBuilder
    private var pageTurnHUD: some View {
        let pageIndex = workspaceStore.activeContext.pageIndex
        let totalPages = workspaceStore.activeContext.totalPages
        if showThumbnailBar {
            HStack(spacing: 10) {
                NativePDFThumbnailBar(pdfView: pdfController.pdfView, documentToken: pdfController.documentToken)
                    .frame(height: 68)
                Text("\(pageIndex + 1) / \(totalPages)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .padding(.trailing, 8)
            }
            .padding(.horizontal, 6)
            .studyOSGlassCard(cornerRadius: 16, prominent: true)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            HStack(spacing: 12) {
                Button { pdfController.goToPreviousPage() } label: {
                    Image(systemName: "chevron.left").frame(width: 30, height: 30)
                }
                .disabled(pageIndex <= 0)

                Text("\(pageIndex + 1) / \(totalPages)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.primary)

                Button { pdfController.goToNextPage() } label: {
                    Image(systemName: "chevron.right").frame(width: 30, height: 30)
                }
                .disabled(pageIndex >= totalPages - 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .studyOSGlassCapsule(prominent: true)
            .padding(.bottom, 16)
            .transition(.opacity)
        }
    }
}

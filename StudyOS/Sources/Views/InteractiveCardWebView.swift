import SwiftUI
import UIKit
import WebKit

struct InteractiveCardWebView: View {
    let markup: String
    var streaming: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var renderError: String?

    private var themeName: String {
        colorScheme == .dark ? "noir" : "paper"
    }

    private var indexURL: URL? {
        Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WebRuntime")
            ?? Bundle.main.url(forResource: "index", withExtension: "html")
    }

    var body: some View {
        if let indexURL {
            ZStack(alignment: .top) {
                InteractiveCardWKWebView(
                    indexURL: indexURL,
                    markup: markup,
                    theme: themeName,
                    streaming: streaming,
                    onError: { message in
                        renderError = message
                    }
                )

                if let renderError {
                    HStack(alignment: .center, spacing: StudyDesign.spacingS) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(StudyDesign.warning)
                        Text(renderError)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        StudyIconButton(
                            systemImage: "xmark",
                            accessibilityLabel: "关闭渲染提示",
                            size: 28
                        ) {
                            self.renderError = nil
                        }
                    }
                    .padding(.leading, StudyDesign.spacingM)
                    .padding(.trailing, StudyDesign.spacingXS)
                    .padding(.vertical, StudyDesign.spacingXS)
                    .studyOSGlassCard(cornerRadius: StudyDesign.cardRadius, tint: StudyDesign.warning)
                    .padding(StudyDesign.spacingM)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: renderError)
        } else {
            VStack(spacing: StudyDesign.spacingM) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(StudyDesign.warning)
                Text("无法加载交互卡片引擎")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("缺少离线资源 WebRuntime/index.html")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(StudyDesign.spacingXL)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(StudyDesign.paperSurface(colorScheme))
        }
    }
}

private struct InteractiveCardWKWebView: UIViewRepresentable {
    let indexURL: URL
    let markup: String
    let theme: String
    let streaming: Bool
    let onError: (String?) -> Void

    private var webRuntimeDir: URL {
        indexURL.deletingLastPathComponent()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(webRuntimeDir: webRuntimeDir, onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground

        context.coordinator.storePending(markup: markup, theme: theme, streaming: streaming)
        webView.loadFileURL(indexURL, allowingReadAccessTo: webRuntimeDir)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onError = onError
        context.coordinator.webRuntimeDir = webRuntimeDir
        context.coordinator.storePending(markup: markup, theme: theme, streaming: streaming)
        if context.coordinator.isLoaded {
            context.coordinator.renderIfNeeded(in: webView)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var isLoaded: Bool = false
        var lastRenderedMarkup: String?
        var lastRenderedTheme: String?
        var lastRenderedStreaming: Bool?
        var webRuntimeDir: URL
        var onError: (String?) -> Void

        private var pendingMarkup: String = ""
        private var pendingTheme: String = "paper"
        private var pendingStreaming: Bool = false

        init(webRuntimeDir: URL, onError: @escaping (String?) -> Void) {
            self.webRuntimeDir = webRuntimeDir
            self.onError = onError
        }

        func storePending(markup: String, theme: String, streaming: Bool) {
            pendingMarkup = markup
            pendingTheme = theme
            pendingStreaming = streaming
        }

        func renderIfNeeded(in webView: WKWebView, force: Bool = false) {
            if !force,
               lastRenderedMarkup == pendingMarkup,
               lastRenderedTheme == pendingTheme,
               lastRenderedStreaming == pendingStreaming {
                return
            }

            let targetMarkup = pendingMarkup
            let targetTheme = pendingTheme == "noir" ? "noir" : "paper"
            let targetStreaming = pendingStreaming

            guard let jsonData = try? JSONEncoder().encode(targetMarkup),
                  let encodedMarkup = String(data: jsonData, encoding: .utf8) else {
                reportError("无法序列化交互卡片内容")
                return
            }

            lastRenderedMarkup = targetMarkup
            lastRenderedTheme = targetTheme
            lastRenderedStreaming = targetStreaming

            let script = "window.__studyosRenderIUI(\(encodedMarkup), \"\(targetTheme)\", \(targetStreaming ? "true" : "false"))"
            webView.evaluateJavaScript(script) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let error {
                        self.onError("渲染失败：\(error.localizedDescription)")
                    } else if let ok = result as? Bool, !ok {
                        self.onError("渲染引擎返回异常，请检查 IUI 标记格式")
                    } else {
                        self.onError(nil)
                    }
                }
            }
        }

        private func reportError(_ message: String?) {
            DispatchQueue.main.async { [weak self] in
                self?.onError(message)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }

            if url.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }

            if url.isFileURL {
                let basePath = webRuntimeDir.standardizedFileURL.path
                let targetPath = url.standardizedFileURL.path
                let allowedPrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
                if targetPath == basePath || targetPath.hasPrefix(allowedPrefix) {
                    decisionHandler(.allow)
                    return
                }
            }

            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            renderIfNeeded(in: webView, force: true)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportError("页面加载失败：\(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            reportError("资源加载失败：\(error.localizedDescription)")
        }
    }
}

struct InteractiveCardSheet: View {
    let documentTitle: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var markupText: String = ""
    @State private var showRawMarkup: Bool = false
    @State private var statusMessage: String?
    @State private var statusState: StudyStatusDot.State = .idle

    private var hasContent: Bool {
        !markupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let statusMessage {
                    HStack(spacing: StudyDesign.spacingS) {
                        StudyStatusDot(state: statusState, size: 7)
                        Text(statusMessage)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: StudyDesign.spacingS)
                        StudyIconButton(
                            systemImage: "xmark",
                            accessibilityLabel: "关闭提示",
                            size: 28
                        ) {
                            self.statusMessage = nil
                        }
                    }
                    .padding(.leading, StudyDesign.spacingM)
                    .padding(.trailing, StudyDesign.spacingXS)
                    .studyOSGlassCapsule(tint: statusTintColor)
                    .padding(.horizontal, StudyDesign.spacingM)
                    .padding(.vertical, StudyDesign.spacingS)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if showRawMarkup {
                    TextEditor(text: $markupText)
                        .font(.system(.footnote, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(StudyDesign.spacingM)
                        .background(StudyDesign.paperSurface(colorScheme))
                        .clipShape(RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                                .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                        )
                        .padding(StudyDesign.spacingM)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if hasContent {
                    InteractiveCardWebView(markup: markupText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    emptyStateView
                }
            }
            .animation(.easeInOut(duration: 0.2), value: statusMessage)
            .background(StudyDesign.paperSurface(colorScheme))
            .navigationTitle("交互卡片 · \(documentTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .studyOSGlassSheetStyle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    StudyIconButton(
                        systemImage: showRawMarkup ? "rectangle.on.rectangle.angled" : "chevron.left.forwardslash.chevron.right",
                        isActive: showRawMarkup,
                        accessibilityLabel: showRawMarkup ? "预览卡片" : "查看源码",
                        size: 32
                    ) {
                        showRawMarkup.toggle()
                    }

                    StudyIconButton(
                        systemImage: "doc.on.clipboard",
                        accessibilityLabel: "从剪贴板粘贴",
                        size: 32
                    ) {
                        pasteFromClipboard()
                    }

                    StudyIconButton(
                        systemImage: "square.and.arrow.down",
                        accessibilityLabel: "保存交互卡片",
                        size: 32
                    ) {
                        saveCardToDocuments()
                    }
                    .disabled(!hasContent)
                    .opacity(hasContent ? 1.0 : 0.35)
                }
            }
            .onAppear {
                if let raw = UIPasteboard.general.string {
                    let sanitized = GeminiBridge.sanitizeIUIMarkup(raw)
                    if !sanitized.isEmpty {
                        markupText = sanitized
                    }
                }
            }
        }
    }

    private var statusTintColor: Color {
        switch statusState {
        case .error: return StudyDesign.danger
        case .pending: return StudyDesign.warning
        case .updated: return StudyDesign.success
        case .syncing, .idle: return StudyDesign.accent(colorScheme)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: StudyDesign.spacingL) {
            ZStack {
                RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                    .fill(StudyDesign.mutedFill(colorScheme))
                    .frame(width: 64, height: 64)
                    .overlay(
                        RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                            .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                    )
                Image(systemName: "rectangle.on.rectangle.angled")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(StudyDesign.accent(colorScheme))
            }

            VStack(spacing: StudyDesign.spacingS) {
                Text("暂无交互卡片内容")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("先用「复制 IUI 讲解 Prompt」让 AI 生成交互卡片，再点「从剪贴板粘贴」或切换到源码视图输入。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, StudyDesign.spacingXL)
            }

            HStack(spacing: StudyDesign.spacingM) {
                Button {
                    pasteFromClipboard()
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, StudyDesign.spacingL)
                        .frame(minHeight: StudyDesign.minTapTarget)
                }
                .buttonStyle(.borderedProminent)
                .tint(StudyDesign.accent(colorScheme))

                Button {
                    showRawMarkup = true
                } label: {
                    Label("输入源码", systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, StudyDesign.spacingM)
                        .frame(minHeight: StudyDesign.minTapTarget)
                }
                .buttonStyle(.bordered)
                .tint(StudyDesign.accent(colorScheme))
            }
        }
        .padding(StudyDesign.spacingXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func pasteFromClipboard() {
        guard let raw = UIPasteboard.general.string else {
            statusState = .pending
            statusMessage = "剪贴板为空"
            return
        }
        let cleaned = GeminiBridge.sanitizeIUIMarkup(raw)
        guard !cleaned.isEmpty else {
            statusState = .pending
            statusMessage = "剪贴板中没有有效文本"
            return
        }
        markupText = cleaned
        showRawMarkup = false
        statusState = .updated
        statusMessage = "已从剪贴板粘贴并更新预览"
    }

    private func saveCardToDocuments() {
        let content = markupText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            statusState = .pending
            statusMessage = "没有可保存的内容"
            return
        }
        guard let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            statusState = .error
            statusMessage = "无法定位文档目录"
            return
        }

        let cardsDir = documentsDir.appendingPathComponent("InteractiveCards", isDirectory: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())
        let targetURL = cardsDir.appendingPathComponent("\(timestamp).iui.txt")

        do {
            try FileManager.default.createDirectory(at: cardsDir, withIntermediateDirectories: true)
            try content.write(to: targetURL, atomically: true, encoding: .utf8)
            statusState = .updated
            statusMessage = "已保存到 InteractiveCards/\(targetURL.lastPathComponent)"
        } catch {
            statusState = .error
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}

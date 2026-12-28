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
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(renderError)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            self.renderError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
                    )
                    .padding(12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: renderError)
        } else {
            ContentUnavailableView(
                "无法加载交互卡片引擎",
                systemImage: "exclamationmark.triangle",
                description: Text("缺少离线资源 WebRuntime/index.html")
            )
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

    @State private var markupText: String = ""
    @State private var showRawMarkup: Bool = false
    @State private var statusMessage: String?

    private var hasContent: Bool {
        !markupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let statusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                        Button {
                            self.statusMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground))
                }

                if showRawMarkup {
                    TextEditor(text: $markupText)
                        .font(.system(.footnote, design: .monospaced))
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemBackground))
                } else if hasContent {
                    InteractiveCardWebView(markup: markupText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("暂无交互卡片内容", systemImage: "rectangle.on.rectangle.angled")
                    } description: {
                        Text("先用「复制 IUI 讲解 Prompt」让 Gemini 生成交互卡片，再点「从剪贴板粘贴」或切换到源码视图输入。")
                    } actions: {
                        Button("从剪贴板粘贴") {
                            pasteFromClipboard()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("交互卡片 · \(documentTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showRawMarkup.toggle()
                    } label: {
                        Label(
                            showRawMarkup ? "预览卡片" : "源码",
                            systemImage: showRawMarkup ? "rectangle.on.rectangle.angled" : "chevron.left.forwardslash.chevron.right"
                        )
                    }

                    Button {
                        pasteFromClipboard()
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }

                    Button {
                        saveCardToDocuments()
                    } label: {
                        Label("保存", systemImage: "square.and.arrow.down")
                    }
                    .disabled(!hasContent)
                }
            }
            .onAppear {
                if let raw = UIPasteboard.general.string {
                    markupText = GeminiBridge.sanitizeIUIMarkup(raw)
                }
            }
        }
    }

    private func pasteFromClipboard() {
        guard let raw = UIPasteboard.general.string else {
            statusMessage = "剪贴板为空"
            return
        }
        let cleaned = GeminiBridge.sanitizeIUIMarkup(raw)
        guard !cleaned.isEmpty else {
            statusMessage = "剪贴板中没有有效文本"
            return
        }
        markupText = cleaned
        showRawMarkup = false
        statusMessage = "已从剪贴板粘贴并更新预览"
    }

    private func saveCardToDocuments() {
        let content = markupText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            statusMessage = "没有可保存的内容"
            return
        }
        guard let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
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
            statusMessage = "已保存到 InteractiveCards/\(targetURL.lastPathComponent)"
        } catch {
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}

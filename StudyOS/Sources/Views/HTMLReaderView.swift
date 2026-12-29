import SwiftUI
import WebKit

final class HTMLSnapshotController: ObservableObject {
    weak var webView: WKWebView?

    @MainActor
    func captureSnapshot(completion: @escaping (UIImage?) -> Void) {
        guard let webView else {
            completion(nil)
            return
        }
        let config = WKSnapshotConfiguration()
        webView.takeSnapshot(with: config) { image, _ in
            completion(image)
        }
    }
}

struct HTMLReaderView: UIViewRepresentable {
    let fileURL: URL
    @ObservedObject var snapshotController: HTMLSnapshotController
    let onContentExtracted: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onContentExtracted: onContentExtracted)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        snapshotController.webView = webView
        loadLocalFile(in: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        snapshotController.webView = webView
        if context.coordinator.currentURL != fileURL {
            loadLocalFile(in: webView, coordinator: context.coordinator)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.releaseScopedURL()
    }

    private func loadLocalFile(in webView: WKWebView, coordinator: Coordinator) {
        coordinator.releaseScopedURL()
        coordinator.currentURL = fileURL
        let accessed = fileURL.startAccessingSecurityScopedResource()
        if accessed {
            coordinator.activeScopedURL = fileURL
        }
        webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var currentURL: URL?
        var activeScopedURL: URL?
        let onContentExtracted: (String) -> Void

        init(onContentExtracted: @escaping (String) -> Void) {
            self.onContentExtracted = onContentExtracted
        }

        func releaseScopedURL() {
            if let url = activeScopedURL {
                url.stopAccessingSecurityScopedResource()
                activeScopedURL = nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 3500) : ''") { [weak self] result, _ in
                if let text = result as? String {
                    DispatchQueue.main.async {
                        self?.onContentExtracted(text)
                    }
                }
                self?.releaseScopedURL()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            releaseScopedURL()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            releaseScopedURL()
        }
    }
}

struct PlainTextPreviewView: View {
    let fileURL: URL
    let kind: DocumentKind
    let onContentLoaded: (String) -> Void

    @State private var content: String = ""
    @State private var renderedMarkdown: AttributedString?
    @State private var loadError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(
                        kind == .latex ? "LaTeX 源码预览" : "Markdown 文档预览",
                        systemImage: kind.iconName
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.bottom, 4)

                if let loadError {
                    ContentUnavailableView("无法读取文件", systemImage: "exclamationmark.triangle", description: Text(loadError))
                } else if kind == .latex {
                    Text(content)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(renderedMarkdown ?? AttributedString(content))
                        .font(.body)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(24)
        }
        .background(Color(.systemBackground))
        .task(id: fileURL) {
            await loadFileAsync()
        }
    }

    private func loadFileAsync() async {
        let url = fileURL
        let docKind = kind
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(String, AttributedString?), Error> in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let parsed: AttributedString? = (docKind == .markdown)
                    ? try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                    : nil
                return .success((text, parsed))
            } catch {
                return .failure(error)
            }
        }.value

        guard !Task.isCancelled else { return }
        switch result {
        case .success(let (text, parsed)):
            content = text
            renderedMarkdown = parsed
            loadError = nil
            onContentLoaded(String(text.prefix(3500)))
        case .failure(let error):
            loadError = error.localizedDescription
        }
    }
}

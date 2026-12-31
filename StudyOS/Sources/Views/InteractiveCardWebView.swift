import SwiftUI
import UIKit
import WebKit

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

struct InteractiveCardWebView: UIViewRepresentable {
    let markup: String
    let theme: String
    var streaming: Bool = false
    var onRenderError: ((String?) -> Void)? = nil
    var onAction: ((String) -> Void)? = nil

    private static let bridgeName = "iuiBridge"
    private static let paperBackground = UIColor(red: 0xFA / 255.0, green: 0xF9 / 255.0, blue: 0xF5 / 255.0, alpha: 1.0)
    private static let noirBackground = UIColor(red: 0x15 / 255.0, green: 0x17 / 255.0, blue: 0x1B / 255.0, alpha: 1.0)

    private var normalizedTheme: String {
        theme == "noir" ? "noir" : "paper"
    }

    private func resolvedIndexURL() -> URL? {
        Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WebRuntime")
            ?? Bundle.main.url(forResource: "index", withExtension: "html")
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            webRuntimeDir: resolvedIndexURL()?.deletingLastPathComponent(),
            onRenderError: onRenderError,
            onAction: onAction
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.add(
            WeakScriptMessageHandler(context.coordinator),
            name: Self.bridgeName
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        applyBackground(for: normalizedTheme, to: webView)

        context.coordinator.storePending(
            markup: markup,
            theme: normalizedTheme,
            streaming: streaming
        )

        if let indexURL = resolvedIndexURL() {
            let runtimeDir = indexURL.deletingLastPathComponent()
            context.coordinator.webRuntimeDir = runtimeDir
            webView.loadFileURL(indexURL, allowingReadAccessTo: runtimeDir)
        } else {
            context.coordinator.reportMissingRuntimeOnce()
        }

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let currentTheme = normalizedTheme
        context.coordinator.onRenderError = onRenderError
        context.coordinator.onAction = onAction
        applyBackground(for: currentTheme, to: webView)

        context.coordinator.storePending(
            markup: markup,
            theme: currentTheme,
            streaming: streaming
        )

        if context.coordinator.webRuntimeDir == nil {
            if let indexURL = resolvedIndexURL() {
                let runtimeDir = indexURL.deletingLastPathComponent()
                context.coordinator.webRuntimeDir = runtimeDir
                context.coordinator.isLoaded = false
                webView.loadFileURL(indexURL, allowingReadAccessTo: runtimeDir)
            } else {
                context.coordinator.reportMissingRuntimeOnce()
            }
            return
        }

        if context.coordinator.isLoaded {
            context.coordinator.renderIfNeeded(in: webView)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: bridgeName)
        coordinator.onRenderError = nil
        coordinator.onAction = nil
    }

    private func applyBackground(for theme: String, to webView: WKWebView) {
        let bg = theme == "noir" ? Self.noirBackground : Self.paperBackground
        webView.isOpaque = false
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var webRuntimeDir: URL?
        var isLoaded: Bool = false
        var onRenderError: ((String?) -> Void)?
        var onAction: ((String) -> Void)?

        private var pendingMarkup: String = ""
        private var pendingTheme: String = "paper"
        private var pendingStreaming: Bool = false

        private var lastRenderedMarkup: String?
        private var lastRenderedTheme: String?
        private var lastRenderedStreaming: Bool?
        private var didReportMissingRuntime: Bool = false

        init(
            webRuntimeDir: URL?,
            onRenderError: ((String?) -> Void)?,
            onAction: ((String) -> Void)?
        ) {
            self.webRuntimeDir = webRuntimeDir
            self.onRenderError = onRenderError
            self.onAction = onAction
        }

        func storePending(markup: String, theme: String, streaming: Bool) {
            pendingMarkup = markup
            pendingTheme = theme == "noir" ? "noir" : "paper"
            pendingStreaming = streaming
        }

        func reportMissingRuntimeOnce() {
            guard !didReportMissingRuntime else { return }
            didReportMissingRuntime = true
            reportError("缺少离线资源 WebRuntime/index.html，无法加载交互卡片引擎。")
        }

        func renderIfNeeded(in webView: WKWebView, force: Bool = false) {
            if !force,
               lastRenderedMarkup == pendingMarkup,
               lastRenderedTheme == pendingTheme,
               lastRenderedStreaming == pendingStreaming {
                return
            }

            let targetMarkup = pendingMarkup
            let targetTheme = pendingTheme
            let targetStreaming = pendingStreaming

            let payload: [String: Any] = [
                "markup": targetMarkup,
                "theme": targetTheme,
                "streaming": targetStreaming
            ]

            guard JSONSerialization.isValidJSONObject(payload),
                  let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
                  var jsonString = String(data: jsonData, encoding: .utf8) else {
                reportError("无法序列化交互卡片内容")
                return
            }

            jsonString = jsonString
                .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                .replacingOccurrences(of: "\u{2029}", with: "\\u2029")

            lastRenderedMarkup = targetMarkup
            lastRenderedTheme = targetTheme
            lastRenderedStreaming = targetStreaming

            let script = """
            (function () {
              const payload = \(jsonString);
              if (typeof window.__studyosRenderIUI !== "function") {
                throw new Error("window.__studyosRenderIUI 未就绪");
              }
              return window.__studyosRenderIUI(payload.markup, payload.theme, payload.streaming);
            })();
            """

            webView.evaluateJavaScript(script) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let error {
                        self.onRenderError?("渲染失败：\(error.localizedDescription)")
                    } else if let ok = result as? Bool, !ok {
                        self.onRenderError?("渲染引擎返回异常，请检查 IUI 标记格式")
                    }
                }
            }
        }

        private func reportError(_ message: String?) {
            DispatchQueue.main.async { [weak self] in
                self?.onRenderError?(message)
            }
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == InteractiveCardWebView.bridgeName,
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String else {
                return
            }

            let detail = (body["message"] as? String) ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch type {
                case "error":
                    self.onRenderError?(detail.isEmpty ? "交互卡片渲染出错" : detail)
                case "rendered":
                    self.onRenderError?(nil)
                case "action":
                    self.onAction?(detail)
                case "ready":
                    if let webView = message.webView {
                        self.isLoaded = true
                        self.renderIfNeeded(in: webView)
                    }
                default:
                    break
                }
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

            guard url.isFileURL, let webRuntimeDir else {
                decisionHandler(.cancel)
                return
            }

            let basePath = webRuntimeDir.standardizedFileURL.path
            let targetPath = url.standardizedFileURL.path
            let allowedPrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
            if targetPath == basePath || targetPath.hasPrefix(allowedPrefix) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            renderIfNeeded(in: webView, force: true)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportError("页面加载失败：\(error.localizedDescription)")
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            reportError("资源加载失败：\(error.localizedDescription)")
        }
    }
}

extension Notification.Name {
    static let studyOSInteractiveCardsDidChange = Notification.Name("studyos.interactiveCardsDidChange")
}

struct SavedInteractiveCard: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var markup: String
    var sourceDocument: String?
    var documentKey: String?
    var pageIndex: Int?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        markup: String,
        sourceDocument: String? = nil,
        documentKey: String? = nil,
        pageIndex: Int? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.markup = markup
        self.sourceDocument = sourceDocument
        self.documentKey = documentKey
        self.pageIndex = pageIndex
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum InteractiveCardStore {
    static var storageDirectory: URL? {
        guard let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return documentsDir.appendingPathComponent("InteractiveCards", isDirectory: true)
    }

    private static func ensureDirectory() throws -> URL {
        guard let dir = storageDirectory else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "无法定位文档目录"])
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func listCards() -> [SavedInteractiveCard] {
        guard let dir = storageDirectory,
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let decoder = makeDecoder()
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(SavedInteractiveCard.self, from: data)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    static func hasCard(
        documentKey: String,
        documentName: String,
        relativePath: String? = nil,
        pageIndex: Int?
    ) -> Bool {
        let cards = listCards()
        guard !cards.isEmpty else { return false }
        return cards.contains { card in
            let matchesDocument: Bool = {
                if let key = card.documentKey, !key.isEmpty, key == documentKey {
                    return true
                }
                if let src = card.sourceDocument, !src.isEmpty {
                    if src == documentName || src == documentKey {
                        return true
                    }
                    if let relativePath, !relativePath.isEmpty, src == relativePath {
                        return true
                    }
                }
                return false
            }()
            guard matchesDocument else { return false }
            if let cardPage = card.pageIndex, let pageIndex {
                return cardPage == pageIndex
            }
            return true
        }
    }

    @discardableResult
    static func saveCard(
        title: String,
        markup: String,
        sourceDocument: String? = nil,
        documentKey: String? = nil,
        pageIndex: Int? = nil
    ) throws -> SavedInteractiveCard {
        let dir = try ensureDirectory()
        let now = Date()
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let card = SavedInteractiveCard(
            title: cleanTitle.isEmpty ? "交互卡片" : cleanTitle,
            markup: markup,
            sourceDocument: sourceDocument,
            documentKey: documentKey,
            pageIndex: pageIndex,
            createdAt: now,
            updatedAt: now
        )
        let fileURL = dir.appendingPathComponent("\(card.id.uuidString).json")
        let data = try makeEncoder().encode(card)
        try data.write(to: fileURL, options: .atomic)
        NotificationCenter.default.post(name: .studyOSInteractiveCardsDidChange, object: nil)
        return card
    }

    static func deleteCard(id: UUID) throws {
        guard let dir = storageDirectory else { return }
        let fileURL = dir.appendingPathComponent("\(id.uuidString).json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
            NotificationCenter.default.post(name: .studyOSInteractiveCardsDidChange, object: nil)
        }
    }
}

private enum InteractiveCardViewMode: String, CaseIterable, Identifiable {
    case preview = "渲染卡片"
    case raw = "原始标记"

    var id: String { rawValue }
}

private enum InteractiveCardThemeChoice: String, CaseIterable, Identifiable {
    case auto = "自动"
    case paper = "Paper"
    case noir = "Noir"

    var id: String { rawValue }
}

struct InteractiveCardSheet: View {
    let initialMarkup: String
    let defaultTitle: String
    var sourceDocument: String? = nil
    var documentKey: String? = nil
    var pageIndex: Int? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var markupText: String = ""
    @State private var viewMode: InteractiveCardViewMode = .preview
    @State private var themeChoice: InteractiveCardThemeChoice = .auto
    @State private var renderError: String?
    @State private var statusMessage: String?
    @State private var savedCards: [SavedInteractiveCard] = []
    @State private var showSavedList: Bool = false
    @State private var didInitialize: Bool = false

    init(
        initialMarkup: String = "",
        defaultTitle: String,
        sourceDocument: String? = nil,
        documentKey: String? = nil,
        pageIndex: Int? = nil
    ) {
        self.initialMarkup = initialMarkup
        self.defaultTitle = defaultTitle
        self.sourceDocument = sourceDocument
        self.documentKey = documentKey
        self.pageIndex = pageIndex
    }

    init(documentTitle: String, documentKey: String? = nil, pageIndex: Int? = nil) {
        let clip = GeminiBridge.readTextFromPasteboard() ?? ""
        let autoMarkup = GeminiBridge.containsIUIMarkup(clip) ? GeminiBridge.stripCodeFenceIfWrapped(clip) : ""
        self.initialMarkup = autoMarkup
        self.defaultTitle = documentTitle
        self.sourceDocument = documentTitle
        self.documentKey = documentKey
        self.pageIndex = pageIndex
    }

    private var resolvedTheme: String {
        switch themeChoice {
        case .auto:
            return colorScheme == .dark ? "noir" : "paper"
        case .paper:
            return "paper"
        case .noir:
            return "noir"
        }
    }

    private var hasContent: Bool {
        !markupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topControlBar

                if let renderError, viewMode == .preview {
                    renderErrorBanner(renderError)
                }

                if let statusMessage {
                    statusBanner(statusMessage)
                }

                contentArea
            }
            .studyOSGlassSheetStyle()
            .navigationTitle(defaultTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                    .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Picker("主题", selection: $themeChoice) {
                            ForEach(InteractiveCardThemeChoice.allCases) { choice in
                                Text(choice.rawValue).tag(choice)
                            }
                        }
                    } label: {
                        Label(
                            themeChoice.rawValue,
                            systemImage: resolvedTheme == "noir" ? "moon.fill" : "sun.max.fill"
                        )
                    }
                    .help("切换卡片主题")
                }
            }
            .sheet(isPresented: $showSavedList) {
                savedCardsSheet
            }
            .onAppear {
                guard !didInitialize else { return }
                didInitialize = true
                let cleaned = GeminiBridge.stripCodeFenceIfWrapped(initialMarkup)
                if !cleaned.isEmpty {
                    markupText = cleaned
                }
                reloadSavedCards()
            }
        }
    }

    private var topControlBar: some View {
        VStack(spacing: 8) {
            Picker("视图模式", selection: $viewMode) {
                ForEach(InteractiveCardViewMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Button {
                    pasteFromClipboard()
                } label: {
                    Label("剪贴板粘贴", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.plain)
                .studyOSGlassCapsule()

                Button {
                    saveCurrentCard()
                } label: {
                    Label("保存离线", systemImage: "square.and.arrow.down")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.plain)
                .studyOSGlassCapsule(tint: hasContent ? StudyDesign.accent(colorScheme) : nil)
                .disabled(!hasContent)

                Button {
                    reloadSavedCards()
                    showSavedList = true
                } label: {
                    Label("已存 (\(savedCards.count))", systemImage: "tray.full")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.plain)
                .studyOSGlassCapsule()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var contentArea: some View {
        switch viewMode {
        case .raw:
            TextEditor(text: $markupText)
                .font(.system(.footnote, design: .monospaced))
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudyDesign.paperSurface(colorScheme))
        case .preview:
            if hasContent {
                InteractiveCardWebView(
                    markup: markupText,
                    theme: resolvedTheme,
                    streaming: false,
                    onRenderError: { message in
                        renderError = message
                    },
                    onAction: { actionText in
                        let trimmed = actionText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            statusMessage = "动作：\(trimmed)"
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("暂无交互卡片内容", systemImage: "rectangle.on.rectangle.angled")
                } description: {
                    Text("复制外部 AI 生成的 <intelligent-ui> 交互卡片代码后，点击「从剪贴板粘贴」即可离线渲染并保存。")
                } actions: {
                    HStack(spacing: 12) {
                        Button("从剪贴板粘贴") {
                            pasteFromClipboard()
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)

                        if !savedCards.isEmpty {
                            Button("已保存 (\(savedCards.count))") {
                                showSavedList = true
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func renderErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(StudyDesign.warning)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                renderError = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .studyOSGlassCard(cornerRadius: 12, tint: StudyDesign.warning)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func statusBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                statusMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .studyOSGlassCapsule(tint: StudyDesign.accent(colorScheme))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var savedCardsSheet: some View {
        NavigationStack {
            Group {
                if savedCards.isEmpty {
                    ContentUnavailableView(
                        "暂无离线卡片",
                        systemImage: "tray",
                        description: Text("在渲染卡片后点击「保存离线」，即可随时离线回放。")
                    )
                } else {
                    List {
                        ForEach(savedCards) { card in
                            Button {
                                markupText = card.markup
                                renderError = nil
                                viewMode = .preview
                                showSavedList = false
                                statusMessage = "已加载：\(card.title)"
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(card.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        if let source = card.sourceDocument, !source.isEmpty {
                                            Text(source)
                                                .lineLimit(1)
                                        }
                                        Text(card.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 2)
                            }
                            .listRowBackground(StudyOSGlassListRowSurface())
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    deleteCard(card)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .studyOSGlassSheetStyle()
                }
            }
            .navigationTitle("已保存离线卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") {
                        showSavedList = false
                    }
                }
            }
        }
    }

    private func reloadSavedCards() {
        savedCards = InteractiveCardStore.listCards()
    }

    private func pasteFromClipboard() {
        guard let raw = GeminiBridge.readTextFromPasteboard() else {
            statusMessage = "剪贴板为空"
            return
        }
        let cleaned = GeminiBridge.stripCodeFenceIfWrapped(raw)
        guard !cleaned.isEmpty else {
            statusMessage = "剪贴板中没有有效文本"
            return
        }
        markupText = cleaned
        renderError = nil
        viewMode = .preview
        statusMessage = "已从剪贴板粘贴并更新预览"
    }

    private func saveCurrentCard() {
        let content = markupText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            statusMessage = "没有可保存的内容"
            return
        }
        do {
            let saved = try InteractiveCardStore.saveCard(
                title: defaultTitle,
                markup: content,
                sourceDocument: sourceDocument ?? defaultTitle,
                documentKey: documentKey,
                pageIndex: pageIndex
            )
            reloadSavedCards()
            statusMessage = "已保存离线：\(saved.title)"
        } catch {
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func deleteCard(_ card: SavedInteractiveCard) {
        do {
            try InteractiveCardStore.deleteCard(id: card.id)
            reloadSavedCards()
        } catch {
            statusMessage = "删除失败：\(error.localizedDescription)"
        }
    }
}

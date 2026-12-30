import Combine
import PDFKit
import SwiftUI
import UIKit

struct WorkbenchSceneSnapshot: Codable, Equatable, Sendable {
    var primaryTabKeys: [String]
    var primarySelectedKey: String?
    var primaryPageByKey: [String: Int]
    var secondaryTabKeys: [String]
    var secondarySelectedKey: String?
    var secondaryPageByKey: [String: Int]
    var focusedPaneRaw: String
    var isSplitActive: Bool
    var isSplitSwapped: Bool
    var splitRatio: Double
    var auxiliaryModeRaw: String

    static func decode(from json: String) -> WorkbenchSceneSnapshot? {
        guard !json.isEmpty, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WorkbenchSceneSnapshot.self, from: data)
    }

    func encodeToJSON() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }
}

enum WorkspacePaneID: String, CaseIterable, Identifiable, Hashable {
    case primary
    case secondary

    var id: String { rawValue }

    var label: String {
        switch self {
        case .primary: return "主窗口"
        case .secondary: return "副窗口"
        }
    }
}

enum SplitRatioPreset: String, CaseIterable, Identifiable {
    case oneToTwo
    case twoToThree
    case oneToOne
    case threeToTwo
    case twoToOne

    var id: String { rawValue }

    var ratio: Double {
        switch self {
        case .oneToTwo: return 0.34
        case .twoToThree: return 0.40
        case .oneToOne: return 0.50
        case .threeToTwo: return 0.60
        case .twoToOne: return 0.66
        }
    }

    var shortLabel: String {
        switch self {
        case .oneToTwo: return "1:2"
        case .twoToThree: return "2:3"
        case .oneToOne: return "1:1"
        case .threeToTwo: return "3:2"
        case .twoToOne: return "2:1"
        }
    }

    var menuTitle: String {
        switch self {
        case .oneToTwo: return "1:2 (34:66)"
        case .twoToThree: return "2:3 阅读做题 (40:60)"
        case .oneToOne: return "1:1 对称双窗 (50:50)"
        case .threeToTwo: return "3:2 (60:40)"
        case .twoToOne: return "2:1 (66:34)"
        }
    }
}

enum SplitRatioAllocator {
    static let minRatio: Double = 0.25
    static let maxRatio: Double = 0.75
    static let snapDetents: [Double] = [0.34, 0.40, 0.50, 0.60, 0.66]
    static let snapThreshold: Double = 0.022

    static func clamp(_ value: Double) -> Double {
        min(maxRatio, max(minRatio, value))
    }

    static func snap(_ rawValue: Double) -> (ratio: Double, snappedDetent: Double?) {
        let clamped = clamp(rawValue)
        if let detent = snapDetents.first(where: { abs(clamped - $0) <= snapThreshold }) {
            return (detent, detent)
        }
        return (clamped, nil)
    }

    static func percentageLabel(for ratio: Double, isSwapped: Bool = false) -> String {
        let clamped = clamp(ratio)
        let leftPct = Int(((isSwapped ? (1.0 - clamped) : clamped) * 100.0).rounded())
        let rightPct = max(1, 100 - leftPct)
        return "\(leftPct):\(rightPct)"
    }
}

@MainActor
final class DocumentPaneState: ObservableObject, Identifiable {
    let paneID: WorkspacePaneID
    var id: String { paneID.rawValue }

    @Published var tabs: [DocumentNode] = []
    @Published var selectedDocument: DocumentNode?
    @Published var requestedPageIndex: Int = 0
    @Published var showPairedTeXSource: Bool = false

    @Published private(set) var pageIndexByKey: [String: Int] = [:]
    @Published private(set) var totalPagesByKey: [String: Int] = [:]
    private(set) var pageSnippetByKey: [String: String] = [:]
    private(set) var selectedTextByKey: [String: String] = [:]

    let pdfController = PDFReaderController()
    let htmlSnapshotController = HTMLSnapshotController()

    init(paneID: WorkspacePaneID) {
        self.paneID = paneID
    }

    var currentPageIndex: Int {
        guard let key = selectedDocument?.logicalKey else { return 0 }
        return max(0, pageIndexByKey[key] ?? requestedPageIndex)
    }

    var currentTotalPages: Int {
        guard let key = selectedDocument?.logicalKey else { return 0 }
        return max(0, totalPagesByKey[key] ?? pdfController.totalPages)
    }

    var currentSnippet: String {
        guard let key = selectedDocument?.logicalKey else { return "" }
        return pageSnippetByKey[key] ?? ""
    }

    var currentSelectedText: String {
        guard let key = selectedDocument?.logicalKey else { return "" }
        return selectedTextByKey[key] ?? ""
    }

    func pageIndex(for logicalKey: String) -> Int {
        max(0, pageIndexByKey[logicalKey] ?? 0)
    }

    func totalPages(for logicalKey: String) -> Int {
        max(0, totalPagesByKey[logicalKey] ?? 0)
    }

    func openDocument(_ node: DocumentNode, atPage initialPage: Int? = nil, fallbackSavedPage: Int = 0) {
        guard !node.isDirectory else { return }
        if let existingIdx = tabs.firstIndex(where: { $0.logicalKey == node.logicalKey }) {
            tabs[existingIdx] = node
        } else {
            tabs.append(node)
        }

        let resolvedPage = max(0, initialPage ?? pageIndexByKey[node.logicalKey] ?? fallbackSavedPage)
        pageIndexByKey[node.logicalKey] = resolvedPage
        showPairedTeXSource = false

        let isSameDocument = selectedDocument?.logicalKey == node.logicalKey
        selectedDocument = node
        requestedPageIndex = resolvedPage
        if isSameDocument && node.kind == .pdf {
            pdfController.goToPage(resolvedPage)
        }
    }

    func selectTab(_ node: DocumentNode) {
        if selectedDocument?.logicalKey == node.logicalKey { return }
        pdfController.flushPendingSaves()
        let savedPage = pageIndex(for: node.logicalKey)
        showPairedTeXSource = false
        selectedDocument = node
        requestedPageIndex = savedPage
    }

    @discardableResult
    func closeTab(_ node: DocumentNode) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.logicalKey == node.logicalKey }) else {
            return !tabs.isEmpty
        }
        let wasActive = selectedDocument?.logicalKey == node.logicalKey
        if wasActive {
            pdfController.flushPendingSaves()
        }
        tabs.remove(at: idx)
        if wasActive {
            showPairedTeXSource = false
            if tabs.isEmpty {
                selectedDocument = nil
                requestedPageIndex = 0
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                let nextDoc = tabs[nextIdx]
                selectedDocument = nextDoc
                requestedPageIndex = pageIndex(for: nextDoc.logicalKey)
            }
        }
        return !tabs.isEmpty
    }

    func closeOtherTabs(keeping node: DocumentNode) {
        guard tabs.contains(where: { $0.logicalKey == node.logicalKey }) else { return }
        if selectedDocument?.logicalKey != node.logicalKey {
            selectTab(node)
        }
        tabs = [node]
    }

    func recordScrollPageChange(pageIndex: Int, totalPages: Int, pageText: String, for logicalKey: String) {
        let clampedPage = max(0, pageIndex)
        let clampedTotal = max(0, totalPages)
        if pageIndexByKey[logicalKey] != clampedPage {
            pageIndexByKey[logicalKey] = clampedPage
        }
        if totalPagesByKey[logicalKey] != clampedTotal {
            totalPagesByKey[logicalKey] = clampedTotal
        }
        pageSnippetByKey[logicalKey] = pageText
        if selectedDocument?.logicalKey == logicalKey && requestedPageIndex != clampedPage {
            requestedPageIndex = clampedPage
        }
    }

    func recordSelectionChange(_ selectedText: String, for logicalKey: String) {
        selectedTextByKey[logicalKey] = selectedText
    }

    func jumpToPage(_ targetPage: Int) {
        guard let doc = selectedDocument, doc.kind == .pdf else { return }
        let total = currentTotalPages
        let clamped = total > 0 ? min(max(0, targetPage), total - 1) : max(0, targetPage)
        pageIndexByKey[doc.logicalKey] = clamped
        requestedPageIndex = clamped
        pdfController.goToPage(clamped)
    }

    func stepPage(by delta: Int) {
        let total = currentTotalPages
        guard total > 0 else { return }
        jumpToPage(min(max(0, currentPageIndex + delta), total - 1))
    }

    func refreshMetadata(from latestNodesByKey: [String: DocumentNode]) {
        for idx in tabs.indices {
            if let updated = latestNodesByKey[tabs[idx].logicalKey] {
                tabs[idx] = updated
                if selectedDocument?.logicalKey == updated.logicalKey {
                    selectedDocument = updated
                }
            }
        }
    }
}

@MainActor
final class MultiDocWorkbenchController: ObservableObject {
    let primaryPane = DocumentPaneState(paneID: .primary)
    let secondaryPane = DocumentPaneState(paneID: .secondary)

    @Published var focusedPaneID: WorkspacePaneID = .primary
    @Published var isSplitActive: Bool = false
    @Published var isSplitSwapped: Bool = false
    @Published var auxiliaryMode: WorkspaceInspectorMode = .none

    private var cancellables: Set<AnyCancellable> = []

    init() {
        primaryPane.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        secondaryPane.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    var focusedPane: DocumentPaneState {
        if isSplitActive && auxiliaryMode == .none && focusedPaneID == .secondary {
            return secondaryPane
        }
        return primaryPane
    }

    func pane(for id: WorkspacePaneID) -> DocumentPaneState {
        id == .primary ? primaryPane : secondaryPane
    }

    var isShowingDualDocuments: Bool {
        isSplitActive && auxiliaryMode == .none && secondaryPane.selectedDocument != nil
    }

    var isSamePDFDualEditing: Bool {
        guard isShowingDualDocuments,
              let leftDoc = primaryPane.selectedDocument,
              let rightDoc = secondaryPane.selectedDocument else {
            return false
        }
        return leftDoc.kind == .pdf && leftDoc.logicalKey == rightDoc.logicalKey
    }

    func focusPane(_ id: WorkspacePaneID, workspaceStore: WorkspaceStore? = nil) {
        guard id == .primary || (isSplitActive && auxiliaryMode == .none) else { return }
        if focusedPaneID != id {
            focusedPaneID = id
        }
        if let workspaceStore {
            syncActiveContext(to: workspaceStore)
        }
    }

    func openDocument(
        _ node: DocumentNode,
        in targetPaneID: WorkspacePaneID? = nil,
        atPage initialPage: Int? = nil,
        workspaceStore: WorkspaceStore
    ) {
        guard !node.isDirectory else { return }
        let destinationID = targetPaneID ?? focusedPane.paneID
        let savedPage = initialPage ?? workspaceStore.savedPageIndex(for: node.logicalKey)
        workspaceStore.registerOpenedDocument(node, pageIndex: savedPage)

        if destinationID == .secondary {
            auxiliaryMode = .none
            isSplitActive = true
            secondaryPane.openDocument(node, atPage: initialPage, fallbackSavedPage: savedPage)
            focusedPaneID = .secondary
        } else {
            primaryPane.openDocument(node, atPage: initialPage, fallbackSavedPage: savedPage)
            focusedPaneID = .primary
        }
        syncWorkspaceTabsAndSelection(to: workspaceStore)
    }

    @discardableResult
    func splitCurrentDocumentForReadingAndAnswering(
        workspaceStore: WorkspaceStore
    ) -> (leftPage: Int, rightPage: Int)? {
        guard let activeDoc = focusedPane.selectedDocument ?? primaryPane.selectedDocument ?? workspaceStore.selectedDocument else {
            return nil
        }

        let sourcePane = (focusedPane.selectedDocument != nil) ? focusedPane : primaryPane
        let currentPage = sourcePane.currentPageIndex
        let total = max(sourcePane.currentTotalPages, 1)

        if primaryPane.selectedDocument?.logicalKey != activeDoc.logicalKey {
            primaryPane.openDocument(activeDoc, atPage: currentPage, fallbackSavedPage: currentPage)
        }

        let leftPage = primaryPane.currentPageIndex
        let rightTargetPage: Int
        if activeDoc.kind == .pdf && total > 1 {
            if leftPage + 1 < total {
                rightTargetPage = leftPage + 1
            } else {
                let adjustedLeft = max(0, leftPage - 1)
                primaryPane.jumpToPage(adjustedLeft)
                rightTargetPage = leftPage
            }
        } else {
            rightTargetPage = leftPage
        }

        auxiliaryMode = .none
        isSplitActive = true
        secondaryPane.openDocument(activeDoc, atPage: rightTargetPage, fallbackSavedPage: rightTargetPage)
        focusedPaneID = .secondary
        syncWorkspaceTabsAndSelection(to: workspaceStore)
        return (primaryPane.currentPageIndex + 1, rightTargetPage + 1)
    }

    func alignSecondaryToNextPage() {
        guard let doc = primaryPane.selectedDocument else { return }
        let total = max(primaryPane.currentTotalPages, secondaryPane.currentTotalPages)
        let target = total > 0 ? min(primaryPane.currentPageIndex + 1, total - 1) : primaryPane.currentPageIndex
        if secondaryPane.selectedDocument?.logicalKey != doc.logicalKey {
            secondaryPane.openDocument(doc, atPage: target, fallbackSavedPage: target)
        } else {
            secondaryPane.jumpToPage(target)
        }
        auxiliaryMode = .none
        isSplitActive = true
    }

    func toggleAuxiliaryMode(_ mode: WorkspaceInspectorMode) {
        if mode == .none {
            auxiliaryMode = .none
            if secondaryPane.selectedDocument == nil {
                isSplitActive = false
                focusedPaneID = .primary
            }
            return
        }
        if isSplitActive && auxiliaryMode == mode {
            auxiliaryMode = .none
            if secondaryPane.selectedDocument == nil {
                isSplitActive = false
            }
            focusedPaneID = .primary
        } else {
            auxiliaryMode = mode
            isSplitActive = true
            focusedPaneID = .primary
        }
    }

    func swapPanes() {
        isSplitSwapped.toggle()
    }

    func closeTab(_ node: DocumentNode, in paneID: WorkspacePaneID, workspaceStore: WorkspaceStore) {
        let targetPane = pane(for: paneID)
        let hasRemaining = targetPane.closeTab(node)
        if paneID == .secondary && !hasRemaining {
            isSplitActive = false
            auxiliaryMode = .none
            focusedPaneID = .primary
        } else if paneID == .primary && !hasRemaining && isSplitActive && secondaryPane.selectedDocument != nil {
            for tab in secondaryPane.tabs {
                let saved = secondaryPane.pageIndex(for: tab.logicalKey)
                primaryPane.openDocument(tab, atPage: saved, fallbackSavedPage: saved)
            }
            if let activeSecondary = secondaryPane.selectedDocument {
                primaryPane.selectTab(activeSecondary)
            }
            secondaryPane.tabs.removeAll()
            secondaryPane.selectedDocument = nil
            isSplitActive = false
            auxiliaryMode = .none
            focusedPaneID = .primary
        }
        syncWorkspaceTabsAndSelection(to: workspaceStore)
    }

    func closeSecondarySplit(mergeTabsIntoPrimary: Bool = true, workspaceStore: WorkspaceStore) {
        secondaryPane.pdfController.flushPendingSaves()
        if mergeTabsIntoPrimary {
            for tab in secondaryPane.tabs where !primaryPane.tabs.contains(where: { $0.logicalKey == tab.logicalKey }) {
                primaryPane.tabs.append(tab)
            }
        }
        isSplitActive = false
        auxiliaryMode = .none
        focusedPaneID = .primary
        syncWorkspaceTabsAndSelection(to: workspaceStore)
    }

    func flushAllPendingSaves() {
        primaryPane.pdfController.flushPendingSaves()
        secondaryPane.pdfController.flushPendingSaves()
    }

    func reloadAllPDFDocuments() {
        primaryPane.pdfController.reloadDocument()
        if isSplitActive {
            secondaryPane.pdfController.reloadDocument()
        }
    }

    func reconcileWithWorkspaceSelection(workspaceStore: WorkspaceStore) {
        guard let storeDoc = workspaceStore.selectedDocument else {
            if primaryPane.tabs.isEmpty && secondaryPane.tabs.isEmpty {
                isSplitActive = false
            }
            return
        }
        let activePane = focusedPane
        if activePane.selectedDocument?.logicalKey != storeDoc.logicalKey {
            let initialPage = workspaceStore.activeContext.pageIndex
            activePane.openDocument(
                storeDoc,
                atPage: initialPage,
                fallbackSavedPage: workspaceStore.savedPageIndex(for: storeDoc.logicalKey)
            )
            syncWorkspaceTabsAndSelection(to: workspaceStore)
        }
    }

    func syncWorkspaceTabsAndSelection(to workspaceStore: WorkspaceStore) {
        var combined: [DocumentNode] = []
        var seen = Set<String>()
        for doc in primaryPane.tabs + secondaryPane.tabs where seen.insert(doc.logicalKey).inserted {
            combined.append(doc)
        }
        if workspaceStore.openTabs != combined {
            workspaceStore.openTabs = combined
        }
        syncActiveContext(to: workspaceStore)
    }

    func syncActiveContext(to workspaceStore: WorkspaceStore) {
        let active = focusedPane
        guard let doc = active.selectedDocument else {
            if primaryPane.selectedDocument == nil && secondaryPane.selectedDocument == nil {
                workspaceStore.selectedDocument = nil
            }
            return
        }
        if workspaceStore.selectedDocument?.logicalKey != doc.logicalKey {
            workspaceStore.selectedDocument = doc
        }
        workspaceStore.activeContext.documentTitle = doc.name
        workspaceStore.activeContext.documentKey = doc.logicalKey
        workspaceStore.updateContext(
            pageIndex: active.currentPageIndex,
            totalPages: active.currentTotalPages,
            selectedText: active.currentSelectedText,
            pageTextSnippet: active.currentSnippet
        )
    }

    func makeSceneSnapshot(splitRatio: Double) -> WorkbenchSceneSnapshot {
        WorkbenchSceneSnapshot(
            primaryTabKeys: primaryPane.tabs.map(\.logicalKey),
            primarySelectedKey: primaryPane.selectedDocument?.logicalKey,
            primaryPageByKey: primaryPane.pageIndexByKey,
            secondaryTabKeys: secondaryPane.tabs.map(\.logicalKey),
            secondarySelectedKey: secondaryPane.selectedDocument?.logicalKey,
            secondaryPageByKey: secondaryPane.pageIndexByKey,
            focusedPaneRaw: focusedPaneID.rawValue,
            isSplitActive: isSplitActive,
            isSplitSwapped: isSplitSwapped,
            splitRatio: SplitRatioAllocator.clamp(splitRatio),
            auxiliaryModeRaw: auxiliaryMode.rawValue
        )
    }

    @discardableResult
    func restore(
        from snapshot: WorkbenchSceneSnapshot,
        availableDocumentsByKey: [String: DocumentNode],
        workspaceStore: WorkspaceStore
    ) -> Bool {
        func uniqueNodes(for keys: [String]) -> [DocumentNode] {
            var seen = Set<String>()
            var result: [DocumentNode] = []
            for key in keys where seen.insert(key).inserted {
                if let node = availableDocumentsByKey[key] {
                    result.append(node)
                }
            }
            return result
        }

        let primaryDocs = uniqueNodes(for: snapshot.primaryTabKeys)
        let secondaryDocs = uniqueNodes(for: snapshot.secondaryTabKeys)
        let restoredAux = WorkspaceInspectorMode(rawValue: snapshot.auxiliaryModeRaw) ?? .none

        guard !primaryDocs.isEmpty || !secondaryDocs.isEmpty else {
            return false
        }

        primaryPane.tabs = primaryDocs
        if let selKey = snapshot.primarySelectedKey,
           let selNode = primaryDocs.first(where: { $0.logicalKey == selKey }) {
            let page = max(0, snapshot.primaryPageByKey[selKey] ?? workspaceStore.savedPageIndex(for: selKey))
            primaryPane.openDocument(selNode, atPage: page, fallbackSavedPage: page)
        } else if let first = primaryDocs.first {
            let page = max(0, snapshot.primaryPageByKey[first.logicalKey] ?? workspaceStore.savedPageIndex(for: first.logicalKey))
            primaryPane.openDocument(first, atPage: page, fallbackSavedPage: page)
        } else {
            primaryPane.selectedDocument = nil
            primaryPane.requestedPageIndex = 0
        }
        for (key, page) in snapshot.primaryPageByKey where availableDocumentsByKey[key] != nil {
            primaryPane.recordScrollPageChange(
                pageIndex: max(0, page),
                totalPages: primaryPane.totalPages(for: key),
                pageText: "",
                for: key
            )
        }

        secondaryPane.tabs = secondaryDocs
        if let selKey = snapshot.secondarySelectedKey,
           let selNode = secondaryDocs.first(where: { $0.logicalKey == selKey }) {
            let page = max(0, snapshot.secondaryPageByKey[selKey] ?? workspaceStore.savedPageIndex(for: selKey))
            secondaryPane.openDocument(selNode, atPage: page, fallbackSavedPage: page)
        } else if let first = secondaryDocs.first {
            let page = max(0, snapshot.secondaryPageByKey[first.logicalKey] ?? workspaceStore.savedPageIndex(for: first.logicalKey))
            secondaryPane.openDocument(first, atPage: page, fallbackSavedPage: page)
        } else {
            secondaryPane.selectedDocument = nil
            secondaryPane.requestedPageIndex = 0
        }
        for (key, page) in snapshot.secondaryPageByKey where availableDocumentsByKey[key] != nil {
            secondaryPane.recordScrollPageChange(
                pageIndex: max(0, page),
                totalPages: secondaryPane.totalPages(for: key),
                pageText: "",
                for: key
            )
        }

        // If primary ended up empty but secondary still has docs, promote secondary into primary.
        if primaryPane.selectedDocument == nil, let secDoc = secondaryPane.selectedDocument {
            for tab in secondaryPane.tabs {
                let page = secondaryPane.pageIndex(for: tab.logicalKey)
                primaryPane.openDocument(tab, atPage: page, fallbackSavedPage: page)
            }
            primaryPane.selectTab(secDoc)
            secondaryPane.tabs.removeAll()
            secondaryPane.selectedDocument = nil
        }

        auxiliaryMode = restoredAux
        isSplitSwapped = snapshot.isSplitSwapped
        if secondaryPane.tabs.isEmpty && restoredAux == .none {
            isSplitActive = false
            focusedPaneID = .primary
        } else {
            isSplitActive = snapshot.isSplitActive
            let preferredFocus = WorkspacePaneID(rawValue: snapshot.focusedPaneRaw) ?? .primary
            focusedPaneID = (preferredFocus == .secondary && isSplitActive && restoredAux == .none) ? .secondary : .primary
        }

        syncWorkspaceTabsAndSelection(to: workspaceStore)
        return true
    }
}

// MARK: - Ultra-Slim 34pt Multi-Document Tab Strip (Hidden in Single-Tab Unsplit Mode)

struct MultiDocPaneTabHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var workspaceStore: WorkspaceStore
    @ObservedObject var pane: DocumentPaneState

    let isSplitActive: Bool
    let isFocused: Bool
    let onFocus: () -> Void
    let onSelectTab: (DocumentNode) -> Void
    let onCloseTab: (DocumentNode) -> Void
    let onSplitSameDocument: () -> Void
    let onOpenDocumentInThisPane: (DocumentNode, Int?) -> Void
    let onOpenDocumentInOtherPane: (DocumentNode, Int?) -> Void
    let onShowFileImporter: () -> Void
    let onShowPageNavigator: () -> Void
    let onCloseSecondaryPane: (() -> Void)?

    private var accentColor: Color {
        StudyDesign.accent(colorScheme)
    }

    private static func cleanDisplayTitle(_ rawName: String) -> String {
        if rawName.lowercased().hasSuffix(".pdf") && rawName.count > 4 {
            return String(rawName.dropLast(4))
        }
        return rawName
    }

    var body: some View {
        HStack(spacing: StudyDesign.spacingXS) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(pane.tabs, id: \.logicalKey) { tab in
                        tabPill(for: tab)
                    }
                }
                .padding(.leading, StudyDesign.spacingS)
                .padding(.trailing, StudyDesign.spacingXS)
            }

            trailingCluster
                .padding(.trailing, StudyDesign.spacingS)
        }
        .frame(height: 34)
        .background(StudyDesign.elevatedSurface(colorScheme))
        .overlay(alignment: .top) {
            if isSplitActive {
                Rectangle()
                    .fill(isFocused ? accentColor : Color.clear)
                    .frame(height: 1.5)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(StudyDesign.hairline(colorScheme))
                .frame(height: StudyDesign.hairlineWidth)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onFocus()
        }
    }

    private func tabPill(for tab: DocumentNode) -> some View {
        let isActive = pane.selectedDocument?.logicalKey == tab.logicalKey
        let canClose = pane.tabs.count > 1 || pane.paneID == .secondary

        return HStack(spacing: 2) {
            Button {
                onFocus()
                withAnimation(.snappy(duration: 0.18)) {
                    onSelectTab(tab)
                }
            } label: {
                Text(Self.cleanDisplayTitle(tab.name))
                    .font(.caption.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: isSplitActive ? 140 : 196)
                    .padding(.leading, 10)
                    .padding(.trailing, canClose ? 2 : 10)
                    .frame(minHeight: StudyDesign.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canClose {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        onCloseTab(tab)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 18, height: 18)
                        .frame(minWidth: 28, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭标签 \(tab.name)")
            }
        }
        .frame(height: 26)
        .studyOSTabPill(isActive: isActive)
        .contextMenu {
            Button {
                let targetPage = tab.kind == .pdf ? pane.pageIndex(for: tab.logicalKey) + 1 : 0
                onOpenDocumentInOtherPane(tab, targetPage)
            } label: {
                Label("在另一窗双开 (P+1)", systemImage: "rectangle.split.2x1")
            }

            if UIApplication.shared.supportsMultipleScenes {
                Button {
                    StudyOSSceneActivity.requestNewWindow(
                        for: tab,
                        pageIndex: pane.pageIndex(for: tab.logicalKey)
                    )
                } label: {
                    Label("在新系统窗口打开", systemImage: "macwindow.badge.plus")
                }
            }

            if pane.tabs.count > 1 {
                Divider()
                Button {
                    pane.closeOtherTabs(keeping: tab)
                } label: {
                    Label("关闭其他标签", systemImage: "xmark.square")
                }
            }

            if canClose {
                Button(role: .destructive) {
                    onCloseTab(tab)
                } label: {
                    Label("关闭此标签", systemImage: "xmark")
                }
            }
        }
    }

    @ViewBuilder
    private var trailingCluster: some View {
        HStack(spacing: 3) {
            if isSplitActive, let activeDoc = pane.selectedDocument, activeDoc.kind == .pdf {
                compactPageChip
            }

            openTabMenuButton

            if let onCloseSecondaryPane, isSplitActive {
                StudyIconButton(
                    systemImage: "xmark",
                    accessibilityLabel: "收起副窗口并合并标签",
                    size: 26,
                    action: onCloseSecondaryPane
                )
            }
        }
    }

    private var compactPageChip: some View {
        let page = max(1, pane.currentPageIndex + 1)
        let total = max(1, pane.currentTotalPages)

        return Button {
            onFocus()
            onShowPageNavigator()
        } label: {
            Text("\(page)/\(total)")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(isFocused ? Color.primary : Color.secondary)
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(StudyDesign.mutedFill(colorScheme), in: Capsule(style: .continuous))
                .frame(minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(pane.paneID.label)第 \(page) 页，共 \(total) 页，点击跳转")
    }

    private var openTabMenuButton: some View {
        let openKeys = Set(pane.tabs.map(\.logicalKey))
        let otherWorkspaceTabs = workspaceStore.openTabs.filter { !openKeys.contains($0.logicalKey) }

        return Menu {
            if let current = pane.selectedDocument, current.kind == .pdf {
                Button {
                    onSplitSameDocument()
                } label: {
                    Label(isSplitActive ? "对齐下一页 (P+1)" : "同卷双开 (P / P+1)", systemImage: "rectangle.split.2x1")
                }
                Divider()
            }

            if !otherWorkspaceTabs.isEmpty {
                Section("另一窗已开") {
                    ForEach(otherWorkspaceTabs, id: \.logicalKey) { doc in
                        Button {
                            onOpenDocumentInThisPane(doc, nil)
                        } label: {
                            Label(doc.name, systemImage: doc.kind.iconName)
                        }
                    }
                }
            }

            if !workspaceStore.recents.isEmpty {
                Section("最近打开") {
                    ForEach(workspaceStore.recents.prefix(6)) { entry in
                        let key = entry.documentKey ?? StableKeyBuilder.logicalKey(for: entry.relativePath)
                        if let node = workspaceStore.findDocumentNode(logicalKey: key) {
                            Button {
                                onOpenDocumentInThisPane(node, entry.lastPageIndex)
                            } label: {
                                Label(entry.name, systemImage: node.kind.iconName)
                            }
                        }
                    }
                }
            }

            Divider()

            Button(action: onShowFileImporter) {
                Label("导入文件…", systemImage: "folder.badge.plus")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.secondary)
                .frame(width: 26, height: 26)
                .background(StudyDesign.mutedFill(colorScheme), in: Circle())
                .frame(minWidth: 34, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("在此窗口新开文稿标签")
    }
}

// MARK: - Continuous 25%–75% Draggable Split Divider with Live Ratio HUD

struct SplitRatioDividerView: View {
    @Environment(\.colorScheme) private var colorScheme

    @Binding var splitRatio: Double
    let isSwapped: Bool
    let totalAvailableWidth: CGFloat
    let onResetToHalf: () -> Void
    var livePreviewRatio: Binding<Double?>? = nil

    @SwiftUI.State private var dragStartRatio: Double?
    @SwiftUI.State private var lastSnappedDetent: Double?
    @SwiftUI.State private var isDragging: Bool = false

    private var displayedRatio: Double {
        livePreviewRatio?.wrappedValue ?? splitRatio
    }

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)

        ZStack {
            Rectangle()
                .fill(StudyDesign.paperSurface(colorScheme))

            Rectangle()
                .fill(isDragging ? accent.opacity(0.45) : StudyDesign.hairline(colorScheme))
                .frame(width: isDragging ? 1.5 : StudyDesign.hairlineWidth)

            Capsule(style: .continuous)
                .fill(isDragging ? accent : Color.secondary.opacity(0.42))
                .frame(width: isDragging ? 5 : 4, height: isDragging ? 54 : 42)

            if isDragging {
                Text(SplitRatioAllocator.percentageLabel(for: displayedRatio, isSwapped: isSwapped))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .studyOSGlassCapsule(prominent: true)
                    .fixedSize()
                    .offset(y: -48)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("splitWorkspace"))
                .onChanged { value in
                    if dragStartRatio == nil {
                        dragStartRatio = SplitRatioAllocator.clamp(splitRatio)
                        withAnimation(.easeOut(duration: 0.14)) {
                            isDragging = true
                        }
                    }
                    let base = dragStartRatio ?? 0.50
                    let signedDelta = isSwapped ? -value.translation.width : value.translation.width
                    let raw = base + Double(signedDelta / max(1, totalAvailableWidth))
                    let snapped = SplitRatioAllocator.snap(raw)

                    if let detent = snapped.snappedDetent {
                        if lastSnappedDetent != detent {
                            lastSnappedDetent = detent
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                    } else {
                        lastSnappedDetent = nil
                    }
                    if let livePreviewRatio {
                        livePreviewRatio.wrappedValue = snapped.ratio
                    } else {
                        splitRatio = snapped.ratio
                    }
                }
                .onEnded { _ in
                    if let livePreviewRatio, let finalRatio = livePreviewRatio.wrappedValue {
                        splitRatio = SplitRatioAllocator.clamp(finalRatio)
                        livePreviewRatio.wrappedValue = nil
                    }
                    dragStartRatio = nil
                    lastSnappedDetent = nil
                    withAnimation(.easeOut(duration: 0.16)) {
                        isDragging = false
                    }
                }
        )
        .onTapGesture(count: 2) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onResetToHalf()
        }
        .accessibilityLabel("拖动调整左右窗口比例（25% 至 75%），双击恢复 50 比 50")
    }
}

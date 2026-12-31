import Combine
import PDFKit
import SwiftUI
import UIKit

struct WorkbenchSceneSnapshot: Codable, Equatable, Sendable {
    var leftTabKeys: [String]
    var leftSelectedKey: String?
    var leftPageByKey: [String: Int]
    var rightTabKeys: [String]
    var rightSelectedKey: String?
    var rightPageByKey: [String: Int]
    var focusedPaneRaw: String
    var isSplitActive: Bool
    var splitRatio: Double
    var auxiliaryModeRaw: String
    var auxiliaryHostPaneRaw: String

    private enum CodingKeys: String, CodingKey {
        case leftTabKeys
        case leftSelectedKey
        case leftPageByKey
        case rightTabKeys
        case rightSelectedKey
        case rightPageByKey
        case focusedPaneRaw
        case isSplitActive
        case splitRatio
        case auxiliaryModeRaw
        case auxiliaryHostPaneRaw
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case primaryTabKeys
        case primarySelectedKey
        case primaryPageByKey
        case secondaryTabKeys
        case secondarySelectedKey
        case secondaryPageByKey
        case focusedPaneRaw
        case isSplitActive
        case isSplitSwapped
        case splitRatio
        case auxiliaryModeRaw
    }

    init(
        leftTabKeys: [String],
        leftSelectedKey: String?,
        leftPageByKey: [String: Int],
        rightTabKeys: [String],
        rightSelectedKey: String?,
        rightPageByKey: [String: Int],
        focusedPaneRaw: String,
        isSplitActive: Bool,
        splitRatio: Double,
        auxiliaryModeRaw: String,
        auxiliaryHostPaneRaw: String = WorkspacePaneID.left.rawValue
    ) {
        self.leftTabKeys = leftTabKeys
        self.leftSelectedKey = leftSelectedKey
        self.leftPageByKey = leftPageByKey
        self.rightTabKeys = rightTabKeys
        self.rightSelectedKey = rightSelectedKey
        self.rightPageByKey = rightPageByKey
        self.focusedPaneRaw = focusedPaneRaw
        self.isSplitActive = isSplitActive
        self.splitRatio = splitRatio
        self.auxiliaryModeRaw = auxiliaryModeRaw
        self.auxiliaryHostPaneRaw = auxiliaryHostPaneRaw
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.leftTabKeys) {
            self.leftTabKeys = try container.decode([String].self, forKey: .leftTabKeys)
            self.leftSelectedKey = try container.decodeIfPresent(String.self, forKey: .leftSelectedKey)
            self.leftPageByKey = try container.decodeIfPresent([String: Int].self, forKey: .leftPageByKey) ?? [:]
            self.rightTabKeys = try container.decodeIfPresent([String].self, forKey: .rightTabKeys) ?? []
            self.rightSelectedKey = try container.decodeIfPresent(String.self, forKey: .rightSelectedKey)
            self.rightPageByKey = try container.decodeIfPresent([String: Int].self, forKey: .rightPageByKey) ?? [:]
            let rawFocus = try container.decodeIfPresent(String.self, forKey: .focusedPaneRaw) ?? WorkspacePaneID.left.rawValue
            self.focusedPaneRaw = WorkspacePaneID(rawValue: rawFocus)?.rawValue ?? WorkspacePaneID.left.rawValue
            self.isSplitActive = try container.decodeIfPresent(Bool.self, forKey: .isSplitActive) ?? false
            self.splitRatio = SplitRatioAllocator.clamp(try container.decodeIfPresent(Double.self, forKey: .splitRatio) ?? 0.50)
            let rawAux = try container.decodeIfPresent(String.self, forKey: .auxiliaryModeRaw) ?? WorkspaceInspectorMode.none.rawValue
            self.auxiliaryModeRaw = (WorkspaceInspectorMode(rawValue: rawAux) ?? .none).rawValue
            let rawHost = try container.decodeIfPresent(String.self, forKey: .auxiliaryHostPaneRaw) ?? WorkspacePaneID.left.rawValue
            self.auxiliaryHostPaneRaw = WorkspacePaneID(rawValue: rawHost)?.rawValue ?? WorkspacePaneID.left.rawValue
            return
        }

        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let primaryTabs = try legacy.decodeIfPresent([String].self, forKey: .primaryTabKeys) ?? []
        let primarySelected = try legacy.decodeIfPresent(String.self, forKey: .primarySelectedKey)
        let primaryPages = try legacy.decodeIfPresent([String: Int].self, forKey: .primaryPageByKey) ?? [:]
        let secondaryTabs = try legacy.decodeIfPresent([String].self, forKey: .secondaryTabKeys) ?? []
        let secondarySelected = try legacy.decodeIfPresent(String.self, forKey: .secondarySelectedKey)
        let secondaryPages = try legacy.decodeIfPresent([String: Int].self, forKey: .secondaryPageByKey) ?? [:]
        let legacyFocus = try legacy.decodeIfPresent(String.self, forKey: .focusedPaneRaw) ?? "primary"
        let legacySplitActive = try legacy.decodeIfPresent(Bool.self, forKey: .isSplitActive) ?? false
        let legacySwapped = try legacy.decodeIfPresent(Bool.self, forKey: .isSplitSwapped) ?? false
        let legacyRatio = try legacy.decodeIfPresent(Double.self, forKey: .splitRatio) ?? 0.50
        let legacyAux = try legacy.decodeIfPresent(String.self, forKey: .auxiliaryModeRaw) ?? WorkspaceInspectorMode.none.rawValue

        if legacySwapped {
            self.leftTabKeys = secondaryTabs
            self.leftSelectedKey = secondarySelected
            self.leftPageByKey = secondaryPages
            self.rightTabKeys = primaryTabs
            self.rightSelectedKey = primarySelected
            self.rightPageByKey = primaryPages
            self.splitRatio = SplitRatioAllocator.invert(legacyRatio)
            self.auxiliaryHostPaneRaw = WorkspacePaneID.right.rawValue
        } else {
            self.leftTabKeys = primaryTabs
            self.leftSelectedKey = primarySelected
            self.leftPageByKey = primaryPages
            self.rightTabKeys = secondaryTabs
            self.rightSelectedKey = secondarySelected
            self.rightPageByKey = secondaryPages
            self.splitRatio = SplitRatioAllocator.clamp(legacyRatio)
            self.auxiliaryHostPaneRaw = WorkspacePaneID.left.rawValue
        }

        switch legacyFocus {
        case "primary":
            self.focusedPaneRaw = (legacySwapped ? WorkspacePaneID.right : WorkspacePaneID.left).rawValue
        case "secondary":
            self.focusedPaneRaw = (legacySwapped ? WorkspacePaneID.left : WorkspacePaneID.right).rawValue
        case WorkspacePaneID.left.rawValue, WorkspacePaneID.right.rawValue:
            self.focusedPaneRaw = legacyFocus
        default:
            self.focusedPaneRaw = WorkspacePaneID.left.rawValue
        }

        self.isSplitActive = legacySplitActive
        self.auxiliaryModeRaw = (WorkspaceInspectorMode(rawValue: legacyAux) ?? .none).rawValue
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(leftTabKeys, forKey: .leftTabKeys)
        try container.encodeIfPresent(leftSelectedKey, forKey: .leftSelectedKey)
        try container.encode(leftPageByKey, forKey: .leftPageByKey)
        try container.encode(rightTabKeys, forKey: .rightTabKeys)
        try container.encodeIfPresent(rightSelectedKey, forKey: .rightSelectedKey)
        try container.encode(rightPageByKey, forKey: .rightPageByKey)
        try container.encode(focusedPaneRaw, forKey: .focusedPaneRaw)
        try container.encode(isSplitActive, forKey: .isSplitActive)
        try container.encode(splitRatio, forKey: .splitRatio)
        try container.encode(auxiliaryModeRaw, forKey: .auxiliaryModeRaw)
        try container.encode(auxiliaryHostPaneRaw, forKey: .auxiliaryHostPaneRaw)
    }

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
    case left = "left"
    case right = "right"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .left: return "左窗"
        case .right: return "右窗"
        }
    }

    var shortTag: String {
        switch self {
        case .left: return "左"
        case .right: return "右"
        }
    }

    var opposite: WorkspacePaneID {
        self == .left ? .right : .left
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

    static func invert(_ value: Double) -> Double {
        clamp(1.0 - clamp(value))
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
    let instanceID = UUID()
    var paneID: WorkspacePaneID
    var id: UUID { instanceID }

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

    func mergeTabs(from other: DocumentPaneState) {
        var knownKeys = Set(tabs.map(\.logicalKey))
        for tab in other.tabs where knownKeys.insert(tab.logicalKey).inserted {
            tabs.append(tab)
        }
        for (key, page) in other.pageIndexByKey where pageIndexByKey[key] == nil {
            pageIndexByKey[key] = max(0, page)
        }
        for (key, total) in other.totalPagesByKey where totalPagesByKey[key] == nil {
            totalPagesByKey[key] = max(0, total)
        }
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
    private(set) var leftPane: DocumentPaneState
    private(set) var rightPane: DocumentPaneState

    @Published var focusedPaneID: WorkspacePaneID = .left
    @Published var isSplitActive: Bool = false
    @Published var auxiliaryMode: WorkspaceInspectorMode = .none
    @Published var auxiliaryHostPaneID: WorkspacePaneID = .left

    private var paneCancellables: [UUID: AnyCancellable] = [:]

    var onInkDirtyForSync: ((DocumentNode, Set<Int>) -> Void)? {
        didSet {
            bindInkDirtyCallback(for: leftPane)
            bindInkDirtyCallback(for: rightPane)
        }
    }

    init() {
        let left = DocumentPaneState(paneID: .left)
        let right = DocumentPaneState(paneID: .right)
        self.leftPane = left
        self.rightPane = right
        configurePane(left)
        configurePane(right)
    }

    private func configurePane(_ pane: DocumentPaneState) {
        paneCancellables[pane.instanceID] = pane.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        bindInkDirtyCallback(for: pane)
    }

    private func bindInkDirtyCallback(for pane: DocumentPaneState) {
        pane.pdfController.onInkDirtyForSync = { [weak pane, weak self] dirtyPages in
            guard let self,
                  let doc = pane?.selectedDocument,
                  doc.kind == .pdf,
                  !dirtyPages.isEmpty else { return }
            self.onInkDirtyForSync?(doc, dirtyPages)
        }
    }

    var allPanes: [DocumentPaneState] {
        [leftPane, rightPane]
    }

    var allOpenDocumentKeys: Set<String> {
        Set(allPanes.flatMap { $0.tabs.map(\.logicalKey) })
    }

    var focusedPane: DocumentPaneState {
        if isSplitActive && auxiliaryMode != .none {
            return pane(for: auxiliaryHostPaneID)
        }
        if isSplitActive && focusedPaneID == .right && rightPane.selectedDocument != nil {
            return rightPane
        }
        return leftPane
    }

    func pane(for id: WorkspacePaneID) -> DocumentPaneState {
        id == .left ? leftPane : rightPane
    }

    var isShowingDualDocuments: Bool {
        isSplitActive && auxiliaryMode == .none && leftPane.selectedDocument != nil && rightPane.selectedDocument != nil
    }

    var isSamePDFDualEditing: Bool {
        guard isShowingDualDocuments,
              let leftDoc = leftPane.selectedDocument,
              let rightDoc = rightPane.selectedDocument else {
            return false
        }
        return leftDoc.kind == .pdf && leftDoc.logicalKey == rightDoc.logicalKey
    }

    func focusPane(_ id: WorkspacePaneID, workspaceStore: WorkspaceStore? = nil) {
        if isSplitActive && auxiliaryMode != .none {
            guard id == auxiliaryHostPaneID else { return }
        } else {
            guard id == .left || (isSplitActive && rightPane.selectedDocument != nil) else { return }
        }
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
        let requestedID = targetPaneID ?? focusedPane.paneID
        let isSwappedSingleAux = isSplitActive && auxiliaryMode != .none && auxiliaryHostPaneID == .right && rightPane.selectedDocument != nil
        let destinationID: WorkspacePaneID = (requestedID == .right && leftPane.selectedDocument == nil && !isSwappedSingleAux) ? .left : requestedID
        let savedPage = initialPage ?? workspaceStore.savedPageIndex(for: node.logicalKey)
        workspaceStore.registerOpenedDocument(node, pageIndex: savedPage)

        if auxiliaryMode != .none && auxiliaryHostPaneID != destinationID {
            auxiliaryMode = .none
        }

        if destinationID == .right {
            isSplitActive = true
            rightPane.openDocument(node, atPage: initialPage, fallbackSavedPage: savedPage)
        } else {
            leftPane.openDocument(node, atPage: initialPage, fallbackSavedPage: savedPage)
            if rightPane.selectedDocument == nil && auxiliaryMode == .none {
                isSplitActive = false
            }
        }
        focusedPaneID = destinationID
        syncWorkspaceTabsAndSelection(to: workspaceStore)
    }

    @discardableResult
    func openInOppositePane(
        _ node: DocumentNode,
        atPage initialPage: Int? = nil,
        workspaceStore: WorkspaceStore
    ) -> WorkspacePaneID {
        guard !node.isDirectory else { return focusedPane.paneID }
        if leftPane.selectedDocument == nil {
            openDocument(node, in: .left, atPage: initialPage, workspaceStore: workspaceStore)
            return .left
        }
        let targetID: WorkspacePaneID = isSplitActive ? focusedPane.paneID.opposite : .right
        if auxiliaryMode != .none {
            auxiliaryMode = .none
        }
        openDocument(node, in: targetID, atPage: initialPage, workspaceStore: workspaceStore)
        return targetID
    }

    @discardableResult
    func splitCurrentDocumentForReadingAndAnswering(
        from sourcePaneID: WorkspacePaneID? = nil,
        workspaceStore: WorkspaceStore
    ) -> (leftPage: Int, rightPage: Int)? {
        let preferredSourceID = sourcePaneID ?? focusedPane.paneID
        let preferredPane = pane(for: preferredSourceID)
        guard let activeDoc = preferredPane.selectedDocument
            ?? focusedPane.selectedDocument
            ?? leftPane.selectedDocument
            ?? rightPane.selectedDocument
            ?? workspaceStore.selectedDocument else {
            return nil
        }

        if isShowingDualDocuments, preferredPane.selectedDocument != nil {
            let currentPage = preferredPane.currentPageIndex
            let total = max(preferredPane.currentTotalPages, 1)
            let oppositeID = preferredPane.paneID.opposite
            let oppositePane = pane(for: oppositeID)
            let targetPage: Int
            if activeDoc.kind == .pdf && total > 1 {
                if currentPage + 1 < total {
                    targetPage = currentPage + 1
                } else {
                    let adjusted = max(0, currentPage - 1)
                    preferredPane.jumpToPage(adjusted)
                    targetPage = currentPage
                }
            } else {
                targetPage = currentPage
            }
            oppositePane.openDocument(activeDoc, atPage: targetPage, fallbackSavedPage: targetPage)
            auxiliaryMode = .none
            isSplitActive = true
            focusedPaneID = oppositeID
            syncWorkspaceTabsAndSelection(to: workspaceStore)
            return (leftPane.currentPageIndex + 1, rightPane.currentPageIndex + 1)
        }

        let sourcePane = (preferredPane.selectedDocument != nil)
            ? preferredPane
            : ((focusedPane.selectedDocument != nil) ? focusedPane : leftPane)
        let currentPage = sourcePane.currentPageIndex
        let total = max(sourcePane.currentTotalPages, 1)

        if leftPane.selectedDocument?.logicalKey != activeDoc.logicalKey {
            leftPane.openDocument(activeDoc, atPage: currentPage, fallbackSavedPage: currentPage)
        }

        let leftPage = leftPane.currentPageIndex
        let rightTargetPage: Int
        if activeDoc.kind == .pdf && total > 1 {
            if leftPage + 1 < total {
                rightTargetPage = leftPage + 1
            } else {
                let adjustedLeft = max(0, leftPage - 1)
                leftPane.jumpToPage(adjustedLeft)
                rightTargetPage = leftPage
            }
        } else {
            rightTargetPage = leftPage
        }

        auxiliaryMode = .none
        isSplitActive = true
        rightPane.openDocument(activeDoc, atPage: rightTargetPage, fallbackSavedPage: rightTargetPage)
        focusedPaneID = .right
        syncWorkspaceTabsAndSelection(to: workspaceStore)
        return (leftPane.currentPageIndex + 1, rightTargetPage + 1)
    }

    @discardableResult
    func alignOtherPaneToNextPage(
        from sourcePaneID: WorkspacePaneID? = nil
    ) -> (targetPaneID: WorkspacePaneID, pageNumber: Int)? {
        let sourceID = sourcePaneID ?? focusedPane.paneID
        let sourcePane = pane(for: sourceID)
        guard let doc = sourcePane.selectedDocument else { return nil }
        let targetID = sourceID.opposite
        let targetPane = pane(for: targetID)
        let total = max(sourcePane.currentTotalPages, targetPane.currentTotalPages)
        let targetPage = total > 0 ? min(sourcePane.currentPageIndex + 1, total - 1) : sourcePane.currentPageIndex
        if targetPane.selectedDocument?.logicalKey != doc.logicalKey {
            targetPane.openDocument(doc, atPage: targetPage, fallbackSavedPage: targetPage)
        } else {
            targetPane.jumpToPage(targetPage)
        }
        auxiliaryMode = .none
        isSplitActive = true
        return (targetID, targetPage + 1)
    }

    func toggleAuxiliaryMode(_ mode: WorkspaceInspectorMode) {
        if mode == .none {
            let previousHost = auxiliaryHostPaneID
            auxiliaryMode = .none
            if pane(for: previousHost.opposite).selectedDocument != nil {
                isSplitActive = true
                focusedPaneID = previousHost
            } else {
                if previousHost == .right && rightPane.selectedDocument != nil && leftPane.selectedDocument == nil {
                    objectWillChange.send()
                    paneCancellables.removeValue(forKey: leftPane.instanceID)
                    let promoted = rightPane
                    promoted.paneID = .left
                    leftPane = promoted
                    let freshRight = DocumentPaneState(paneID: .right)
                    rightPane = freshRight
                    configurePane(freshRight)
                }
                isSplitActive = false
                focusedPaneID = .left
                auxiliaryHostPaneID = .left
            }
            return
        }
        if isSplitActive && auxiliaryMode == mode {
            toggleAuxiliaryMode(.none)
        } else {
            openAuxiliaryMode(mode, for: focusedPane.paneID)
        }
    }

    func openAuxiliaryMode(_ mode: WorkspaceInspectorMode, for hostPaneID: WorkspacePaneID) {
        if mode == .none {
            toggleAuxiliaryMode(.none)
            return
        }
        let resolvedHost: WorkspacePaneID = (hostPaneID == .right && rightPane.selectedDocument == nil) ? .left : hostPaneID
        auxiliaryHostPaneID = resolvedHost
        auxiliaryMode = mode
        isSplitActive = true
        focusedPaneID = resolvedHost
    }

    func swapPanes() {
        guard isSplitActive else { return }
        if auxiliaryMode == .none && rightPane.selectedDocument == nil {
            return
        }
        objectWillChange.send()
        let oldLeft = leftPane
        let oldRight = rightPane
        leftPane = oldRight
        rightPane = oldLeft
        leftPane.paneID = .left
        rightPane.paneID = .right
        if auxiliaryMode != .none {
            auxiliaryHostPaneID = auxiliaryHostPaneID.opposite
            focusedPaneID = auxiliaryHostPaneID
        } else {
            focusedPaneID = focusedPaneID.opposite
            auxiliaryHostPaneID = auxiliaryHostPaneID.opposite
        }
    }

    func closePane(
        _ paneID: WorkspacePaneID,
        mergeTabsIntoRemaining: Bool = true,
        workspaceStore: WorkspaceStore
    ) {
        objectWillChange.send()
        switch paneID {
        case .right:
            rightPane.pdfController.flushPendingSaves()
            if mergeTabsIntoRemaining {
                leftPane.mergeTabs(from: rightPane)
            }
            paneCancellables.removeValue(forKey: rightPane.instanceID)
            let freshRight = DocumentPaneState(paneID: .right)
            rightPane = freshRight
            configurePane(freshRight)
        case .left:
            leftPane.pdfController.flushPendingSaves()
            if rightPane.selectedDocument != nil {
                if mergeTabsIntoRemaining {
                    rightPane.mergeTabs(from: leftPane)
                }
                paneCancellables.removeValue(forKey: leftPane.instanceID)
                let promoted = rightPane
                promoted.paneID = .left
                leftPane = promoted
                let freshRight = DocumentPaneState(paneID: .right)
                rightPane = freshRight
                configurePane(freshRight)
            } else {
                paneCancellables.removeValue(forKey: leftPane.instanceID)
                let freshLeft = DocumentPaneState(paneID: .left)
                leftPane = freshLeft
                configurePane(freshLeft)
            }
        }
        isSplitActive = false
        auxiliaryMode = .none
        focusedPaneID = .left
        auxiliaryHostPaneID = .left
        syncWorkspaceTabsAndSelection(to: workspaceStore)
    }

    func closeTab(_ node: DocumentNode, in paneID: WorkspacePaneID, workspaceStore: WorkspaceStore) {
        let targetPane = pane(for: paneID)
        let hasRemaining = targetPane.closeTab(node)
        if !hasRemaining {
            if isSplitActive && pane(for: paneID.opposite).selectedDocument != nil {
                closePane(paneID, mergeTabsIntoRemaining: false, workspaceStore: workspaceStore)
                return
            }
            isSplitActive = false
            auxiliaryMode = .none
            focusedPaneID = .left
            auxiliaryHostPaneID = .left
        }
        syncWorkspaceTabsAndSelection(to: workspaceStore)
    }

    func moveTab(_ node: DocumentNode, from sourcePaneID: WorkspacePaneID, workspaceStore: WorkspaceStore) {
        let sourcePane = pane(for: sourcePaneID)
        guard sourcePane.tabs.count > 1,
              sourcePane.tabs.contains(where: { $0.logicalKey == node.logicalKey }) else {
            return
        }
        let savedPage = sourcePane.pageIndex(for: node.logicalKey)
        sourcePane.closeTab(node)
        openDocument(node, in: sourcePaneID.opposite, atPage: savedPage, workspaceStore: workspaceStore)
    }

    func resetAllPanes() {
        objectWillChange.send()
        for existing in allPanes {
            existing.pdfController.flushPendingSaves()
            paneCancellables.removeValue(forKey: existing.instanceID)
        }
        let freshLeft = DocumentPaneState(paneID: .left)
        let freshRight = DocumentPaneState(paneID: .right)
        leftPane = freshLeft
        rightPane = freshRight
        configurePane(freshLeft)
        configurePane(freshRight)
        isSplitActive = false
        auxiliaryMode = .none
        focusedPaneID = .left
        auxiliaryHostPaneID = .left
    }

    func flushAllPendingSaves() {
        for pane in allPanes {
            pane.pdfController.flushPendingSaves()
        }
    }

    func reloadAllPDFDocuments() {
        leftPane.pdfController.reloadDocument()
        if isSplitActive {
            rightPane.pdfController.reloadDocument()
        }
    }

    func reconcileWithWorkspaceSelection(workspaceStore: WorkspaceStore) {
        guard let storeDoc = workspaceStore.selectedDocument else {
            if allPanes.allSatisfy({ $0.tabs.isEmpty }) {
                isSplitActive = false
                auxiliaryMode = .none
                focusedPaneID = .left
                auxiliaryHostPaneID = .left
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
        for doc in allPanes.flatMap(\.tabs) where seen.insert(doc.logicalKey).inserted {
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
            if allPanes.allSatisfy({ $0.selectedDocument == nil }) {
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
            leftTabKeys: leftPane.tabs.map(\.logicalKey),
            leftSelectedKey: leftPane.selectedDocument?.logicalKey,
            leftPageByKey: leftPane.pageIndexByKey,
            rightTabKeys: rightPane.tabs.map(\.logicalKey),
            rightSelectedKey: rightPane.selectedDocument?.logicalKey,
            rightPageByKey: rightPane.pageIndexByKey,
            focusedPaneRaw: focusedPaneID.rawValue,
            isSplitActive: isSplitActive,
            splitRatio: SplitRatioAllocator.clamp(splitRatio),
            auxiliaryModeRaw: auxiliaryMode.rawValue,
            auxiliaryHostPaneRaw: auxiliaryHostPaneID.rawValue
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

        let leftDocs = uniqueNodes(for: snapshot.leftTabKeys)
        let rightDocs = uniqueNodes(for: snapshot.rightTabKeys)
        let restoredAux = WorkspaceInspectorMode(rawValue: snapshot.auxiliaryModeRaw) ?? .none

        guard !leftDocs.isEmpty || !rightDocs.isEmpty else {
            return false
        }

        func populate(
            _ targetPane: DocumentPaneState,
            docs: [DocumentNode],
            selectedKey: String?,
            pageByKey: [String: Int]
        ) {
            targetPane.tabs = docs
            if let selKey = selectedKey,
               let selNode = docs.first(where: { $0.logicalKey == selKey }) {
                let page = max(0, pageByKey[selKey] ?? workspaceStore.savedPageIndex(for: selKey))
                targetPane.openDocument(selNode, atPage: page, fallbackSavedPage: page)
            } else if let first = docs.first {
                let page = max(0, pageByKey[first.logicalKey] ?? workspaceStore.savedPageIndex(for: first.logicalKey))
                targetPane.openDocument(first, atPage: page, fallbackSavedPage: page)
            } else {
                targetPane.selectedDocument = nil
                targetPane.requestedPageIndex = 0
            }
            for (key, page) in pageByKey where availableDocumentsByKey[key] != nil {
                targetPane.recordScrollPageChange(
                    pageIndex: max(0, page),
                    totalPages: targetPane.totalPages(for: key),
                    pageText: "",
                    for: key
                )
            }
        }

        populate(leftPane, docs: leftDocs, selectedKey: snapshot.leftSelectedKey, pageByKey: snapshot.leftPageByKey)
        populate(rightPane, docs: rightDocs, selectedKey: snapshot.rightSelectedKey, pageByKey: snapshot.rightPageByKey)

        let preferredAuxHost = WorkspacePaneID(rawValue: snapshot.auxiliaryHostPaneRaw) ?? .left
        let keepSwappedSingleAux = restoredAux != .none
            && snapshot.isSplitActive
            && preferredAuxHost == .right
            && leftPane.selectedDocument == nil
            && rightPane.selectedDocument != nil

        // If left ended up empty while right still has documents, promote right into left without losing instance state.
        var didPromoteRightToLeft = false
        if leftPane.selectedDocument == nil, rightPane.selectedDocument != nil, !keepSwappedSingleAux {
            objectWillChange.send()
            paneCancellables.removeValue(forKey: leftPane.instanceID)
            let promoted = rightPane
            promoted.paneID = .left
            leftPane = promoted
            let freshRight = DocumentPaneState(paneID: .right)
            rightPane = freshRight
            configurePane(freshRight)
            didPromoteRightToLeft = true
        }

        auxiliaryMode = restoredAux
        if rightPane.tabs.isEmpty && restoredAux == .none {
            isSplitActive = false
            focusedPaneID = .left
            auxiliaryHostPaneID = .left
        } else {
            isSplitActive = snapshot.isSplitActive
            let preferredHost: WorkspacePaneID = didPromoteRightToLeft ? .left : preferredAuxHost
            auxiliaryHostPaneID = (preferredHost == .right && rightPane.selectedDocument == nil) ? .left : preferredHost

            if restoredAux != .none && isSplitActive {
                focusedPaneID = auxiliaryHostPaneID
            } else {
                let preferredFocus = WorkspacePaneID(rawValue: snapshot.focusedPaneRaw) ?? .left
                focusedPaneID = (!didPromoteRightToLeft && preferredFocus == .right && isSplitActive && rightPane.selectedDocument != nil)
                    ? .right
                    : .left
            }
        }

        syncWorkspaceTabsAndSelection(to: workspaceStore)
        return true
    }
}

// MARK: - Ultra-Slim 36pt Multi-Document Tab Strip (Hidden in Single-Tab Unsplit Mode)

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
    let onMoveTabToOtherPane: (DocumentNode) -> Void
    let onShowFileImporter: () -> Void
    let onShowPageNavigator: () -> Void
    let onClosePane: (() -> Void)?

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
            .opacity((!isSplitActive || isFocused) ? 1.0 : 0.65)

            trailingCluster
                .padding(.trailing, StudyDesign.spacingS)
        }
        .frame(height: StudyDesign.paneTabBarHeight)
        .background(
            (!isSplitActive || isFocused)
                ? StudyDesign.elevatedSurface(colorScheme)
                : StudyDesign.paperSurface(colorScheme)
        )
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
        let canClose = pane.tabs.count > 1 || isSplitActive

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
                Label(tab.kind == .pdf ? "在另一窗双开 (P+1)" : "在另一窗打开", systemImage: "rectangle.split.2x1")
            }

            if pane.tabs.count > 1 {
                Button {
                    onMoveTabToOtherPane(tab)
                } label: {
                    Label("移至另一窗", systemImage: "arrow.left.arrow.right")
                }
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

            if let onClosePane, isSplitActive {
                StudyIconButton(
                    systemImage: "xmark",
                    accessibilityLabel: "关闭\(pane.paneID.label)并保留\(pane.paneID.opposite.label)",
                    size: 26,
                    action: onClosePane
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
                .font(.caption2.monospacedDigit().weight(isFocused ? .semibold : .medium))
                .foregroundStyle(isFocused ? accentColor : Color.secondary)
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(
                    isFocused
                        ? accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
                        : StudyDesign.mutedFill(colorScheme),
                    in: Capsule(style: .continuous)
                )
                .overlay {
                    if isFocused {
                        Capsule(style: .continuous)
                            .strokeBorder(
                                accentColor.opacity(colorScheme == .dark ? 0.40 : 0.24),
                                lineWidth: StudyDesign.hairlineWidth
                            )
                    }
                }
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
                    Label(isSplitActive ? "在另一窗对齐下一页 (P+1)" : "同卷双开 (P / P+1)", systemImage: "rectangle.split.2x1")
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
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("在此窗口新开文稿标签")
    }
}

// MARK: - Continuous 25%–75% Draggable Split Divider with Live Ratio HUD

struct SplitRatioDividerView: View {
    @Environment(\.colorScheme) private var colorScheme

    @Binding var splitRatio: Double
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
                .frame(width: isDragging ? 4 : 3, height: isDragging ? 48 : 36)

            if isDragging {
                Text(SplitRatioAllocator.percentageLabel(for: displayedRatio))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .studyOSGlassCapsule(prominent: true)
                    .fixedSize()
                    .offset(y: -48)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 8)
        .frame(maxHeight: .infinity)
        .overlay {
            Color.clear
                .frame(width: 24)
                .frame(maxHeight: .infinity)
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
                            let raw = base + Double(value.translation.width / max(1, totalAvailableWidth))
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
        }
        .accessibilityLabel("拖动调整左右窗口比例（25% 至 75%），双击恢复 50 比 50")
    }
}

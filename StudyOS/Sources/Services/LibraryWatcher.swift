import Foundation

/// Monitors a mounted security-scoped study folder (including iPadOS File Provider / Google Drive)
/// and debounces subitem change notifications back onto the main queue.
final class LibraryWatcher: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.studyos.app.filepresenter"
        q.maxConcurrentOperationCount = 1
        return q
    }()

    private let onChange: (URL?) -> Void
    private var debounceWorkItem: DispatchWorkItem?
    private var isRegistered = false

    init(folderURL: URL, onChange: @escaping (URL?) -> Void) {
        self.presentedItemURL = folderURL
        self.onChange = onChange
        super.init()
    }

    func start() {
        guard !isRegistered else { return }
        NSFileCoordinator.addFilePresenter(self)
        isRegistered = true
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        guard isRegistered else { return }
        NSFileCoordinator.removeFilePresenter(self)
        isRegistered = false
    }

    func presentedSubitemDidChange(at url: URL) {
        scheduleChange(url: url)
    }

    func presentedItemDidChange() {
        scheduleChange(url: presentedItemURL)
    }

    private func scheduleChange(url: URL?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.debounceWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.onChange(url)
            }
            self.debounceWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
        }
    }

    // MARK: - Coordinated Read & Cloud Download Helpers

    static func coordinatedReadData(from url: URL) -> Data? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        var readData: Data?
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordinatedURL in
            readData = try? Data(contentsOf: coordinatedURL)
        }
        return readData
    }

    static func ensureLocalDownload(for url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if values?.isUbiquitousItem == true,
           values?.ubiquitousItemDownloadingStatus != .current {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }
}

import Foundation

/// Persistent queue of documents & page indices that failed or timed out while uploading.
/// Stored in Application Support so offline strokes survive app restarts and auto-drain on recovery.
@MainActor
final class OfflineUploadQueue: ObservableObject {
    static let shared = OfflineUploadQueue()

    struct Entry: Codable, Equatable, Sendable {
        let relativePath: String
        var pageIndices: [Int]
        var notebookIndices: [Int]
        var updatedAt: TimeInterval
    }

    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.studyos.app.offline-queue", qos: .utility)
    @Published private(set) var entriesByPath: [String: Entry] = [:]

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent(".studyos-ink", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("offline_upload_queue.json")
        load()
    }

    var isEmpty: Bool { entriesByPath.isEmpty }

    func enqueue(relativePath: String, pageIndices: Set<Int>?, notebookIndices: Set<Int>?) {
        let key = relativePath.precomposedStringWithCanonicalMapping
        guard !key.isEmpty else { return }
        var existing = entriesByPath[key] ?? Entry(
            relativePath: key,
            pageIndices: [],
            notebookIndices: [],
            updatedAt: Date().timeIntervalSince1970
        )
        if let pageIndices {
            existing.pageIndices = Array(Set(existing.pageIndices).union(pageIndices)).sorted()
        }
        if let notebookIndices {
            existing.notebookIndices = Array(Set(existing.notebookIndices).union(notebookIndices)).sorted()
        }
        existing.updatedAt = Date().timeIntervalSince1970
        entriesByPath[key] = existing
        saveAsync()
    }

    func markUploaded(relativePath: String, pageIndices: Set<Int>?, notebookIndices: Set<Int>?) {
        let key = relativePath.precomposedStringWithCanonicalMapping
        guard var existing = entriesByPath[key] else { return }
        if let pageIndices {
            existing.pageIndices = Array(Set(existing.pageIndices).subtracting(pageIndices)).sorted()
        } else {
            existing.pageIndices.removeAll()
        }
        if let notebookIndices {
            existing.notebookIndices = Array(Set(existing.notebookIndices).subtracting(notebookIndices)).sorted()
        } else if pageIndices == nil {
            existing.notebookIndices.removeAll()
        }
        if existing.pageIndices.isEmpty && existing.notebookIndices.isEmpty {
            entriesByPath.removeValue(forKey: key)
        } else {
            existing.updatedAt = Date().timeIntervalSince1970
            entriesByPath[key] = existing
        }
        saveAsync()
    }

    func pendingEntries() -> [Entry] {
        entriesByPath.values.sorted { $0.updatedAt < $1.updatedAt }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return
        }
        entriesByPath = decoded
    }

    private func saveAsync() {
        let snapshot = entriesByPath
        let targetURL = fileURL
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? SyncPathSanitizer.atomicWriteViaPartFile(data: data, to: targetURL)
        }
    }
}

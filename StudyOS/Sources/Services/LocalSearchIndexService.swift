import Foundation
import SQLite3

private let studyOSSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum LocalIndexSource: String, CaseIterable, Codable, Sendable {
    case pdf
    case ocr
    case ink
    case note
}

enum LocalMemoryScope: String, CaseIterable, Codable, Sendable {
    case doc
    case subject
    case global
}

enum LocalMemoryKind: String, CaseIterable, Codable, Sendable {
    case gap
    case note
    case mistake
    case summary
}

enum LocalMemoryOrigin: String, CaseIterable, Codable, Sendable {
    case user
    case `import`
    case assistant
}

struct LocalSearchResult: Identifiable, Equatable, Sendable {
    enum EntryKind: String, Codable, Sendable {
        case documentPage
        case memory
    }

    let id: String
    let entryKind: EntryKind
    let documentKey: String
    let pageIndex: Int
    let subject: String
    let title: String
    let source: LocalIndexSource?
    let memoryKind: LocalMemoryKind?
    let scope: LocalMemoryScope?
    let snippet: String
    let importance: Int
    let timestamp: TimeInterval
    let score: Double

    /// Maps document page hits cleanly into `StudyOCRSearchHit` for unified UI display.
    var asOCRSearchHit: StudyOCRSearchHit? {
        guard entryKind == .documentPage else { return nil }
        let mappedSource: StudyOCRSearchHit.Source
        switch source {
        case .pdf: mappedSource = .pdf
        case .ocr: mappedSource = .ocr
        case .ink: mappedSource = .ink
        case .note, .none: return nil
        }
        return StudyOCRSearchHit(
            id: id,
            pageIndex: pageIndex,
            snippet: snippet,
            source: mappedSource,
            wordBox: nil
        )
    }
}

struct LocalSearchQuery: Equatable, Sendable {
    var query: String
    var activeDocumentKey: String? = nil
    var activeSubject: String? = nil
    var filterScope: LocalMemoryScope? = nil
    var filterSubject: String? = nil
    var filterSource: LocalIndexSource? = nil
    var includeDocuments: Bool = true
    var includeMemories: Bool = true
    var limit: Int = 20
    var referenceDate: Date = Date()

    init(
        query: String,
        activeDocumentKey: String? = nil,
        activeSubject: String? = nil,
        filterScope: LocalMemoryScope? = nil,
        filterSubject: String? = nil,
        filterSource: LocalIndexSource? = nil,
        includeDocuments: Bool = true,
        includeMemories: Bool = true,
        limit: Int = 20,
        referenceDate: Date = Date()
    ) {
        self.query = query
        self.activeDocumentKey = activeDocumentKey
        self.activeSubject = activeSubject
        self.filterScope = filterScope
        self.filterSubject = filterSubject
        self.filterSource = filterSource
        self.includeDocuments = includeDocuments
        self.includeMemories = includeMemories
        self.limit = limit
        self.referenceDate = referenceDate
    }
}

struct LocalMemoryRecord: Identifiable, Codable, Equatable, Sendable {
    let id: Int64
    let subject: String
    let documentKey: String
    let pageIndex: Int
    let scope: LocalMemoryScope
    let kind: LocalMemoryKind
    let content: String
    let importance: Int
    let createdAt: TimeInterval
    let lastAccessedAt: TimeInterval
    let origin: LocalMemoryOrigin
}

struct LocalSearchRebuildPage: Sendable {
    let documentKey: String
    let pageIndex: Int
    let source: LocalIndexSource
    let subject: String
    let title: String
    let text: String
    let contentFingerprint: String
    let updatedAt: TimeInterval
}

/// ICU-free tokenizer generating ASCII words + CJK unigrams/bigrams for portable SQLite FTS5 matching.
enum LocalSearchTokenizer {
    private static func isASCIIWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39)
            || (v >= 0x61 && v <= 0x7A)
            || v == 0x5F
    }

    private static func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x3040 && v <= 0x30FF)
            || (v >= 0xAC00 && v <= 0xD7AF)
    }

    static func tokenizeForIndex(_ text: String) -> String {
        let lowered = text.lowercased()
        var tokens: [String] = []
        var asciiBuf: [Unicode.Scalar] = []
        var cjkBuf: [Unicode.Scalar] = []

        func flushASCII() {
            if !asciiBuf.isEmpty {
                var s = String.UnicodeScalarView()
                s.append(contentsOf: asciiBuf)
                tokens.append(String(s))
                asciiBuf.removeAll(keepingCapacity: true)
            }
        }

        func flushCJK() {
            guard !cjkBuf.isEmpty else { return }
            for scalar in cjkBuf {
                tokens.append(String(scalar))
            }
            if cjkBuf.count >= 2 {
                for i in 0..<(cjkBuf.count - 1) {
                    var pair = String.UnicodeScalarView()
                    pair.append(cjkBuf[i])
                    pair.append(cjkBuf[i + 1])
                    tokens.append(String(pair))
                }
            }
            cjkBuf.removeAll(keepingCapacity: true)
        }

        for scalar in lowered.unicodeScalars {
            if isASCIIWordScalar(scalar) {
                flushCJK()
                asciiBuf.append(scalar)
            } else if isCJKScalar(scalar) {
                flushASCII()
                cjkBuf.append(scalar)
            } else {
                flushASCII()
                flushCJK()
            }
        }
        flushASCII()
        flushCJK()
        return tokens.joined(separator: " ")
    }

    static func buildFTSMatchQuery(_ rawQuery: String) -> String? {
        let lowered = rawQuery.lowercased()
        var terms: [String] = []
        var seen: Set<String> = []
        var asciiBuf: [Unicode.Scalar] = []
        var cjkBuf: [Unicode.Scalar] = []

        func appendTerm(_ term: String) {
            guard !term.isEmpty, terms.count < 24, seen.insert(term).inserted else { return }
            terms.append(term)
        }

        func flushASCII() {
            if !asciiBuf.isEmpty {
                var s = String.UnicodeScalarView()
                s.append(contentsOf: asciiBuf)
                appendTerm(String(s))
                asciiBuf.removeAll(keepingCapacity: true)
            }
        }

        func flushCJK() {
            guard !cjkBuf.isEmpty else { return }
            if cjkBuf.count == 1 {
                appendTerm(String(cjkBuf[0]))
            } else {
                for i in 0..<(cjkBuf.count - 1) {
                    var pair = String.UnicodeScalarView()
                    pair.append(cjkBuf[i])
                    pair.append(cjkBuf[i + 1])
                    appendTerm(String(pair))
                }
            }
            cjkBuf.removeAll(keepingCapacity: true)
        }

        for scalar in lowered.unicodeScalars {
            if isASCIIWordScalar(scalar) {
                flushCJK()
                asciiBuf.append(scalar)
            } else if isCJKScalar(scalar) {
                flushASCII()
                cjkBuf.append(scalar)
            } else {
                flushASCII()
                flushCJK()
            }
        }
        flushASCII()
        flushCJK()

        guard !terms.isEmpty else { return nil }
        return terms.map { term in
            let escaped = term.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }.joined(separator: " AND ")
    }

    static func extractQueryTerms(_ rawQuery: String) -> [String] {
        let lowered = rawQuery.lowercased()
        return lowered
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}

/// Deterministic vector-free hybrid scorer combining BM25, scope, recency, and importance.
enum LocalSearchScoring {
    static let lexicalWeight: Double = 0.45
    static let scopeWeight: Double = 0.25
    static let recencyWeight: Double = 0.15
    static let importanceWeight: Double = 0.15
    static let recencyHalfLifeDays: Double = 14.0

    static func computeScore(
        rawBM25: Double,
        scopeMatch: Double,
        ageSeconds: TimeInterval,
        importanceNormalized: Double
    ) -> Double {
        let positiveBM25 = max(0.0, -rawBM25)
        let bm25Norm = positiveBM25 / (1.0 + positiveBM25)
        let ageDays = max(0.0, ageSeconds / 86400.0)
        let recency = exp(-log(2.0) / recencyHalfLifeDays * ageDays)
        let clampedScope = min(1.0, max(0.0, scopeMatch))
        let clampedImportance = min(1.0, max(0.0, importanceNormalized))
        return lexicalWeight * bm25Norm
            + scopeWeight * clampedScope
            + recencyWeight * recency
            + importanceWeight * clampedImportance
    }
}

/// Local, reconstructible SQLite3 + FTS5 projection for cross-document search and study memories.
/// Excluded from cloud sync and safe to delete & rebuild from source files at any time.
final class LocalSearchIndexService: @unchecked Sendable {
    static let shared = LocalSearchIndexService()
    static let schemaVersion: Int = 1

    private let databaseURL: URL
    private let dbQueue = DispatchQueue(label: "com.studyos.app.local-fts-index", qos: .utility)
    private let recoveryLock = NSLock()
    private var _didRecoverFromCorruption: Bool = false
    private var db: OpaquePointer?

    var didRecoverFromCorruption: Bool {
        recoveryLock.lock()
        defer { recoveryLock.unlock() }
        return _didRecoverFromCorruption
    }

    init(databaseURL: URL? = nil) {
        if let databaseURL {
            self.databaseURL = databaseURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.databaseURL = appSupport
                .appendingPathComponent("StudyOS", isDirectory: true)
                .appendingPathComponent("LocalIndex", isDirectory: true)
                .appendingPathComponent("studyos_index.sqlite")
        }
    }

    deinit {
        if let handle = db {
            sqlite3_close(handle)
            db = nil
        }
    }

    // MARK: - Lifecycle & Corruption Recovery

    func resetAndCloseForRebuild() {
        dbQueue.sync {
            closeLocked()
            removeDatabaseFilesLocked()
        }
    }

    private func closeLocked() {
        if let handle = db {
            sqlite3_close(handle)
            db = nil
        }
    }

    private func removeDatabaseFilesLocked() {
        let fm = FileManager.default
        let base = databaseURL.path
        for suffix in ["", "-wal", "-shm"] {
            try? fm.removeItem(atPath: base + suffix)
        }
    }

    private func setRecoveredFlag(_ value: Bool) {
        recoveryLock.lock()
        _didRecoverFromCorruption = value
        recoveryLock.unlock()
    }

    private func excludeFromBackupLocked() {
        var mutableURL = databaseURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    private func ensureOpenLocked() -> Bool {
        if db != nil { return true }

        let dir = databaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if openAndValidateLocked() {
            excludeFromBackupLocked()
            return true
        }

        // Recovery path: remove corrupt/outdated DB files and recreate cleanly.
        closeLocked()
        removeDatabaseFilesLocked()
        setRecoveredFlag(true)

        if openAndValidateLocked() {
            excludeFromBackupLocked()
            return true
        }
        closeLocked()
        return false
    }

    private func openAndValidateLocked() -> Bool {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            if let handle { sqlite3_close(handle) }
            return false
        }
        db = opened

        sqlite3_busy_timeout(opened, 3000)
        guard executeSimpleLocked("PRAGMA journal_mode=WAL;"),
              executeSimpleLocked("PRAGMA synchronous=NORMAL;"),
              executeSimpleLocked("PRAGMA foreign_keys=ON;") else {
            return false
        }

        // Quick integrity check fails on garbage or truncated SQLite files.
        guard verifyQuickCheckLocked() else {
            return false
        }

        if tableExistsLocked("meta") {
            let storedVersion = readMetaValueLocked(key: "schema_version")
            if let storedVersion, Int(storedVersion) != Self.schemaVersion {
                return false
            }
        }

        guard createSchemaLocked() else {
            return false
        }
        return true
    }

    private func verifyQuickCheckLocked() -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check(1);", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else {
            return false
        }
        return String(cString: cStr).lowercased() == "ok"
    }

    private func tableExistsLocked(_ tableName: String) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: tableName)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func readMetaValueLocked(key: String) -> String? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        let sql = "SELECT value FROM meta WHERE key=? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        guard sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func createSchemaLocked() -> Bool {
        let statements = [
            """
            CREATE TABLE IF NOT EXISTS meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS docs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                document_key TEXT NOT NULL,
                page_index INTEGER NOT NULL,
                source TEXT NOT NULL,
                subject TEXT NOT NULL DEFAULT '',
                title TEXT NOT NULL DEFAULT '',
                content TEXT NOT NULL,
                content_fingerprint TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL,
                UNIQUE(document_key, page_index, source)
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_docs_key ON docs(document_key);",
            "CREATE INDEX IF NOT EXISTS idx_docs_subject ON docs(subject);",
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS docs_fts USING fts5(
                tokens,
                title_tokens,
                tokenize='unicode61 remove_diacritics 2'
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS memories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                subject TEXT NOT NULL DEFAULT '',
                document_key TEXT NOT NULL DEFAULT '',
                page_index INTEGER NOT NULL DEFAULT 0,
                scope TEXT NOT NULL DEFAULT 'doc',
                kind TEXT NOT NULL DEFAULT 'note',
                content TEXT NOT NULL,
                importance INTEGER NOT NULL DEFAULT 3,
                created_at REAL NOT NULL,
                last_accessed_at REAL NOT NULL,
                origin TEXT NOT NULL DEFAULT 'user'
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_memories_doc ON memories(document_key);",
            "CREATE INDEX IF NOT EXISTS idx_memories_subject ON memories(subject);",
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
                tokens,
                tokenize='unicode61 remove_diacritics 2'
            );
            """
        ]

        for sql in statements {
            if !executeSimpleLocked(sql) {
                return false
            }
        }
        return upsertMetaLocked(key: "schema_version", value: String(Self.schemaVersion))
    }

    private func upsertMetaLocked(key: String, value: String) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = "INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        bindText(stmt, index: 2, value: value)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func executeSimpleLocked(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, studyOSSQLiteTransient)
    }

    private func readText(_ stmt: OpaquePointer, column: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: ptr)
    }

    // MARK: - Document Indexing

    func upsertPageAsync(
        documentKey: String,
        pageIndex: Int,
        source: LocalIndexSource,
        subject: String = "",
        title: String = "",
        text: String,
        contentFingerprint: String = "",
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        dbQueue.async { [weak self] in
            self?.upsertPageLocked(
                documentKey: documentKey,
                pageIndex: pageIndex,
                source: source,
                subject: subject,
                title: title,
                text: text,
                contentFingerprint: contentFingerprint,
                updatedAt: updatedAt
            )
        }
    }

    @discardableResult
    func upsertPage(
        documentKey: String,
        pageIndex: Int,
        source: LocalIndexSource,
        subject: String = "",
        title: String = "",
        text: String,
        contentFingerprint: String = "",
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        dbQueue.sync {
            upsertPageLocked(
                documentKey: documentKey,
                pageIndex: pageIndex,
                source: source,
                subject: subject,
                title: title,
                text: text,
                contentFingerprint: contentFingerprint,
                updatedAt: updatedAt
            )
        }
    }

    @discardableResult
    private func upsertPageLocked(
        documentKey: String,
        pageIndex: Int,
        source: LocalIndexSource,
        subject: String,
        title: String,
        text: String,
        contentFingerprint: String,
        updatedAt: TimeInterval
    ) -> Bool {
        guard !documentKey.isEmpty, ensureOpenLocked(), let db else { return false }
        let safePage = max(0, pageIndex)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard executeSimpleLocked("BEGIN IMMEDIATE;") else { return false }
        var existingID: Int64?
        do {
            var findStmt: OpaquePointer?
            let findSQL = "SELECT id FROM docs WHERE document_key=? AND page_index=? AND source=? LIMIT 1;"
            if sqlite3_prepare_v2(db, findSQL, -1, &findStmt, nil) == SQLITE_OK, let findStmt {
                bindText(findStmt, index: 1, value: documentKey)
                sqlite3_bind_int(findStmt, 2, Int32(safePage))
                bindText(findStmt, index: 3, value: source.rawValue)
                if sqlite3_step(findStmt) == SQLITE_ROW {
                    existingID = sqlite3_column_int64(findStmt, 0)
                }
                sqlite3_finalize(findStmt)
            }
        }

        if trimmedText.isEmpty {
            if let existingID {
                _ = deleteDocRowLocked(id: existingID)
            }
            return executeSimpleLocked("COMMIT;")
        }

        let targetID: Int64
        if let existingID {
            var updStmt: OpaquePointer?
            let updSQL = """
            UPDATE docs
               SET subject=?, title=?, content=?, content_fingerprint=?, updated_at=?
             WHERE id=?;
            """
            guard sqlite3_prepare_v2(db, updSQL, -1, &updStmt, nil) == SQLITE_OK, let updStmt else {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
            bindText(updStmt, index: 1, value: subject)
            bindText(updStmt, index: 2, value: title)
            bindText(updStmt, index: 3, value: trimmedText)
            bindText(updStmt, index: 4, value: contentFingerprint)
            sqlite3_bind_double(updStmt, 5, updatedAt)
            sqlite3_bind_int64(updStmt, 6, existingID)
            let ok = sqlite3_step(updStmt) == SQLITE_DONE
            sqlite3_finalize(updStmt)
            guard ok else {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
            targetID = existingID
            guard executeDeleteFTSEntryLocked(table: "docs_fts", rowid: targetID) else {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
        } else {
            var insStmt: OpaquePointer?
            let insSQL = """
            INSERT INTO docs(document_key, page_index, source, subject, title, content, content_fingerprint, updated_at)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?);
            """
            guard sqlite3_prepare_v2(db, insSQL, -1, &insStmt, nil) == SQLITE_OK, let insStmt else {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
            bindText(insStmt, index: 1, value: documentKey)
            sqlite3_bind_int(insStmt, 2, Int32(safePage))
            bindText(insStmt, index: 3, value: source.rawValue)
            bindText(insStmt, index: 4, value: subject)
            bindText(insStmt, index: 5, value: title)
            bindText(insStmt, index: 6, value: trimmedText)
            bindText(insStmt, index: 7, value: contentFingerprint)
            sqlite3_bind_double(insStmt, 8, updatedAt)
            let ok = sqlite3_step(insStmt) == SQLITE_DONE
            sqlite3_finalize(insStmt)
            guard ok else {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
            targetID = sqlite3_last_insert_rowid(db)
        }

        let contentTokens = LocalSearchTokenizer.tokenizeForIndex(trimmedText)
        let titleTokens = LocalSearchTokenizer.tokenizeForIndex(title)
        var ftsStmt: OpaquePointer?
        let ftsSQL = "INSERT INTO docs_fts(rowid, tokens, title_tokens) VALUES(?, ?, ?);"
        guard sqlite3_prepare_v2(db, ftsSQL, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt else {
            _ = executeSimpleLocked("ROLLBACK;")
            return false
        }
        sqlite3_bind_int64(ftsStmt, 1, targetID)
        bindText(ftsStmt, index: 2, value: contentTokens)
        bindText(ftsStmt, index: 3, value: titleTokens)
        let ftsOK = sqlite3_step(ftsStmt) == SQLITE_DONE
        sqlite3_finalize(ftsStmt)
        guard ftsOK else {
            _ = executeSimpleLocked("ROLLBACK;")
            return false
        }
        return executeSimpleLocked("COMMIT;")
    }

    private func executeDeleteFTSEntryLocked(table: String, rowid: Int64) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = "DELETE FROM \(table) WHERE rowid=?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, rowid)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func deleteDocRowLocked(id: Int64) -> Bool {
        guard let db else { return false }
        _ = executeDeleteFTSEntryLocked(table: "docs_fts", rowid: id)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM docs WHERE id=?;", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    func removeDocumentAsync(documentKey: String) {
        dbQueue.async { [weak self] in
            _ = self?.removeDocumentLocked(documentKey: documentKey)
        }
    }

    @discardableResult
    func removeDocument(documentKey: String) -> Bool {
        dbQueue.sync {
            removeDocumentLocked(documentKey: documentKey)
        }
    }

    private func removeDocumentLocked(documentKey: String) -> Bool {
        guard ensureOpenLocked(), let db else { return false }
        guard executeSimpleLocked("BEGIN IMMEDIATE;") else { return false }
        var rowids: [Int64] = []
        var selectStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id FROM docs WHERE document_key=?;", -1, &selectStmt, nil) == SQLITE_OK,
           let selectStmt {
            bindText(selectStmt, index: 1, value: documentKey)
            while sqlite3_step(selectStmt) == SQLITE_ROW {
                rowids.append(sqlite3_column_int64(selectStmt, 0))
            }
            sqlite3_finalize(selectStmt)
        }
        for rowid in rowids {
            if !executeDeleteFTSEntryLocked(table: "docs_fts", rowid: rowid) {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
        }
        var delStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM docs WHERE document_key=?;", -1, &delStmt, nil) == SQLITE_OK,
              let delStmt else {
            _ = executeSimpleLocked("ROLLBACK;")
            return false
        }
        bindText(delStmt, index: 1, value: documentKey)
        let ok = sqlite3_step(delStmt) == SQLITE_DONE
        sqlite3_finalize(delStmt)
        guard ok else {
            _ = executeSimpleLocked("ROLLBACK;")
            return false
        }
        return executeSimpleLocked("COMMIT;")
    }

    // MARK: - Study Memories

    @discardableResult
    func remember(
        content: String,
        subject: String = "",
        documentKey: String = "",
        pageIndex: Int = 0,
        scope: LocalMemoryScope = .doc,
        kind: LocalMemoryKind = .note,
        importance: Int = 3,
        origin: LocalMemoryOrigin = .user,
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        lastAccessedAt: TimeInterval? = nil
    ) -> Int64? {
        dbQueue.sync {
            rememberLocked(
                content: content,
                subject: subject,
                documentKey: documentKey,
                pageIndex: pageIndex,
                scope: scope,
                kind: kind,
                importance: importance,
                origin: origin,
                createdAt: createdAt,
                lastAccessedAt: lastAccessedAt ?? createdAt
            )
        }
    }

    private func rememberLocked(
        content: String,
        subject: String,
        documentKey: String,
        pageIndex: Int,
        scope: LocalMemoryScope,
        kind: LocalMemoryKind,
        importance: Int,
        origin: LocalMemoryOrigin,
        createdAt: TimeInterval,
        lastAccessedAt: TimeInterval
    ) -> Int64? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, ensureOpenLocked(), let db else { return nil }
        let safeImportance = min(5, max(1, importance))
        let safePage = max(0, pageIndex)

        guard executeSimpleLocked("BEGIN IMMEDIATE;") else { return nil }
        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO memories(subject, document_key, page_index, scope, kind, content, importance, created_at, last_accessed_at, origin)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            _ = executeSimpleLocked("ROLLBACK;")
            return nil
        }
        bindText(stmt, index: 1, value: subject)
        bindText(stmt, index: 2, value: documentKey)
        sqlite3_bind_int(stmt, 3, Int32(safePage))
        bindText(stmt, index: 4, value: scope.rawValue)
        bindText(stmt, index: 5, value: kind.rawValue)
        bindText(stmt, index: 6, value: trimmed)
        sqlite3_bind_int(stmt, 7, Int32(safeImportance))
        sqlite3_bind_double(stmt, 8, createdAt)
        sqlite3_bind_double(stmt, 9, lastAccessedAt)
        bindText(stmt, index: 10, value: origin.rawValue)
        let ok = sqlite3_step(stmt) == SQLITE_DONE
        sqlite3_finalize(stmt)
        guard ok else {
            _ = executeSimpleLocked("ROLLBACK;")
            return nil
        }
        let rowid = sqlite3_last_insert_rowid(db)

        var ftsStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO memories_fts(rowid, tokens) VALUES(?, ?);", -1, &ftsStmt, nil) == SQLITE_OK,
              let ftsStmt else {
            _ = executeSimpleLocked("ROLLBACK;")
            return nil
        }
        sqlite3_bind_int64(ftsStmt, 1, rowid)
        bindText(ftsStmt, index: 2, value: LocalSearchTokenizer.tokenizeForIndex(trimmed))
        let ftsOK = sqlite3_step(ftsStmt) == SQLITE_DONE
        sqlite3_finalize(ftsStmt)
        guard ftsOK, executeSimpleLocked("COMMIT;") else {
            _ = executeSimpleLocked("ROLLBACK;")
            return nil
        }
        return rowid
    }

    @discardableResult
    func removeMemory(id: Int64) -> Bool {
        dbQueue.sync {
            guard ensureOpenLocked(), let db else { return false }
            guard executeSimpleLocked("BEGIN IMMEDIATE;") else { return false }
            _ = executeDeleteFTSEntryLocked(table: "memories_fts", rowid: id)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM memories WHERE id=?;", -1, &stmt, nil) == SQLITE_OK,
                  let stmt else {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
            sqlite3_bind_int64(stmt, 1, id)
            let ok = sqlite3_step(stmt) == SQLITE_DONE
            sqlite3_finalize(stmt)
            guard ok else {
                _ = executeSimpleLocked("ROLLBACK;")
                return false
            }
            return executeSimpleLocked("COMMIT;")
        }
    }

    // MARK: - Hybrid FTS5 Search

    func search(_ request: LocalSearchQuery) -> [LocalSearchResult] {
        dbQueue.sync {
            searchLocked(request)
        }
    }

    private func searchLocked(_ request: LocalSearchQuery) -> [LocalSearchResult] {
        guard let ftsQuery = LocalSearchTokenizer.buildFTSMatchQuery(request.query),
              request.limit > 0,
              ensureOpenLocked() else {
            return []
        }

        let candidateCap = max(40, request.limit * 4)
        let refTimestamp = request.referenceDate.timeIntervalSince1970
        let activeDoc = request.activeDocumentKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let activeSubject = request.activeSubject?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var results: [LocalSearchResult] = []

        if request.includeDocuments && request.filterScope == nil {
            results.append(contentsOf: searchDocsLocked(
                ftsQuery: ftsQuery,
                rawQuery: request.query,
                request: request,
                candidateCap: candidateCap,
                refTimestamp: refTimestamp,
                activeDoc: activeDoc,
                activeSubject: activeSubject
            ))
        }

        if request.includeMemories && request.filterSource == nil {
            results.append(contentsOf: searchMemoriesLocked(
                ftsQuery: ftsQuery,
                rawQuery: request.query,
                request: request,
                candidateCap: candidateCap,
                refTimestamp: refTimestamp,
                activeDoc: activeDoc,
                activeSubject: activeSubject
            ))
        }

        results.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-9 {
                return lhs.score > rhs.score
            }
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp > rhs.timestamp
            }
            return lhs.id < rhs.id
        }
        return Array(results.prefix(request.limit))
    }

    private func searchDocsLocked(
        ftsQuery: String,
        rawQuery: String,
        request: LocalSearchQuery,
        candidateCap: Int,
        refTimestamp: TimeInterval,
        activeDoc: String,
        activeSubject: String
    ) -> [LocalSearchResult] {
        guard let db else { return [] }
        var clauses: [String] = ["docs_fts MATCH ?"]
        if let filterSubject = request.filterSubject, !filterSubject.isEmpty {
            clauses.append("LOWER(d.subject) = LOWER(?)")
        }
        if let filterSource = request.filterSource {
            clauses.append("d.source = ?")
        }

        let sql = """
        SELECT d.document_key, d.page_index, d.source, d.subject, d.title, d.content, d.updated_at, bm25(docs_fts) AS rank
          FROM docs_fts
          JOIN docs d ON d.id = docs_fts.rowid
         WHERE \(clauses.joined(separator: " AND "))
         ORDER BY rank
         LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        bindText(stmt, index: bindIdx, value: ftsQuery)
        bindIdx += 1
        if let filterSubject = request.filterSubject, !filterSubject.isEmpty {
            bindText(stmt, index: bindIdx, value: filterSubject)
            bindIdx += 1
        }
        if let filterSource = request.filterSource {
            bindText(stmt, index: bindIdx, value: filterSource.rawValue)
            bindIdx += 1
        }
        sqlite3_bind_int(stmt, bindIdx, Int32(candidateCap))

        var out: [LocalSearchResult] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let docKey = readText(stmt, column: 0)
            let pageIndex = Int(sqlite3_column_int(stmt, 1))
            let sourceRaw = readText(stmt, column: 2)
            let subject = readText(stmt, column: 3)
            let title = readText(stmt, column: 4)
            let content = readText(stmt, column: 5)
            let updatedAt = sqlite3_column_double(stmt, 6)
            let rawBM25 = sqlite3_column_double(stmt, 7)

            let src = LocalIndexSource(rawValue: sourceRaw) ?? .ocr
            let scopeMatch: Double
            if !activeDoc.isEmpty && docKey == activeDoc {
                scopeMatch = 1.0
            } else if !activeSubject.isEmpty && subject.lowercased() == activeSubject {
                scopeMatch = 0.55
            } else {
                scopeMatch = 0.0
            }

            let importanceNorm = (src == .ink || src == .note) ? 0.65 : 0.50
            let score = LocalSearchScoring.computeScore(
                rawBM25: rawBM25,
                scopeMatch: scopeMatch,
                ageSeconds: max(0.0, refTimestamp - updatedAt),
                importanceNormalized: importanceNorm
            )

            out.append(
                LocalSearchResult(
                    id: "\(docKey)|\(pageIndex)|\(src.rawValue)",
                    entryKind: .documentPage,
                    documentKey: docKey,
                    pageIndex: pageIndex,
                    subject: subject,
                    title: title.isEmpty ? docKey : title,
                    source: src,
                    memoryKind: nil,
                    scope: !activeDoc.isEmpty && docKey == activeDoc ? .doc : .subject,
                    snippet: makeSnippet(content: content, rawQuery: rawQuery),
                    importance: (src == .ink || src == .note) ? 3 : 2,
                    timestamp: updatedAt,
                    score: score
                )
            )
        }
        return out
    }

    private func searchMemoriesLocked(
        ftsQuery: String,
        rawQuery: String,
        request: LocalSearchQuery,
        candidateCap: Int,
        refTimestamp: TimeInterval,
        activeDoc: String,
        activeSubject: String
    ) -> [LocalSearchResult] {
        guard let db else { return [] }
        var clauses: [String] = ["memories_fts MATCH ?"]
        if let filterSubject = request.filterSubject, !filterSubject.isEmpty {
            clauses.append("LOWER(m.subject) = LOWER(?)")
        }
        if let filterScope = request.filterScope {
            clauses.append("m.scope = ?")
        }

        let sql = """
        SELECT m.id, m.subject, m.document_key, m.page_index, m.scope, m.kind, m.content, m.importance, m.last_accessed_at, bm25(memories_fts) AS rank
          FROM memories_fts
          JOIN memories m ON m.id = memories_fts.rowid
         WHERE \(clauses.joined(separator: " AND "))
         ORDER BY rank
         LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        bindText(stmt, index: bindIdx, value: ftsQuery)
        bindIdx += 1
        if let filterSubject = request.filterSubject, !filterSubject.isEmpty {
            bindText(stmt, index: bindIdx, value: filterSubject)
            bindIdx += 1
        }
        if let filterScope = request.filterScope {
            bindText(stmt, index: bindIdx, value: filterScope.rawValue)
            bindIdx += 1
        }
        sqlite3_bind_int(stmt, bindIdx, Int32(candidateCap))

        var out: [LocalSearchResult] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let subject = readText(stmt, column: 1)
            let docKey = readText(stmt, column: 2)
            let pageIndex = Int(sqlite3_column_int(stmt, 3))
            let scope = LocalMemoryScope(rawValue: readText(stmt, column: 4)) ?? .doc
            let kind = LocalMemoryKind(rawValue: readText(stmt, column: 5)) ?? .note
            let content = readText(stmt, column: 6)
            let importance = Int(sqlite3_column_int(stmt, 7))
            let lastAccessed = sqlite3_column_double(stmt, 8)
            let rawBM25 = sqlite3_column_double(stmt, 9)

            let scopeMatch: Double
            if !activeDoc.isEmpty && docKey == activeDoc {
                scopeMatch = 1.0
            } else if !activeSubject.isEmpty && subject.lowercased() == activeSubject {
                scopeMatch = 0.55
            } else if scope == .global {
                scopeMatch = 0.25
            } else {
                scopeMatch = 0.0
            }

            let kindBoost = (kind == .mistake || kind == .gap) ? 0.15 : 0.0
            let importanceNorm = min(1.0, Double(max(1, min(5, importance)) - 1) / 4.0 + kindBoost)
            let score = LocalSearchScoring.computeScore(
                rawBM25: rawBM25,
                scopeMatch: scopeMatch,
                ageSeconds: max(0.0, refTimestamp - lastAccessed),
                importanceNormalized: importanceNorm
            )

            out.append(
                LocalSearchResult(
                    id: "memory|\(id)",
                    entryKind: .memory,
                    documentKey: docKey,
                    pageIndex: pageIndex,
                    subject: subject,
                    title: kind.rawValue,
                    source: nil,
                    memoryKind: kind,
                    scope: scope,
                    snippet: makeSnippet(content: content, rawQuery: rawQuery),
                    importance: importance,
                    timestamp: lastAccessed,
                    score: score
                )
            )
        }
        return out
    }

    // MARK: - Rebuild

    @discardableResult
    func rebuild(
        pages: [LocalSearchRebuildPage],
        memories: [LocalMemoryRecord] = []
    ) -> Int {
        dbQueue.sync {
            closeLocked()
            removeDatabaseFilesLocked()
            guard ensureOpenLocked() else { return 0 }

            var count = 0
            for page in pages {
                if upsertPageLocked(
                    documentKey: page.documentKey,
                    pageIndex: page.pageIndex,
                    source: page.source,
                    subject: page.subject,
                    title: page.title,
                    text: page.text,
                    contentFingerprint: page.contentFingerprint,
                    updatedAt: page.updatedAt
                ) {
                    count += 1
                }
            }
            for mem in memories {
                if rememberLocked(
                    content: mem.content,
                    subject: mem.subject,
                    documentKey: mem.documentKey,
                    pageIndex: mem.pageIndex,
                    scope: mem.scope,
                    kind: mem.kind,
                    importance: mem.importance,
                    origin: mem.origin,
                    createdAt: mem.createdAt,
                    lastAccessedAt: mem.lastAccessedAt
                ) != nil {
                    count += 1
                }
            }
            return count
        }
    }

    private func makeSnippet(content: String, rawQuery: String) -> String {
        let radius = 24
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchRange: Range<String.Index>?
        if !trimmedQuery.isEmpty, let direct = content.range(of: trimmedQuery, options: [.caseInsensitive]) {
            matchRange = direct
        } else {
            let terms = LocalSearchTokenizer.extractQueryTerms(trimmedQuery)
            matchRange = terms.compactMap { content.range(of: $0, options: [.caseInsensitive]) }.first
        }

        if let range = matchRange {
            let start = content.index(range.lowerBound, offsetBy: -radius, limitedBy: content.startIndex) ?? content.startIndex
            let end = content.index(range.upperBound, offsetBy: radius, limitedBy: content.endIndex) ?? content.endIndex
            let raw = content[start..<end]
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let prefix = start > content.startIndex ? "…" : ""
            let suffix = end < content.endIndex ? "…" : ""
            return "\(prefix)\(raw)\(suffix)"
        }

        let compact = content
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return compact.count > 72 ? "\(compact.prefix(72))…" : compact
    }
}

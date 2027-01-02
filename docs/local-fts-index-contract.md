# Local SQLite FTS5 Search & Memory Index Contract

Clean-room local search and traceable study memory specification shared by StudyOS (`LocalSearchIndexService.swift`) and the stdlib Python CLI (`scripts/studyos_index.py`).

## Design Principles

- **No Vector DB / No Embeddings**: Pure system `SQLite3` + `FTS5` with portable ICU-free CJK unigram/bigram tokenization and deterministic hybrid ranking.
- **Reconstructible Projection**: Original PDFs, `.studyink` files, Markdown/TeX notes, and `ocr_index.json` coordinate files remain the single source of truth. `studyos_index.sqlite` is strictly a local, disposable projection (`isExcludedFromBackup = true`) and is **never** uploaded to cloud sync.
- **Automatic Recovery**: On startup, the index checks `PRAGMA quick_check(1)` and `meta.schema_version`. If corrupt or mismatched, the `.sqlite` / `-wal` / `-shm` files are removed and recreated cleanly without crashing the app.
- **Clean-Room Implementation**: Conceptual inspiration only (local FTS + scope/recency/importance scoring + reconstructible projection); zero external dependencies and zero copied source code.

## SQLite Schema (`schema_version = 1`)

Default iOS path: `<Application Support>/StudyOS/LocalIndex/studyos_index.sqlite` (WAL mode, `synchronous=NORMAL`, `busy_timeout=3000`).

```sql
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS docs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    document_key TEXT NOT NULL,
    page_index INTEGER NOT NULL,
    source TEXT NOT NULL,          -- pdf | ocr | ink | note
    subject TEXT NOT NULL DEFAULT '',
    title TEXT NOT NULL DEFAULT '',
    content TEXT NOT NULL,
    content_fingerprint TEXT NOT NULL DEFAULT '',
    updated_at REAL NOT NULL,
    UNIQUE(document_key, page_index, source)
);

CREATE VIRTUAL TABLE IF NOT EXISTS docs_fts USING fts5(
    tokens,
    title_tokens,
    tokenize='unicode61 remove_diacritics 2'
);

CREATE TABLE IF NOT EXISTS memories (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    subject TEXT NOT NULL DEFAULT '',
    document_key TEXT NOT NULL DEFAULT '',
    page_index INTEGER NOT NULL DEFAULT 0,
    scope TEXT NOT NULL DEFAULT 'doc',      -- doc | subject | global
    kind TEXT NOT NULL DEFAULT 'note',      -- gap | note | mistake | summary
    content TEXT NOT NULL,
    importance INTEGER NOT NULL DEFAULT 3,  -- 1..5
    created_at REAL NOT NULL,
    last_accessed_at REAL NOT NULL,
    origin TEXT NOT NULL DEFAULT 'user'     -- user | import | assistant
);

CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
    tokens,
    tokenize='unicode61 remove_diacritics 2'
);
```

## Tokenization & Deterministic Ranking

- **Index tokenization**: Lowercased ASCII alphanumeric/underscore words (`[a-z0-9_]+`) plus CJK unigrams and adjacent 2-character bigrams separated by spaces.
- **Query tokenization**: ASCII words plus CJK bigrams (unigram when length is 1), joined with `AND` (capped to 24 unique terms).
- **Hybrid Score**:

```text
bm25_norm = max(0, -raw_bm25) / (1 + max(0, -raw_bm25))
recency   = exp(-ln(2) / 14.0 * age_days)
score     = 0.45 * bm25_norm
          + 0.25 * scope_match
          + 0.15 * recency
          + 0.15 * importance_norm
```

- `scope_match`: `1.0` for matching `active_document_key`, `0.55` for matching `active_subject`, `0.25` for `global` memories, else `0.0`.
- `importance_norm`:
  - Document pages: `0.65` for `ink`/`note`, `0.50` for `pdf`/`ocr`.
  - Memories: `min(1.0, (importance - 1) / 4.0 + (0.15 if kind in {mistake, gap} else 0.0))`.

## CLI Contract (`scripts/studyos_index.py`)

```bash
# Search across documents & memories
python3 scripts/studyos_index.py --db /path/to/studyos_index.sqlite --json \
  search "导数单调性" --subject "数学" --limit 10

# Record a traceable memory / mistake mark
python3 scripts/studyos_index.py --db /path/to/studyos_index.sqlite --json \
  remember "求导后易漏讨论定义域断点" --subject "数学" --doc "02_数学/导数" --page 2 \
  --scope doc --kind mistake --importance 5

# Idempotently upsert one page
python3 scripts/studyos_index.py --db /path/to/studyos_index.sqlite --json \
  upsert-page --doc "02_数学/导数" --page 0 --source pdf --subject "数学" \
  --title "导数讲义" --text "函数单调性与导数符号"

# Remove all indexed rows for a document
python3 scripts/studyos_index.py --db /path/to/studyos_index.sqlite --json \
  remove-doc --doc "02_数学/导数"

# Rebuild from ocr_index.json, .md, and .tex files
python3 scripts/studyos_index.py --db /path/to/studyos_index.sqlite --json \
  rebuild --source-dir /path/to/library
```

Example `search --json` output:

```json
{
  "results": [
    {
      "id": "02_数学/导数|2|pdf",
      "entry_kind": "document_page",
      "document_key": "02_数学/导数",
      "page_index": 2,
      "subject": "数学",
      "title": "导数",
      "source": "pdf",
      "memory_kind": null,
      "scope": "subject",
      "snippet": "…导数单调性定理…",
      "importance": 2,
      "timestamp": 1760000000.0,
      "score": 0.712345
    }
  ],
  "recovered": false
}
```

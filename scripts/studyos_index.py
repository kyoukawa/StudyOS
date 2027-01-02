#!/usr/bin/env python3
"""StudyOS local SQLite FTS5 search & memory CLI.

Shares the exact schema, tokenization (ASCII words + CJK unigrams/bigrams),
and deterministic hybrid scoring constants with `LocalSearchIndexService.swift`.

Pure standard library implementation: no LLM calls, no API keys, no network access.
"""

from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path
import sqlite3
import sys
import time
from typing import Any

SCHEMA_VERSION = 1
LEXICAL_WEIGHT = 0.45
SCOPE_WEIGHT = 0.25
RECENCY_WEIGHT = 0.15
IMPORTANCE_WEIGHT = 0.15
RECENCY_HALF_LIFE_DAYS = 14.0

DEFAULT_DB_NAME = "studyos_index.sqlite"


def _is_ascii_word(ch: str) -> bool:
    code = ord(ch)
    return (0x30 <= code <= 0x39) or (0x61 <= code <= 0x7A) or code == 0x5F


def _is_cjk(ch: str) -> bool:
    code = ord(ch)
    return (
        (0x4E00 <= code <= 0x9FFF)
        or (0x3400 <= code <= 0x4DBF)
        or (0xF900 <= code <= 0xFAFF)
        or (0x3040 <= code <= 0x30FF)
        or (0xAC00 <= code <= 0xD7AF)
    )


def tokenize_for_index(text: str) -> str:
    lowered = text.lower()
    tokens: list[str] = []
    ascii_buf: list[str] = []
    cjk_buf: list[str] = []

    def flush_ascii() -> None:
        if ascii_buf:
            tokens.append("".join(ascii_buf))
            ascii_buf.clear()

    def flush_cjk() -> None:
        if not cjk_buf:
            return
        tokens.extend(cjk_buf)
        if len(cjk_buf) >= 2:
            for idx in range(len(cjk_buf) - 1):
                tokens.append(cjk_buf[idx] + cjk_buf[idx + 1])
        cjk_buf.clear()

    for ch in lowered:
        if _is_ascii_word(ch):
            flush_cjk()
            ascii_buf.append(ch)
        elif _is_cjk(ch):
            flush_ascii()
            cjk_buf.append(ch)
        else:
            flush_ascii()
            flush_cjk()
    flush_ascii()
    flush_cjk()
    return " ".join(tokens)


def build_fts_match_query(raw_query: str) -> str | None:
    lowered = raw_query.lower()
    terms: list[str] = []
    seen: set[str] = set()
    ascii_buf: list[str] = []
    cjk_buf: list[str] = []

    def add_term(term: str) -> None:
        if term and len(terms) < 24 and term not in seen:
            seen.add(term)
            terms.append(term)

    def flush_ascii() -> None:
        if ascii_buf:
            add_term("".join(ascii_buf))
            ascii_buf.clear()

    def flush_cjk() -> None:
        if not cjk_buf:
            return
        if len(cjk_buf) == 1:
            add_term(cjk_buf[0])
        else:
            for idx in range(len(cjk_buf) - 1):
                add_term(cjk_buf[idx] + cjk_buf[idx + 1])
        cjk_buf.clear()

    for ch in lowered:
        if _is_ascii_word(ch):
            flush_cjk()
            ascii_buf.append(ch)
        elif _is_cjk(ch):
            flush_ascii()
            cjk_buf.append(ch)
        else:
            flush_ascii()
            flush_cjk()
    flush_ascii()
    flush_cjk()

    if not terms:
        return None
    escaped = [f'"{term.replace(chr(34), chr(34) * 2)}"' for term in terms]
    return " AND ".join(escaped)


def compute_score(
    raw_bm25: float,
    scope_match: float,
    age_seconds: float,
    importance_normalized: float,
) -> float:
    positive_bm25 = max(0.0, -raw_bm25)
    bm25_norm = positive_bm25 / (1.0 + positive_bm25)
    age_days = max(0.0, age_seconds / 86400.0)
    recency = math.exp(-math.log(2.0) / RECENCY_HALF_LIFE_DAYS * age_days)
    clamped_scope = min(1.0, max(0.0, scope_match))
    clamped_importance = min(1.0, max(0.0, importance_normalized))
    return (
        LEXICAL_WEIGHT * bm25_norm
        + SCOPE_WEIGHT * clamped_scope
        + RECENCY_WEIGHT * recency
        + IMPORTANCE_WEIGHT * clamped_importance
    )


def _remove_db_files(db_path: Path) -> None:
    for suffix in ("", "-wal", "-shm"):
        candidate = Path(str(db_path) + suffix)
        if candidate.exists():
            candidate.unlink()


def _create_schema(conn: sqlite3.Connection) -> None:
    statements = [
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
        """,
    ]
    for sql in statements:
        conn.execute(sql)
    conn.execute(
        "INSERT INTO meta(key, value) VALUES('schema_version', ?) "
        "ON CONFLICT(key) DO UPDATE SET value=excluded.value;",
        (str(SCHEMA_VERSION),),
    )
    conn.commit()


def open_index(db_path: Path) -> tuple[sqlite3.Connection, bool]:
    """Opens and validates the SQLite FTS5 index, auto-recreating if corrupt or outdated."""
    db_path.parent.mkdir(parents=True, exist_ok=True)
    recovered = False

    for attempt in range(2):
        conn: sqlite3.Connection | None = None
        try:
            conn = sqlite3.connect(str(db_path), timeout=3.0)
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA synchronous=NORMAL;")
            conn.execute("PRAGMA busy_timeout=3000;")
            conn.execute("PRAGMA foreign_keys=ON;")
            check = conn.execute("PRAGMA quick_check(1);").fetchone()
            if not check or str(check[0]).lower() != "ok":
                raise sqlite3.DatabaseError("quick_check failed")

            has_meta = conn.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='meta' LIMIT 1;"
            ).fetchone()
            if has_meta:
                row = conn.execute(
                    "SELECT value FROM meta WHERE key='schema_version' LIMIT 1;"
                ).fetchone()
                if row and int(row[0]) != SCHEMA_VERSION:
                    raise sqlite3.DatabaseError("schema_version mismatch")

            _create_schema(conn)
            return conn, recovered
        except (sqlite3.DatabaseError, ValueError):
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass
            if attempt == 0:
                _remove_db_files(db_path)
                recovered = True
            else:
                raise
    raise RuntimeError("unreachable")


def upsert_page(
    conn: sqlite3.Connection,
    document_key: str,
    page_index: int,
    source: str,
    text: str,
    subject: str = "",
    title: str = "",
    content_fingerprint: str = "",
    updated_at: float | None = None,
) -> bool:
    if not document_key:
        return False
    safe_page = max(0, int(page_index))
    trimmed = text.strip()
    ts = float(updated_at if updated_at is not None else time.time())

    with conn:
        row = conn.execute(
            "SELECT id FROM docs WHERE document_key=? AND page_index=? AND source=? LIMIT 1;",
            (document_key, safe_page, source),
        ).fetchone()
        existing_id = int(row["id"]) if row else None

        if not trimmed:
            if existing_id is not None:
                conn.execute("DELETE FROM docs_fts WHERE rowid=?;", (existing_id,))
                conn.execute("DELETE FROM docs WHERE id=?;", (existing_id,))
            return True

        if existing_id is not None:
            conn.execute(
                "UPDATE docs SET subject=?, title=?, content=?, content_fingerprint=?, updated_at=? "
                "WHERE id=?;",
                (subject, title, trimmed, content_fingerprint, ts, existing_id),
            )
            conn.execute("DELETE FROM docs_fts WHERE rowid=?;", (existing_id,))
            target_id = existing_id
        else:
            cur = conn.execute(
                "INSERT INTO docs(document_key, page_index, source, subject, title, content, content_fingerprint, updated_at) "
                "VALUES(?, ?, ?, ?, ?, ?, ?, ?);",
                (document_key, safe_page, source, subject, title, trimmed, content_fingerprint, ts),
            )
            target_id = int(cur.lastrowid)

        conn.execute(
            "INSERT INTO docs_fts(rowid, tokens, title_tokens) VALUES(?, ?, ?);",
            (target_id, tokenize_for_index(trimmed), tokenize_for_index(title)),
        )
    return True


def remove_document(conn: sqlite3.Connection, document_key: str) -> int:
    with conn:
        rows = conn.execute(
            "SELECT id FROM docs WHERE document_key=?;", (document_key,)
        ).fetchall()
        for row in rows:
            conn.execute("DELETE FROM docs_fts WHERE rowid=?;", (int(row["id"]),))
        conn.execute("DELETE FROM docs WHERE document_key=?;", (document_key,))
    return len(rows)


def remember(
    conn: sqlite3.Connection,
    content: str,
    subject: str = "",
    document_key: str = "",
    page_index: int = 0,
    scope: str = "doc",
    kind: str = "note",
    importance: int = 3,
    origin: str = "user",
    created_at: float | None = None,
    last_accessed_at: float | None = None,
) -> int:
    trimmed = content.strip()
    if not trimmed:
        raise ValueError("memory content must not be empty")
    safe_importance = min(5, max(1, int(importance)))
    safe_page = max(0, int(page_index))
    now_ts = float(created_at if created_at is not None else time.time())
    access_ts = float(last_accessed_at if last_accessed_at is not None else now_ts)

    with conn:
        cur = conn.execute(
            "INSERT INTO memories(subject, document_key, page_index, scope, kind, content, importance, created_at, last_accessed_at, origin) "
            "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
            (
                subject,
                document_key,
                safe_page,
                scope,
                kind,
                trimmed,
                safe_importance,
                now_ts,
                access_ts,
                origin,
            ),
        )
        rowid = int(cur.lastrowid)
        conn.execute(
            "INSERT INTO memories_fts(rowid, tokens) VALUES(?, ?);",
            (rowid, tokenize_for_index(trimmed)),
        )
    return rowid


def _make_snippet(content: str, raw_query: str, radius: int = 24) -> str:
    trimmed_q = raw_query.strip()
    lowered = content.lower()
    pos = lowered.find(trimmed_q.lower()) if trimmed_q else -1
    if pos < 0:
        for term in trimmed_q.lower().split():
            hit = lowered.find(term)
            if hit >= 0:
                pos = hit
                trimmed_q = term
                break
    if pos >= 0:
        start = max(0, pos - radius)
        end = min(len(content), pos + len(trimmed_q) + radius)
        raw = " ".join(content[start:end].split())
        prefix = "…" if start > 0 else ""
        suffix = "…" if end < len(content) else ""
        return f"{prefix}{raw}{suffix}"
    compact = " ".join(content.split())
    return compact[:72] + "…" if len(compact) > 72 else compact


def search_index(
    conn: sqlite3.Connection,
    query: str,
    *,
    active_document_key: str | None = None,
    active_subject: str | None = None,
    filter_scope: str | None = None,
    filter_subject: str | None = None,
    filter_source: str | None = None,
    include_docs: bool = True,
    include_memories: bool = True,
    limit: int = 20,
    reference_ts: float | None = None,
) -> list[dict[str, Any]]:
    fts_query = build_fts_match_query(query)
    if not fts_query or limit <= 0:
        return []

    candidate_cap = max(40, limit * 4)
    ref_ts = float(reference_ts if reference_ts is not None else time.time())
    active_doc = (active_document_key or "").strip()
    active_subj = (active_subject or "").strip().lower()
    results: list[dict[str, Any]] = []

    if include_docs and not filter_scope:
        clauses = ["docs_fts MATCH ?"]
        params: list[Any] = [fts_query]
        if filter_subject:
            clauses.append("LOWER(d.subject) = LOWER(?)")
            params.append(filter_subject)
        if filter_source:
            clauses.append("d.source = ?")
            params.append(filter_source)
        params.append(candidate_cap)
        sql = (
            "SELECT d.document_key, d.page_index, d.source, d.subject, d.title, "
            "d.content, d.updated_at, bm25(docs_fts) AS rank "
            "FROM docs_fts JOIN docs d ON d.id = docs_fts.rowid "
            f"WHERE {' AND '.join(clauses)} ORDER BY rank LIMIT ?;"
        )
        for row in conn.execute(sql, params).fetchall():
            doc_key = str(row["document_key"])
            subj = str(row["subject"])
            src = str(row["source"])
            updated_at = float(row["updated_at"])
            raw_bm25 = float(row["rank"])
            if active_doc and doc_key == active_doc:
                scope_match = 1.0
            elif active_subj and subj.lower() == active_subj:
                scope_match = 0.55
            else:
                scope_match = 0.0
            imp_norm = 0.65 if src in ("ink", "note") else 0.50
            score = compute_score(
                raw_bm25, scope_match, max(0.0, ref_ts - updated_at), imp_norm
            )
            results.append(
                {
                    "id": f"{doc_key}|{row['page_index']}|{src}",
                    "entry_kind": "document_page",
                    "document_key": doc_key,
                    "page_index": int(row["page_index"]),
                    "subject": subj,
                    "title": str(row["title"]) or doc_key,
                    "source": src,
                    "memory_kind": None,
                    "scope": "doc" if (active_doc and doc_key == active_doc) else "subject",
                    "snippet": _make_snippet(str(row["content"]), query),
                    "importance": 3 if src in ("ink", "note") else 2,
                    "timestamp": updated_at,
                    "score": round(score, 6),
                }
            )

    if include_memories and not filter_source:
        clauses = ["memories_fts MATCH ?"]
        params = [fts_query]
        if filter_subject:
            clauses.append("LOWER(m.subject) = LOWER(?)")
            params.append(filter_subject)
        if filter_scope:
            clauses.append("m.scope = ?")
            params.append(filter_scope)
        params.append(candidate_cap)
        sql = (
            "SELECT m.id, m.subject, m.document_key, m.page_index, m.scope, m.kind, "
            "m.content, m.importance, m.last_accessed_at, bm25(memories_fts) AS rank "
            "FROM memories_fts JOIN memories m ON m.id = memories_fts.rowid "
            f"WHERE {' AND '.join(clauses)} ORDER BY rank LIMIT ?;"
        )
        for row in conn.execute(sql, params).fetchall():
            doc_key = str(row["document_key"])
            subj = str(row["subject"])
            scope = str(row["scope"])
            kind = str(row["kind"])
            importance = int(row["importance"])
            last_accessed = float(row["last_accessed_at"])
            raw_bm25 = float(row["rank"])
            if active_doc and doc_key == active_doc:
                scope_match = 1.0
            elif active_subj and subj.lower() == active_subj:
                scope_match = 0.55
            elif scope == "global":
                scope_match = 0.25
            else:
                scope_match = 0.0
            kind_boost = 0.15 if kind in ("mistake", "gap") else 0.0
            imp_norm = min(1.0, (max(1, min(5, importance)) - 1) / 4.0 + kind_boost)
            score = compute_score(
                raw_bm25, scope_match, max(0.0, ref_ts - last_accessed), imp_norm
            )
            results.append(
                {
                    "id": f"memory|{row['id']}",
                    "entry_kind": "memory",
                    "document_key": doc_key,
                    "page_index": int(row["page_index"]),
                    "subject": subj,
                    "title": kind,
                    "source": None,
                    "memory_kind": kind,
                    "scope": scope,
                    "snippet": _make_snippet(str(row["content"]), query),
                    "importance": importance,
                    "timestamp": last_accessed,
                    "score": round(score, 6),
                }
            )

    results.sort(key=lambda item: (-item["score"], -item["timestamp"], item["id"]))
    return results[:limit]


def _infer_subject_from_key(document_key: str) -> str:
    mapping = {
        "01_语文": "语文",
        "02_数学": "数学",
        "03_英语": "英语",
        "04_物理": "物理",
        "05_化学": "化学",
        "06_地理": "地理",
        "00_月考": "复盘",
        "08_阅读": "阅读",
    }
    for prefix, label in mapping.items():
        if prefix in document_key or label in document_key:
            return label
    return ""


def rebuild_from_source_dir(db_path: Path, source_dir: Path) -> int:
    _remove_db_files(db_path)
    conn, _ = open_index(db_path)
    indexed = 0
    try:
        if not source_dir.exists():
            return 0
        for root, _, files in os.walk(source_dir):
            root_path = Path(root)
            for fname in sorted(files):
                fpath = root_path / fname
                rel = fpath.relative_to(source_dir).as_posix()
                if fname == "ocr_index.json":
                    try:
                        payload = json.loads(fpath.read_text(encoding="utf-8"))
                    except Exception:
                        continue
                    doc_key = str(payload.get("documentKey") or "").strip()
                    if not doc_key:
                        continue
                    fp = str(payload.get("contentFingerprint") or "")
                    subject = _infer_subject_from_key(doc_key)
                    title = Path(doc_key).stem
                    pages = payload.get("pages") or {}
                    for entry in pages.values():
                        if not isinstance(entry, dict):
                            continue
                        page_idx = int(entry.get("pageIndex") or 0)
                        updated_at = float(entry.get("updatedAt") or fpath.stat().st_mtime)
                        pdf_text = str(entry.get("pdfText") or "").strip()
                        if pdf_text:
                            src = "pdf" if entry.get("source") == "pdf" else "ocr"
                            if upsert_page(conn, doc_key, page_idx, src, pdf_text, subject, title, fp, updated_at):
                                indexed += 1
                        ink_text = str(entry.get("inkText") or "").strip()
                        if ink_text:
                            if upsert_page(conn, doc_key, page_idx, "ink", ink_text, subject, title, fp, updated_at):
                                indexed += 1
                elif fpath.suffix.lower() in (".md", ".markdown", ".tex"):
                    try:
                        text = fpath.read_text(encoding="utf-8")
                    except Exception:
                        continue
                    doc_key = rel.rsplit(".", 1)[0]
                    stat = fpath.stat()
                    if upsert_page(
                        conn,
                        doc_key,
                        0,
                        "note",
                        text,
                        subject=_infer_subject_from_key(doc_key),
                        title=fpath.stem,
                        content_fingerprint=f"{stat.st_size}_{int(stat.st_mtime)}",
                        updated_at=stat.st_mtime,
                    ):
                        indexed += 1
    finally:
        conn.close()
    return indexed


def _default_db_path() -> Path:
    return Path.cwd() / DEFAULT_DB_NAME


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="studyos-index",
        description="Manage StudyOS local SQLite FTS5 search & memory index.",
    )
    parser.add_argument("--db", type=Path, default=_default_db_path(), help="Path to SQLite index file.")
    parser.add_argument("--json", action="store_true", help="Emit JSON output.")

    sub = parser.add_subparsers(dest="command", required=True)

    p_search = sub.add_parser("search", help="Search indexed pages and study memories.")
    p_search.add_argument("query", help="Search keyword(s).")
    p_search.add_argument("--doc", dest="active_doc", default=None, help="Boost active document key.")
    p_search.add_argument("--subject", dest="subject", default=None, help="Filter or boost subject.")
    p_search.add_argument("--active-subject", dest="active_subject", default=None, help="Boost subject without filtering.")
    p_search.add_argument("--scope", choices=("doc", "subject", "global"), default=None)
    p_search.add_argument("--source", choices=("pdf", "ocr", "ink", "note"), default=None)
    p_search.add_argument("--limit", type=int, default=20)
    p_search.add_argument("--ref-ts", type=float, default=None, help="Optional reference UNIX timestamp.")

    p_upsert = sub.add_parser("upsert-page", help="Idempotently upsert one document page.")
    p_upsert.add_argument("--doc", required=True)
    p_upsert.add_argument("--page", type=int, default=0)
    p_upsert.add_argument("--source", choices=("pdf", "ocr", "ink", "note"), default="note")
    p_upsert.add_argument("--subject", default="")
    p_upsert.add_argument("--title", default="")
    p_upsert.add_argument("--text", required=True)
    p_upsert.add_argument("--fingerprint", default="")
    p_upsert.add_argument("--updated-at", type=float, default=None)

    p_rm = sub.add_parser("remove-doc", help="Remove all indexed entries for a document key.")
    p_rm.add_argument("--doc", required=True)

    p_rem = sub.add_parser("remember", help="Store a traceable study memory entry.")
    p_rem.add_argument("content", help="Memory note text.")
    p_rem.add_argument("--subject", default="")
    p_rem.add_argument("--doc", default="")
    p_rem.add_argument("--page", type=int, default=0)
    p_rem.add_argument("--scope", choices=("doc", "subject", "global"), default="doc")
    p_rem.add_argument("--kind", choices=("gap", "note", "mistake", "summary"), default="note")
    p_rem.add_argument("--importance", type=int, default=3)
    p_rem.add_argument("--origin", choices=("user", "import", "assistant"), default="user")
    p_rem.add_argument("--created-at", type=float, default=None)
    p_rem.add_argument("--last-accessed-at", type=float, default=None)

    p_reb = sub.add_parser("rebuild", help="Rebuild index from ocr_index.json, .md, and .tex files.")
    p_reb.add_argument("--source-dir", type=Path, required=True)

    args = parser.parse_args(argv)

    if args.command == "rebuild":
        count = rebuild_from_source_dir(args.db, args.source_dir)
        payload = {"status": "ok", "indexed_count": count, "db": str(args.db)}
        print(json.dumps(payload, ensure_ascii=False, indent=2) if args.json else f"Rebuilt {count} entries.")
        return 0

    conn, recovered = open_index(args.db)
    try:
        if args.command == "search":
            hits = search_index(
                conn,
                args.query,
                active_document_key=args.active_doc,
                active_subject=args.active_subject or args.subject,
                filter_scope=args.scope,
                filter_subject=args.subject,
                filter_source=args.source,
                limit=args.limit,
                reference_ts=args.ref_ts,
            )
            if args.json:
                print(json.dumps({"results": hits, "recovered": recovered}, ensure_ascii=False, indent=2))
            else:
                for hit in hits:
                    print(f"[{hit['score']:.3f}] ({hit['entry_kind']}) {hit['document_key']} p.{hit['page_index'] + 1}: {hit['snippet']}")
        elif args.command == "upsert-page":
            ok = upsert_page(
                conn,
                args.doc,
                args.page,
                args.source,
                args.text,
                subject=args.subject,
                title=args.title,
                content_fingerprint=args.fingerprint,
                updated_at=args.updated_at,
            )
            payload = {"status": "ok" if ok else "error", "recovered": recovered}
            print(json.dumps(payload, ensure_ascii=False) if args.json else ("Updated." if ok else "Failed."))
        elif args.command == "remove-doc":
            deleted = remove_document(conn, args.doc)
            payload = {"status": "ok", "deleted_rows": deleted, "recovered": recovered}
            print(json.dumps(payload, ensure_ascii=False) if args.json else f"Deleted {deleted} rows.")
        elif args.command == "remember":
            mem_id = remember(
                conn,
                args.content,
                subject=args.subject,
                document_key=args.doc,
                page_index=args.page,
                scope=args.scope,
                kind=args.kind,
                importance=args.importance,
                origin=args.origin,
                created_at=args.created_at,
                last_accessed_at=args.last_accessed_at,
            )
            payload = {"status": "ok", "id": mem_id, "recovered": recovered}
            print(json.dumps(payload, ensure_ascii=False) if args.json else f"Stored memory #{mem_id}.")
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

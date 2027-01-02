import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import studyos_index  # noqa: E402


class TestLocalSearchIndexCLI(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.db_path = self.root / "studyos_index.sqlite"

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_schema_wal_and_idempotent_upsert(self) -> None:
        conn, recovered = studyos_index.open_index(self.db_path)
        self.assertFalse(recovered)
        try:
            mode = conn.execute("PRAGMA journal_mode;").fetchone()[0]
            self.assertEqual(str(mode).lower(), "wal")
            studyos_index.upsert_page(conn, "02_数学/导数", 0, "pdf", "旧版导数定义", subject="数学", title="导数")
            studyos_index.upsert_page(conn, "02_数学/导数", 0, "pdf", "新版导数单调性定理", subject="数学", title="导数")
            row_count = conn.execute("SELECT COUNT(*) FROM docs;").fetchone()[0]
            fts_count = conn.execute("SELECT COUNT(*) FROM docs_fts;").fetchone()[0]
            self.assertEqual(row_count, 1)
            self.assertEqual(fts_count, 1)
            old_hits = studyos_index.search_index(conn, "旧版")
            new_hits = studyos_index.search_index(conn, "单调性")
            self.assertEqual(old_hits, [])
            self.assertEqual(len(new_hits), 1)
        finally:
            conn.close()

    def test_chinese_mixed_search_and_deterministic_ranking(self) -> None:
        now = 1_760_000_000.0
        conn, _ = studyos_index.open_index(self.db_path)
        try:
            studyos_index.upsert_page(
                conn,
                "04_物理/力学",
                1,
                "pdf",
                "牛顿第二定律 F=ma 与洛伦兹力",
                subject="物理",
                title="力学",
                updated_at=now - 3600,
            )
            studyos_index.upsert_page(
                conn,
                "02_数学/导数",
                2,
                "pdf",
                "牛顿第二定律例题中的导数单调性应用",
                subject="数学",
                title="导数",
                updated_at=now - 3600,
            )

            ranked_docs = studyos_index.search_index(
                conn,
                "牛顿第二定律",
                active_document_key="02_数学/导数",
                active_subject="数学",
                include_memories=False,
                reference_ts=now,
            )
            self.assertGreaterEqual(len(ranked_docs), 2)
            self.assertEqual(ranked_docs[0]["document_key"], "02_数学/导数")

            # Memory ranking: recent high-importance mistake must outrank old low-importance note
            studyos_index.remember(
                conn,
                "函数单调性符号判断容易出错",
                subject="数学",
                document_key="02_数学/导数",
                page_index=2,
                scope="doc",
                kind="note",
                importance=1,
                created_at=now - 60 * 86400,
                last_accessed_at=now - 60 * 86400,
            )
            studyos_index.remember(
                conn,
                "函数单调性求导后忘记讨论定义域断点",
                subject="数学",
                document_key="02_数学/导数",
                page_index=2,
                scope="doc",
                kind="mistake",
                importance=5,
                created_at=now - 3600,
                last_accessed_at=now - 3600,
            )
            ranked_mems = studyos_index.search_index(
                conn,
                "单调性",
                active_document_key="02_数学/导数",
                active_subject="数学",
                include_docs=False,
                reference_ts=now,
            )
            self.assertEqual(len(ranked_mems), 2)
            self.assertEqual(ranked_mems[0]["importance"], 5)
            self.assertEqual(ranked_mems[0]["memory_kind"], "mistake")
        finally:
            conn.close()

    def test_remove_document_and_corruption_recovery(self) -> None:
        conn, _ = studyos_index.open_index(self.db_path)
        studyos_index.upsert_page(conn, "05_化学/平衡", 0, "ocr", "勒夏特列原理移动方向", subject="化学")
        deleted = studyos_index.remove_document(conn, "05_化学/平衡")
        self.assertEqual(deleted, 1)
        self.assertEqual(studyos_index.search_index(conn, "勒夏特列"), [])
        conn.close()

        # Corrupt SQLite header and verify automatic recovery
        self.db_path.write_bytes(b"not-a-valid-sqlite-database-header!!!")
        conn2, recovered = studyos_index.open_index(self.db_path)
        self.assertTrue(recovered)
        try:
            studyos_index.upsert_page(conn2, "05_化学/酸碱", 0, "note", "弱电解质电离平衡", subject="化学")
            hits = studyos_index.search_index(conn2, "电离平衡")
            self.assertEqual(len(hits), 1)
        finally:
            conn2.close()

    def test_rebuild_from_source_dir_equivalence(self) -> None:
        src = self.root / "source"
        ocr_dir = src / "02_数学__导数"
        ocr_dir.mkdir(parents=True)
        (ocr_dir / "ocr_index.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "documentKey": "02_数学/导数",
                    "contentFingerprint": "fp1",
                    "recognizerID": "test",
                    "pages": {
                        "0": {
                            "pageIndex": 0,
                            "source": "pdf",
                            "pdfText": "洛必达法则与泰勒展开",
                            "pdfWords": [],
                            "inkText": "注意零比零型前提",
                            "inkWords": [],
                            "updatedAt": 1760000000.0,
                        }
                    },
                },
                ensure_ascii=False,
            ),
            encoding="utf-8",
        )
        (src / "01_语文_文言文.md").write_text("劝学篇核心实词归纳", encoding="utf-8")

        count1 = studyos_index.rebuild_from_source_dir(self.db_path, src)
        self.assertEqual(count1, 3)

        conn1, _ = studyos_index.open_index(self.db_path)
        before_hits = studyos_index.search_index(conn1, "泰勒展开", reference_ts=1760000100.0)
        before_note = studyos_index.search_index(conn1, "实词", reference_ts=1760000100.0)
        conn1.close()

        self.assertEqual(len(before_hits), 1)
        self.assertEqual(len(before_note), 1)

        # Delete DB and rebuild cleanly
        for suffix in ("", "-wal", "-shm"):
            p = Path(str(self.db_path) + suffix)
            if p.exists():
                p.unlink()

        count2 = studyos_index.rebuild_from_source_dir(self.db_path, src)
        self.assertEqual(count2, count1)
        conn2, _ = studyos_index.open_index(self.db_path)
        after_hits = studyos_index.search_index(conn2, "泰勒展开", reference_ts=1760000100.0)
        after_note = studyos_index.search_index(conn2, "实词", reference_ts=1760000100.0)
        conn2.close()
        self.assertEqual(before_hits, after_hits)
        self.assertEqual(before_note, after_note)


if __name__ == "__main__":
    unittest.main()

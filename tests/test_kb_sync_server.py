"""Unit tests for tools/kb_sync_server.py (pure Python stdlib)."""

from __future__ import annotations

import hashlib
import http.client
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from urllib.parse import quote

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.kb_sync_server import (  # noqa: E402
    DEFAULT_ANNOTATED_SUBDIR,
    MAX_UPLOAD_BYTES,
    create_server,
)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class _ServerFixture:
    def __init__(self, root: Path, token: str | None = None) -> None:
        self.server = create_server(
            root=root,
            annotated_subdir=DEFAULT_ANNOTATED_SUBDIR,
            host="127.0.0.1",
            port=0,
            token=token,
        )
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def request(
        self,
        method: str,
        raw_path: str,
        body: bytes | None = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, dict[str, str], bytes]:
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.request(method, raw_path, body=body, headers=headers or {})
            resp = conn.getresponse()
            data = resp.read()
            resp_headers = {k.lower(): v for k, v in resp.getheaders()}
            return resp.status, resp_headers, data
        finally:
            conn.close()

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)


class TestKbSyncServer(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory()
        self.root = Path(self.tmpdir.name) / "kb_root"
        self.root.mkdir()
        self.outside_secret = Path(self.tmpdir.name) / "secret.pdf"
        self.outside_secret.write_bytes(b"%PDF-1.4 SECRET")

        # Allowed files (incl. nested and Unicode)
        self.allowed_files: dict[str, bytes] = {
            "guide.md": "# 高三物理\n\n牛顿定律".encode("utf-8"),
            "notes.tex": r"\documentclass{article}".encode("utf-8"),
            "view.html": "<html><body>OK</body></html>".encode("utf-8"),
            "物理/力学专题.pdf": b"%PDF-1.4 mechanics content",
        }
        for rel, content in self.allowed_files.items():
            target = self.root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content)

        # Excluded files & dirs
        excluded_files = {
            "99_待清理旧版/old.pdf": b"%PDF-1.4 old",
            "GoodNotes/notebook.pdf": b"%PDF-1.4 gn",
            f"{DEFAULT_ANNOTATED_SUBDIR}/returned.pdf": b"%PDF-1.4 returned",
            ".hidden.md": b"hidden file",
            ".hidden_dir/inside.pdf": b"%PDF-1.4 hidden dir",
            "物理/.secret.pdf": b"%PDF-1.4 hidden nested",
            "readme.txt": b"plain text not allowed",
            "物理/data.json": b"{}",
        }
        for rel, content in excluded_files.items():
            target = self.root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content)

        self.fixture = _ServerFixture(self.root)

    def tearDown(self) -> None:
        self.fixture.close()
        self.tmpdir.cleanup()

    def test_healthz(self) -> None:
        status, headers, body = self.fixture.request("GET", "/healthz")
        self.assertEqual(status, 200)
        self.assertIn("application/json", headers.get("content-type", ""))
        self.assertEqual(json.loads(body), {"ok": True})

    def test_manifest_filtering_and_metadata(self) -> None:
        status, _, body = self.fixture.request("GET", "/manifest.json")
        self.assertEqual(status, 200)
        payload = json.loads(body.decode("utf-8"))
        self.assertIn("generated_at", payload)
        self.assertTrue(payload["generated_at"].endswith("Z"))

        files = payload["files"]
        paths = [entry["path"] for entry in files]
        self.assertEqual(paths, sorted(self.allowed_files.keys()))

        by_path = {entry["path"]: entry for entry in files}
        for rel, content in self.allowed_files.items():
            entry = by_path[rel]
            full_path = self.root / rel
            self.assertEqual(entry["size"], len(content))
            self.assertEqual(entry["sha256"], _sha256(content))
            self.assertAlmostEqual(entry["mtime"], full_path.stat().st_mtime, places=3)

    def test_get_files_success_unicode_and_missing(self) -> None:
        encoded = quote("物理/力学专题.pdf", safe="/")
        status, headers, body = self.fixture.request("GET", f"/files/{encoded}")
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("content-type"), "application/pdf")
        self.assertEqual(body, self.allowed_files["物理/力学专题.pdf"])
        self.assertEqual(int(headers["content-length"]), len(body))

        status, headers, body = self.fixture.request("GET", "/files/guide.md")
        self.assertEqual(status, 200)
        self.assertIn("text/markdown", headers.get("content-type", ""))
        self.assertEqual(body, self.allowed_files["guide.md"])

        status, _, _ = self.fixture.request("GET", "/files/does_not_exist.pdf")
        self.assertEqual(status, 404)

    def test_get_files_rejections(self) -> None:
        rejected_paths = [
            "/files/../secret.pdf",
            "/files/" + quote("物理") + "/../../secret.pdf",
            "/files/%2e%2e/secret.pdf",
            "/files/%2E%2E/secret.pdf",
            "/files/a%5cb.pdf",
            r"/files/a\b.pdf",
            "/files/C:/Windows/win.ini",
            "/files/C%3A/foo.pdf",
            "/files/guide.md%00.pdf",
            "/files/" + quote("99_待清理旧版/old.pdf", safe="/"),
            "/files/GoodNotes/notebook.pdf",
            "/files/" + quote(f"{DEFAULT_ANNOTATED_SUBDIR}/returned.pdf", safe="/"),
            "/files/.hidden.md",
            "/files/.hidden_dir/inside.pdf",
            "/files/" + quote("物理/.secret.pdf", safe="/"),
            "/files/readme.txt",
            "/files/" + quote("物理/data.json", safe="/"),
        ]
        for raw_path in rejected_paths:
            with self.subTest(path=raw_path):
                status, _, _ = self.fixture.request("GET", raw_path)
                self.assertIn(status, (403, 404), f"Expected 403/404 for {raw_path}, got {status}")

    def test_put_annotated_success_and_atomic_replace(self) -> None:
        # Remove annotated dir to verify auto-creation
        annotated_dir = self.root / DEFAULT_ANNOTATED_SUBDIR
        for child in annotated_dir.iterdir():
            child.unlink()
        annotated_dir.rmdir()
        self.assertFalse(annotated_dir.exists())

        filename = "批改_力学专题.pdf"
        raw_path = "/annotated/" + quote(filename, safe="")
        first_payload = b"%PDF-1.4 first annotation"
        status, _, body = self.fixture.request(
            "PUT", raw_path, body=first_payload, headers={"Content-Type": "application/pdf"}
        )
        self.assertEqual(status, 200)
        resp = json.loads(body.decode("utf-8"))
        self.assertTrue(resp["ok"])
        self.assertEqual(resp["path"], f"{DEFAULT_ANNOTATED_SUBDIR}/{filename}")
        self.assertEqual(resp["size"], len(first_payload))
        self.assertEqual(resp["sha256"], _sha256(first_payload))

        target = annotated_dir / filename
        self.assertTrue(target.is_file())
        self.assertEqual(target.read_bytes(), first_payload)

        # Overwrite atomically and verify no leftover temp files
        second_payload = b"%PDF-1.4 second updated annotation"
        status, _, body = self.fixture.request(
            "PUT", raw_path, body=second_payload, headers={"Content-Type": "application/pdf"}
        )
        self.assertEqual(status, 200)
        resp2 = json.loads(body.decode("utf-8"))
        self.assertEqual(resp2["sha256"], _sha256(second_payload))
        self.assertEqual(target.read_bytes(), second_payload)

        dir_entries = [p.name for p in annotated_dir.iterdir()]
        self.assertEqual(dir_entries, [filename])

    def test_put_annotated_rejections(self) -> None:
        bad_paths = [
            "/annotated/note.txt",
            "/annotated/note.md",
            "/annotated/note.pdf.exe",
            "/annotated/.hidden.pdf",
            "/annotated/../escape.pdf",
            "/annotated/sub%2fevil.pdf",
            "/annotated/sub%2Fevil.pdf",
            "/annotated/sub%5cevil.pdf",
            r"/annotated/sub\evil.pdf",
            "/annotated/C:evil.pdf",
            "/annotated/C%3Aevil.pdf",
            "/annotated/evil%00.pdf",
            "/annotated/a..b.pdf",
        ]
        for raw_path in bad_paths:
            with self.subTest(path=raw_path):
                status, _, _ = self.fixture.request("PUT", raw_path, body=b"%PDF-1.4 x")
                self.assertEqual(status, 403, f"Expected 403 for {raw_path}, got {status}")

    def test_put_annotated_size_limit_413(self) -> None:
        conn = http.client.HTTPConnection("127.0.0.1", self.fixture.port, timeout=5)
        try:
            conn.putrequest("PUT", "/annotated/huge.pdf")
            conn.putheader("Content-Length", str(MAX_UPLOAD_BYTES + 1))
            conn.putheader("Content-Type", "application/pdf")
            conn.endheaders()
            resp = conn.getresponse()
            _ = resp.read()
            self.assertEqual(resp.status, 413)
        finally:
            conn.close()

        self.assertFalse((self.root / DEFAULT_ANNOTATED_SUBDIR / "huge.pdf").exists())

    def test_bearer_auth_enforcement(self) -> None:
        auth_fixture = _ServerFixture(self.root, token="unit-test-secret-token")
        try:
            # /healthz is exempt
            status, _, _ = auth_fixture.request("GET", "/healthz")
            self.assertEqual(status, 200)

            # Missing token -> 401
            status, headers, _ = auth_fixture.request("GET", "/manifest.json")
            self.assertEqual(status, 401)
            self.assertEqual(headers.get("www-authenticate"), "Bearer")

            # Wrong token -> 401
            status, _, _ = auth_fixture.request(
                "GET",
                "/manifest.json",
                headers={"Authorization": "Bearer wrong-token"},
            )
            self.assertEqual(status, 401)

            # Right token -> 200
            right_headers = {"Authorization": "Bearer unit-test-secret-token"}
            status, _, _ = auth_fixture.request("GET", "/manifest.json", headers=right_headers)
            self.assertEqual(status, 200)

            status, _, _ = auth_fixture.request("GET", "/files/guide.md", headers=right_headers)
            self.assertEqual(status, 200)

            status, _, _ = auth_fixture.request(
                "PUT",
                "/annotated/auth_ok.pdf",
                body=b"%PDF-1.4 ok",
                headers=right_headers,
            )
            self.assertEqual(status, 200)

            # PUT without token -> 401
            status, _, _ = auth_fixture.request(
                "PUT",
                "/annotated/auth_fail.pdf",
                body=b"%PDF-1.4 fail",
            )
            self.assertEqual(status, 401)
        finally:
            auth_fixture.close()


if __name__ == "__main__":
    unittest.main()

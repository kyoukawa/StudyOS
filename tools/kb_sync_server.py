#!/usr/bin/env python3
"""StudyOS bidirectional cloud-sync HTTP server (pure Python stdlib).

Serves read-only study materials from a local knowledge-base directory and
accepts annotated PDF uploads into a dedicated return subdirectory.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
from datetime import datetime, timezone
import hashlib
import hmac
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import logging
import mimetypes
import os
from pathlib import Path
import stat
import sys
import tempfile
import threading
from urllib.parse import unquote, urlsplit

DEFAULT_ROOT = os.path.expanduser("~/StudyOS_Library")
DEFAULT_ANNOTATED_SUBDIR = "00_StudyOS笔迹回传"
DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 8765
DEFAULT_TOKEN_ENV = "STUDYOS_SYNC_TOKEN"

EXCLUDED_DIRS = frozenset({
    "99_待清理旧版",
    "GoodNotes",
    "00_StudyOS笔迹回传",
})
STUDYUI_SUFFIX = ".studyui.json"
ALLOWED_READ_EXTENSIONS = frozenset({".pdf", ".tex", ".html", ".md"})
ALLOWED_LAYERED_EXTENSIONS = frozenset({".drawing", ".png", ".json", ".pdf"})
MAX_UPLOAD_BYTES = 50 * 1024 * 1024
STREAM_CHUNK_SIZE = 64 * 1024

CONTENT_TYPES: dict[str, str] = {
    ".pdf": "application/pdf",
    ".tex": "text/plain; charset=utf-8",
    ".html": "text/html; charset=utf-8",
    ".md": "text/markdown; charset=utf-8",
}


def _is_allowed_read_filename(filename: str) -> bool:
    """Allow standard study extensions plus compound `*.studyui.json` only (never plain `.json`)."""
    if not filename or filename.startswith("."):
        return False
    lower = filename.lower()
    if lower.endswith(STUDYUI_SUFFIX):
        return len(filename) > len(STUDYUI_SUFFIX)
    return Path(filename).suffix.lower() in ALLOWED_READ_EXTENSIONS

logger = logging.getLogger("kb_sync_server")


class RequestError(Exception):
    """HTTP error raised during request validation or handling."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.message = message


def _validate_annotated_subdir(subdir: str, root: Path) -> Path:
    """Validate and resolve the annotated upload subdirectory under root."""
    if not subdir or "\x00" in subdir or "\\" in subdir or ":" in subdir:
        raise ValueError(f"Invalid annotated subdir: {subdir!r}")
    if subdir.startswith("/"):
        raise ValueError(f"Annotated subdir must be relative: {subdir!r}")
    parts = subdir.split("/")
    for part in parts:
        if part in ("", ".", "..") or part.startswith("."):
            raise ValueError(f"Unsafe annotated subdir segment: {part!r}")
    resolved = (root / Path(*parts)).resolve(strict=False)
    if not resolved.is_relative_to(root) or resolved == root:
        raise ValueError(f"Annotated subdir escapes root: {subdir!r}")
    return resolved


@dataclass(frozen=True)
class SyncConfig:
    """Immutable server configuration attached to SyncHTTPServer."""

    root: Path
    annotated_subdir: str = DEFAULT_ANNOTATED_SUBDIR
    token: str | None = None
    excluded_dirs: frozenset[str] = field(init=False)
    annotated_dir: Path = field(init=False)

    def __post_init__(self) -> None:
        resolved_root = Path(self.root).resolve(strict=False)
        annotated_dir = _validate_annotated_subdir(self.annotated_subdir, resolved_root)
        normalized_token = self.token if self.token else None
        excluded = EXCLUDED_DIRS | {self.annotated_subdir}
        top_segment = self.annotated_subdir.split("/", 1)[0]
        if top_segment:
            excluded = excluded | {top_segment}

        object.__setattr__(self, "root", resolved_root)
        object.__setattr__(self, "token", normalized_token)
        object.__setattr__(self, "excluded_dirs", frozenset(excluded))
        object.__setattr__(self, "annotated_dir", annotated_dir)


class ManifestHashCache:
    """Thread-safe stat-keyed SHA-256 cache for manifest generation and ETag checks."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._entries: dict[Path, tuple[tuple[int, int, int, int], str]] = {}

    @staticmethod
    def _stat_key(st: os.stat_result) -> tuple[int, int, int, int]:
        return (st.st_dev, st.st_ino, st.st_mtime_ns, st.st_size)

    def digest(self, path: Path, st: os.stat_result | None = None) -> str:
        resolved_stat = st if st is not None else path.stat()
        key = self._stat_key(resolved_stat)
        with self._lock:
            cached = self._entries.get(path)
            if cached is not None and cached[0] == key:
                return cached[1]
        value = _sha256_file(path)
        with self._lock:
            self._entries[path] = (key, value)
        return value

    def prune(self, active_paths: set[Path]) -> None:
        with self._lock:
            stale = [p for p in self._entries if p not in active_paths]
            for p in stale:
                del self._entries[p]


class SyncHTTPServer(ThreadingHTTPServer):
    """Threaded HTTP server carrying StudyOS SyncConfig and manifest hash cache."""

    allow_reuse_address = os.name != "nt"
    daemon_threads = True

    def __init__(
        self,
        server_address: tuple[str, int],
        handler_class: type[BaseHTTPRequestHandler],
        config: SyncConfig,
    ) -> None:
        self.config = config
        self.hash_cache = ManifestHashCache()
        super().__init__(server_address, handler_class)


def _is_inside_annotated_dir(path: Path, config: SyncConfig) -> bool:
    return path == config.annotated_dir or path.is_relative_to(config.annotated_dir)


def _has_forbidden_segment(parts: tuple[str, ...], config: SyncConfig) -> bool:
    for part in parts:
        if part.startswith(".") or part in config.excluded_dirs:
            return True
    return False


def _validate_read_path(raw_relpath: str, config: SyncConfig) -> Path:
    """Validate raw and URL-decoded relative path for GET /files/<relpath>."""
    if not raw_relpath:
        raise RequestError(HTTPStatus.NOT_FOUND, "missing file path")

    def _check_string(value: str) -> list[str]:
        if not value or value.startswith("/") or value.startswith("\\"):
            raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")
        if "\x00" in value or "\\" in value or ":" in value:
            raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")
        if any(ord(ch) < 32 for ch in value):
            raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")
        segments = value.split("/")
        for seg in segments:
            if seg in ("", ".", ".."):
                raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")
        return segments

    _check_string(raw_relpath)
    decoded = unquote(raw_relpath)
    decoded_segments = _check_string(decoded)

    if Path(decoded).is_absolute():
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")

    for seg in decoded_segments:
        if seg.startswith(".") or seg in config.excluded_dirs:
            raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")

    if not _is_allowed_read_filename(decoded_segments[-1]):
        raise RequestError(HTTPStatus.FORBIDDEN, "extension not allowed")

    try:
        candidate = (config.root / Path(*decoded_segments)).resolve(strict=False)
    except (OSError, ValueError) as exc:
        raise RequestError(HTTPStatus.FORBIDDEN, "invalid path") from exc

    if not candidate.is_relative_to(config.root) or candidate == config.root:
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")
    if _is_inside_annotated_dir(candidate, config):
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")

    rel_parts = candidate.relative_to(config.root).parts
    if _has_forbidden_segment(rel_parts, config):
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden path")
    if not _is_allowed_read_filename(candidate.name):
        raise RequestError(HTTPStatus.FORBIDDEN, "extension not allowed")

    try:
        st = candidate.stat()
    except FileNotFoundError as exc:
        raise RequestError(HTTPStatus.NOT_FOUND, "file not found") from exc
    except OSError as exc:
        raise RequestError(HTTPStatus.FORBIDDEN, "cannot access file") from exc

    if not stat.S_ISREG(st.st_mode):
        raise RequestError(HTTPStatus.NOT_FOUND, "file not found")

    return candidate


def _validate_single_segment(raw_name: str, *, label: str = "filename") -> str:
    """Validate and URL-decode a single safe path segment (no separators, traversal, or hidden prefix)."""
    if not raw_name:
        raise RequestError(HTTPStatus.FORBIDDEN, f"missing {label}")

    def _check(name: str) -> None:
        if not name:
            raise RequestError(HTTPStatus.FORBIDDEN, f"invalid {label}")
        if any(ch in name for ch in ("/", "\\", ":", "\x00")):
            raise RequestError(HTTPStatus.FORBIDDEN, f"forbidden {label}")
        if any(ord(ch) < 32 or ord(ch) == 127 for ch in name):
            raise RequestError(HTTPStatus.FORBIDDEN, f"forbidden {label}")
        if name in (".", "..") or ".." in name:
            raise RequestError(HTTPStatus.FORBIDDEN, f"forbidden {label}")
        if name.startswith("."):
            raise RequestError(HTTPStatus.FORBIDDEN, f"hidden {label} not allowed")

    _check(raw_name)
    decoded = unquote(raw_name)
    _check(decoded)

    if decoded.endswith((".", " ")):
        raise RequestError(HTTPStatus.FORBIDDEN, f"invalid {label}")
    if Path(decoded).is_absolute() or Path(decoded).name != decoded:
        raise RequestError(HTTPStatus.FORBIDDEN, f"forbidden {label}")
    return decoded


def _validate_annotated_filename(raw_name: str, config: SyncConfig) -> tuple[str, Path]:
    """Validate and resolve a sanitized PDF basename for PUT /annotated/<filename>."""
    decoded = _validate_single_segment(raw_name, label="filename")
    if Path(decoded).suffix.lower() != ".pdf":
        raise RequestError(HTTPStatus.FORBIDDEN, "only .pdf files are allowed")

    try:
        target_dir = config.annotated_dir.resolve(strict=False)
        target_path = (target_dir / decoded).resolve(strict=False)
    except (OSError, ValueError) as exc:
        raise RequestError(HTTPStatus.FORBIDDEN, "invalid target path") from exc

    if not target_dir.is_relative_to(config.root):
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden target directory")
    if not target_path.is_relative_to(target_dir) or not target_path.is_relative_to(config.root):
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden target path")

    return decoded, target_path


def _validate_layered_target(
    raw_doc_base: str, raw_filename: str, config: SyncConfig
) -> tuple[str, str, Path]:
    """Validate PUT /layered/<doc_base>/<filename> inside annotated_dir."""
    doc_base = _validate_single_segment(raw_doc_base, label="document folder")
    filename = _validate_single_segment(raw_filename, label="filename")
    ext = Path(filename).suffix.lower()
    if ext not in ALLOWED_LAYERED_EXTENSIONS:
        raise RequestError(HTTPStatus.FORBIDDEN, "extension not allowed")

    try:
        annotated_root = config.annotated_dir.resolve(strict=False)
        doc_dir = (annotated_root / doc_base).resolve(strict=False)
        target_path = (doc_dir / filename).resolve(strict=False)
    except (OSError, ValueError) as exc:
        raise RequestError(HTTPStatus.FORBIDDEN, "invalid target path") from exc

    if not annotated_root.is_relative_to(config.root):
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden target directory")
    if not doc_dir.is_relative_to(annotated_root) or doc_dir == annotated_root:
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden target directory")
    if not target_path.is_relative_to(doc_dir) or not target_path.is_relative_to(config.annotated_dir):
        raise RequestError(HTTPStatus.FORBIDDEN, "forbidden target path")

    return doc_base, filename, target_path


def _sha256_file(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(STREAM_CHUNK_SIZE)
            if not chunk:
                break
            hasher.update(chunk)
    return hasher.hexdigest()


def build_manifest(
    config: SyncConfig,
    hash_cache: ManifestHashCache | None = None,
) -> dict[str, object]:
    """Scan config.root and build the sorted JSON-serializable manifest."""
    entries: list[dict[str, object]] = []
    active_paths: set[Path] = set()

    if config.root.is_dir():
        for dirpath_str, dirnames, filenames in os.walk(
            config.root, topdown=True, followlinks=False
        ):
            dirpath = Path(dirpath_str)
            kept_dirs: list[str] = []
            for dname in sorted(dirnames):
                if dname.startswith(".") or dname in config.excluded_dirs:
                    continue
                dpath = (dirpath / dname).resolve(strict=False)
                if not dpath.is_relative_to(config.root):
                    continue
                if _is_inside_annotated_dir(dpath, config):
                    continue
                kept_dirs.append(dname)
            dirnames[:] = kept_dirs

            for fname in sorted(filenames):
                if fname.startswith("."):
                    continue
                if not _is_allowed_read_filename(fname):
                    continue
                full_path = dirpath / fname
                try:
                    resolved = full_path.resolve(strict=True)
                except OSError:
                    continue
                if not resolved.is_relative_to(config.root):
                    continue
                if _is_inside_annotated_dir(resolved, config):
                    continue
                rel_parts = resolved.relative_to(config.root).parts
                if _has_forbidden_segment(rel_parts, config):
                    continue
                if not _is_allowed_read_filename(resolved.name):
                    continue
                try:
                    st = resolved.stat()
                    if not stat.S_ISREG(st.st_mode):
                        continue
                    digest = (
                        hash_cache.digest(resolved, st)
                        if hash_cache is not None
                        else _sha256_file(resolved)
                    )
                except OSError:
                    continue

                active_paths.add(resolved)
                relpath = full_path.relative_to(config.root).as_posix()
                entries.append({
                    "path": relpath,
                    "size": st.st_size,
                    "mtime": st.st_mtime,
                    "sha256": digest,
                })

    if hash_cache is not None:
        hash_cache.prune(active_paths)

    entries.sort(key=lambda item: str(item["path"]))
    generated_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
    return {
        "generated_at": generated_at,
        "files": entries,
    }


def _guess_content_type(path: Path) -> str:
    if path.name.lower().endswith(STUDYUI_SUFFIX):
        return "application/json; charset=utf-8"
    ext = path.suffix.lower()
    if ext in CONTENT_TYPES:
        return CONTENT_TYPES[ext]
    guessed, _ = mimetypes.guess_type(path.name)
    return guessed or "application/octet-stream"


class SyncRequestHandler(BaseHTTPRequestHandler):
    """HTTP handler for /healthz, /manifest.json, /files/*, and PUT /annotated/*."""

    protocol_version = "HTTP/1.1"
    server: SyncHTTPServer

    def log_message(self, format: str, *args: object) -> None:
        logger.info("%s - %s", self.address_string(), format % args)

    def _send_json(
        self,
        status: int,
        payload: dict[str, object],
        extra_headers: dict[str, str] | None = None,
    ) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            if extra_headers:
                for key, value in extra_headers.items():
                    self.send_header(key, value)
            if self.close_connection:
                self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _check_auth(self) -> bool:
        expected = self.server.config.token
        if not expected:
            return True
        auth_header = self.headers.get("Authorization", "")
        parts = auth_header.split(" ", 1)
        if len(parts) == 2 and parts[0].lower() == "bearer":
            if hmac.compare_digest(parts[1], expected):
                return True
        self._send_json(
            HTTPStatus.UNAUTHORIZED,
            {"ok": False, "error": "unauthorized"},
            extra_headers={"WWW-Authenticate": "Bearer"},
        )
        return False

    def _raw_path(self) -> str:
        # Preserve raw traversal tokens (.., %2e%2e, \) without normalization.
        return urlsplit(self.path).path

    def do_GET(self) -> None:  # noqa: N802
        path = self._raw_path()
        if path == "/healthz":
            self._send_json(HTTPStatus.OK, {"ok": True})
            return

        if not self._check_auth():
            return

        try:
            if path == "/manifest.json":
                manifest = build_manifest(self.server.config, self.server.hash_cache)
                self._send_json(HTTPStatus.OK, manifest)
                return

            if path.startswith("/files/"):
                raw_relpath = path[len("/files/"):]
                target = _validate_read_path(raw_relpath, self.server.config)
                self._stream_file(target)
                return

            self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "not found"})
        except RequestError as exc:
            self._send_json(exc.status, {"ok": False, "error": exc.message})

    def _stream_file(self, target: Path) -> None:
        try:
            st = target.stat()
            etag = f'"{self.server.hash_cache.digest(target, st)}"'
        except FileNotFoundError as exc:
            raise RequestError(HTTPStatus.NOT_FOUND, "file not found") from exc
        except OSError as exc:
            raise RequestError(HTTPStatus.FORBIDDEN, "cannot read file") from exc

        if_none_match = self.headers.get("If-None-Match", "")
        if if_none_match:
            candidates = {tag.strip().removeprefix("W/") for tag in if_none_match.split(",")}
            if etag in candidates or "*" in candidates:
                self.send_response(HTTPStatus.NOT_MODIFIED)
                self.send_header("ETag", etag)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

        try:
            fh = target.open("rb")
        except FileNotFoundError as exc:
            raise RequestError(HTTPStatus.NOT_FOUND, "file not found") from exc
        except OSError as exc:
            raise RequestError(HTTPStatus.FORBIDDEN, "cannot read file") from exc

        try:
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", _guess_content_type(target))
            self.send_header("Content-Length", str(st.st_size))
            self.send_header("ETag", etag)
            self.end_headers()
            while True:
                chunk = fh.read(STREAM_CHUNK_SIZE)
                if not chunk:
                    break
                self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            fh.close()

    def do_PUT(self) -> None:  # noqa: N802
        path = self._raw_path()
        if not self._check_auth():
            return

        try:
            if path.startswith("/annotated/"):
                raw_name = path[len("/annotated/"):]
                safe_name, _ = _validate_annotated_filename(
                    raw_name, self.server.config
                )
                self._receive_upload(self.server.config.annotated_dir, safe_name)
                return

            if path.startswith("/layered/"):
                rest = path[len("/layered/"):]
                if "/" not in rest:
                    raise RequestError(HTTPStatus.FORBIDDEN, "invalid layered path")
                raw_doc_base, raw_filename = rest.split("/", 1)
                if "/" in raw_filename:
                    raise RequestError(HTTPStatus.FORBIDDEN, "nested layered path forbidden")
                doc_base, safe_name, _ = _validate_layered_target(
                    raw_doc_base, raw_filename, self.server.config
                )
                self._receive_upload(self.server.config.annotated_dir / doc_base, safe_name)
                return

            self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "not found"})
        except RequestError as exc:
            if exc.status == HTTPStatus.REQUEST_ENTITY_TOO_LARGE:
                self.close_connection = True
            self._send_json(exc.status, {"ok": False, "error": exc.message})

    def _parse_content_length(self) -> int:
        raw_len = self.headers.get("Content-Length")
        if raw_len is None:
            self.close_connection = True
            raise RequestError(HTTPStatus.LENGTH_REQUIRED, "Content-Length required")
        try:
            content_length = int(raw_len.strip())
        except ValueError as exc:
            self.close_connection = True
            raise RequestError(HTTPStatus.BAD_REQUEST, "invalid Content-Length") from exc
        if content_length < 0:
            self.close_connection = True
            raise RequestError(HTTPStatus.BAD_REQUEST, "invalid Content-Length")
        if content_length > MAX_UPLOAD_BYTES:
            self.close_connection = True
            raise RequestError(
                HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                f"file exceeds {MAX_UPLOAD_BYTES} bytes limit",
            )
        return content_length

    def _receive_upload(self, target_dir: Path, safe_name: str) -> None:
        content_length = self._parse_content_length()
        config = self.server.config
        annotated_root = config.annotated_dir

        try:
            target_dir.mkdir(parents=True, exist_ok=True)
            resolved_annotated = annotated_root.resolve(strict=True)
            resolved_dir = target_dir.resolve(strict=True)
            resolved_target = (resolved_dir / safe_name).resolve(strict=False)
        except OSError as exc:
            raise RequestError(
                HTTPStatus.INTERNAL_SERVER_ERROR, "failed to prepare upload directory"
            ) from exc

        if (
            not resolved_annotated.is_relative_to(config.root)
            or not resolved_dir.is_relative_to(resolved_annotated)
            or not resolved_target.is_relative_to(resolved_dir)
            or not resolved_target.is_relative_to(config.root)
        ):
            raise RequestError(HTTPStatus.FORBIDDEN, "forbidden target path")

        tmp_path: str | None = None
        hasher = hashlib.sha256()
        bytes_written = 0
        remaining = content_length
        try:
            with tempfile.NamedTemporaryFile(
                dir=resolved_dir,
                prefix=".upload-",
                suffix=".tmp",
                delete=False,
            ) as tmp:
                tmp_path = tmp.name
                while remaining > 0:
                    to_read = min(STREAM_CHUNK_SIZE, remaining)
                    chunk = self.rfile.read(to_read)
                    if not chunk:
                        break
                    bytes_written += len(chunk)
                    if bytes_written > MAX_UPLOAD_BYTES:
                        raise RequestError(
                            HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                            f"file exceeds {MAX_UPLOAD_BYTES} bytes limit",
                        )
                    hasher.update(chunk)
                    tmp.write(chunk)
                    remaining -= len(chunk)
                if remaining != 0:
                    raise RequestError(HTTPStatus.BAD_REQUEST, "incomplete request body")
                tmp.flush()
                os.fsync(tmp.fileno())

            os.replace(tmp_path, resolved_target)
            tmp_path = None
        finally:
            if tmp_path is not None:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass

        rel_posix = resolved_target.relative_to(config.root).as_posix()
        self._send_json(
            HTTPStatus.OK,
            {
                "ok": True,
                "path": rel_posix,
                "size": bytes_written,
                "sha256": hasher.hexdigest(),
            },
        )


def create_server(
    root: str | os.PathLike[str],
    annotated_subdir: str = DEFAULT_ANNOTATED_SUBDIR,
    host: str = DEFAULT_HOST,
    port: int = DEFAULT_PORT,
    token: str | None = None,
) -> SyncHTTPServer:
    """Create a configured SyncHTTPServer instance."""
    config = SyncConfig(
        root=Path(root),
        annotated_subdir=annotated_subdir,
        token=token,
    )
    return SyncHTTPServer((host, port), SyncRequestHandler, config)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="StudyOS bidirectional cloud-sync HTTP server"
    )
    parser.add_argument(
        "--root",
        default=DEFAULT_ROOT,
        help=f"Root directory to serve (default: {DEFAULT_ROOT})",
    )
    parser.add_argument(
        "--annotated-subdir",
        default=DEFAULT_ANNOTATED_SUBDIR,
        help=f"Subdirectory for annotated PDF uploads (default: {DEFAULT_ANNOTATED_SUBDIR})",
    )
    parser.add_argument(
        "--host",
        default=DEFAULT_HOST,
        help=f"Bind address (default: {DEFAULT_HOST})",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=DEFAULT_PORT,
        help=f"Bind port (default: {DEFAULT_PORT})",
    )
    parser.add_argument(
        "--token-env",
        default=DEFAULT_TOKEN_ENV,
        help=f"Environment variable holding optional Bearer token (default: {DEFAULT_TOKEN_ENV})",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    args = parse_args(argv)
    token = os.environ.get(args.token_env, "").strip() or None
    if token is None:
        logger.warning(
            "Env var %s is unset/empty; running WITHOUT authentication (local/LAN only).",
            args.token_env,
        )

    server = create_server(
        root=args.root,
        annotated_subdir=args.annotated_subdir,
        host=args.host,
        port=args.port,
        token=token,
    )
    host, port = server.server_address[:2]
    logger.info(
        "StudyOS kb_sync_server listening on http://%s:%s (root=%s, annotated_subdir=%s, auth=%s)",
        host,
        port,
        server.config.root,
        server.config.annotated_subdir,
        "enabled" if token else "disabled",
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        logger.info("Shutting down...")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())

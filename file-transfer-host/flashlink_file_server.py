#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""FlashLink iOS <-> Windows Two-Way File Transfer Companion Server.

Zero external dependencies (Python 3.8+ standard library only).
Listens on TCP 47995 (LAN + Tailscale) with a persistent 6-digit security token.
"""

from __future__ import annotations

import argparse
import json
import mimetypes
import os
import secrets
import socket
import string
import sys
import urllib.parse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

CHUNK_SIZE = 256 * 1024  # 256 KB streaming chunks


def default_token_path() -> Path:
    base = Path(os.environ.get("LOCALAPPDATA", Path.home())) / "FlashLink"
    base.mkdir(parents=True, exist_ok=True)
    return base / "file_transfer_token.txt"


def load_or_create_token(token_path: Path, explicit_token: str | None = None) -> str:
    if explicit_token:
        return explicit_token.strip()
    if token_path.exists():
        existing = token_path.read_text(encoding="utf-8").strip()
        if existing:
            return existing
    token = "".join(secrets.choice(string.digits) for _ in range(6))
    token_path.parent.mkdir(parents=True, exist_ok=True)
    token_path.write_text(token + "\n", encoding="utf-8")
    return token


def default_receive_dir() -> Path:
    desktop = Path.home() / "Desktop"
    target = (desktop if desktop.exists() else Path.home()) / "FlashLink接收"
    target.mkdir(parents=True, exist_ok=True)
    return target


def sanitize_filename(name: str) -> str:
    base = os.path.basename(name.replace("\\", "/")).strip()
    invalid = '<>:"/\\|?*'
    cleaned = "".join("_" if c in invalid or ord(c) < 32 else c for c in base)
    return cleaned or "unnamed_file"


def unique_dest_path(directory: Path, filename: str) -> Path:
    candidate = directory / filename
    if not candidate.exists():
        return candidate
    stem = candidate.stem
    suffix = candidate.suffix
    idx = 1
    while True:
        alt = directory / f"{stem} ({idx}){suffix}"
        if not alt.exists():
            return alt
        idx += 1


def discover_quick_roots(receive_dir: Path) -> list[dict]:
    roots: list[dict] = []
    candidates = [
        ("FlashLink 接收", receive_dir, "tray.and.arrow.down.fill"),
        ("桌面", Path.home() / "Desktop", "menubar.dock.rectangle"),
        ("下載", Path.home() / "Downloads", "arrow.down.circle.fill"),
        ("文件", Path.home() / "Documents", "doc.fill"),
        ("圖片", Path.home() / "Pictures", "photo.fill"),
    ]
    seen: set[str] = set()
    for label, path, icon in candidates:
        try:
            if path.exists() and path.is_dir():
                resolved = str(path.resolve())
                if resolved.lower() not in seen:
                    seen.add(resolved.lower())
                    roots.append({"name": label, "path": resolved, "icon": icon})
        except OSError:
            pass

    if os.name == "nt":
        for letter in string.ascii_uppercase:
            drive = Path(f"{letter}:\\")
            if drive.exists():
                roots.append({"name": f"{letter}: 磁碟", "path": str(drive), "icon": "internaldrive.fill"})
    return roots


class FlashLinkFileServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address, token: str, receive_dir: Path):
        self.auth_token = token
        self.receive_dir = receive_dir
        super().__init__(server_address, FileTransferHandler)


class FileTransferHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args) -> None:
        sys.stdout.write(f"[FileTransfer] {self.address_string()} - {fmt % args}\n")
        sys.stdout.flush()

    def _send_json(self, code: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def _check_auth(self, query: dict[str, list[str]]) -> bool:
        expected: str = self.server.auth_token  # type: ignore[attr-defined]
        if not expected:
            return True
        provided = self.headers.get("X-FlashLink-Token", "").strip()
        if not provided:
            provided = (query.get("token", [""])[0]).strip()
        if secrets.compare_digest(provided, expected):
            return True
        self._send_json(HTTPStatus.UNAUTHORIZED, {"ok": False, "error": "安全碼不正確，請輸入電腦端顯示的 6 位數安全碼"})
        return False

    def do_GET(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        if not self._check_auth(query):
            return

        receive_dir: Path = self.server.receive_dir  # type: ignore[attr-defined]

        if parsed.path == "/api/ping":
            self._send_json(HTTPStatus.OK, {
                "ok": True,
                "host": socket.gethostname(),
                "receiveDir": str(receive_dir.resolve()),
                "version": "1.0",
            })
            return

        if parsed.path == "/api/roots":
            self._send_json(HTTPStatus.OK, {
                "ok": True,
                "receiveDir": str(receive_dir.resolve()),
                "roots": discover_quick_roots(receive_dir),
            })
            return

        if parsed.path == "/api/list":
            raw_path = query.get("path", [""])[0].strip()
            target = Path(raw_path) if raw_path else receive_dir
            try:
                if not target.exists() or not target.is_dir():
                    self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "資料夾不存在"})
                    return
                entries = []
                for child in target.iterdir():
                    try:
                        st = child.stat()
                        is_dir = child.is_dir()
                        entries.append({
                            "name": child.name,
                            "path": str(child.resolve()),
                            "isDir": is_dir,
                            "size": 0 if is_dir else st.st_size,
                            "mtime": int(st.st_mtime),
                        })
                    except OSError:
                        continue
                entries.sort(key=lambda e: (not e["isDir"], e["name"].lower()))
                parent = str(target.parent.resolve()) if target.parent != target else ""
                self._send_json(HTTPStatus.OK, {
                    "ok": True,
                    "path": str(target.resolve()),
                    "parent": parent,
                    "entries": entries,
                })
            except PermissionError:
                self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": "沒有權限讀取此資料夾"})
            except OSError as exc:
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"ok": False, "error": str(exc)})
            return

        if parsed.path == "/api/download":
            raw_path = query.get("path", [""])[0].strip()
            if not raw_path:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "缺少 path 參數"})
                return
            target = Path(raw_path)
            if not target.exists() or not target.is_file():
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "檔案不存在"})
                return
            try:
                file_size = target.stat().st_size
                mime, _ = mimetypes.guess_type(target.name)
                encoded_name = urllib.parse.quote(target.name)
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", mime or "application/octet-stream")
                self.send_header("Content-Length", str(file_size))
                self.send_header("Content-Disposition", f"attachment; filename*=UTF-8''{encoded_name}")
                self.send_header("Connection", "close")
                self.end_headers()
                with target.open("rb") as f:
                    while True:
                        chunk = f.read(CHUNK_SIZE)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass
            except OSError as exc:
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"ok": False, "error": str(exc)})
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未知 API 路徑"})

    def do_POST(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        if not self._check_auth(query):
            return

        receive_dir: Path = self.server.receive_dir  # type: ignore[attr-defined]

        if parsed.path == "/api/upload":
            raw_name = query.get("name", [""])[0] or self.headers.get("X-File-Name", "")
            raw_name = urllib.parse.unquote(raw_name)
            filename = sanitize_filename(raw_name)
            raw_dir = query.get("dir", [""])[0].strip()
            target_dir = Path(raw_dir) if raw_dir else receive_dir
            try:
                target_dir.mkdir(parents=True, exist_ok=True)
            except OSError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": f"無法建立目標資料夾: {exc}"})
                return

            content_len_str = self.headers.get("Content-Length")
            if content_len_str is None:
                self._send_json(HTTPStatus.LENGTH_REQUIRED, {"ok": False, "error": "缺少 Content-Length"})
                return
            remaining = int(content_len_str)
            dest = unique_dest_path(target_dir, filename)
            tmp_dest = dest.with_name(dest.name + ".flpart")
            written = 0
            try:
                with tmp_dest.open("wb") as out:
                    while remaining > 0:
                        chunk = self.rfile.read(min(CHUNK_SIZE, remaining))
                        if not chunk:
                            break
                        out.write(chunk)
                        written += len(chunk)
                        remaining -= len(chunk)
                if remaining > 0:
                    tmp_dest.unlink(missing_ok=True)
                    self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "上傳連線中斷"})
                    return
                tmp_dest.replace(dest)
                self._send_json(HTTPStatus.OK, {
                    "ok": True,
                    "name": dest.name,
                    "path": str(dest.resolve()),
                    "size": written,
                })
            except OSError as exc:
                tmp_dest.unlink(missing_ok=True)
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"ok": False, "error": str(exc)})
            return

        if parsed.path == "/api/mkdir":
            raw_dir = query.get("dir", [""])[0].strip()
            raw_name = sanitize_filename(query.get("name", [""])[0].strip())
            if not raw_dir or not raw_name:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "缺少資料夾名稱"})
                return
            try:
                new_dir = Path(raw_dir) / raw_name
                new_dir.mkdir(parents=True, exist_ok=True)
                self._send_json(HTTPStatus.OK, {"ok": True, "path": str(new_dir.resolve())})
            except OSError as exc:
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"ok": False, "error": str(exc)})
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未知 API 路徑"})


def local_ipv4_list() -> list[str]:
    ips: list[str] = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except OSError:
        pass
    return ips


def main() -> int:
    parser = argparse.ArgumentParser(description="FlashLink iOS <-> Windows 雙向檔案傳輸服務")
    parser.add_argument("--host", default="0.0.0.0", help="監聽地址（預設 0.0.0.0）")
    parser.add_argument("--port", type=int, default=47995, help="監聽埠號（預設 47995）")
    parser.add_argument("--token", default=None, help="指定 6 位數安全碼（省略則自動產生並儲存）")
    parser.add_argument("--receive-dir", default=None, help="手機上傳預設儲存資料夾")
    args = parser.parse_args()

    token = load_or_create_token(default_token_path(), args.token)
    receive_dir = Path(args.receive_dir) if args.receive_dir else default_receive_dir()
    receive_dir.mkdir(parents=True, exist_ok=True)

    server = FlashLinkFileServer((args.host, args.port), token=token, receive_dir=receive_dir)
    print("=" * 56)
    print("  FlashLink 雙向檔案傳輸服務已啟動")
    print("=" * 56)
    print(f"  電腦名稱    : {socket.gethostname()}")
    print(f"  監聽埠號    : {args.port}")
    print(f"  安全碼 Token: {token}")
    print(f"  預設接收目錄: {receive_dir}")
    ips = local_ipv4_list()
    if ips:
        print(f"  可用 IP     : {', '.join(ips)}")
    print("=" * 56)
    print("  保持此視窗開啟即可在 iPhone FlashLink App 雙向互傳檔案。")
    print("  按 Ctrl+C 停止服務。")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n正在關閉檔案傳輸服務...")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())

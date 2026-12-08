#!/usr/bin/env python3
import json
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from flashlink_file_server import FlashLinkFileServer


class FileServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory()
        self.receive_dir = Path(self.tmpdir.name) / "receive"
        self.receive_dir.mkdir()
        self.token = "123456"
        self.server = FlashLinkFileServer(("127.0.0.1", 0), token=self.token, receive_dir=self.receive_dir)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.tmpdir.cleanup()

    def _req(self, path: str, method: str = "GET", data: bytes | None = None, token: str | None = None):
        url = f"http://127.0.0.1:{self.port}{path}"
        headers = {}
        if token is not None:
            headers["X-FlashLink-Token"] = token
        if data is not None:
            headers["Content-Length"] = str(len(data))
        req = urllib.request.Request(url, data=data, headers=headers, method=method)
        return urllib.request.urlopen(req, timeout=5)

    def test_auth_upload_list_download(self) -> None:
        # Wrong token -> 401
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self._req("/api/ping", token="000000")
        self.assertEqual(ctx.exception.code, 401)

        # Ping
        with self._req("/api/ping", token=self.token) as resp:
            info = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(info["ok"])

        # Upload Chinese filename
        payload = b"hello flashlink file transfer!" * 100
        qname = urllib.parse.quote("測試檔案.txt")
        with self._req(f"/api/upload?name={qname}", method="POST", data=payload, token=self.token) as resp:
            up = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(up["ok"])
            self.assertEqual(up["name"], "測試檔案.txt")
            self.assertEqual(up["size"], len(payload))
            saved_path = up["path"]

        # Duplicate upload auto-renames
        with self._req(f"/api/upload?name={qname}", method="POST", data=b"v2", token=self.token) as resp:
            up2 = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(up2["name"], "測試檔案 (1).txt")

        # List directory
        qdir = urllib.parse.quote(str(self.receive_dir))
        with self._req(f"/api/list?path={qdir}", token=self.token) as resp:
            listing = json.loads(resp.read().decode("utf-8"))
            names = [e["name"] for e in listing["entries"]]
            self.assertIn("測試檔案.txt", names)
            self.assertIn("測試檔案 (1).txt", names)

        # Download back and compare bytes
        qfile = urllib.parse.quote(saved_path)
        with self._req(f"/api/download?path={qfile}", token=self.token) as resp:
            downloaded = resp.read()
            self.assertEqual(downloaded, payload)


if __name__ == "__main__":
    unittest.main()

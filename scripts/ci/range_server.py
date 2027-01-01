#!/usr/bin/env python3
"""Tiny range-capable HTTP server used by spike workflows to serve test media to iOS Simulators.

Usage: python3 range_server.py <root-dir> <port>
"""

from __future__ import annotations

import os
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = sys.argv[1]
PORT = int(sys.argv[2])


class RangeHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: object) -> None:
        sys.stderr.write("REQ %s %s\n" % (self.command, self.path))

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0].lstrip("/")
        target = os.path.normpath(os.path.join(ROOT, path))
        if not target.startswith(os.path.normpath(ROOT)) or not os.path.isfile(target):
            self.send_response(404)
            self.end_headers()
            return
        size = os.path.getsize(target)
        ctype = (
            "application/vnd.apple.mpegurl"
            if target.endswith(".m3u8")
            else ("video/mp2t" if target.endswith(".ts") else "video/mp4")
        )
        range_header = self.headers.get("Range", "")
        start, end = 0, size - 1
        status = 200
        match = re.match(r"bytes=(\d*)-(\d*)", range_header)
        if match:
            if match.group(1):
                start = int(match.group(1))
                if match.group(2):
                    end = min(end, int(match.group(2)))
            elif match.group(2):
                start = max(0, size - int(match.group(2)))
            status = 206
        length = max(0, end - start + 1)
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(length))
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        with open(target, "rb") as handle:
            handle.seek(start)
            remaining = length
            while remaining > 0:
                chunk = handle.read(min(65536, remaining))
                if not chunk:
                    break
                try:
                    self.wfile.write(chunk)
                except (BrokenPipeError, ConnectionResetError):
                    break
                remaining -= len(chunk)


ThreadingHTTPServer(("0.0.0.0", PORT), RangeHandler).serve_forever()

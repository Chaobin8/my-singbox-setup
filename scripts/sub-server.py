#!/usr/bin/env python3
import http.server
import os
import re
import socketserver
import sys

MIME_TYPES = {
    ".json": "application/json; charset=utf-8",
    ".yaml": "text/yaml; charset=utf-8",
    ".yml": "text/yaml; charset=utf-8",
    ".txt": "text/plain; charset=utf-8",
    ".srs": "application/octet-stream",
}


class Handler(http.server.BaseHTTPRequestHandler):
    timeout = 15

    def _handle(self, send_body):
        if self.command not in ("GET", "HEAD"):
            self.send_error(405, "Method Not Allowed")
            return
        raw_path = self.path.split("?", 1)[0].split("#", 1)[0]
        if "\x00" in raw_path:
            self.send_error(400, "Bad Request")
            return
        # Disallow listing: explicit directory-style request -> 403
        if raw_path == "" or raw_path.endswith("/"):
            self.send_error(403, "Forbidden")
            return
        rel = raw_path.lstrip("/")
        # Reject path traversal on the logical (non-dereferenced) path.
        parts = []
        for seg in rel.split("/"):
            if seg in ("", "."):
                continue
            if seg == "..":
                self.send_error(403, "Forbidden")
                return
            parts.append(seg)
        if not parts:
            self.send_error(403, "Forbidden")
            return
        target = os.path.join(self.root, *parts)
        # If the logical target is a directory (including symlinked dir like /srs), deny listing.
        if os.path.isdir(target):
            self.send_error(403, "Forbidden")
            return
        # Allow symlinks pointing outside the root (e.g. /srs -> /opt/srs, token dir -> /etc/s-box).
        if not os.path.isfile(target):
            self.send_error(404, "Not Found")
            return
        try:
            with open(target, "rb") as f:
                data = f.read()
        except OSError:
            self.send_error(404, "Not Found")
            return
        ext = os.path.splitext(target)[1].lower()
        ctype = MIME_TYPES.get(ext, "application/octet-stream")
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if send_body:
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_GET(self):
        self._handle(True)

    def do_HEAD(self):
        self._handle(False)

    def do_POST(self):
        self._handle(True)

    def do_PUT(self):
        self._handle(True)

    def do_DELETE(self):
        self._handle(True)

    def do_OPTIONS(self):
        self._handle(True)

    def log_message(self, fmt, *args):
        msg = re.sub(r"(/[0-9a-fA-F]{16,64})/", "/***/", fmt % args)
        sys.stderr.write("%s - %s\n" % (self.address_string(), msg))


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
    request_queue_size = 32


def main():
    if len(sys.argv) != 3:
        sys.stderr.write("usage: sub-server.py <port> <root>\n")
        sys.exit(2)
    port = int(sys.argv[1])
    root = sys.argv[2]
    if not os.path.isdir(root):
        sys.stderr.write("root not found: %s\n" % root)
        sys.exit(1)
    Handler.root = root
    with Server(("0.0.0.0", port), Handler) as httpd:
        httpd.serve_forever()


if __name__ == "__main__":
    main()
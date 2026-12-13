"""Exercise the real Tcl S3 client with an isolated, in-memory HTTP endpoint."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
from pathlib import Path
import subprocess
import sys
import threading
import tempfile

objects = {}
requests = []


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def serve(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        assert self.headers["Authorization"].startswith("AWS4-HMAC-SHA256 Credential=test/")
        if self.command == "PUT":
            digest = hashlib.sha256(data).hexdigest()
            assert self.path == f"/fixture/snapshots/catalog/registry/{digest}.gitpack"
            assert digest == self.headers["X-Amz-Content-Sha256"]
            objects[self.path] = data
        requests.append(self.command)
        result = objects.get(self.path, b"") if self.command != "PUT" else b""
        self.send_response(200 if self.path in objects else 404)
        self.send_header("Content-Length", str(len(result)))
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(result)

    do_GET = do_PUT = serve


with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        for step in ("save", "load"):
            subprocess.run([sys.argv[1], str(Path(__file__).with_suffix(".tcl")),
                            f"http://127.0.0.1:{server.server_port}", step, str(Path(tmp) / "records.db"), *sys.argv[2:]],
                           check=True, timeout=100)
        assert requests == ["PUT", "GET"], requests
        print("SQLite and S3 round trip passed across independent workers")
    finally:
        server.shutdown()

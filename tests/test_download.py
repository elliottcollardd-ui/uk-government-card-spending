"""GOV.UK refuses downloads that come too fast (HTTP 429). A real local server does the same twice, then gives the file: the downloader must wait and get it."""
import http.server, os, sys, tempfile, threading, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ingest"))
import download

asked = []
class Server(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        asked.append(time.time())
        if len(asked) < 3: self.send_response(429); self.send_header("Retry-After", "1"); self.end_headers()
        else: self.send_response(200); self.end_headers(); self.wfile.write(b"Date,Amount\n")
    def log_message(self, *a): pass

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server); threading.Thread(target=server.serve_forever, daemon=True).start()
os.environ["no_proxy"] = "127.0.0.1"
os.chdir(tempfile.mkdtemp()); os.makedirs("data/raw")
_, size, _, err = download.fetch({"url": f"http://127.0.0.1:{server.server_port}/a.csv", "extension": "csv", "sha256": ""})
good = err is None and size == 12 and len(asked) == 3 and asked[1] - asked[0] >= 1
print("ok  " if good else "FAIL", f"a refused download is tried again after the wait it was given  [{len(asked)} requests, {size} bytes, {err}]")
sys.exit(not good)

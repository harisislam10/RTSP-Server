#!/usr/bin/env python3
"""
line_server.py  —  tiny HTTP endpoint for saving the counting line position

Listens on port 8081. nginx proxies /api/set_line → localhost:8081

Browser POST /api/set_line  body: {"line_y_fraction": 0.55}
→ writes /var/www/html/api/line_config.json
→ live_counts.py reads it every ~2 seconds and updates line position

Run:  python3 line_server.py &
"""

import json, os
from http.server import HTTPServer, BaseHTTPRequestHandler

LINE_CFG = "/var/www/html/api/line_config.json"
PORT     = 8081


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass   # suppress access log noise

    def do_POST(self):
        if self.path != '/api/set_line':
            self.send_response(404); self.end_headers(); return

        length = int(self.headers.get('Content-Length', 0))
        body   = self.rfile.read(length)

        try:
            data = json.loads(body)
            frac = float(data['line_y_fraction'])
            assert 0.0 < frac < 1.0
        except Exception as e:
            self.send_response(400)
            self.send_header('Content-Type','application/json')
            self.end_headers()
            self.wfile.write(json.dumps({"error": str(e)}).encode())
            return

        cfg = {"line_y_fraction": round(frac, 4)}
        tmp = LINE_CFG + ".tmp"
        with open(tmp, "w") as f:
            json.dump(cfg, f)
        os.replace(tmp, LINE_CFG)

        print(f"Line updated → {frac*100:.1f}%  ({LINE_CFG})")

        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Access-Control-Allow-Origin', '*')
        self.end_headers()
        self.wfile.write(json.dumps({"ok": True, "line_y_fraction": frac}).encode())

    def do_OPTIONS(self):
        self.send_response(200)
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
        self.send_header('Access-Control-Allow-Headers', 'Content-Type')
        self.end_headers()


if __name__ == '__main__':
    os.makedirs(os.path.dirname(LINE_CFG), exist_ok=True)
    print(f"line_server.py listening on :{PORT}")
    print(f"  POST /api/set_line  →  writes {LINE_CFG}")
    HTTPServer(('', PORT), Handler).serve_forever()

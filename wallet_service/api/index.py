"""Vercel Python Function for stateless Apple Wallet pass signing."""
from http.server import BaseHTTPRequestHandler

from app import encode, make_pass, parse_request


class handler(BaseHTTPRequestHandler):
    def _send(self, status, data, content_type="application/json", extra_headers=()):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        for name, value in extra_headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def _error(self, status, code):
        self._send(status, encode({"error": {"code": code}}))

    def do_GET(self):
        self._send(200, encode({"status": "ok"}))

    def do_POST(self):
        if self.headers.get_content_type() != "application/json":
            self._error(415, "JSON_REQUIRED")
            return

        try:
            length = int(self.headers.get("Content-Length") or 0)
            if length > 16384:
                self._error(413, "PAYLOAD_TOO_LARGE")
                return
            if length <= 0:
                raise ValueError()
            serial, barcode = parse_request(self.rfile.read(length))
        except (KeyError, TypeError, ValueError, AttributeError, RecursionError):
            self._error(400, "INVALID_PAYLOAD")
            return

        try:
            data = make_pass(serial, barcode)
        except Exception:
            self._error(503, "SIGNING_SERVICE_UNAVAILABLE")
            return

        self._send(
            200,
            data,
            "application/vnd.apple.pkpass",
            (("Content-Disposition", 'attachment; filename="qr-permanent.pkpass"'),),
        )

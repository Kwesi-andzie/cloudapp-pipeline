from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os

# WHY: Port 8080 lets the service bind without root privileges (ports <1024 require root)
PORT = int(os.getenv("APP_PORT", "8080"))


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps({"status": "healthy"}).encode())
        else:
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"CloudApp is running\n")

    def log_message(self, format, *args):
        # WHY: Print clean stdout logs so journald captures them directly
        print(f"{self.address_string()} - {format % args}", flush=True)


if __name__ == "__main__":
    server = HTTPServer(("0.0.0.0", PORT), Handler)
    print(f"Starting server on port {PORT}...", flush=True)
    server.serve_forever()

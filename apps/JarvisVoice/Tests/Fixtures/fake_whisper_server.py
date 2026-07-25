#!/usr/bin/env python3
"""Deterministic loopback-only whisper-server stand-in for native tests."""

from __future__ import annotations

import argparse
import http.server
import json
import pathlib
import time


class QuietThreadingHTTPServer(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):  # noqa: ANN001
        del request, client_address


def make_handler(behavior: str, inference_path: str):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format, *args):  # noqa: A002, ANN001
            del format, args

        def do_POST(self):  # noqa: N802
            content_length = min(int(self.headers.get("Content-Length", "0")), 20 * 1024 * 1024)
            if content_length:
                self.rfile.read(content_length)
            if self.path != inference_path:
                self.send_error(404)
                return
            if behavior == "timeout":
                time.sleep(2.0)
            if behavior == "failure":
                self.send_error(500)
                return
            transcript = (
                "x" * (70 * 1024)
                if behavior == "oversized"
                else "[background noise]\nHi Jarvis, test command, done"
            )
            payload = json.dumps({"text": transcript}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            try:
                self.wfile.write(payload)
            except (BrokenPipeError, ConnectionResetError):
                pass

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("-m", dest="model_path", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--inference-path", required=True)
    args, _ = parser.parse_known_args()
    behavior = pathlib.Path(args.model_path).read_text(encoding="utf-8").strip()
    server = QuietThreadingHTTPServer(
        (args.host, args.port),
        make_handler(behavior, args.inference_path),
    )
    server.serve_forever(poll_interval=0.05)


if __name__ == "__main__":
    main()

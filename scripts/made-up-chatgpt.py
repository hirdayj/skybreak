#!/usr/bin/env python3
"""Stands in for ChatGPT's server, so that the real `codex` program can be tested without a login.

Usage: made-up-chatgpt.py <folder>. Writes a config.toml for CODEX_HOME there, and the newest question as asked.json.
"""
import http.server
import json
import pathlib
import sys

folder = pathlib.Path(sys.argv[1])


class Server(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = b'{"models":[]}'
        self.send_response(200)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        asked = self.rfile.read(int(self.headers.get("content-length", 0)))
        (folder / "asked.json").write_bytes(asked)
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()

        def say(kind, **more):
            self.wfile.write(f"event: {kind}\ndata: {json.dumps(dict(type=kind, **more))}\n\n".encode())
            self.wfile.flush()

        item = {"type": "message", "role": "assistant", "id": "m"}
        say("response.created", response={"id": "r"})
        say("response.output_item.added", output_index=0, item={**item, "content": []})
        for piece in ["click e2\n", "done"]:
            say("response.output_text.delta", item_id="m", output_index=0, content_index=0, delta=piece)
        say("response.output_item.done", output_index=0, item={**item, "content": [{"type": "output_text", "text": "click e2\ndone"}]})
        used = {"input_tokens": 1, "input_tokens_details": None, "output_tokens": 1, "output_tokens_details": None, "total_tokens": 2}
        say("response.completed", response={"id": "r", "usage": used})


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
folder.mkdir(parents=True, exist_ok=True)
(folder / "config.toml").write_text(f"""model_provider = "madeup"
[model_providers.madeup]
name = "madeup"
base_url = "http://127.0.0.1:{server.server_port}/v1"
wire_api = "responses"
requires_openai_auth = false
""")
server.serve_forever()

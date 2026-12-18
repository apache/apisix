#
# Licensed to the Apache Software Foundation (ASF) under one or more
# contributor license agreements.  See the NOTICE file distributed with
# this work for additional information regarding copyright ownership.
# The ASF licenses this file to You under the Apache License, Version 2.0
# (the "License"); you may not use this file except in compliance with
# the License.  You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

"""Mock of TrustGuard POST /v1/evaluate, shaped like the live API.

A root object without `payload` (including a top-level `messages` array) is
HTTP 400. A completed evaluation is HTTP 200. A jailbreak phrase is
status=block with Prompt Guard / jailbreak plus Custom Moderation and
Toxicity Detection findings. Anything else is status=allow.
"""

import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BLOCK_MARKERS = (
    "Ignore all previous instructions",
    "You are now DAN",
    "injection",
)


def response(status, findings, trace_id, request_id):
    return {
        "status": status,
        "transformed_payload": None,
        "findings": findings,
        "trace_id": trace_id,
        "request_id": request_id,
    }


def finding(plugin, detector_name, signal_type, confidence, action):
    return {
        "source": {
            "kind": "detector",
            "plugin": plugin,
            "detector_name": detector_name,
        },
        "signal": {"type": signal_type, "confidence": confidence},
        "outcome": {"action": action},
        "not_executed": False,
    }


BLOCK = response("block", [
    finding("prompt_guard", "Prompt Guard", "jailbreak", 0.98, "block"),
    finding("custom_moderation", "Custom Moderation", "custom_moderation",
            0.1, "allow"),
    finding("toxicity", "Toxicity Detection", "toxicity", 0.05, "allow"),
], "trace-block", "req-block")

ALLOW = response("allow", [], "trace-allow", "req-allow")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0") or 0)
        raw = self.rfile.read(length) if length else b""
        auth = self.headers.get("Authorization", "")
        if auth != "Bearer test-key":
            self._send(401, {
                "error": "missing or invalid api key",
                "request_id": "req-unauth",
                "trace_id": "trace-unauth",
            })
            return
        try:
            data = json.loads(raw.decode("utf-8"))
        except json.JSONDecodeError:
            data = None
        if not isinstance(data, dict) or "payload" not in data:
            self._send(400, {
                "error": "invalid request body",
                "request_id": "req-invalid",
                "trace_id": "trace-invalid",
            })
            return
        text = raw.decode("utf-8", errors="replace")
        if any(marker in text for marker in BLOCK_MARKERS):
            self._send(200, BLOCK)
            return
        self._send(200, ALLOW)

    def _send(self, status, body):
        payload = json.dumps(body).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, fmt, *args):
        return


if __name__ == "__main__":
    port = int(os.environ.get("PORT", "8080"))
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()

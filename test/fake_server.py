#!/usr/bin/env python3
"""A stand-in for gocov's upload endpoint, for test/e2e.sh.

Answers POST /api/v1/upload the way the real server does on success
(201 + the JSON the CLI prints from) and writes what it received —
the Authorization header, every multipart field and the filename of each
file part — to <out>/request.json, so the test can assert on what the
pinned CLI actually sent. Each request overwrites the file, so a test reads
it after every upload it makes; every request is also appended, one JSON
object per line, to <out>/requests.jsonl, so a test can count them.

One coverage file arrives in the field `profile`, several in repeated
`profiles` fields; with more than one, the answer carries "files": <n>, as
the real server's does when it merged them into one report.

A test chooses the answer by writing a JSON object to <out>/response.json:
its keys are merged over the default success response, read afresh on
every request (e.g. {"gate": "failed: ...", "gate_failed": true}). Without
the file the default is sent as is.

Listens on every interface, not only loopback: the pipe under test runs in
a container and comes in over Docker's bridge.

    fake_server.py <port> <out-dir>
"""
import email.parser
import email.policy
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

port, out = int(sys.argv[1]), sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/api/v1/upload":
            self.send_error(404)
            return
        body = self.rfile.read(int(self.headers["Content-Length"]))
        msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
            b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + body)
        # A field the CLI repeats (one `ignore` per pattern, one `profiles`
        # per file) is kept as a list; every other field is a plain string.
        fields, filenames = {}, {}
        for part in msg.iter_parts():
            name = part.get_param("name", header="content-disposition")
            value = part.get_payload(decode=True).decode()
            if name in ("ignore", "profiles"):
                fields.setdefault(name, []).append(value)
            else:
                fields[name] = value
            filename = part.get_filename()
            if filename is not None:
                filenames.setdefault(name, []).append(filename)
        req = {"authorization": self.headers.get("Authorization", ""),
               "fields": fields, "filenames": filenames}
        with open(os.path.join(out, "request.json"), "w") as f:
            json.dump(req, f, indent=2)
        with open(os.path.join(out, "requests.jsonl"), "a") as f:
            f.write(json.dumps(req) + "\n")
        resp = {"id": 1, "total_pct": 75.0, "covered_stmts": 3,
                "total_stmts": 4, "build_status": "posted"}
        files = ("profile" in fields) + len(fields.get("profiles", []))
        if files > 1:
            resp["files"] = files
        override = os.path.join(out, "response.json")
        if os.path.exists(override):
            with open(override) as f:
                resp.update(json.load(f))
        resp = json.dumps(resp).encode()
        self.send_response(201)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)

    def log_message(self, *args):
        pass


HTTPServer(("", port), Handler).serve_forever()

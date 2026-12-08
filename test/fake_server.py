#!/usr/bin/env python3
"""A stand-in for gocov's upload endpoints, for test/e2e.sh.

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

A test chooses the upload's answer by writing a JSON object to
<out>/response.json: its keys are merged over the default success
response, read afresh on every upload (e.g. {"gate": "failed: ...",
"gate_failed": true}). Without the file the default is sent as is.

POST /api/v1/test-results, gocov upload-tests' endpoint, is recorded the
same way but apart, to <out>/test-results.json and <out>/test-results.jsonl,
so the coverage assertions never see it; its JUnit reports arrive in
repeated `reports` fields. The answer is the real server's 201, with the
<testcase>, <failure>/<error> and <skipped> elements of the reports
counted. A test makes it refuse by writing an HTTP status to
<out>/test-results-status: the request is still recorded, and answered
with that status and {"error": "..."}.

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
        if self.path == "/api/v1/upload":
            self.upload()
        elif self.path == "/api/v1/test-results":
            self.test_results()
        else:
            self.send_error(404)

    def record(self, last, every):
        """Writes the multipart request to <out>/<last>, overwriting it, and
        appends it to <out>/<every>, one JSON object per line; returns its
        fields."""
        body = self.rfile.read(int(self.headers["Content-Length"]))
        msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
            b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + body)
        # A field the CLI repeats (one `ignore` per pattern, one `profiles`
        # or `reports` per file) is kept as a list; every other field is a
        # plain string.
        fields, filenames = {}, {}
        for part in msg.iter_parts():
            name = part.get_param("name", header="content-disposition")
            value = part.get_payload(decode=True).decode()
            if name in ("ignore", "profiles", "reports"):
                fields.setdefault(name, []).append(value)
            else:
                fields[name] = value
            filename = part.get_filename()
            if filename is not None:
                filenames.setdefault(name, []).append(filename)
        req = {"authorization": self.headers.get("Authorization", ""),
               "fields": fields, "filenames": filenames}
        with open(os.path.join(out, last), "w") as f:
            json.dump(req, f, indent=2)
        with open(os.path.join(out, every), "a") as f:
            f.write(json.dumps(req) + "\n")
        return fields

    def upload(self):
        fields = self.record("request.json", "requests.jsonl")
        resp = {"id": 1, "total_pct": 75.0, "covered_stmts": 3,
                "total_stmts": 4, "build_status": "posted"}
        files = ("profile" in fields) + len(fields.get("profiles", []))
        if files > 1:
            resp["files"] = files
        override = os.path.join(out, "response.json")
        if os.path.exists(override):
            with open(override) as f:
                resp.update(json.load(f))
        self.answer(201, resp)

    def test_results(self):
        fields = self.record("test-results.json", "test-results.jsonl")
        refuse = os.path.join(out, "test-results-status")
        if os.path.exists(refuse):
            with open(refuse) as f:
                self.answer(int(f.read()), {"error": "the fake server refuses these test results"})
            return
        reports = fields.get("reports", [])
        def count(*tags):
            return sum(r.count(tag) for r in reports for tag in tags)
        self.answer(201, {"commit": fields.get("commit", ""),
                          "branch": fields.get("branch", ""),
                          "part": fields.get("part") or "default",
                          "cases": count("<testcase"),
                          "failed": count("<failure", "<error"),
                          "skipped": count("<skipped")})

    def answer(self, status, resp):
        resp = json.dumps(resp).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)

    def log_message(self, *args):
        pass


HTTPServer(("", port), Handler).serve_forever()

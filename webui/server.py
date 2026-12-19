#!/usr/bin/env python3
"""Local web interface for mediactl. Listens on 127.0.0.1 only; stdlib only.

It never builds shell strings: every action is an argv list for ./mediactl drawn from a
fixed allow-list. Mutating actions (archive, restore, sync) are two-step: /api/plan runs the
dry-run form and returns a plan_id (a hash of the command and the exact plan text);
/api/run re-runs the dry run and only proceeds if the plan is unchanged.
"""
import hashlib
import json
import os
import re
import secrets
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).resolve().parent
DEFAULT_PORT = 7600
PLAN_TTL_SECS = 600
MAX_TERMS = 100
MAX_TERM_LEN = 200
MAX_BODY = 64 * 1024
MAX_LOG_LINES = 2000
READ_TIMEOUT = 90
OPS = ("archive", "restore")
# Host port of each service's web UI (all published in docker-compose.yml; tests/test_webui.sh
# checks they still are). Services with no UI (recyclarr, unpackerr, vpn, flaresolverr) are absent.
SERVICE_UI_PORTS = {
    "radarr": 7878, "sonarr": 8989, "prowlarr": 9696, "qbittorrent": 5080, "seerr": 5055,
    "jellyfin": 8096, "bazarr": 6767, "maintainerr": 6246, "homarr": 7575, "recommendarr": 3000,
    "dispatcharr": 9191,
}


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status
        self.message = message


def load_token(path):
    """Return the shared token, creating it (mode 0600) on first use."""
    path = Path(path)
    if path.exists():
        token = path.read_text().strip()
        if token:
            return token
    path.parent.mkdir(parents=True, exist_ok=True)
    token = secrets.token_urlsafe(32)
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(token + "\n")
    return token


def validate_terms(terms):
    if not isinstance(terms, list) or not 1 <= len(terms) <= MAX_TERMS:
        raise ApiError(400, "terms must be a list of 1-%d titles" % MAX_TERMS)
    clean = []
    for term in terms:
        if not isinstance(term, str):
            raise ApiError(400, "each title must be a string")
        term = term.strip()
        if not term or len(term) > MAX_TERM_LEN or term.startswith("-") or re.search(r"[\x00-\x1f]", term):
            raise ApiError(400, "invalid title: %r" % term[:40])
        clean.append(term)
    return clean


class App:
    def __init__(self, mediactl, token, frame_origins="http://localhost:7575 http://127.0.0.1:7575"):
        self.mediactl = mediactl
        self.token = token
        self.frame_origins = frame_origins
        self.port = None
        self.plans = {}
        self.jobs = {}
        self.current = None
        self.lock = threading.Lock()

    # ------------------------------------------------------------ mediactl calls
    def run(self, args, timeout=READ_TIMEOUT):
        env = dict(os.environ, NO_COLOR="1")
        try:
            proc = subprocess.run([self.mediactl] + args, stdin=subprocess.DEVNULL, capture_output=True,
                                  text=True, timeout=timeout, env=env)
        except subprocess.TimeoutExpired:
            raise ApiError(504, "mediactl %s timed out" % args[0])
        return proc.returncode, (proc.stdout + proc.stderr).strip()

    def run_json(self, args):
        rc, out = self.run(args)
        if rc != 0:
            raise ApiError(502, out or "mediactl %s failed" % args[0])
        try:
            return json.loads(out)
        except ValueError:
            raise ApiError(502, "mediactl %s returned invalid JSON" % args[0])

    # ------------------------------------------------------------------- reads
    def status(self):
        data = self.run_json(["status", "--json"])
        for c in data.get("containers", []):
            c["ui_port"] = SERVICE_UI_PORTS.get(c.get("service"))
        return data

    def library(self):
        return self.run_json(["library"])

    def find(self, op, term):
        if op not in OPS:
            raise ApiError(400, "op must be archive or restore")
        (term,) = validate_terms([term])
        return self.run_json(["find", op, term])

    # ------------------------------------------------------------- plan and run
    def _commands(self, body):
        """Return (plan_args, run_args) for a plan request."""
        op = body.get("op")
        if op in OPS:
            terms = validate_terms(body.get("terms"))
            base = [op]
            if op == "archive" and body.get("remove_torrents"):
                base.append("--remove-torrents")
            if body.get("all"):
                base.append("--all")
            base += terms
            return base + ["--dry-run"], base + ["--yes"]
        if op == "sync":
            return ["sync"], ["sync", "--yes"]
        raise ApiError(400, "op must be archive, restore or sync")

    @staticmethod
    def _plan_id(run_args, output):
        return hashlib.sha256(json.dumps([run_args, output]).encode()).hexdigest()[:32]

    def plan(self, body):
        plan_args, run_args = self._commands(body)
        rc, out = self.run(plan_args)
        if rc != 0:
            raise ApiError(409, out or "nothing to do")
        plan_id = self._plan_id(run_args, out)
        now = time.time()
        with self.lock:
            self.plans = {k: v for k, v in self.plans.items() if now - v["at"] < PLAN_TTL_SECS}
            self.plans[plan_id] = {"plan_args": plan_args, "run_args": run_args, "at": now}
        return {"plan_id": plan_id, "plan": out}

    def run_plan(self, plan_id):
        with self.lock:
            entry = self.plans.pop(plan_id, None)
        if not entry or time.time() - entry["at"] > PLAN_TTL_SECS:
            raise ApiError(409, "that preview expired; preview again")
        rc, out = self.run(entry["plan_args"])
        if rc != 0 or self._plan_id(entry["run_args"], out) != plan_id:
            raise ApiError(409, "the plan changed since the preview; preview again")
        return self.start_job(entry["run_args"])

    # -------------------------------------------------------------------- jobs
    def start_job(self, args):
        with self.lock:
            if self.current and self.jobs[self.current]["state"] == "running":
                raise ApiError(409, "another job is still running")
            job_id = uuid.uuid4().hex[:12]
            self.jobs[job_id] = {"args": args, "state": "running", "rc": None, "lines": [], "dropped": 0}
            self.current = job_id
            while len(self.jobs) > 20:
                self.jobs.pop(next(iter(self.jobs)))
        threading.Thread(target=self._work, args=(job_id,), daemon=True).start()
        return {"job": job_id}

    def _work(self, job_id):
        job = self.jobs[job_id]
        env = dict(os.environ, NO_COLOR="1")
        try:
            with subprocess.Popen([self.mediactl] + job["args"], stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env) as proc:
                for line in proc.stdout:
                    with self.lock:
                        job["lines"].append(line.rstrip("\n"))
                        if len(job["lines"]) > MAX_LOG_LINES:
                            job["lines"].pop(0)
                            job["dropped"] += 1
                rc = proc.wait()
        except OSError as exc:
            rc = 127
            with self.lock:
                job["lines"].append("could not start mediactl: %s" % exc)
        with self.lock:
            job["rc"] = rc
            job["state"] = "done" if rc == 0 else "failed"

    def job(self, job_id, since):
        with self.lock:
            job = self.jobs.get(job_id)
            if not job:
                raise ApiError(404, "unknown job")
            start = max(0, since - job["dropped"])
            return {"state": job["state"], "rc": job["rc"], "command": job["args"],
                    "next": job["dropped"] + len(job["lines"]), "lines": job["lines"][start:]}


def make_handler(app):
    class Handler(BaseHTTPRequestHandler):
        server_version = "mediactl-web"
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):  # quiet; launchd captures stderr if wanted
            sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

        # -------------------------------------------------------------- helpers
        def _hosts(self):
            return {"127.0.0.1:%d" % app.port, "localhost:%d" % app.port}

        def _send(self, status, body, ctype="application/json", extra=None):
            data = body if isinstance(body, bytes) else json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Connection", "close")
            self.close_connection = True
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(data)

        def _guard(self, post):
            if self.headers.get("Host", "") not in self._hosts():
                raise ApiError(403, "bad Host header")
            if post:
                origin = self.headers.get("Origin")
                if origin is not None and origin not in {"http://" + h for h in self._hosts()}:
                    raise ApiError(403, "bad Origin")

        def _auth(self):
            if not secrets.compare_digest(self.headers.get("X-Mediactl-Token", ""), app.token):
                raise ApiError(403, "missing or wrong token")

        def _body(self):
            if "application/json" not in self.headers.get("Content-Type", ""):
                raise ApiError(415, "send application/json")
            length = int(self.headers.get("Content-Length") or 0)
            if length > MAX_BODY:
                raise ApiError(413, "body too large")
            try:
                data = json.loads(self.rfile.read(length) or b"{}")
            except ValueError:
                raise ApiError(400, "invalid JSON")
            if not isinstance(data, dict):
                raise ApiError(400, "body must be an object")
            return data

        def _handle(self, fn):
            try:
                fn()
            except ApiError as err:
                self._send(err.status, {"error": err.message})
            except Exception as exc:  # keep the server alive; never leak a traceback to the page
                sys.stderr.write("internal error: %r\n" % (exc,))
                self._send(500, {"error": "internal error"})

        # ------------------------------------------------------------------ GET
        def do_GET(self):
            self._handle(self._get)

        def _get(self):
            self._guard(post=False)
            url = urlparse(self.path)
            if url.path == "/":
                page = (HERE / "index.html").read_text().replace("__TOKEN__", app.token)
                csp = ("default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
                       "frame-ancestors " + app.frame_origins)
                return self._send(200, page.encode(), "text/html; charset=utf-8", {"Content-Security-Policy": csp})
            self._auth()
            query = parse_qs(url.query)
            if url.path == "/api/status":
                return self._send(200, app.status())
            if url.path == "/api/library":
                return self._send(200, app.library())
            if url.path == "/api/find":
                return self._send(200, app.find(query.get("op", [""])[0], query.get("q", [""])[0]))
            match = re.fullmatch(r"/api/jobs/([0-9a-f]{12})", url.path)
            if match:
                try:
                    since = int(query.get("since", ["0"])[0])
                except ValueError:
                    raise ApiError(400, "bad since")
                return self._send(200, app.job(match.group(1), since))
            raise ApiError(404, "not found")

        # ----------------------------------------------------------------- POST
        def do_POST(self):
            self._handle(self._post)

        def _post(self):
            self._guard(post=True)
            self._auth()
            path = urlparse(self.path).path
            body = self._body()
            if path == "/api/plan":
                return self._send(200, app.plan(body))
            if path == "/api/run":
                plan_id = body.get("plan_id")
                if not isinstance(plan_id, str) or not re.fullmatch(r"[0-9a-f]{32}", plan_id):
                    raise ApiError(400, "bad plan_id")
                return self._send(200, app.run_plan(plan_id))
            if path == "/api/up":
                return self._send(200, app.start_job(["up"]))
            if path == "/api/stop":
                return self._send(200, app.start_job(["stop", "--down"] if body.get("down") is True else ["stop"]))
            raise ApiError(404, "not found")

    return Handler


def build_server(app, port):
    server = ThreadingHTTPServer(("127.0.0.1", port), make_handler(app))
    server.daemon_threads = True
    app.port = server.server_address[1]
    return server


def main(argv):
    port = int(os.environ.get("MEDIACTL_WEB_PORT", DEFAULT_PORT))
    if len(argv) == 2 and argv[0] == "--port":
        port = int(argv[1])
    elif argv:
        print("usage: mediactl web [--port N]", file=sys.stderr)
        return 2
    mediactl = os.environ.get("MEDIACTL_BIN", str(HERE.parent / "mediactl"))
    token_file = os.environ.get("MEDIACTL_WEB_TOKEN_FILE", str(Path.home() / ".config" / "mediactl-web" / "token"))
    frame = os.environ.get("MEDIACTL_WEB_FRAME_ORIGINS", "http://localhost:7575 http://127.0.0.1:7575")
    app = App(mediactl, load_token(token_file), frame)
    server = build_server(app, port)
    print("mediactl web: http://127.0.0.1:%d (Ctrl+C to stop)" % app.port, flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""Tests for webui/server.py. Uses a fake mediactl script that logs its argv."""
import http.client
import json
import os
import stat
import tempfile
import threading
import time
import unittest
from pathlib import Path

import server

FAKE = r"""#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
case "$1 $2" in
  "status --json") echo '{"running_data_root":null,"drives":[],"containers":[{"service":"radarr","state":"running","health":""},{"service":"vpn","state":"running","health":"healthy"}],"clamav":{"finished":"2026-11-20T01:00:00Z","scanned":5,"infected":1,"error":null,"detections":[{"time":"2026-11-20T01:00:00Z","signature":"Win.Test.EICAR_HDB-1","path":"/data/torrents/movies/evil.mkv"}]}}' ;;
  "library ") echo '{"running_data_root":null,"arr_error":null,"titles":[{"app":"radarr","id":1,"title":"Heat","year":1995,"path":"/data/media/movies/Heat (1995)","size_bytes":5,"location":"library"}],"internal_pending":[]}' ;;
  "find archive") echo '[{"app":"radarr","id":1,"title":"Heat","year":1995,"path":"/data/media/movies/Heat (1995)"}]' ;;
  "find restore") echo '[]' ;;
esac
case "$1" in
  archive|restore)
    case " $* " in
      *" --dry-run "*) echo "Matched: 1 movie(s), 0 show(s)"; echo "Will $1:"; echo "  movie  [1] ${PLAN_TITLE:-Heat} (1995)"; exit 0 ;;
      *" --yes "*) echo "moving"; sleep "${JOB_SLEEP:-0}"; echo "done"; exit 0 ;;
    esac ;;
  sync) if [ "$2" = --yes ]; then echo "synced"; else echo "Will move from a to b:"; fi ;;
  up) echo "started" ;;
  stop) echo "stopped $2" ;;
esac
"""


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        tmp = Path(self.tmp.name)
        self.log = tmp / "calls.log"
        self.log.write_text("")
        os.environ["FAKE_LOG"] = str(self.log)
        os.environ.pop("PLAN_TITLE", None)
        os.environ.pop("JOB_SLEEP", None)
        fake = tmp / "mediactl"
        fake.write_text(FAKE)
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
        self.token = server.load_token(tmp / "token")
        self.app = server.App(str(fake), self.token)
        self.srv = server.build_server(self.app, 0)
        self.port = self.app.port
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def tearDown(self):
        self.srv.shutdown()
        self.srv.server_close()
        self.tmp.cleanup()

    def req(self, method, path, body=None, headers=None, token=True, host=None):
        h = {"Host": host or "127.0.0.1:%d" % self.port}
        if token:
            h["X-Mediactl-Token"] = self.token
        if body is not None:
            h["Content-Type"] = "application/json"
        h.update(headers or {})
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        conn.request(method, path, json.dumps(body) if body is not None else None, h)
        res = conn.getresponse()
        raw = res.read()
        conn.close()
        try:
            return res.status, json.loads(raw)
        except ValueError:
            return res.status, raw.decode()

    def calls(self):
        return self.log.read_text().splitlines()

    def wait_job(self, job_id):
        for _ in range(100):
            status, data = self.req("GET", "/api/jobs/%s" % job_id)
            if data["state"] != "running":
                return data
            time.sleep(0.05)
        self.fail("job did not finish")


class SecurityTests(Base):
    def test_wrong_host_is_rejected(self):
        for path in ("/", "/api/status"):
            status, _ = self.req("GET", path, host="evil.example:%d" % self.port)
            self.assertEqual(status, 403)

    def test_missing_or_wrong_token_is_rejected(self):
        self.assertEqual(self.req("GET", "/api/status", token=False)[0], 403)
        self.assertEqual(self.req("GET", "/api/status", headers={"X-Mediactl-Token": "nope"})[0], 403)
        self.assertEqual(self.req("POST", "/api/stop", {}, token=False)[0], 403)
        self.assertEqual(self.calls(), [])

    def test_cross_origin_post_is_rejected(self):
        status, _ = self.req("POST", "/api/stop", {}, headers={"Origin": "http://evil.example"})
        self.assertEqual(status, 403)
        self.assertEqual(self.calls(), [])

    def test_same_origin_post_is_allowed(self):
        origin = "http://127.0.0.1:%d" % self.port
        status, _ = self.req("POST", "/api/up", {}, headers={"Origin": origin})
        self.assertEqual(status, 200)

    def test_post_requires_json_content_type(self):
        status, _ = self.req("POST", "/api/stop", None)
        self.assertEqual(status, 415)

    def test_page_carries_token_and_framing_policy(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port)
        conn.request("GET", "/", headers={"Host": "127.0.0.1:%d" % self.port})
        res = conn.getresponse()
        page = res.read().decode()
        self.assertIn(self.token, page)
        self.assertNotIn("__TOKEN__", page)
        self.assertIn("frame-ancestors http://localhost:7575", res.getheader("Content-Security-Policy"))
        conn.close()

    def test_token_file_is_private(self):
        mode = stat.S_IMODE((Path(self.tmp.name) / "token").stat().st_mode)
        self.assertEqual(mode, 0o600)


class InputTests(Base):
    def test_invalid_terms_are_rejected(self):
        for terms in ([], [""], ["   "], ["--yes"], ["-x"], ["bad\nterm"], ["x" * 500], "Heat", [1]):
            status, _ = self.req("POST", "/api/plan", {"op": "archive", "terms": terms})
            self.assertEqual(status, 400, terms)
        self.assertEqual(self.calls(), [])

    def test_unknown_op_is_rejected(self):
        self.assertEqual(self.req("POST", "/api/plan", {"op": "rm", "terms": ["x"]})[0], 400)
        self.assertEqual(self.req("GET", "/api/find?op=rm&q=x")[0], 400)

    def test_shell_metacharacters_stay_a_single_argument(self):
        term = "Heat; touch %s/pwned $(id)" % self.tmp.name
        status, data = self.req("POST", "/api/plan", {"op": "archive", "terms": [term]})
        self.assertEqual(status, 200)
        self.assertFalse((Path(self.tmp.name) / "pwned").exists())
        self.assertEqual(self.calls(), ["archive %s --dry-run" % term])

    def test_bad_plan_id_and_job_id(self):
        self.assertEqual(self.req("POST", "/api/run", {"plan_id": "../x"})[0], 400)
        self.assertEqual(self.req("GET", "/api/jobs/zzzz")[0], 404)


class FlowTests(Base):
    def test_status_and_find_pass_through(self):
        status, data = self.req("GET", "/api/status")
        self.assertEqual(status, 200)
        self.assertEqual([(c["service"], c["ui_port"]) for c in data["containers"]], [("radarr", 7878), ("vpn", None)])
        self.assertEqual(data["clamav"]["detections"][0]["signature"], "Win.Test.EICAR_HDB-1")
        status, data = self.req("GET", "/api/library")
        self.assertEqual((status, data["titles"][0]["title"]), (200, "Heat"))
        status, data = self.req("GET", "/api/find?op=archive&q=Heat")
        self.assertEqual(data[0]["title"], "Heat")

    def test_plan_then_run_executes_with_yes(self):
        status, plan = self.req("POST", "/api/plan", {"op": "archive", "terms": ["Heat (1995)"], "remove_torrents": True})
        self.assertIn("Will archive:", plan["plan"])
        self.assertNotIn("--yes", self.calls()[-1])
        status, job = self.req("POST", "/api/run", {"plan_id": plan["plan_id"]})
        data = self.wait_job(job["job"])
        self.assertEqual((data["state"], data["lines"]), ("done", ["moving", "done"]))
        self.assertEqual(self.calls()[-1], "archive --remove-torrents Heat (1995) --yes")

    def test_changed_plan_is_rejected_and_nothing_runs(self):
        _, plan = self.req("POST", "/api/plan", {"op": "archive", "terms": ["Heat"]})
        os.environ["PLAN_TITLE"] = "Something Else"
        status, data = self.req("POST", "/api/run", {"plan_id": plan["plan_id"]})
        self.assertEqual(status, 409)
        self.assertFalse(any("--yes" in c for c in self.calls()))

    def test_plan_is_single_use(self):
        _, plan = self.req("POST", "/api/plan", {"op": "restore", "terms": ["Alien"]})
        self.assertEqual(self.req("POST", "/api/run", {"plan_id": plan["plan_id"]})[0], 200)
        self.assertEqual(self.req("POST", "/api/run", {"plan_id": plan["plan_id"]})[0], 409)

    def test_unknown_plan_is_rejected(self):
        self.assertEqual(self.req("POST", "/api/run", {"plan_id": "0" * 32})[0], 409)

    def test_only_one_job_at_a_time(self):
        os.environ["JOB_SLEEP"] = "1"
        _, plan = self.req("POST", "/api/plan", {"op": "archive", "terms": ["Heat"]})
        status, job = self.req("POST", "/api/run", {"plan_id": plan["plan_id"]})
        self.assertEqual(status, 200)
        status, data = self.req("POST", "/api/up", {})
        self.assertEqual(status, 409)
        self.wait_job(job["job"])
        self.assertEqual(self.req("POST", "/api/up", {})[0], 200)

    def test_sync_plan_run_and_stop_variants(self):
        _, plan = self.req("POST", "/api/plan", {"op": "sync"})
        self.assertIn("Will move from", plan["plan"])
        _, job = self.req("POST", "/api/run", {"plan_id": plan["plan_id"]})
        self.assertEqual(self.wait_job(job["job"])["lines"], ["synced"])
        _, job = self.req("POST", "/api/stop", {"down": True})
        self.wait_job(job["job"])
        self.assertEqual(self.calls()[-1], "stop --down")
        _, job = self.req("POST", "/api/stop", {"down": "yes"})  # only a real true removes containers
        self.wait_job(job["job"])
        self.assertEqual(self.calls()[-1], "stop")


if __name__ == "__main__":
    unittest.main()

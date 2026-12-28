#!/usr/bin/env python3
import http.cookiejar
import importlib.util
import json
import os
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("kp_web_server_api", ROOT / "web" / "server.py")
server = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(server)


class QuietHandler(server.Handler):
    def log_message(self, fmt, *args):
        pass


class WebApiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        base = Path(cls.tmp.name)
        cls.fake_kp = base / "fake-kp"
        cls.fake_log = base / "fake-kp.log"
        cls.fake_kp.write_text(
            "#!/usr/bin/env bash\n"
            "printf '%s\\n' \"$@\" >>\"${KP_FAKE_LOG}\"\n"
            "if [[ \"$1\" == export ]]; then printf 'vless://demo-uri\\n'; fi\n"
            "exit 0\n",
            encoding="utf-8",
        )
        cls.fake_kp.chmod(0o755)
        os.environ["KP_FAKE_LOG"] = str(cls.fake_log)

        server.KP_BIN = str(cls.fake_kp)
        server.JOB_DIR = base / "jobs"
        server.STATE_FILE = base / "state.json"
        server.CLIENT_DIR = base / "clients"
        server.CLIENT_DIR.mkdir()
        server.write_json(
            server.STATE_FILE,
            {
                "xhttp": {
                    "domain": "x.example.com",
                    "node_name": "XHTTP-EXAMPLE",
                    "port": 10880,
                    "path": "/demo/",
                }
            },
        )
        (server.CLIENT_DIR / "xhttp-x.example.com.uri").write_text("vless://xhttp-demo\n", encoding="utf-8")
        server.certificate_expiry = lambda domain: "Dec 31 00:00:00 2027 GMT"
        server.service_state = lambda name: "active"

        config = {
            "listen_host": "127.0.0.1",
            "listen_port": 8787,
            "allow_insecure_http": True,
            "secure_cookie": False,
        }
        auth = server.hash_password("test-password-123", "admin")
        server.APP = server.App(config, auth)
        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), QuietHandler)
        cls.port = cls.httpd.server_address[1]
        cls.thread = threading.Thread(target=cls.httpd.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()
        cls.thread.join(timeout=2)
        cls.tmp.cleanup()

    def setUp(self):
        self.jar = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar))

    def request(self, method, path, payload=None, headers=None):
        data = None if payload is None else json.dumps(payload).encode("utf-8")
        request_headers = {"Accept": "application/json"}
        if payload is not None:
            request_headers["Content-Type"] = "application/json"
        request_headers.update(headers or {})
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{path}",
            data=data,
            headers=request_headers,
            method=method,
        )
        try:
            response = self.opener.open(request, timeout=5)
            body = response.read().decode("utf-8")
            return response.status, body
        except urllib.error.HTTPError as exc:
            try:
                return exc.code, exc.read().decode("utf-8")
            finally:
                exc.close()

    def test_login_deploy_export_and_static(self):
        status, _ = self.request("GET", "/api/status")
        self.assertEqual(401, status)

        status, _ = self.request("POST", "/api/login", {"username": "admin", "password": "wrong"})
        self.assertEqual(401, status)

        status, body = self.request("POST", "/api/login", {"username": "admin", "password": "test-password-123"})
        self.assertEqual(200, status)
        csrf = json.loads(body)["csrf"]

        status, _ = self.request("POST", "/api/deploy", {"protocols": ["xhttp"]})
        self.assertEqual(403, status)

        status, body = self.request(
            "POST",
            "/api/deploy",
            {
                "protocols": ["xhttp"],
                "domains": {"xhttp": "x.example.com"},
                "email": "admin@example.com",
                "vless_encryption": "0",
                "xhttp_mode": "stream-up",
                "site_profile": "notes",
            },
            {"X-CSRF-Token": csrf},
        )
        self.assertEqual(202, status)
        job_id = json.loads(body)["job_id"]

        job = None
        for _ in range(30):
            status, body = self.request("GET", f"/api/jobs/{job_id}?offset=0")
            self.assertEqual(200, status)
            job = json.loads(body)
            if job["status"] in ("success", "failed"):
                break
            time.sleep(0.1)
        self.assertEqual("success", job["status"])
        self.assertTrue(any("--xhttp-domain" in line for line in job["logs"]))
        self.assertTrue(any("--xhttp-mode" in line for line in job["logs"]))
        self.assertTrue(any("stream-up" in line for line in job["logs"]))
        self.assertTrue(any("--site-profile" in line for line in job["logs"]))

        status, body = self.request(
            "POST",
            "/api/export",
            {"format": "list"},
            {"X-CSRF-Token": csrf},
        )
        self.assertEqual(200, status)
        exported = json.loads(body)
        self.assertEqual("nodes.list", exported["filename"])
        self.assertIn("vless://demo-uri", exported["content"])

        status, body = self.request(
            "POST",
            "/api/bbr/enable",
            {},
            {"X-CSRF-Token": csrf},
        )
        self.assertEqual(202, status)
        bbr_job_id = json.loads(body)["job_id"]

        bbr_job = None
        for _ in range(30):
            status, body = self.request("GET", f"/api/jobs/{bbr_job_id}?offset=0")
            self.assertEqual(200, status)
            bbr_job = json.loads(body)
            if bbr_job["status"] in ("success", "failed"):
                break
            time.sleep(0.1)
        self.assertEqual("success", bbr_job["status"])
        self.assertEqual([[str(self.fake_kp), "bbr", "apply"]], bbr_job["commands"])

        status, html = self.request("GET", "/")
        self.assertEqual(200, status)
        self.assertIn("kp Control", html)

    def test_xhttp_mode_switch(self):
        status, body = self.request("POST", "/api/login", {"username": "admin", "password": "test-password-123"})
        self.assertEqual(200, status)
        csrf = json.loads(body)["csrf"]

        for payload in (
            {"protocol": "reality", "mode": "auto"},
            {"protocol": "xhttp", "mode": "bogus"},
            {"protocol": "xhttp"},
        ):
            status, _ = self.request("POST", "/api/xhttp-mode", payload, {"X-CSRF-Token": csrf})
            self.assertEqual(400, status)

        status, body = self.request(
            "POST",
            "/api/xhttp-mode",
            {"protocol": "xhttp", "mode": "stream-up"},
            {"X-CSRF-Token": csrf},
        )
        self.assertEqual(202, status)
        job_id = json.loads(body)["job_id"]

        job = None
        for _ in range(30):
            status, body = self.request("GET", f"/api/jobs/{job_id}?offset=0")
            self.assertEqual(200, status)
            job = json.loads(body)
            if job["status"] in ("success", "failed"):
                break
            time.sleep(0.1)
        self.assertEqual("success", job["status"])
        self.assertEqual(
            [[str(self.fake_kp), "install", "xhttp", "--xhttp-mode", "stream-up", "--no-install-cli"]],
            job["commands"],
        )
        self.assertEqual("1", job["extra_env"]["SKIP_CERT_DRY_RUN"])


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Minimal kp web panel backend using only the Python standard library."""

import base64
import hashlib
import hmac
import json
import mimetypes
import os
import re
import secrets
import shutil
import subprocess
import sys
import threading
import time
import uuid
from datetime import datetime, timezone
from http import HTTPStatus
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlparse

APP_DIR = Path(__file__).resolve().parent
CONFIG_FILE = Path(os.environ.get("KP_WEB_CONFIG", "/etc/kp-web/config.json"))
AUTH_FILE = Path(os.environ.get("KP_WEB_AUTH", "/etc/kp-web/auth.json"))
STATE_FILE = Path(os.environ.get("KP_STATE_FILE", "/etc/nginx-proxy-stack/state.json"))
CLIENT_DIR = Path(os.environ.get("KP_CLIENT_DIR", "/root/proxy-stack-clients"))
JOB_DIR = Path(os.environ.get("KP_WEB_JOB_DIR", "/var/lib/kp-web/jobs"))
KP_BIN = os.environ.get("KP_BIN", "/usr/local/bin/kp")
VERSION_FILE = APP_DIR.parent / "VERSION"
SESSION_TTL = 12 * 60 * 60
LOGIN_LIMIT = 5
LOGIN_WINDOW = 5 * 60
MAX_BODY = 1024 * 1024
SCRYPT_N = 2**14
SCRYPT_R = 8
SCRYPT_P = 1
SCRYPT_DKLEN = 64
XHTTP_MODES = ("packet-up", "stream-up", "auto")
XHTTP_MODE_PROTOCOLS = ("xhttp", "xhttp-reality")
SITE_PROFILES = ("auto", "studio", "software", "notes", "advisory", "products", "docs")


def utc_now():
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def read_json(path, default=None):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return default


def write_json(path, value, mode=0o600):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name("." + path.name + "." + secrets.token_hex(4))
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(value, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    os.chmod(tmp, mode)
    tmp.replace(path)


def b64encode(value):
    return base64.b64encode(value).decode("ascii")


def b64decode(value):
    return base64.b64decode(value.encode("ascii"))


def hash_password(password, username):
    salt = secrets.token_bytes(16)
    digest = hashlib.scrypt(
        password.encode("utf-8"),
        salt=salt,
        n=SCRYPT_N,
        r=SCRYPT_R,
        p=SCRYPT_P,
        dklen=SCRYPT_DKLEN,
    )
    return {
        "version": 1,
        "username": username,
        "password_algo": "scrypt",
        "salt": b64encode(salt),
        "password_hash": b64encode(digest),
        "n": SCRYPT_N,
        "r": SCRYPT_R,
        "p": SCRYPT_P,
        "dklen": SCRYPT_DKLEN,
        "created_at": utc_now(),
    }


def verify_password(auth, username, password):
    stored_user = str(auth.get("username", ""))
    user_ok = hmac.compare_digest(stored_user.encode("utf-8"), username.encode("utf-8"))
    try:
        salt = b64decode(auth["salt"])
        expected = b64decode(auth["password_hash"])
        actual = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=int(auth.get("n", SCRYPT_N)),
            r=int(auth.get("r", SCRYPT_R)),
            p=int(auth.get("p", SCRYPT_P)),
            dklen=int(auth.get("dklen", SCRYPT_DKLEN)),
        )
    except (KeyError, TypeError, ValueError):
        return False
    return user_ok and hmac.compare_digest(expected, actual)


def generate_username():
    return "kp-" + secrets.token_hex(4)


def generate_password():
    alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%+=-_"
    return "".join(secrets.choice(alphabet) for _ in range(28))


DOMAIN_RE = re.compile(
    r"^(?=.{1,253}$)(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$"
)


def validate_domain(value):
    return bool(DOMAIN_RE.fullmatch(str(value or "")))


def read_version():
    try:
        return VERSION_FILE.read_text(encoding="utf-8").strip()
    except OSError:
        return "unknown"


class SessionStore:
    def __init__(self):
        self._lock = threading.Lock()
        self._sessions = {}

    def create(self, username):
        token = secrets.token_urlsafe(32)
        csrf = secrets.token_urlsafe(32)
        with self._lock:
            self._sessions[token] = {
                "username": username,
                "csrf": csrf,
                "expires": time.time() + SESSION_TTL,
            }
        return token, csrf

    def get(self, token):
        if not token:
            return None
        now = time.time()
        with self._lock:
            session = self._sessions.get(token)
            if not session:
                return None
            if session["expires"] <= now:
                self._sessions.pop(token, None)
                return None
            return dict(session)

    def delete(self, token):
        with self._lock:
            self._sessions.pop(token or "", None)


class LoginLimiter:
    def __init__(self):
        self._lock = threading.Lock()
        self._attempts = {}

    def check(self, ip):
        now = time.time()
        with self._lock:
            entry = self._attempts.get(ip)
            if not entry:
                return True
            if entry.get("blocked_until", 0) > now:
                return False
            if now - entry.get("started", now) > LOGIN_WINDOW:
                self._attempts.pop(ip, None)
            return True

    def failure(self, ip):
        now = time.time()
        with self._lock:
            entry = self._attempts.setdefault(ip, {"count": 0, "started": now})
            if now - entry["started"] > LOGIN_WINDOW:
                entry = {"count": 0, "started": now}
            entry["count"] += 1
            if entry["count"] >= LOGIN_LIMIT:
                entry["blocked_until"] = now + LOGIN_WINDOW
            self._attempts[ip] = entry

    def success(self, ip):
        with self._lock:
            self._attempts.pop(ip, None)


class JobManager:
    def __init__(self, kp_bin, job_dir):
        self.kp_bin = kp_bin
        self.job_dir = Path(job_dir)
        self.job_dir.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._jobs = {}
        self._active_id = None
        self._load_history()

    def _job_file(self, job_id):
        return self.job_dir / (job_id + ".json")

    def _log_file(self, job_id):
        return self.job_dir / (job_id + ".log")

    def _load_history(self):
        files = sorted(self.job_dir.glob("*.json"), key=lambda item: item.stat().st_mtime, reverse=True)[:20]
        for path in files:
            job = read_json(path)
            if not isinstance(job, dict) or not job.get("id"):
                continue
            if job.get("status") in ("queued", "running"):
                job["status"] = "failed"
                job["conclusion"] = "服务重启，任务被中断"
                job["finished_at"] = utc_now()
                write_json(path, job)
            self._jobs[job["id"]] = job

    def _save(self, job):
        write_json(self._job_file(job["id"]), job)

    def _append_log(self, job_id, message):
        with open(self._log_file(job_id), "a", encoding="utf-8") as handle:
            handle.write(message.rstrip("\n") + "\n")

    def list(self):
        with self._lock:
            jobs = [dict(item) for item in self._jobs.values()]
        return sorted(jobs, key=lambda item: item.get("created_at", ""), reverse=True)

    def get(self, job_id, offset=0):
        with self._lock:
            job = dict(self._jobs.get(job_id, {}))
        if not job:
            return None
        logs = []
        try:
            with open(self._log_file(job_id), "r", encoding="utf-8") as handle:
                logs = handle.readlines()
        except OSError:
            pass
        try:
            offset = max(0, int(offset))
        except (TypeError, ValueError):
            offset = 0
        job["logs"] = [line.rstrip("\n") for line in logs[offset:]]
        job["next_offset"] = offset + len(job["logs"])
        return job

    def create(self, name, commands, extra_env=None):
        with self._lock:
            if self._active_id:
                active = self._jobs.get(self._active_id)
                if active and active.get("status") in ("queued", "running"):
                    raise RuntimeError("已有任务正在运行，请等待完成")
            job_id = uuid.uuid4().hex
            job = {
                "id": job_id,
                "name": name,
                "status": "queued",
                "progress": 0,
                "commands": commands,
                "extra_env": dict(extra_env or {}),
                "created_at": utc_now(),
                "started_at": None,
                "finished_at": None,
                "exit_code": None,
                "conclusion": None,
            }
            self._jobs[job_id] = job
            self._active_id = job_id
            self._save(job)
        thread = threading.Thread(target=self._run, args=(job_id, commands), daemon=True)
        thread.start()
        return job_id

    def _run(self, job_id, commands):
        with self._lock:
            job = self._jobs[job_id]
            job["status"] = "running"
            job["started_at"] = utc_now()
            job["progress"] = 5
            self._save(job)
        self._append_log(job_id, "[" + utc_now() + "] 任务开始")
        overall_rc = 0
        total = max(1, len(commands))
        job_env = os.environ.copy()
        job_env.update(self._jobs[job_id].get("extra_env") or {})
        for index, command in enumerate(commands):
            command_text = " ".join(command)
            self._append_log(job_id, "[" + utc_now() + "] $ " + command_text)
            try:
                process = subprocess.Popen(
                    command,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    bufsize=1,
                    env=job_env,
                )
                assert process.stdout is not None
                for line in process.stdout:
                    self._append_log(job_id, line.rstrip("\n"))
                process.stdout.close()
                overall_rc = process.wait()
            except OSError as exc:
                overall_rc = 127
                self._append_log(job_id, "无法执行命令：" + str(exc))
            if overall_rc != 0:
                break
            with self._lock:
                job = self._jobs[job_id]
                job["progress"] = int(((index + 1) / total) * 90) + 5
                self._save(job)
        with self._lock:
            job = self._jobs[job_id]
            job["status"] = "success" if overall_rc == 0 else "failed"
            job["exit_code"] = overall_rc
            job["progress"] = 100
            job["finished_at"] = utc_now()
            job["conclusion"] = "任务完成" if overall_rc == 0 else "任务失败"
            self._save(job)
            if self._active_id == job_id:
                self._active_id = None
        self._append_log(job_id, "[" + utc_now() + "] " + job["conclusion"])


def command_env():
    env = os.environ.copy()
    env.setdefault("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
    return env


def run_capture(command, timeout=45):
    try:
        result = subprocess.run(
            command,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            env=command_env(),
        )
        return result.returncode, result.stdout
    except OSError as exc:
        return 127, str(exc)


def service_state(name):
    rc, output = run_capture(["systemctl", "is-active", name], timeout=5)
    value = output.strip().splitlines()[0] if output.strip() else "unknown"
    return value if rc == 0 or value in ("inactive", "failed", "unknown") else value


def certificate_expiry(domain):
    path = Path("/etc/letsencrypt/live") / domain / "fullchain.pem"
    if not path.is_file():
        return None
    rc, output = run_capture(["openssl", "x509", "-in", str(path), "-noout", "-enddate"], timeout=5)
    if rc != 0:
        return None
    return output.strip().removeprefix("notAfter=")


def congestion_control():
    try:
        return Path("/proc/sys/net/ipv4/tcp_congestion_control").read_text(encoding="utf-8").strip()
    except OSError:
        return "unknown"


def system_info():
    os_name = "Linux"
    try:
        for line in Path("/etc/os-release").read_text(encoding="utf-8").splitlines():
            if line.startswith("PRETTY_NAME="):
                os_name = line.split("=", 1)[1].strip().strip('"')
                break
    except OSError:
        pass
    disk_percent = None
    try:
        usage = shutil.disk_usage("/")
        disk_percent = round(usage.used / usage.total * 100)
    except OSError:
        pass
    memory_percent = None
    try:
        values = {}
        for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
            key, value = line.split(":", 1)
            values[key] = int(value.strip().split()[0])
        total = values.get("MemTotal", 0)
        available = values.get("MemAvailable", 0)
        if total:
            memory_percent = round((total - available) / total * 100)
    except (OSError, ValueError):
        pass
    return {"os": os_name, "disk_percent": disk_percent, "memory_percent": memory_percent}


def collect_nodes():
    state = read_json(STATE_FILE, {}) or {}
    nodes = []
    for protocol, credential_field in (
        ("xhttp", "uuid"),
        ("xhttp-reality", "uuid"),
        ("reality", "uuid"),
        ("anytls", "password"),
    ):
        node = state.get(protocol)
        if not isinstance(node, dict) and protocol == "xhttp-reality":
            node = state.get("xhttp_reality")
        if not isinstance(node, dict):
            continue
        domain = str(node.get("domain", ""))
        uri_path = CLIENT_DIR / (protocol + "-" + domain + ".uri")
        try:
            uri = uri_path.read_text(encoding="utf-8").strip()
        except OSError:
            uri = ""
        nodes.append(
            {
                "protocol": protocol,
                "name": node.get("node_name", protocol.upper()),
                "domain": domain,
                "port": 443,
                "internal_port": node.get("port"),
                "credential_type": credential_field,
                "credential": node.get(credential_field, ""),
                "path": node.get("path"),
                "flow": node.get("flow"),
                "mode": node.get("mode"),
                "status": "running" if service_state(
                    "xray-proxy-stack.service" if protocol in ("xhttp", "reality", "xhttp-reality") else "sing-box-anytls.service"
                ) == "active" else "stopped",
                "uri": uri,
                "cert_expires": certificate_expiry(domain),
            }
        )

    snell_node = state.get("snell")
    if isinstance(snell_node, dict):
        host = str(snell_node.get("host", ""))
        port = snell_node.get("port", 6160)
        psk = str(snell_node.get("psk", ""))
        version = snell_node.get("version", 5)
        node_name = str(snell_node.get("node_name") or "SNELL-" + host)
        nodes.append(
            {
                "protocol": "snell",
                "name": node_name,
                "domain": host,
                "host": host,
                "port": port,
                "internal_port": None,
                "credential_type": "psk",
                "credential": psk,
                "path": None,
                "flow": None,
                "mode": None,
                "version": version,
                "status": "running" if service_state("snell-server.service") == "active" else "stopped",
                "uri": f"{node_name} = snell, {host}, {port}, psk={psk}, version={version}",
                "cert_expires": None,
            }
        )
    return nodes


def build_status(app):
    nodes = collect_nodes()
    return {
        "version": read_version(),
        "panel": {
            "host": app.config.get("listen_host"),
            "port": app.config.get("listen_port"),
            "tls_mode": app.config.get("tls_mode", "http"),
        },
        "services": {
            "nginx": service_state("nginx"),
            "xray": service_state("xray-proxy-stack.service"),
            "singbox": service_state("sing-box-anytls.service"),
            "certbot": service_state("certbot.timer"),
        },
        "bbr": congestion_control(),
        "system": system_info(),
        "nodes": nodes,
        "jobs": app.jobs.list()[:5],
    }


def validate_email(value):
    if not value:
        return True
    return bool(re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", value))


def protocol_domain(payload, protocol):
    domains = payload.get("domains") or {}
    value = str(domains.get(protocol, "")).strip()
    if not validate_domain(value):
        raise ValueError("域名格式不合法：" + protocol)
    return value


def build_install_commands(payload):
    protocols = payload.get("protocols")
    if not isinstance(protocols, list) or not protocols:
        raise ValueError("至少选择一种协议")
    allowed = {"xhttp", "reality", "xhttp-reality", "anytls"}
    protocols = [item for item in protocols if item in allowed]
    protocols = list(dict.fromkeys(protocols))
    if not protocols or set(protocols) - allowed:
        raise ValueError("协议参数不合法")
    email = str(payload.get("email", "")).strip()
    if not validate_email(email):
        raise ValueError("邮箱格式不合法")
    encryption = str(payload.get("vless_encryption", "0"))
    if encryption not in ("0", "1"):
        raise ValueError("VLESS Encryption 参数不合法")
    auth = str(payload.get("vless_auth", "mlkem"))
    if auth not in ("mlkem", "x25519"):
        raise ValueError("VLESS 认证方式不合法")
    xhttp_mode = str(payload.get("xhttp_mode", "packet-up"))
    if xhttp_mode not in XHTTP_MODES:
        raise ValueError("XHTTP 上行模式不合法")
    xhttp_reality_mode = str(payload.get("xhttp_reality_mode", "packet-up"))
    if xhttp_reality_mode not in XHTTP_MODES:
        raise ValueError("XHTTP + REALITY 上行模式不合法")
    site_profile = str(payload.get("site_profile", "") or "").strip()
    if site_profile and site_profile not in SITE_PROFILES:
        raise ValueError("站点内容类型不合法")

    domains = {protocol: protocol_domain(payload, protocol) for protocol in protocols}
    if len(set(domains.values())) != len(domains):
        raise ValueError("不同协议必须使用不同域名")

    def common_args(target):
        args = [KP_BIN, "install", target]
        for protocol in ("xhttp", "reality", "xhttp-reality", "anytls"):
            if protocol in domains:
                args.extend(["--" + protocol + "-domain", domains[protocol]])
        if email:
            args.extend(["--email", email])
        if site_profile:
            args.extend(["--site-profile", site_profile])
        if "xhttp" in domains:
            args.extend(["--xhttp-mode", xhttp_mode])
            args.extend(["--xhttp-vless-encryption", encryption])
            if encryption == "1":
                args.extend(["--xhttp-vless-auth", auth])
        if "xhttp-reality" in domains:
            args.extend(["--xhttp-reality-mode", xhttp_reality_mode])
            args.extend(["--xhttp-reality-vless-encryption", encryption])
            if encryption == "1":
                args.extend(["--xhttp-reality-vless-auth", auth])
        return args

    if set(protocols) == allowed:
        return [common_args("all")]
    return [
        common_args(protocol)
        for protocol in ("xhttp", "reality", "xhttp-reality", "anytls")
        if protocol in domains
    ]


class App:
    def __init__(self, config, auth):
        self.config = config
        self.auth = auth
        self.sessions = SessionStore()
        self.limiter = LoginLimiter()
        self.jobs = JobManager(KP_BIN, JOB_DIR)


APP = None


class Handler(BaseHTTPRequestHandler):
    server_version = "kp-web"
    sys_version = ""

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.client_address[0], fmt % args))

    def _headers(self, content_type, status=HTTPStatus.OK, extra=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; "
            "img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'",
        )
        if extra:
            for key, value in extra.items():
                self.send_header(key, value)

    def send_json(self, status, value, extra=None):
        payload = json.dumps(value, ensure_ascii=False).encode("utf-8")
        self._headers("application/json; charset=utf-8", status, extra)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def send_error_json(self, status, message):
        self.send_json(status, {"error": message})

    def parse_body(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length > MAX_BODY:
            raise ValueError("请求体过大")
        raw = self.rfile.read(length) if length else b"{}"
        try:
            return json.loads(raw.decode("utf-8") or "{}")
        except (UnicodeDecodeError, ValueError) as exc:
            raise ValueError("请求 JSON 格式错误") from exc

    def cookie_token(self):
        cookie = SimpleCookie()
        try:
            cookie.load(self.headers.get("Cookie", ""))
        except Exception:
            return ""
        morsel = cookie.get("kp_session")
        return morsel.value if morsel else ""

    def session(self):
        return APP.sessions.get(self.cookie_token())

    def require_session(self):
        session = self.session()
        if not session:
            self.send_error_json(HTTPStatus.UNAUTHORIZED, "未登录或会话已过期")
            return None
        return session

    def require_csrf(self, session):
        token = self.headers.get("X-CSRF-Token", "")
        if not token or not hmac.compare_digest(token, session["csrf"]):
            self.send_error_json(HTTPStatus.FORBIDDEN, "CSRF 校验失败")
            return False
        return True

    def do_GET(self):
        path = unquote(urlparse(self.path).path)
        if path == "/healthz":
            self.send_json(HTTPStatus.OK, {"status": "ok"})
            return
        if path == "/api/session":
            session = self.session()
            if not session:
                self.send_json(HTTPStatus.UNAUTHORIZED, {"authenticated": False})
                return
            self.send_json(
                HTTPStatus.OK,
                {"authenticated": True, "username": session["username"], "csrf": session["csrf"]},
            )
            return
        if path == "/api/status":
            if not self.require_session():
                return
            self.send_json(HTTPStatus.OK, build_status(APP))
            return
        if path == "/api/nodes":
            if not self.require_session():
                return
            self.send_json(HTTPStatus.OK, {"nodes": collect_nodes()})
            return
        if path == "/api/jobs":
            if not self.require_session():
                return
            self.send_json(HTTPStatus.OK, {"jobs": APP.jobs.list()})
            return
        if path.startswith("/api/jobs/"):
            if not self.require_session():
                return
            job_id = path.rsplit("/", 1)[-1]
            query = urlparse(self.path).query
            offset = 0
            for part in query.split("&"):
                if part.startswith("offset="):
                    offset = part.split("=", 1)[1]
            job = APP.jobs.get(job_id, offset)
            if not job:
                self.send_error_json(HTTPStatus.NOT_FOUND, "任务不存在")
                return
            self.send_json(HTTPStatus.OK, job)
            return
        if path in ("", "/"):
            path = "/index.html"
        self.serve_static(path)

    def do_POST(self):
        path = unquote(urlparse(self.path).path)
        try:
            payload = self.parse_body()
        except ValueError as exc:
            self.send_error_json(HTTPStatus.BAD_REQUEST, str(exc))
            return

        if path == "/api/login":
            self.handle_login(payload)
            return
        if path == "/api/logout":
            session = self.require_session()
            if not session or not self.require_csrf(session):
                return
            APP.sessions.delete(self.cookie_token())
            self.send_json(
                HTTPStatus.OK,
                {"ok": True},
                {"Set-Cookie": "kp_session=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict"},
            )
            return

        session = self.require_session()
        if not session or not self.require_csrf(session):
            return
        try:
            if path == "/api/deploy":
                commands = build_install_commands(payload)
                job_id = APP.jobs.create("部署节点", commands)
                self.send_json(HTTPStatus.ACCEPTED, {"job_id": job_id})
                return
            if path == "/api/xhttp-mode":
                protocol = str(payload.get("protocol", ""))
                if protocol not in XHTTP_MODE_PROTOCOLS:
                    raise ValueError("上行模式仅支持 xhttp 和 xhttp-reality")
                mode = str(payload.get("mode", ""))
                if mode not in XHTTP_MODES:
                    raise ValueError("上行模式不合法")
                command = [
                    KP_BIN,
                    "install",
                    protocol,
                    "--" + protocol + "-mode",
                    mode,
                    "--no-install-cli",
                ]
                job_id = APP.jobs.create(
                    "切换 " + protocol + " 上行模式",
                    [command],
                    extra_env={"SKIP_CERT_DRY_RUN": "1"},
                )
                self.send_json(HTTPStatus.ACCEPTED, {"job_id": job_id})
                return
            if path == "/api/doctor":
                job_id = APP.jobs.create("健康检查", [[KP_BIN, "doctor"]])
                self.send_json(HTTPStatus.ACCEPTED, {"job_id": job_id})
                return
            if path == "/api/bbr/enable":
                job_id = APP.jobs.create("自适应 BBR 调优", [[KP_BIN, "bbr", "apply"]])
                self.send_json(HTTPStatus.ACCEPTED, {"job_id": job_id})
                return
            if path == "/api/uninstall":
                target = str(payload.get("target", ""))
                if target not in ("all", "xhttp", "reality", "xhttp-reality", "anytls"):
                    raise ValueError("卸载目标不合法")
                job_id = APP.jobs.create("卸载 " + target, [[KP_BIN, "uninstall", target, "--yes"]])
                self.send_json(HTTPStatus.ACCEPTED, {"job_id": job_id})
                return
            if path == "/api/export":
                export_format = str(payload.get("format", "list"))
                if export_format not in ("list", "uri", "clash", "surge", "json"):
                    raise ValueError("导出格式不合法")
                rc, output = run_capture([KP_BIN, "export", "--format", export_format])
                if rc != 0:
                    self.send_error_json(HTTPStatus.BAD_GATEWAY, output.strip() or "导出失败")
                    return
                filename = {
                    "list": "nodes.list",
                    "uri": "nodes.uri",
                    "clash": "clash.yaml",
                    "surge": "surge.conf",
                    "json": "nodes.json",
                }[export_format]
                self.send_json(HTTPStatus.OK, {"filename": filename, "content": output})
                return
            self.send_error_json(HTTPStatus.NOT_FOUND, "接口不存在")
        except RuntimeError as exc:
            self.send_error_json(HTTPStatus.CONFLICT, str(exc))
        except ValueError as exc:
            self.send_error_json(HTTPStatus.BAD_REQUEST, str(exc))
        except subprocess.TimeoutExpired:
            self.send_error_json(HTTPStatus.GATEWAY_TIMEOUT, "命令执行超时")
        except Exception as exc:
            self.log_message("internal error: %s", exc)
            self.send_error_json(HTTPStatus.INTERNAL_SERVER_ERROR, "服务器内部错误")

    def handle_login(self, payload):
        ip = self.client_address[0]
        if not APP.limiter.check(ip):
            self.send_error_json(HTTPStatus.TOO_MANY_REQUESTS, "登录失败次数过多，请稍后再试")
            return
        username = str(payload.get("username", ""))
        password = str(payload.get("password", ""))
        if not username or not password or not verify_password(APP.auth, username, password):
            APP.limiter.failure(ip)
            self.send_error_json(HTTPStatus.UNAUTHORIZED, "账号或密码错误")
            return
        APP.limiter.success(ip)
        token, csrf = APP.sessions.create(username)
        secure = bool(APP.config.get("secure_cookie", False))
        cookie = "kp_session=%s; Path=/; Max-Age=%d; HttpOnly; SameSite=Strict" % (token, SESSION_TTL)
        if secure:
            cookie += "; Secure"
        self.send_json(
            HTTPStatus.OK,
            {"username": username, "csrf": csrf},
            {"Set-Cookie": cookie},
        )

    def serve_static(self, path):
        if path == "/favicon.ico":
            self.send_response(HTTPStatus.NO_CONTENT)
            self.end_headers()
            return
        relative = path.lstrip("/")
        target = (APP_DIR / relative).resolve()
        try:
            target.relative_to(APP_DIR.resolve())
        except ValueError:
            self.send_error_json(HTTPStatus.NOT_FOUND, "文件不存在")
            return
        if not target.is_file():
            self.send_error_json(HTTPStatus.NOT_FOUND, "文件不存在")
            return
        content_type = mimetypes.guess_type(str(target))[0] or "application/octet-stream"
        data = target.read_bytes()
        self._headers(content_type)
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def load_app():
    config = read_json(CONFIG_FILE)
    auth = read_json(AUTH_FILE)
    if not isinstance(config, dict):
        raise RuntimeError("面板配置文件不存在或无效：" + str(CONFIG_FILE))
    if not isinstance(auth, dict) or auth.get("password_algo") != "scrypt":
        raise RuntimeError("认证文件不存在或无效：" + str(AUTH_FILE))
    host = str(config.get("listen_host", "127.0.0.1"))
    if host not in ("127.0.0.1", "::1", "localhost") and not config.get("allow_insecure_http"):
        raise RuntimeError("非本机监听必须显式允许 HTTP")
    return App(config, auth)


def main():
    global APP
    try:
        APP = load_app()
    except RuntimeError as exc:
        print("kp-web: " + str(exc), file=sys.stderr)
        return 1
    host = str(APP.config.get("listen_host", "127.0.0.1"))
    port = int(APP.config.get("listen_port", 8787))
    server = ThreadingHTTPServer((host, port), Handler)
    server.daemon_threads = True
    print("kp-web listening on http://%s:%d" % (host, port), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

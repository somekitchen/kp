#!/usr/bin/env python3
import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("kp_web_server", ROOT / "web" / "server.py")
server = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(server)


class WebServerTests(unittest.TestCase):
    def test_password_hash_roundtrip(self):
        auth = server.hash_password("correct horse battery staple", "admin")
        self.assertTrue(server.verify_password(auth, "admin", "correct horse battery staple"))
        self.assertFalse(server.verify_password(auth, "admin", "wrong"))
        self.assertFalse(server.verify_password(auth, "other", "correct horse battery staple"))

    def test_domain_validation(self):
        self.assertTrue(server.validate_domain("x.example.com"))
        self.assertFalse(server.validate_domain("-bad.example.com"))
        self.assertFalse(server.validate_domain("localhost"))
        self.assertFalse(server.validate_domain("x.example.com\nmalicious"))

    def test_all_protocol_command(self):
        server.KP_BIN = "/usr/local/bin/kp"
        commands = server.build_install_commands(
            {
                "protocols": ["xhttp", "reality", "xhttp-reality", "anytls"],
                "domains": {
                    "xhttp": "x.example.com",
                    "reality": "r.example.com",
                    "xhttp-reality": "xr.example.com",
                    "anytls": "a.example.com",
                },
                "email": "admin@example.com",
                "vless_encryption": "1",
                "vless_auth": "mlkem",
            }
        )
        self.assertEqual(1, len(commands))
        self.assertEqual("all", commands[0][2])
        self.assertIn("--xhttp-vless-encryption", commands[0])
        self.assertIn("mlkem", commands[0])
        self.assertIn("--xhttp-reality-vless-encryption", commands[0])

    def test_xhttp_reality_command(self):
        server.KP_BIN = "/usr/local/bin/kp"
        commands = server.build_install_commands(
            {
                "protocols": ["xhttp-reality"],
                "domains": {"xhttp-reality": "xr.example.com"},
                "email": "",
                "vless_encryption": "1",
                "vless_auth": "mlkem",
            }
        )
        self.assertEqual(1, len(commands))
        self.assertEqual("xhttp-reality", commands[0][2])
        self.assertIn("--xhttp-reality-domain", commands[0])
        self.assertIn("--xhttp-reality-vless-encryption", commands[0])

    def test_partial_protocol_commands(self):
        server.KP_BIN = "/usr/local/bin/kp"
        commands = server.build_install_commands(
            {
                "protocols": ["xhttp", "reality"],
                "domains": {"xhttp": "x.example.com", "reality": "r.example.com"},
                "email": "",
                "vless_encryption": "0",
            }
        )
        self.assertEqual(2, len(commands))
        self.assertEqual("xhttp", commands[0][2])
        self.assertEqual("reality", commands[1][2])

    def test_site_profile_command(self):
        server.KP_BIN = "/usr/local/bin/kp"
        commands = server.build_install_commands(
            {
                "protocols": ["xhttp", "reality"],
                "domains": {"xhttp": "x.example.com", "reality": "r.example.com"},
                "site_profile": "notes",
            }
        )
        for command in commands:
            self.assertIn("--site-profile", command)
            self.assertEqual("notes", command[command.index("--site-profile") + 1])
        with self.assertRaises(ValueError):
            server.build_install_commands(
                {
                    "protocols": ["xhttp"],
                    "domains": {"xhttp": "x.example.com"},
                    "site_profile": "unknown-profile",
                }
            )

    def test_duplicate_domains_rejected(self):
        server.KP_BIN = "/usr/local/bin/kp"
        with self.assertRaises(ValueError):
            server.build_install_commands(
                {
                    "protocols": ["xhttp", "reality"],
                    "domains": {"xhttp": "same.example.com", "reality": "same.example.com"},
                }
            )

    def test_sessions_and_expiry(self):
        sessions = server.SessionStore()
        token, csrf = sessions.create("admin")
        session = sessions.get(token)
        self.assertEqual("admin", session["username"])
        self.assertEqual(csrf, session["csrf"])
        sessions.delete(token)
        self.assertIsNone(sessions.get(token))

    def test_collect_nodes_includes_snell(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_state, old_client, old_service = server.STATE_FILE, server.CLIENT_DIR, server.service_state
            try:
                base = Path(tmp)
                server.STATE_FILE = base / "state.json"
                server.CLIENT_DIR = base / "clients"
                server.CLIENT_DIR.mkdir()
                server.write_json(
                    server.STATE_FILE,
                    {
                        "snell": {
                            "host": "203.0.113.10",
                            "port": 6160,
                            "psk": "0123456789abcdef",
                            "node_name": "SNELL-EXAMPLE",
                            "version": 5,
                        }
                    },
                )
                server.service_state = lambda name: "active" if name == "snell-server.service" else "inactive"

                nodes = server.collect_nodes()
                self.assertEqual(1, len(nodes))
                snell = nodes[0]
                self.assertEqual("snell", snell["protocol"])
                self.assertEqual("203.0.113.10", snell["host"])
                self.assertEqual(6160, snell["port"])
                self.assertEqual("psk", snell["credential_type"])
                self.assertEqual("running", snell["status"])
                self.assertIn("= snell, 203.0.113.10, 6160, psk=0123456789abcdef, version=5", snell["uri"])
            finally:
                server.STATE_FILE, server.CLIENT_DIR, server.service_state = old_state, old_client, old_service

    def test_non_loopback_requires_insecure_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            config_file = Path(tmp) / "config.json"
            auth_file = Path(tmp) / "auth.json"
            server.write_json(config_file, {"listen_host": "0.0.0.0", "listen_port": 8787})
            server.write_json(auth_file, server.hash_password("password", "admin"))
            old_config, old_auth = server.CONFIG_FILE, server.AUTH_FILE
            try:
                server.CONFIG_FILE = config_file
                server.AUTH_FILE = auth_file
                with self.assertRaises(RuntimeError):
                    server.load_app()
            finally:
                server.CONFIG_FILE = old_config
                server.AUTH_FILE = old_auth


if __name__ == "__main__":
    unittest.main()

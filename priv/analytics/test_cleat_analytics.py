import contextlib
import gzip
import hashlib
import hmac
import http.client
import io
import json
import os
import shutil
import sqlite3
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import cleat_analytics as ca


HOSTS = {
    "nfe.gestaobem.com": {"slug": "nfe-facil", "upstream": "127.0.0.1:4033"}
}


class ParseTest(unittest.TestCase):
    def test_path_strips_query_and_slash(self):
        self.assertEqual(ca.normalize_path("https://nfe.gestaobem.com/login/?x=1"), "/login")
        self.assertEqual(ca.normalize_path("https://nfe.gestaobem.com"), "/")

    def test_utm(self):
        u, m, c = ca.utm_from("https://x.com/?utm_source=google&utm_medium=cpc&utm_campaign=a&foo=1")
        self.assertEqual((u, m, c), ("google", "cpc", "a"))

    def test_referrer_separates_direct_from_internal(self):
        self.assertEqual(
            ca.normalize_referrer("https://nfe.gestaobem.com/x", "nfe.gestaobem.com"),
            "(internal)",
        )
        self.assertEqual(ca.normalize_referrer("", "nfe.gestaobem.com"), "")
        self.assertEqual(ca.normalize_referrer("https://google.com/q", "nfe.gestaobem.com"), "google.com")

    def test_path_pattern_collapses_numeric_and_uuid_segments(self):
        self.assertEqual(
            ca.normalize_path_pattern("/projetos/76/dossie/unifilar"),
            "/projetos/:id/dossie/unifilar",
        )
        self.assertEqual(
            ca.normalize_path_pattern("/clientes/123e4567-e89b-12d3-a456-426614174000/edit"),
            "/clientes/:id/edit",
        )
        self.assertEqual(ca.normalize_path_pattern("/"), "/")

    def test_script_hooks_spa_routes_and_events(self):
        js = ca.SCRIPT_JS.decode()
        self.assertIn("phx:page-loading-stop", js)
        self.assertIn("pushState", js)
        self.assertIn("window.cleat", js)
        self.assertIn("_cleat_ft", js)
        self.assertIn('p={n:"event",e:String(name)', js)
        self.assertIn("send(p)", js)

    def test_script_only_persists_first_touch_with_attribution_and_ttl(self):
        js = ca.SCRIPT_JS.decode()
        self.assertIn("var TTL=2592000000", js)
        self.assertIn("localStorage.removeItem(K)", js)
        self.assertIn("if(ref||u[0]||u[1]||u[2])", js)
        self.assertIn('typeof v.t==="number"', js)
        self.assertIn("h===location.hostname", js)
        self.assertIn("if(v){p.ft=v;}", js)

    def test_script_stores_cookie_and_landing(self):
        js = ca.script_js(".purplestock.com.br").decode()
        self.assertIn('CD=".purplestock.com.br"', js)
        self.assertIn("document.cookie", js)
        self.assertIn("SameSite=Lax", js)
        self.assertIn("Domain=", js)
        self.assertIn("l:path(location.pathname)", js)
        self.assertIn("parse(ck())", js)
        self.assertIn("Max-Age=", js)

    def test_cookie_domain_only_for_shared_registrable_root(self):
        hosts = {
            "purplestock.com.br": {"slug": "purplestock-lp"},
            "www.purplestock.com.br": {"slug": "purplestock-lp"},
            "app.purplestock.com.br": {"slug": "purple-stock"},
        }
        self.assertEqual(
            ca.cookie_domain_for("purplestock.com.br", hosts),
            ".purplestock.com.br",
        )
        self.assertEqual(
            ca.cookie_domain_for("app.purplestock.com.br", hosts),
            ".purplestock.com.br",
        )
        self.assertEqual(ca.cookie_domain_for("app.purplestock.com.br", {}), "")
        self.assertEqual(
            ca.cookie_domain_for(
                "nfe.gestaobem.com",
                {
                    "nfe.gestaobem.com": {"slug": "nfe"},
                    "geo.gestaobem.com": {"slug": "geo"},
                },
            ),
            "",
        )
        self.assertEqual(
            ca.cookie_domain_for(
                "www.example.com",
                {
                    "www.example.com": {"slug": "same"},
                    "example.com": {"slug": "same"},
                },
            ),
            "",
        )
        self.assertEqual(
            ca.cookie_domain_for(
                "app.example.com",
                {"app.example.com": {"slug": "a", "cookie_domain": ".example.com"}},
            ),
            ".example.com",
        )

    def test_ignored_prefix_drops_pageview(self):
        hosts = {
            "nfe.gestaobem.com": {
                "slug": "nfe-facil",
                "upstream": "127.0.0.1:4033",
                "ignore_prefixes": ["/projetos", "/admin"],
            }
        }
        raw = b'{"n":"pageview","u":"https://nfe.gestaobem.com/projetos/76","r":""}'
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=raw,
            hosts=hosts,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNone(row)
        # Prefix must match whole segments: /projects-other is not /projetos.
        raw = b'{"n":"pageview","u":"https://nfe.gestaobem.com/projetos-extra","r":""}'
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=raw,
            hosts=hosts,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNotNone(row)

    def test_ignored_prefix_supports_tenant_admin_glob(self):
        hosts = {
            "decor.gestaobem.com": {
                "slug": "decor",
                "upstream": "127.0.0.1:4005",
                "ignore_prefixes": ["/t/*/admin"],
            }
        }

        def page(path):
            return ca.parse_event(
                host="decor.gestaobem.com",
                payload=json.dumps(
                    {"n": "pageview", "u": "https://decor.gestaobem.com" + path, "r": ""}
                ).encode(),
                hosts=hosts,
                salt=b"x" * 32,
                ip="1.1.1.1",
                ua="ua",
                day="2026-10-01",
            )

        self.assertIsNone(page("/t/loja/admin"))
        self.assertIsNone(page("/t/loja/admin/pedidos"))
        self.assertIsNotNone(page("/t/loja"))
        self.assertIsNotNone(page("/t/loja/admin-login"))

    def test_event_uses_first_touch_and_props(self):
        payload = json.dumps(
            {
                "n": "event",
                "e": "signup_failed",
                "p": {"status": 404},
                "u": "https://nfe.gestaobem.com/cadastro?utm_source=later",
                "ft": {
                    "r": "https://www.google.com/search",
                    "s": "news",
                    "m": "email",
                    "c": "launch",
                    "l": "/compare/bling-vs-purple-stock?utm_source=secret",
                },
            }
        ).encode()
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=payload,
            hosts=HOSTS,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNotNone(row)
        self.assertEqual(row["name"], "signup_failed")
        self.assertEqual(row["referrer"], "www.google.com")
        self.assertEqual(row["utm_source"], "news")
        self.assertEqual(row["utm_medium"], "email")
        self.assertEqual(row["utm_campaign"], "launch")
        self.assertEqual(row["props"], '{"status":404}')
        self.assertEqual(row["path"], "/cadastro")
        self.assertEqual(row["landing"], "/compare/bling-vs-purple-stock")

    def test_event_landing_collapses_ids(self):
        payload = json.dumps(
            {
                "n": "event",
                "e": "signup_started",
                "u": "https://nfe.gestaobem.com/cadastro",
                "ft": {
                    "s": "google",
                    "l": "/projetos/76/dossie/?token=abc",
                },
            }
        ).encode()
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=payload,
            hosts=HOSTS,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertEqual(row["landing"], "/projetos/:id/dossie")

    def test_server_side_event_via_loopback_host(self):
        payload = json.dumps(
            {
                "n": "event",
                "e": "signup_completed",
                "u": "https://nfe.gestaobem.com/welcome?utm_source=news",
            }
        ).encode()
        row = ca.parse_event(
            host="127.0.0.1:8799",
            payload=payload,
            hosts=HOSTS,
            salt=b"x" * 32,
            ip="127.0.0.1",
            ua="python-requests",
            day="2026-10-01",
        )
        self.assertIsNotNone(row)
        self.assertEqual(row["host"], "nfe.gestaobem.com")
        self.assertEqual(row["name"], "signup_completed")
        self.assertEqual(row["utm_source"], "news")

    def test_event_rejects_bad_name(self):
        for bad in ("", "1bad", "with space", "a" * 80):
            payload = json.dumps({"n": "event", "e": bad}).encode()
            row = ca.parse_event(
                host="nfe.gestaobem.com",
                payload=payload,
                hosts=HOSTS,
                salt=b"x" * 32,
                ip="1.1.1.1",
                ua="ua",
                day="2026-10-01",
            )
            self.assertIsNone(row, bad)

    def test_visitor_hash_stable(self):
        salt = b"x" * 32
        a = ca.visitor_hash(salt, "1.1.1.1", "ua", "nfe.gestaobem.com", "2026-10-01")
        b = ca.visitor_hash(salt, "1.1.1.1", "ua", "nfe.gestaobem.com", "2026-10-01")
        c = ca.visitor_hash(salt, "1.1.1.1", "ua", "nfe.gestaobem.com", "2026-10-02")
        self.assertEqual(a, b)
        self.assertNotEqual(a, c)
        self.assertEqual(len(a), 64)
        expected = hmac.new(
            salt, b"1.1.1.1\nua\nnfe.gestaobem.com\n2026-10-01", hashlib.sha256
        ).hexdigest()
        self.assertEqual(a, expected)

    def test_inject_before_body(self):
        html = b"<html><body>hi</body></html>"
        out = ca.inject_html(html)
        self.assertIn(b'<script src="/cleat/a.js" defer></script></body>', out)

    def test_inject_skips_without_body(self):
        raw = b'{"ok":true}'
        self.assertEqual(ca.inject_html(raw), raw)

    def test_inject_uppercase_body(self):
        html = b"<HTML><BODY>hi</BODY></HTML>"
        out = ca.inject_html(html)
        self.assertIn(b'<script src="/cleat/a.js" defer></script></BODY>', out)

    def test_unknown_host_dropped(self):
        row = ca.parse_event(
            host="nope.example",
            payload=b'{"n":"pageview","u":"https://nope.example/","r":""}',
            hosts={},
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNone(row)

    def test_rejects_non_pageview(self):
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=b'{"n":"click","u":"https://nfe.gestaobem.com/","r":""}',
            hosts=HOSTS,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNone(row)

    def test_invalid_json_dropped(self):
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=b"not-json",
            hosts=HOSTS,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNone(row)

    def test_path_max_512(self):
        long_path = "/" + "a" * 600
        payload = json.dumps(
            {"n": "pageview", "u": "https://nfe.gestaobem.com" + long_path, "r": ""}
        ).encode()
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=payload,
            hosts=HOSTS,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNotNone(row)
        self.assertEqual(len(row["path"]), 512)

    def test_utm_max_128(self):
        long = "g" * 200
        payload = json.dumps(
            {
                "n": "pageview",
                "u": "https://nfe.gestaobem.com/?utm_source=" + long,
                "r": "",
            }
        ).encode()
        row = ca.parse_event(
            host="nfe.gestaobem.com",
            payload=payload,
            hosts=HOSTS,
            salt=b"x" * 32,
            ip="1.1.1.1",
            ua="ua",
            day="2026-10-01",
        )
        self.assertIsNotNone(row)
        self.assertEqual(len(row["utm_source"]), 128)
        self.assertNotIn("ip", row)
        self.assertNotIn("ua", row)

    def test_host_accepts_case_and_port(self):
        salt = b"x" * 32
        payload = b'{"n":"pageview","u":"https://nfe.gestaobem.com/login","r":""}'
        expected_hash = ca.visitor_hash(
            salt, "1.1.1.1", "ua", "nfe.gestaobem.com", "2026-10-01"
        )
        for incoming in ("NFE.gestaobem.com", "nfe.gestaobem.com:443"):
            row = ca.parse_event(
                host=incoming,
                payload=payload,
                hosts=HOSTS,
                salt=salt,
                ip="1.1.1.1",
                ua="ua",
                day="2026-10-01",
            )
            self.assertIsNotNone(row, incoming)
            self.assertEqual(row["host"], "nfe.gestaobem.com")
            self.assertEqual(row["visitor_hash"], expected_hash)

    def test_store_and_prune(self):
        fd, path = tempfile.mkstemp(suffix=".db")
        os.close(fd)
        try:
            store = ca.Store(path)
            store.insert_hit(ts=1, host="nfe.gestaobem.com", path="/", referrer="", utm_source="g", utm_medium="", utm_campaign="", visitor_hash="ab", name="pageview")
            store.rollup_and_prune(now_ts=1 + 8 * 86400)
            self.assertEqual(store.count_hits(), 0)
            self.assertGreater(store.count_daily_totals(), 0)
            self.assertEqual(
                store.conn.execute(
                    "SELECT pageviews, unique_visitors FROM daily_totals WHERE host=?",
                    ("nfe.gestaobem.com",),
                ).fetchone(),
                (1, 1),
            )
            self.assertEqual(
                store.conn.execute(
                    "SELECT path, pageviews FROM daily_paths"
                ).fetchone(),
                ("/", 1),
            )
            self.assertEqual(
                store.conn.execute(
                    "SELECT referrer, pageviews FROM daily_referrers"
                ).fetchone(),
                ("", 1),
            )
            self.assertEqual(
                store.conn.execute(
                    "SELECT utm_source, utm_medium, utm_campaign, pageviews FROM daily_utm"
                ).fetchone(),
                ("g", "", "", 1),
            )
        finally:
            os.remove(path)

    def test_rollup_events_and_funnel_90d(self):
        fd, path = tempfile.mkstemp(suffix=".db")
        os.close(fd)
        host = "nfe.gestaobem.com"
        now = int(datetime(2026, 12, 29, tzinfo=timezone.utc).timestamp())
        old = now - 10 * 86400
        try:
            store = ca.Store(path)
            store.insert_hit(
                ts=old,
                host=host,
                path="/",
                referrer="www.google.com",
                utm_source="google",
                utm_medium="cpc",
                utm_campaign="x",
                visitor_hash="a",
                name="pageview",
            )
            for name in ("signup_started", "signup_completed"):
                store.insert_hit(
                    ts=old,
                    host=host,
                    path="/signup",
                    referrer="www.google.com",
                    utm_source="google",
                    utm_medium="cpc",
                    utm_campaign="x",
                    visitor_hash="a",
                    name=name,
                )
            store.rollup_and_prune(now_ts=now)
            self.assertEqual(store.count_hits(), 0)
            summary = store.app_summary(host, "90d", now)
            self.assertEqual(
                summary["events"],
                [
                    {"name": "signup_completed", "count": 1},
                    {"name": "signup_started", "count": 1},
                ],
            )
            self.assertEqual(len(summary["funnel"]), 1)
            funnel = summary["funnel"][0]
            self.assertEqual(funnel["referrer"], "www.google.com")
            self.assertEqual(funnel["visits"], 1)
            self.assertEqual(funnel["signup_started"], 1)
            self.assertEqual(funnel["signup_completed"], 1)
            self.assertEqual(summary["alerts"], [])
        finally:
            os.remove(path)

    def test_rollup_28d_and_landing_funnel(self):
        fd, path = tempfile.mkstemp(suffix=".db")
        os.close(fd)
        host = "nfe.gestaobem.com"
        now = int(datetime(2026, 12, 29, 12, tzinfo=timezone.utc).timestamp())
        old = now - 10 * 86400
        prior = now - 40 * 86400
        landing = "/compare/bling-vs-purple-stock"
        try:
            store = ca.Store(path)
            store.insert_hit(
                ts=old,
                host=host,
                path=landing,
                referrer="www.google.com",
                utm_source="google",
                utm_medium="organic",
                utm_campaign="",
                visitor_hash="a",
                name="pageview",
            )
            for name in ("signup_started", "signup_completed"):
                store.insert_hit(
                    ts=old + 30,
                    host=host,
                    path="/cadastro",
                    referrer="www.google.com",
                    utm_source="google",
                    utm_medium="organic",
                    utm_campaign="",
                    visitor_hash="a",
                    name=name,
                    landing=landing,
                )
            store.insert_hit(
                ts=prior,
                host=host,
                path="/",
                referrer="",
                utm_source="",
                utm_medium="",
                utm_campaign="",
                visitor_hash="old",
                name="pageview",
            )
            store.rollup_and_prune(now_ts=now)
            summary = store.app_summary(host, "28d", now)
            self.assertEqual(summary["pageviews"], 1)
            self.assertEqual(summary["previous"], {"pageviews": 1, "uniques": 1})
            self.assertEqual(
                summary["landings"],
                [
                    {
                        "landing": landing,
                        "visits": 1,
                        "signup_started": 1,
                        "signup_completed": 1,
                        "signup_failed": 0,
                    }
                ],
            )
            visited = store.visited(now, "28d", {host: {"slug": "nfe"}})
            self.assertEqual(visited[0]["pageviews"], 1)
            self.assertEqual(visited[0]["uniques"], 1)
        finally:
            os.remove(path)

    def test_rollup_freezes_partial_raw_day(self):
        fd, path = tempfile.mkstemp(suffix=".db")
        os.close(fd)
        host = "nfe.gestaobem.com"
        day_start = int(datetime(2026, 9, 24, tzinfo=timezone.utc).timestamp())
        try:
            store = ca.Store(path)
            for _ in range(100):
                store.insert_hit(
                    ts=day_start,
                    host=host,
                    path="/",
                    referrer="",
                    utm_source="g",
                    utm_medium="",
                    utm_campaign="",
                    visitor_hash="aa",
                    name="pageview",
                )
            for _ in range(50):
                store.insert_hit(
                    ts=day_start + 12 * 3600,
                    host=host,
                    path="/",
                    referrer="",
                    utm_source="g",
                    utm_medium="",
                    utm_campaign="",
                    visitor_hash="bb",
                    name="pageview",
                )
            # now_ts such that the 7d cutoff splits this UTC day.
            now_ts = day_start + 6 * 3600 + 7 * 86400
            store.rollup_and_prune(now_ts=now_ts)
            store.rollup_and_prune(now_ts=now_ts)
            self.assertEqual(
                store.conn.execute(
                    "SELECT pageviews, unique_visitors FROM daily_totals WHERE day=? AND host=?",
                    ("2026-09-24", host),
                ).fetchone(),
                (150, 2),
            )
        finally:
            os.remove(path)

    def test_trim_does_not_vacuum(self):
        fd, path = tempfile.mkstemp(suffix=".db")
        os.close(fd)
        try:
            store = ca.Store(path)
            executed = []

            class Cursor:
                def fetchone(self):
                    return ("1970-01-01",)

            class Conn:
                def execute(self, sql, *args, **kwargs):
                    executed.append(sql if isinstance(sql, str) else str(sql))
                    return Cursor()

                def commit(self):
                    return None

            store.conn = Conn()
            sizes = iter([ca.DB_MAX_BYTES + 1, ca.DB_TARGET_BYTES + 1, 0])
            store._db_size = lambda: next(sizes, 0)
            store._trim_if_oversized()
            joined = "\n".join(executed).upper()
            self.assertIn("DELETE FROM HITS", joined)
            self.assertIn("WAL_CHECKPOINT", joined)
            self.assertNotIn("VACUUM", joined)
        finally:
            try:
                store.close()
            except Exception:
                pass
            os.remove(path)

    def test_rollup_loop_logs_failure(self):
        class Boom:
            def rollup_and_prune(self, now_ts):
                raise RuntimeError("disk full")

        class Once:
            def __init__(self):
                self.n = 0

            def wait(self, timeout):
                self.n += 1
                return self.n > 1

        buf = io.StringIO()
        with contextlib.redirect_stderr(buf):
            ca._rollup_loop(Boom(), Once())
        err = buf.getvalue()
        self.assertIn("disk full", err)
        self.assertNotIn("1.1.1.1", err)


class HttpTest(unittest.TestCase):
    def setUp(self):
        self._tmpdir = tempfile.mkdtemp(prefix="cleat-analytics-")
        self.db_path = os.path.join(self._tmpdir, "analytics.db")
        self.hosts_path = os.path.join(self._tmpdir, "hosts.json")
        self.salt_path = os.path.join(self._tmpdir, "salt")
        with open(self.hosts_path, "w", encoding="utf-8") as fh:
            json.dump(
                {
                    "nfe.gestaobem.com": {
                        "slug": "nfe-facil",
                        "upstream": "127.0.0.1:9",
                    }
                },
                fh,
            )
        with open(self.salt_path, "wb") as fh:
            fh.write(b"s" * 32)
        self._env = {
            "CLEAT_ANALYTICS_DB": self.db_path,
            "CLEAT_ANALYTICS_HOSTS": self.hosts_path,
            "CLEAT_ANALYTICS_SALT": self.salt_path,
            "CLEAT_ANALYTICS_PORT": "0",
        }
        self._old_env = {key: os.environ.get(key) for key in self._env}
        os.environ.update(self._env)
        self.httpd = ca.make_httpd()
        self.port = self.httpd.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self._wait_up()

    def tearDown(self):
        try:
            self.httpd.shutdown()
            self.httpd.server_close()
        except Exception:
            pass
        store = getattr(self.httpd, "store", None)
        if store is not None:
            try:
                store.close()
            except Exception:
                pass
        for key, value in self._old_env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        shutil.rmtree(self._tmpdir, ignore_errors=True)

    def _wait_up(self):
        url = self.base + "/healthz"
        last = None
        for _ in range(50):
            try:
                with urllib.request.urlopen(url, timeout=0.2) as resp:
                    if resp.status == 200:
                        return
            except Exception as exc:
                last = exc
            time.sleep(0.05)
        self.fail(f"server did not start: {last}")

    def _request(self, path, method="GET", data=None, host="nfe.gestaobem.com", headers=None):
        hdrs = {"Host": host}
        if headers:
            hdrs.update(headers)
        req = urllib.request.Request(self.base + path, data=data, method=method, headers=hdrs)
        try:
            with urllib.request.urlopen(req, timeout=2) as resp:
                return resp.status, resp.headers, resp.read()
        except urllib.error.HTTPError as err:
            try:
                return err.code, err.headers, err.read()
            finally:
                err.close()

    def _post_pageview(self, host="nfe.gestaobem.com", extra=None):
        payload = {"n": "pageview", "u": "https://nfe.gestaobem.com/login", "r": "https://google.com/q"}
        if extra:
            payload.update(extra)
        status, _, _ = self._request(
            "/cleat/a",
            method="POST",
            data=json.dumps(payload).encode(),
            host=host,
            headers={"Content-Type": "application/json", "User-Agent": "ua"},
        )
        return status

    def _hit_count(self):
        conn = sqlite3.connect(self.db_path)
        try:
            return conn.execute("SELECT COUNT(*) FROM hits").fetchone()[0]
        finally:
            conn.close()

    def _post_payload(self, payload):
        return self._request(
            "/cleat/a",
            method="POST",
            data=json.dumps(payload).encode(),
            headers={"Content-Type": "application/json", "User-Agent": "ua"},
        )[0]

    def test_healthz(self):
        status, _, body = self._request("/healthz", host="127.0.0.1")
        self.assertEqual(status, 200)
        self.assertEqual(body, b"ok")

    def test_public_host_does_not_serve_healthz(self):
        status, _, body = self._request("/healthz", host="nfe.gestaobem.com")
        self.assertNotEqual(body, b"ok")
        self.assertNotEqual(status, 200)

    def test_script(self):
        status, headers, body = self._request("/cleat/a.js", host="nfe.gestaobem.com")
        self.assertEqual(status, 200)
        self.assertEqual(headers.get_content_type(), "application/javascript")
        self.assertIn("max-age=3600", headers.get("Cache-Control", ""))
        self.assertIn("public", headers.get("Cache-Control", ""))
        self.assertIn("sendBeacon", body.decode())

    def test_script_embeds_cookie_domain_for_shared_root(self):
        hosts = {
            "purplestock.com.br": {"slug": "purplestock-lp", "upstream": "127.0.0.1:9"},
            "app.purplestock.com.br": {"slug": "purple-stock", "upstream": "127.0.0.1:9"},
        }
        with open(self.hosts_path, encoding="utf-8") as fh:
            original = fh.read()
        try:
            with open(self.hosts_path, "w", encoding="utf-8") as fh:
                json.dump(hosts, fh)
            status, _, body = self._request(
                "/cleat/a.js", host="app.purplestock.com.br"
            )
            self.assertEqual(status, 200)
            text = body.decode()
            self.assertIn('CD=".purplestock.com.br"', text)
            self.assertIn("document.cookie", text)
        finally:
            with open(self.hosts_path, "w", encoding="utf-8") as fh:
                fh.write(original)

    def test_collect_pageview(self):
        status = self._post_pageview()
        self.assertEqual(status, 204)
        self.assertEqual(self._hit_count(), 1)
        conn = sqlite3.connect(self.db_path)
        try:
            sql = conn.execute(
                "SELECT sql FROM sqlite_master WHERE type='table' AND name='hits'"
            ).fetchone()[0]
            self.assertNotIn(" ip", " " + sql.lower())
            cols = [row[1].lower() for row in conn.execute("PRAGMA table_info(hits)")]
            self.assertNotIn("ip", cols)
            self.assertNotIn("ua", cols)
            self.assertNotIn("user_agent", cols)
            row = dict(
                zip(
                    cols,
                    conn.execute("SELECT * FROM hits").fetchone(),
                )
            )
            self.assertNotIn("ip", row)
        finally:
            conn.close()

    def test_unknown_host_no_row(self):
        status = self._post_pageview(host="nope.example")
        self.assertEqual(status, 204)
        self.assertEqual(self._hit_count(), 0)

    def test_visited_24h(self):
        self.assertEqual(self._post_pageview(), 204)
        status, _, body = self._request("/v1/visited?range=24h", host="127.0.0.1")
        self.assertEqual(status, 200)
        payload = json.loads(body)
        self.assertIsInstance(payload, list)
        self.assertGreaterEqual(len(payload), 1)
        self.assertEqual(payload[0]["host"], "nfe.gestaobem.com")
        self.assertEqual(payload[0]["slug"], "nfe-facil")
        self.assertGreaterEqual(payload[0]["pageviews"], 1)
        self.assertEqual(payload[0]["uniques"], 1)

    def test_visited_honors_limit_and_defaults_to_top_20(self):
        store = self.httpd.store
        now = int(time.time())
        for idx in range(25):
            store.insert_hit(
                ts=now,
                host=f"host{idx}.example.com",
                path="/",
                referrer="",
                utm_source="",
                utm_medium="",
                utm_campaign="",
                visitor_hash=f"v{idx}",
                name="pageview",
            )
        status, _, body = self._request("/v1/visited?range=24h", host="127.0.0.1")
        self.assertEqual(status, 200)
        self.assertEqual(len(json.loads(body)), 20)
        status, _, body = self._request(
            "/v1/visited?range=24h&limit=50", host="127.0.0.1"
        )
        self.assertEqual(len(json.loads(body)), 25)
        status, _, body = self._request(
            "/v1/visited?range=24h&limit=3", host="127.0.0.1"
        )
        self.assertEqual(len(json.loads(body)), 3)

    def test_public_host_does_not_serve_visited(self):
        self.assertEqual(self._post_pageview(), 204)
        status, _, body = self._request("/v1/visited?range=90d", host="nfe.gestaobem.com")
        self.assertNotEqual(status, 200)
        try:
            payload = json.loads(body)
        except (TypeError, ValueError):
            payload = None
        self.assertFalse(isinstance(payload, list))

    def test_app_summary_24h(self):
        self.assertEqual(
            self._post_pageview(
                extra={
                    "u": "https://nfe.gestaobem.com/login?utm_source=google&utm_medium=cpc&utm_campaign=a"
                }
            ),
            204,
        )
        status, _, body = self._request(
            "/v1/apps/nfe.gestaobem.com?range=24h", host="127.0.0.1"
        )
        self.assertEqual(status, 200)
        payload = json.loads(body)
        for key in ("pageviews", "uniques", "series", "paths", "referrers", "utm"):
            self.assertIn(key, payload)
        self.assertGreaterEqual(len(payload["utm"]), 1)
        utm = payload["utm"][0]
        self.assertEqual(utm.get("source"), "google")
        self.assertEqual(utm.get("medium"), "cpc")
        self.assertEqual(utm.get("campaign"), "a")
        self.assertNotIn("utm_source", utm)

    def test_public_host_does_not_serve_app_summary(self):
        self.assertEqual(self._post_pageview(), 204)
        status, _, body = self._request(
            "/v1/apps/nfe.gestaobem.com", host="nfe.gestaobem.com"
        )
        self.assertNotEqual(status, 200)
        try:
            payload = json.loads(body)
        except (TypeError, ValueError):
            payload = None
        self.assertFalse(isinstance(payload, dict) and "pageviews" in payload)

    def test_invalid_hosts_keeps_last_good(self):
        self.assertEqual(self._post_pageview(), 204)
        self.assertEqual(self._hit_count(), 1)
        with open(self.hosts_path, "w", encoding="utf-8") as fh:
            fh.write("{not-json")
        self.assertEqual(self._post_pageview(), 204)
        self.assertEqual(self._hit_count(), 2)

    def test_oversized_body_no_row(self):
        status, _, _ = self._request(
            "/cleat/a",
            method="POST",
            data=b"x" * (8 * 1024 + 1),
            headers={"Content-Type": "text/plain", "User-Agent": "ua"},
        )
        self.assertEqual(status, 204)
        self.assertEqual(self._hit_count(), 0)

    def test_summary_normalizes_paths_with_ids(self):
        for path in ("/projetos/76/dossie", "/projetos/77/dossie"):
            self.assertEqual(
                self._post_payload(
                    {"n": "pageview", "u": f"https://nfe.gestaobem.com{path}", "r": ""}
                ),
                204,
            )
        status, _, body = self._request("/v1/apps/nfe.gestaobem.com?range=24h", host="127.0.0.1")
        self.assertEqual(status, 200)
        payload = json.loads(body)
        self.assertEqual(
            payload["paths"], [{"path": "/projetos/:id/dossie", "pageviews": 2}]
        )

    def test_summary_events_funnel_and_signup_failed_alert(self):
        ft = {"r": "https://www.google.com/search", "s": "google", "m": "cpc", "c": "launch"}
        self.assertEqual(
            self._post_payload(
                {
                    "n": "pageview",
                    "u": "https://nfe.gestaobem.com/?utm_source=google&utm_medium=cpc&utm_campaign=launch",
                    "r": "https://www.google.com/search",
                }
            ),
            204,
        )
        for name in ("signup_started", "signup_failed"):
            self.assertEqual(
                self._post_payload(
                    {
                        "n": "event",
                        "e": name,
                        "p": {"status": 404} if name == "signup_failed" else {},
                        "u": "https://nfe.gestaobem.com/cadastro",
                        "ft": ft,
                    }
                ),
                204,
            )
        status, _, body = self._request("/v1/apps/nfe.gestaobem.com?range=24h", host="127.0.0.1")
        self.assertEqual(status, 200)
        payload = json.loads(body)
        self.assertEqual(
            payload["events"],
            [
                {"name": "signup_failed", "count": 1},
                {"name": "signup_started", "count": 1},
            ],
        )
        self.assertEqual(len(payload["funnel"]), 1)
        funnel = payload["funnel"][0]
        self.assertEqual(funnel["referrer"], "www.google.com")
        self.assertEqual(funnel["source"], "google")
        self.assertEqual(funnel["visits"], 1)
        self.assertEqual(funnel["signup_started"], 1)
        self.assertEqual(funnel["signup_completed"], 0)
        self.assertEqual(funnel["signup_failed"], 1)
        rules = {row["rule"]: row["count"] for row in payload["alerts"]}
        self.assertEqual(rules, {"signup_failed": 1, "signup_incomplete": 1})

    def test_signup_started_without_completed_alert(self):
        self.assertEqual(
            self._post_payload({"n": "event", "e": "signup_started", "u": "https://nfe.gestaobem.com/signup"}),
            204,
        )
        status, _, body = self._request("/v1/apps/nfe.gestaobem.com?range=24h", host="127.0.0.1")
        payload = json.loads(body)
        rules = {row["rule"]: row["count"] for row in payload["alerts"]}
        self.assertEqual(rules.get("signup_incomplete"), 1)

    def test_summary_landing_page_funnel(self):
        landing = "/compare/bling-vs-purple-stock"
        self.assertEqual(
            self._post_payload(
                {
                    "n": "pageview",
                    "u": "https://nfe.gestaobem.com"
                    + landing
                    + "?utm_source=google&utm_medium=organic",
                    "r": "https://www.google.com/search",
                }
            ),
            204,
        )
        ft = {
            "r": "https://www.google.com/search",
            "s": "google",
            "m": "organic",
            "c": "",
            "l": landing,
        }
        for name in ("signup_started", "signup_completed"):
            self.assertEqual(
                self._post_payload(
                    {
                        "n": "event",
                        "e": name,
                        "u": "https://nfe.gestaobem.com/cadastro",
                        "ft": ft,
                    }
                ),
                204,
            )
        status, _, body = self._request(
            "/v1/apps/nfe.gestaobem.com?range=24h", host="127.0.0.1"
        )
        self.assertEqual(status, 200)
        payload = json.loads(body)
        self.assertEqual(
            payload["landings"],
            [
                {
                    "landing": landing,
                    "visits": 1,
                    "signup_started": 1,
                    "signup_completed": 1,
                    "signup_failed": 0,
                }
            ],
        )

    def test_summary_accepts_28d(self):
        now = int(time.time())
        self.httpd.store.insert_hit(
            ts=now - 10 * 86400,
            host="nfe.gestaobem.com",
            path="/",
            referrer="",
            utm_source="",
            utm_medium="",
            utm_campaign="",
            visitor_hash="old",
            name="pageview",
        )
        self.httpd.store.rollup_and_prune(now_ts=now)
        status, _, body = self._request(
            "/v1/apps/nfe.gestaobem.com?range=28d", host="127.0.0.1"
        )
        self.assertEqual(status, 200)
        payload = json.loads(body)
        self.assertEqual(payload["pageviews"], 1)
        self.assertIn("landings", payload)
        self.assertEqual(len(payload["series"]), 1)

    def test_summary_previous_period(self):
        now = int(time.time())
        self.httpd.store.insert_hit(
            ts=now - 36 * 3600,
            host="nfe.gestaobem.com",
            path="/",
            referrer="",
            utm_source="",
            utm_medium="",
            utm_campaign="",
            visitor_hash="old",
            name="pageview",
        )
        self.assertEqual(
            self._post_payload({"n": "pageview", "u": "https://nfe.gestaobem.com/", "r": ""}),
            204,
        )
        status, _, body = self._request("/v1/apps/nfe.gestaobem.com?range=24h", host="127.0.0.1")
        payload = json.loads(body)
        self.assertEqual(payload["pageviews"], 1)
        self.assertEqual(payload["previous"]["pageviews"], 1)
        self.assertEqual(payload["previous"]["uniques"], 1)

    def test_internal_referrer_is_separate_from_direct(self):
        self._post_payload({"n": "pageview", "u": "https://nfe.gestaobem.com/", "r": ""})
        self._post_payload(
            {
                "n": "pageview",
                "u": "https://nfe.gestaobem.com/login",
                "r": "https://nfe.gestaobem.com/",
            }
        )
        status, _, body = self._request("/v1/apps/nfe.gestaobem.com?range=24h", host="127.0.0.1")
        payload = json.loads(body)
        refs = {row["referrer"]: row["pageviews"] for row in payload["referrers"]}
        self.assertEqual(refs.get(""), 1)
        self.assertEqual(refs.get("(internal)"), 1)


class UpstreamHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        return

    def do_GET(self):
        encoding = None
        if self.path.startswith("/gzip"):
            body = b"<html><body>zipped</body></html>"
            ctype = "text/html; charset=utf-8"
            if "gzip" in (self.headers.get("Accept-Encoding") or "").lower():
                body = gzip.compress(body)
                encoding = "gzip"
        elif self.path.startswith("/pdf"):
            # Enel anexo PDF takes ~2.5s on hora-solar; 2.0s sidecar → empty 502.
            time.sleep(2.5)
            body = b"%PDF-1.4 slow-anexo\n"
            ctype = "application/pdf"
        elif self.path.startswith("/api"):
            body = b'{"ok":true}'
            ctype = "application/json"
        elif self.path.startswith("/big"):
            body = b"<html><body>" + b"x" * 200 + b"</body></html>"
            ctype = "text/html"
        else:
            body = b"<html><body>hi</body></html>"
            ctype = "text/html"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        if encoding:
            self.send_header("Content-Encoding", encoding)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class ProxyTest(unittest.TestCase):
    def setUp(self):
        self._tmpdir = tempfile.mkdtemp(prefix="cleat-analytics-proxy-")
        self.db_path = os.path.join(self._tmpdir, "analytics.db")
        self.hosts_path = os.path.join(self._tmpdir, "hosts.json")
        self.salt_path = os.path.join(self._tmpdir, "salt")
        with open(self.salt_path, "wb") as fh:
            fh.write(b"s" * 32)
        self.upstream = ThreadingHTTPServer(("127.0.0.1", 0), UpstreamHandler)
        self.upstream.daemon_threads = True
        self.upstream_port = self.upstream.server_address[1]
        self.upstream_thread = threading.Thread(
            target=self.upstream.serve_forever, daemon=True
        )
        self.upstream_thread.start()
        with open(self.hosts_path, "w", encoding="utf-8") as fh:
            json.dump(
                {
                    "nfe.gestaobem.com": {
                        "slug": "nfe-facil",
                        "upstream": f"127.0.0.1:{self.upstream_port}",
                    }
                },
                fh,
            )
        self._env = {
            "CLEAT_ANALYTICS_DB": self.db_path,
            "CLEAT_ANALYTICS_HOSTS": self.hosts_path,
            "CLEAT_ANALYTICS_SALT": self.salt_path,
            "CLEAT_ANALYTICS_PORT": "0",
        }
        self._old_env = {key: os.environ.get(key) for key in self._env}
        os.environ.update(self._env)
        self.httpd = ca.make_httpd()
        self.port = self.httpd.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self._wait_up()

    def tearDown(self):
        for server in (getattr(self, "httpd", None), getattr(self, "upstream", None)):
            if server is None:
                continue
            try:
                server.shutdown()
                server.server_close()
            except Exception:
                pass
        store = getattr(getattr(self, "httpd", None), "store", None)
        if store is not None:
            try:
                store.close()
            except Exception:
                pass
        for key, value in self._old_env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        shutil.rmtree(self._tmpdir, ignore_errors=True)

    def _wait_up(self):
        url = self.base + "/healthz"
        last = None
        for _ in range(50):
            try:
                with urllib.request.urlopen(url, timeout=0.2) as resp:
                    if resp.status == 200:
                        return
            except Exception as exc:
                last = exc
            time.sleep(0.05)
        self.fail(f"server did not start: {last}")

    def _request(self, path, host="nfe.gestaobem.com", method="GET", data=None, headers=None):
        hdrs = {"Host": host}
        if headers:
            hdrs.update(headers)
        req = urllib.request.Request(
            self.base + path, data=data, method=method, headers=hdrs
        )
        try:
            with urllib.request.urlopen(req, timeout=2) as resp:
                return resp.status, resp.headers, resp.read()
        except urllib.error.HTTPError as err:
            try:
                return err.code, err.headers, err.read()
            finally:
                err.close()

    def test_injects_script_into_html(self):
        status, _, body = self._request("/login")
        self.assertEqual(status, 200)
        self.assertIn(b'<script src="/cleat/a.js" defer></script>', body)
        self.assertIn(b"hi", body)

    def test_injects_into_html_when_client_accepts_gzip(self):
        # Phoenix (Bandit) and Next gzip HTML when the client asks; the sidecar
        # must request identity upstream or inject_html sees compressed bytes
        # and silently skips the script tag (issue #263).
        status, headers, body = self._request(
            "/gzip", headers={"Accept-Encoding": "gzip, deflate, br"}
        )
        self.assertEqual(status, 200)
        self.assertIsNone(headers.get("Content-Encoding"))
        self.assertIn(b'<script src="/cleat/a.js" defer></script>', body)
        self.assertIn(b"zipped", body)

    def test_json_body_unchanged(self):
        status, _, body = self._request("/api")
        self.assertEqual(status, 200)
        self.assertEqual(body, b'{"ok":true}')
        self.assertNotIn(b"<script", body)

    def test_upstream_down_502(self):
        self.upstream.shutdown()
        self.upstream.server_close()
        status, _, _ = self._request("/login")
        self.assertEqual(status, 502)

    def test_oversized_html_streams_without_inject(self):
        orig_max = ca.HTML_MAX
        orig_getresponse = http.client.HTTPConnection.getresponse
        orig_read = http.client.HTTPResponse.read
        amts = []
        upstream_port = self.upstream_port

        def spy_getresponse(conn):
            resp = orig_getresponse(conn)
            if conn.port == upstream_port:
                def tracked(amt=None):
                    amts.append(amt)
                    return orig_read(resp, amt)

                resp.read = tracked
            return resp

        ca.HTML_MAX = 64
        http.client.HTTPConnection.getresponse = spy_getresponse
        try:
            status, headers, body = self._request("/big")
            self.assertEqual(status, 200)
            self.assertNotIn(b"<script", body)
            self.assertIn(b"x" * 200, body)
            self.assertTrue(amts, "sidecar never read upstream")
            self.assertTrue(all(amt is not None and amt > 0 for amt in amts), amts)
            cl = headers.get("Content-Length")
            self.assertTrue(cl in (None, ""), cl)
        finally:
            ca.HTML_MAX = orig_max
            http.client.HTTPConnection.getresponse = orig_getresponse

    def test_post_body_forwarded(self):
        payload = b"hello-upload"
        status, _, body = self._request(
            "/echo",
            method="POST",
            data=payload,
            headers={"Content-Type": "application/octet-stream"},
        )
        self.assertEqual(status, 200)
        self.assertEqual(body, payload)

    def _post_mapped_host(self, extra_headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=2)
        try:
            conn.putrequest("POST", "/echo", skip_host=True)
            conn.putheader("Host", "nfe.gestaobem.com")
            conn.putheader("Content-Type", "text/plain")
            for key, value in extra_headers or []:
                conn.putheader(key, value)
            conn.endheaders()
            resp = conn.getresponse()
            return resp.status
        finally:
            conn.close()

    def test_post_without_content_length_rejected(self):
        self.assertEqual(self._post_mapped_host(), 411)

    def test_post_chunked_rejected(self):
        self.assertEqual(
            self._post_mapped_host([("Transfer-Encoding", "chunked")]),
            411,
        )

    def test_proxy_timeout_covers_slow_document_generation(self):
        # Enel anexo PDF ~2.5s; unifilar after logo was 2.2–7.2s.
        # Sidecar timeout of 2.0s returns empty 502; Caddy lb_policy first
        # does not retry a sidecar 502.
        self.assertGreaterEqual(ca.PROXY_TIMEOUT, 15.0)

    def test_slow_pdf_still_proxies_200(self):
        hdrs = {"Host": "nfe.gestaobem.com"}
        req = urllib.request.Request(self.base + "/pdf/anexo", headers=hdrs)
        try:
            with urllib.request.urlopen(req, timeout=8) as resp:
                status = resp.status
                ctype = resp.headers.get_content_type()
                body = resp.read()
        except urllib.error.HTTPError as err:
            try:
                status = err.code
                ctype = err.headers.get_content_type()
                body = err.read()
            finally:
                err.close()
        self.assertEqual(status, 200)
        self.assertEqual(ctype, "application/pdf")
        self.assertTrue(body.startswith(b"%PDF"), body[:32])


if __name__ == "__main__":
    unittest.main()



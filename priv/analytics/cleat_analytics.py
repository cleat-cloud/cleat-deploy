#!/usr/bin/env python3
"""First-party analytics sidecar: parse, HMAC uniques, HTML inject, SQLite store, HTTP collect."""

from __future__ import annotations

import fnmatch
import hashlib
import hmac
import http.client
import json
import os
import re
import sqlite3
import sys
import threading
import time
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

SCRIPT_TAG = b'<script src="/cleat/a.js" defer></script>'


def script_js(cookie_domain=""):
    domain = json.dumps(cookie_domain or "")
    return (
        b'(()=>{var K="_cleat_ft",last="",CD='
        + domain.encode()
        + b';'
        b'var send=function(p){try{var b=new Blob([JSON.stringify(p)],{type:"text/plain"});'
        b'if(navigator.sendBeacon){navigator.sendBeacon("/cleat/a",b);}'
        b'else{fetch("/cleat/a",{method:"POST",body:JSON.stringify(p),keepalive:true}).catch(function(){});}}catch(e){}};'
        b'var utm=function(){try{var q=new URLSearchParams(location.search);'
        b'return[q.get("utm_source")||"",q.get("utm_medium")||"",q.get("utm_campaign")||""];}'
        b'catch(e){return["","",""];}};'
        b'var TTL=2592000000;'
        b'var path=function(p){p=p||"/";if(p.length>1&&p.charAt(p.length-1)==="/"){p=p.replace(/\\/+$/,"")||"/";}return p.slice(0,512)||"/";};'
        b'var extRef=function(){try{var r=document.referrer||"";if(!r){return "";}'
        b'var h=new URL(r,location.href).hostname;if(h===location.hostname){return "";}'
        b'return r;}catch(e){return document.referrer||"";}};'
        b'var ck=function(){try{var ps=document.cookie?document.cookie.split("; "):[];'
        b'for(var i=0;i<ps.length;i++){var j=ps[i].indexOf("=");'
        b'if(j>0&&ps[i].slice(0,j)===K){return decodeURIComponent(ps[i].slice(j+1));}}}catch(e){}return "";};'
        b'var parse=function(raw){try{var v=JSON.parse(raw||"");return(v&&typeof v.t==="number")?v:null;}catch(e){return null;}};'
        b'var save=function(v){try{if(v){var s=JSON.stringify(v);localStorage.setItem(K,s);'
        b'document.cookie=K+"="+encodeURIComponent(s)+"; Max-Age="+(TTL/1000)+"; path=/; SameSite=Lax"+(CD?"; Domain="+CD:"")+(location.protocol==="https:"?"; Secure":"");}'
        b'else{localStorage.removeItem(K);document.cookie=K+"=; Max-Age=0; path=/; SameSite=Lax"+(CD?"; Domain="+CD:"");}}catch(e){}};'
        b'var ft=function(){try{var now=Date.now(),raw=localStorage.getItem(K),v=parse(raw);'
        b'if(!v){v=parse(ck());}'
        b'if(v&&now-v.t<=TTL){return v;}'
        b'if(v){save(null);}'
        b'var u=utm(),ref=extRef(),v={r:ref,s:u[0],m:u[1],c:u[2],l:path(location.pathname),t:now};'
        b'if(ref||u[0]||u[1]||u[2]){save(v);return v;}'
        b'return null;}catch(e){return null;}};'
        b'var pv=function(){var h=location.href;if(h===last){return;}'
        b'var ref=last||document.referrer||"";last=h;send({n:"pageview",u:h,r:ref});};'
        b'window.cleat=function(kind,name,props){if(kind!=="event"||!name){return;}'
        b'var v=ft(),p={n:"event",e:String(name),p:props||{},u:location.href};'
        b'if(v){p.ft=v;}send(p);};'
        b'if(!window.__cleatInit){window.__cleatInit=1;'
        b'var wrap=function(m){var o=history[m];if(!o){return;}'
        b'history[m]=function(){var r=o.apply(this,arguments);setTimeout(pv,0);return r;};};'
        b'wrap("pushState");wrap("replaceState");'
        b'window.addEventListener("popstate",pv);'
        b'window.addEventListener("phx:page-loading-stop",pv);'
        b'window.addEventListener("pageshow",function(e){if(e.persisted){last="";pv();}});'
        b'ft();pv();}})();'
    )


SCRIPT_JS = script_js()
PATH_MAX = 512
UTM_MAX = 128
PROPS_MAX = 512
EVENT_NAME_MAX = 64
INTERNAL_REFERRER = "(internal)"
RAW_DAYS = 7
# 180d keeps the previous 90d window available for period comparisons.
ROLLUP_DAYS = 180
MAX_BODY = 8 * 1024
DEFAULT_PORT = 8799
DEFAULT_DB = "/var/lib/cleat-analytics/analytics.db"
DEFAULT_HOSTS = "/etc/cleat/analytics-hosts.json"
DEFAULT_SALT = "/etc/cleat/analytics.salt"
DB_MAX_BYTES = 200 * 1024 * 1024
DB_TARGET_BYTES = 150 * 1024 * 1024
ROLLUP_INTERVAL = 3600
HTML_MAX = 1024 * 1024
# Origin PDFs (hora-solar Enel anexo ~2.5s, unifilar after logo 2.2–7.2s)
# used to empty-502 here; Caddy lb_policy first does not retry that 502.
PROXY_TIMEOUT = 15.0
HOP_BY_HOP = frozenset(
    {
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailer",
        "transfer-encoding",
        "upgrade",
    }
)
METHODS_WITH_BODY = frozenset({"POST", "PUT", "PATCH"})

SCHEMA = """
CREATE TABLE IF NOT EXISTS hits (
  ts INTEGER NOT NULL,
  host TEXT NOT NULL,
  path TEXT NOT NULL,
  norm_path TEXT NOT NULL DEFAULT '',
  referrer TEXT NOT NULL DEFAULT '',
  utm_source TEXT NOT NULL DEFAULT '',
  utm_medium TEXT NOT NULL DEFAULT '',
  utm_campaign TEXT NOT NULL DEFAULT '',
  visitor_hash TEXT NOT NULL,
  name TEXT NOT NULL,
  props TEXT NOT NULL DEFAULT '',
  landing TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS hits_host_ts ON hits(host, ts);

CREATE TABLE IF NOT EXISTS daily_totals (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  pageviews INTEGER NOT NULL,
  unique_visitors INTEGER NOT NULL,
  PRIMARY KEY (day, host)
);

CREATE TABLE IF NOT EXISTS daily_paths (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  path TEXT NOT NULL,
  pageviews INTEGER NOT NULL,
  PRIMARY KEY (day, host, path)
);

CREATE TABLE IF NOT EXISTS daily_referrers (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  referrer TEXT NOT NULL,
  pageviews INTEGER NOT NULL,
  PRIMARY KEY (day, host, referrer)
);

CREATE TABLE IF NOT EXISTS daily_utm (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  utm_source TEXT NOT NULL,
  utm_medium TEXT NOT NULL,
  utm_campaign TEXT NOT NULL,
  pageviews INTEGER NOT NULL,
  PRIMARY KEY (day, host, utm_source, utm_medium, utm_campaign)
);

CREATE TABLE IF NOT EXISTS daily_attribution (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  referrer TEXT NOT NULL,
  utm_source TEXT NOT NULL,
  utm_medium TEXT NOT NULL,
  utm_campaign TEXT NOT NULL,
  pageviews INTEGER NOT NULL,
  PRIMARY KEY (day, host, referrer, utm_source, utm_medium, utm_campaign)
);

CREATE TABLE IF NOT EXISTS daily_events (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  name TEXT NOT NULL,
  referrer TEXT NOT NULL,
  utm_source TEXT NOT NULL,
  utm_medium TEXT NOT NULL,
  utm_campaign TEXT NOT NULL,
  count INTEGER NOT NULL,
  PRIMARY KEY (day, host, name, referrer, utm_source, utm_medium, utm_campaign)
);

CREATE TABLE IF NOT EXISTS daily_landing_visits (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  landing TEXT NOT NULL,
  visits INTEGER NOT NULL,
  PRIMARY KEY (day, host, landing)
);

CREATE TABLE IF NOT EXISTS daily_landing_events (
  day TEXT NOT NULL,
  host TEXT NOT NULL,
  landing TEXT NOT NULL,
  name TEXT NOT NULL,
  count INTEGER NOT NULL,
  PRIMARY KEY (day, host, landing, name)
);
"""

EVENT_NAME_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9_.-]{0,63}$")
UUID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)
NUMERIC_RE = re.compile(r"^\d+$")


def normalize_path(url):
    path = urlparse(url or "").path or "/"
    if path != "/" and path.endswith("/"):
        path = path.rstrip("/") or "/"
    if len(path) > PATH_MAX:
        path = path[:PATH_MAX]
    return path or "/"


def normalize_path_pattern(path):
    """Collapse numeric and UUID path segments: /projetos/76/dossie -> /projetos/:id/dossie."""
    parts = (path or "/").split("/")
    out = []
    for part in parts:
        if NUMERIC_RE.match(part) or UUID_RE.match(part):
            out.append(":id")
        else:
            out.append(part)
    return "/".join(out)


def normalize_landing(value):
    """Landing path without query string, capped and pattern-normalized."""
    if not isinstance(value, str) or not value.strip():
        return ""
    pattern = normalize_path_pattern(normalize_path(value.strip()))
    return pattern[:PATH_MAX]


def normalize_event_name(value):
    if not isinstance(value, str):
        return ""
    value = value.strip()
    if not EVENT_NAME_RE.match(value):
        return ""
    return value.lower()


def serialize_props(value):
    if not isinstance(value, dict):
        return ""
    try:
        raw = json.dumps(value, separators=(",", ":"), ensure_ascii=False)
    except (TypeError, ValueError):
        return ""
    return raw[:PROPS_MAX]


def _utm_one(values):
    if not values:
        return ""
    value = values[0] or ""
    if not isinstance(value, str):
        value = str(value)
    return value[:UTM_MAX]


def utm_from(url):
    query = parse_qs(urlparse(url or "").query, keep_blank_values=False)
    return (
        _utm_one(query.get("utm_source")),
        _utm_one(query.get("utm_medium")),
        _utm_one(query.get("utm_campaign")),
    )


def normalize_referrer(referrer, host):
    if not referrer:
        return ""
    ref_host = urlparse(referrer).hostname or ""
    if not ref_host:
        return ""
    if host and ref_host.lower() == host.lower():
        return INTERNAL_REFERRER
    return ref_host


def visitor_hash(salt, ip, ua, host, day):
    message = f"{ip}\n{ua}\n{host}\n{day}".encode()
    return hmac.new(salt, message, hashlib.sha256).hexdigest()


def inject_html(html):
    if not isinstance(html, (bytes, bytearray)):
        return html
    raw = bytes(html)
    idx = raw.lower().rfind(b"</body>")
    if idx < 0:
        return raw
    return raw[:idx] + SCRIPT_TAG + raw[idx:]


def canonical_host(host):
    if not host:
        return ""
    host = host.strip()
    if host.startswith("["):
        end = host.find("]")
        if end != -1:
            host = host[1:end]
        return host.lower()
    if ":" in host:
        name, port = host.rsplit(":", 1)
        if port.isdigit():
            host = name
    return host.lower()


def resolve_host(host, hosts):
    key = canonical_host(host)
    if not key or not hosts:
        return None
    folded = {canonical_host(name): name for name in hosts}
    return folded.get(key)


def _host_info(hosts, resolved):
    info = hosts.get(resolved) if isinstance(hosts, dict) else None
    return info if isinstance(info, dict) else {}


# Second-level public suffixes that need three labels to reach the root domain.
MULTI_LABEL_SUFFIXES = frozenset(
    {
        "com.br", "net.br", "org.br", "gov.br", "edu.br", "art.br", "blog.br",
        "eco.br", "emp.br", "ind.br", "inf.br", "med.br", "mp.br", "tur.br",
        "tv.br", "co.uk", "org.uk", "me.uk", "ac.uk", "com.ar", "com.mx",
        "com.co", "com.pe", "com.cl", "com.pt", "com.es", "com.au", "com.ca",
        "co.jp", "co.nz", "co.za",
    }
)


def registrable_domain(host):
    key = canonical_host(host)
    if not key or "." not in key or re.match(r"^[\d.]+$", key):
        return ""
    labels = key.split(".")
    if len(labels) < 2:
        return ""
    last_two = ".".join(labels[-2:])
    if last_two in MULTI_LABEL_SUFFIXES:
        return ".".join(labels[-3:]) if len(labels) >= 3 else ""
    return last_two


def cookie_domain_for(host, hosts):
    """Root cookie domain when >1 app shares the host's registrable domain."""
    key = canonical_host(host)
    if not key or not isinstance(hosts, dict):
        return ""
    info = _host_info(hosts, resolve_host(key, hosts))
    override = info.get("cookie_domain")
    if isinstance(override, str) and override.strip():
        return override.strip()
    root = registrable_domain(key)
    if not root:
        return ""
    folded = {canonical_host(name): name for name in hosts}
    if root not in folded:
        return ""
    slugs = set()
    for name in folded:
        if name == root or name.endswith("." + root):
            slug = _host_info(hosts, folded[name]).get("slug")
            if isinstance(slug, str) and slug:
                slugs.add(slug)
    if len(slugs) < 2:
        return ""
    return "." + root


def ignored_path(path, info):
    prefixes = info.get("ignore_prefixes") if isinstance(info, dict) else None
    if not isinstance(prefixes, list):
        return False
    for prefix in prefixes:
        if not isinstance(prefix, str):
            continue
        base = prefix.strip().rstrip("/") or "/"
        if "*" in base:
            if fnmatch.fnmatchcase(path, base) or fnmatch.fnmatchcase(path, base + "/*"):
                return True
        elif base == "/" or path == base or path.startswith(base + "/"):
            return True
    return False


def _event_attribution(data, url):
    ft = data.get("ft")
    has_first_touch = isinstance(ft, dict) and bool(ft)
    if not isinstance(ft, dict):
        ft = {}
    referrer = ft.get("r") or ft.get("referrer") or data.get("r") or ""
    source = ft.get("s") if ft.get("s") is not None else ft.get("utm_source", "")
    medium = ft.get("m") if ft.get("m") is not None else ft.get("utm_medium", "")
    campaign = ft.get("c") if ft.get("c") is not None else ft.get("utm_campaign", "")
    landing = ft.get("l") if ft.get("l") is not None else ft.get("landing", "")
    if not has_first_touch and not (source or medium or campaign):
        source, medium, campaign = utm_from(url)
        if source or medium or campaign:
            landing = normalize_path(url)
    if not isinstance(referrer, str):
        referrer = ""
    if not isinstance(landing, str):
        landing = ""
    return (
        referrer,
        _utm_one([source]),
        _utm_one([medium]),
        _utm_one([campaign]),
        normalize_landing(landing),
    )


def parse_event(*, host, payload, hosts, salt, ip, ua, day):
    try:
        data = json.loads(payload)
    except (TypeError, ValueError, UnicodeDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    kind = data.get("n")
    url = data.get("u") or ""
    if not isinstance(url, str):
        return None
    # Server-side event posts hit the loopback sidecar directly, so the Host
    # header is 127.0.0.1; trust the public hostname in `u` only in that case.
    target_host = host
    if canonical_host(host) in ("127.0.0.1", "localhost"):
        parsed_host = urlparse(url).hostname
        if parsed_host:
            target_host = parsed_host
    resolved = resolve_host(target_host, hosts)
    if not resolved:
        return None
    path = normalize_path(url)
    norm_path = normalize_path_pattern(path)
    if kind == "pageview":
        info = _host_info(hosts, resolved)
        if ignored_path(path, info):
            return None
        referrer = data.get("r") or ""
        if not isinstance(referrer, str):
            return None
        utm_source, utm_medium, utm_campaign = utm_from(url)
        return {
            "host": resolved,
            "path": path,
            "norm_path": norm_path,
            "referrer": normalize_referrer(referrer, resolved),
            "utm_source": utm_source,
            "utm_medium": utm_medium,
            "utm_campaign": utm_campaign,
            "visitor_hash": visitor_hash(salt, ip, ua, resolved, day),
            "name": "pageview",
            "props": "",
            "landing": "",
        }
    if kind == "event":
        event_name = normalize_event_name(data.get("e"))
        if not event_name or event_name == "pageview":
            return None
        (
            referrer,
            utm_source,
            utm_medium,
            utm_campaign,
            landing,
        ) = _event_attribution(data, url)
        return {
            "host": resolved,
            "path": path,
            "norm_path": norm_path,
            "referrer": normalize_referrer(referrer, resolved),
            "utm_source": utm_source,
            "utm_medium": utm_medium,
            "utm_campaign": utm_campaign,
            "visitor_hash": visitor_hash(salt, ip, ua, resolved, day),
            "name": event_name,
            "props": serialize_props(data.get("p")),
            "landing": landing,
        }
    return None


class Store:
    def __init__(self, path):
        self.path = path
        self._lock = threading.Lock()
        self.conn = sqlite3.connect(path, timeout=5.0, check_same_thread=False)
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.execute("PRAGMA busy_timeout=5000")
        self.conn.execute("PRAGMA synchronous=NORMAL")
        self.conn.executescript(SCHEMA)
        self._migrate()
        self.conn.commit()

    def _migrate(self):
        cols = {row[1] for row in self.conn.execute("PRAGMA table_info(hits)")}
        if "norm_path" not in cols:
            self.conn.execute(
                "ALTER TABLE hits ADD COLUMN norm_path TEXT NOT NULL DEFAULT ''"
            )
        if "props" not in cols:
            self.conn.execute(
                "ALTER TABLE hits ADD COLUMN props TEXT NOT NULL DEFAULT ''"
            )
        if "landing" not in cols:
            self.conn.execute(
                "ALTER TABLE hits ADD COLUMN landing TEXT NOT NULL DEFAULT ''"
            )
        rows = self.conn.execute(
            "SELECT rowid, path FROM hits WHERE norm_path = ''"
        ).fetchall()
        if rows:
            self.conn.executemany(
                "UPDATE hits SET norm_path = ? WHERE rowid = ?",
                [(normalize_path_pattern(path), rowid) for rowid, path in rows],
            )

    def insert_hit(
        self,
        ts,
        host,
        path,
        referrer,
        utm_source,
        utm_medium,
        utm_campaign,
        visitor_hash,
        name,
        norm_path="",
        props="",
        landing="",
    ):
        with self._lock:
            self.conn.execute(
                """
                INSERT INTO hits (
                  ts, host, path, norm_path, referrer, utm_source, utm_medium,
                  utm_campaign, visitor_hash, name, props, landing
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    int(ts),
                    host,
                    path,
                    norm_path or normalize_path_pattern(path),
                    referrer or "",
                    utm_source or "",
                    utm_medium or "",
                    utm_campaign or "",
                    visitor_hash,
                    name,
                    props or "",
                    normalize_landing(landing),
                ),
            )
            self.conn.commit()

    def count_hits(self):
        with self._lock:
            return self.conn.execute("SELECT COUNT(*) FROM hits").fetchone()[0]

    def count_daily_totals(self):
        with self._lock:
            return self.conn.execute("SELECT COUNT(*) FROM daily_totals").fetchone()[0]

    def visited(self, now_ts, range_key, hosts, limit=20):
        hosts = hosts or {}
        if range_key in ("28d", "90d"):
            start_day = _day_ago(now_ts, _range_days(range_key))
            with self._lock:
                rows = self.conn.execute(
                    """
                    SELECT host, SUM(pageviews) AS pageviews,
                           SUM(unique_visitors) AS uniques
                    FROM daily_totals
                    WHERE day >= ?
                    GROUP BY host
                    ORDER BY pageviews DESC
                    LIMIT ?
                    """,
                    (start_day, limit),
                ).fetchall()
        else:
            since = int(now_ts) - _range_seconds(range_key)
            with self._lock:
                rows = self.conn.execute(
                    """
                    SELECT host, COUNT(*) AS pageviews,
                           COUNT(DISTINCT visitor_hash) AS uniques
                    FROM hits
                    WHERE name = 'pageview' AND ts >= ?
                    GROUP BY host
                    ORDER BY pageviews DESC
                    LIMIT ?
                    """,
                    (since, limit),
                ).fetchall()
        out = []
        for host, pageviews, uniques in rows:
            resolved = resolve_host(host, hosts) or host
            info = hosts.get(resolved) or hosts.get(host) or {}
            slug = info.get("slug") if isinstance(info, dict) else ""
            out.append(
                {
                    "host": host,
                    "slug": slug or "",
                    "pageviews": int(pageviews or 0),
                    "uniques": int(uniques or 0),
                }
            )
        return out

    def app_summary(self, host, range_key, now_ts, hosts=None):
        resolved = resolve_host(host, hosts or {}) or canonical_host(host) or host
        now_ts = int(now_ts)
        alerts = self._alerts_24h(resolved, now_ts)
        if range_key in ("28d", "90d"):
            return self._app_summary_rollup(resolved, now_ts, alerts, range_key)
        since = now_ts - _range_seconds(range_key)
        hourly = range_key != "7d"
        with self._lock:
            pageviews, uniques = self.conn.execute(
                """
                SELECT COUNT(*), COUNT(DISTINCT visitor_hash)
                FROM hits
                WHERE name = 'pageview' AND host = ? AND ts >= ?
                """,
                (resolved, since),
            ).fetchone()
            if hourly:
                series_sql = """
                    SELECT strftime('%Y-%m-%dT%H:00:00Z', ts, 'unixepoch') AS bucket,
                           COUNT(*)
                    FROM hits
                    WHERE name = 'pageview' AND host = ? AND ts >= ?
                    GROUP BY bucket
                    ORDER BY bucket
                """
            else:
                series_sql = """
                    SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS bucket, COUNT(*)
                    FROM hits
                    WHERE name = 'pageview' AND host = ? AND ts >= ?
                    GROUP BY bucket
                    ORDER BY bucket
                """
            series = [
                {"t": bucket, "pageviews": int(n)}
                for bucket, n in self.conn.execute(series_sql, (resolved, since))
            ]
            paths = [
                {"path": path, "pageviews": int(n)}
                for path, n in self.conn.execute(
                    """
                    SELECT CASE WHEN norm_path != '' THEN norm_path ELSE path END AS p,
                           COUNT(*)
                    FROM hits
                    WHERE name = 'pageview' AND host = ? AND ts >= ?
                    GROUP BY p
                    ORDER BY COUNT(*) DESC
                    LIMIT 20
                    """,
                    (resolved, since),
                )
            ]
            referrers = [
                {"referrer": ref, "pageviews": int(n)}
                for ref, n in self.conn.execute(
                    """
                    SELECT referrer, COUNT(*)
                    FROM hits
                    WHERE name = 'pageview' AND host = ? AND ts >= ?
                    GROUP BY referrer
                    ORDER BY COUNT(*) DESC
                    LIMIT 20
                    """,
                    (resolved, since),
                )
            ]
            utm = [
                _utm_json(source, medium, campaign, n)
                for source, medium, campaign, n in self.conn.execute(
                    """
                    SELECT utm_source, utm_medium, utm_campaign, COUNT(*)
                    FROM hits
                    WHERE name = 'pageview' AND host = ? AND ts >= ?
                    GROUP BY utm_source, utm_medium, utm_campaign
                    ORDER BY COUNT(*) DESC
                    LIMIT 20
                    """,
                    (resolved, since),
                )
            ]
            events = [
                {"name": name, "count": int(n)}
                for name, n in self.conn.execute(
                    """
                    SELECT name, COUNT(*)
                    FROM hits
                    WHERE name != 'pageview' AND host = ? AND ts >= ?
                    GROUP BY name
                    ORDER BY COUNT(*) DESC, name
                    LIMIT 20
                    """,
                    (resolved, since),
                )
            ]
            visit_rows = self.conn.execute(
                """
                SELECT referrer, utm_source, utm_medium, utm_campaign, COUNT(*)
                FROM hits
                WHERE name = 'pageview' AND host = ? AND ts >= ?
                GROUP BY referrer, utm_source, utm_medium, utm_campaign
                """,
                (resolved, since),
            ).fetchall()
            event_rows = self.conn.execute(
                """
                SELECT name, referrer, utm_source, utm_medium, utm_campaign, COUNT(*)
                FROM hits
                WHERE name != 'pageview' AND host = ? AND ts >= ?
                GROUP BY name, referrer, utm_source, utm_medium, utm_campaign
                """,
                (resolved, since),
            ).fetchall()
            landing_visit_rows = self.conn.execute(
                """
                SELECT CASE WHEN norm_path != '' THEN norm_path ELSE path END AS p,
                       COUNT(*)
                FROM hits
                WHERE name = 'pageview' AND host = ? AND ts >= ?
                  AND (utm_source != '' OR utm_medium != '' OR utm_campaign != ''
                       OR (referrer != '' AND referrer != ?))
                GROUP BY p
                """,
                (resolved, since, INTERNAL_REFERRER),
            ).fetchall()
            landing_event_rows = self.conn.execute(
                """
                SELECT landing, name, COUNT(*)
                FROM hits
                WHERE name IN ('signup_started', 'signup_completed', 'signup_failed')
                  AND landing != '' AND host = ? AND ts >= ?
                GROUP BY landing, name
                """,
                (resolved, since),
            ).fetchall()
        previous = self._previous_raw(resolved, now_ts, range_key)
        return {
            "pageviews": int(pageviews or 0),
            "uniques": int(uniques or 0),
            "series": series,
            "paths": paths,
            "referrers": referrers,
            "utm": utm,
            "events": events,
            "funnel": _build_funnel(visit_rows, event_rows),
            "landings": _build_landing_funnel(landing_visit_rows, landing_event_rows),
            "previous": previous,
            "alerts": alerts,
        }

    def _previous_raw(self, host, now_ts, range_key):
        if range_key == "7d":
            return self._previous_rollup_for_host(host, now_ts, 14, 7)
        since = now_ts - _range_seconds(range_key)
        prev_start = since - _range_seconds(range_key)
        with self._lock:
            row = self.conn.execute(
                """
                SELECT COUNT(*), COUNT(DISTINCT visitor_hash)
                FROM hits
                WHERE name = 'pageview' AND host = ? AND ts >= ? AND ts < ?
                """,
                (host, prev_start, since),
            ).fetchone()
        return {"pageviews": int(row[0] or 0), "uniques": int(row[1] or 0)}

    def _alerts_24h(self, host, now_ts):
        since = now_ts - 86400
        with self._lock:
            rows = dict(
                self.conn.execute(
                    """
                    SELECT name, COUNT(*)
                    FROM hits
                    WHERE host = ? AND ts >= ?
                      AND name IN ('signup_started', 'signup_completed', 'signup_failed')
                    GROUP BY name
                    """,
                    (host, since),
                ).fetchall()
            )
        failed = int(rows.get("signup_failed", 0) or 0)
        started = int(rows.get("signup_started", 0) or 0)
        completed = int(rows.get("signup_completed", 0) or 0)
        alerts = []
        if failed > 0:
            alerts.append({"rule": "signup_failed", "count": failed})
        if started > 0 and completed == 0:
            alerts.append({"rule": "signup_incomplete", "count": started})
        return alerts

    def _app_summary_rollup(self, host, now_ts, alerts=None, range_key="90d"):
        days = _range_days(range_key)
        start_day = _day_ago(now_ts, days)
        with self._lock:
            pageviews, uniques = self.conn.execute(
                """
                SELECT COALESCE(SUM(pageviews), 0), COALESCE(SUM(unique_visitors), 0)
                FROM daily_totals
                WHERE host = ? AND day >= ?
                """,
                (host, start_day),
            ).fetchone()
            series = [
                {"t": day, "pageviews": int(n)}
                for day, n in self.conn.execute(
                    """
                    SELECT day, pageviews
                    FROM daily_totals
                    WHERE host = ? AND day >= ?
                    ORDER BY day
                    """,
                    (host, start_day),
                )
            ]
            raw_paths = self.conn.execute(
                """
                SELECT path, SUM(pageviews)
                FROM daily_paths
                WHERE host = ? AND day >= ?
                GROUP BY path
                """,
                (host, start_day),
            ).fetchall()
            path_totals = {}
            for path, n in raw_paths:
                key = normalize_path_pattern(path)
                path_totals[key] = path_totals.get(key, 0) + int(n or 0)
            paths = [
                {"path": path, "pageviews": n}
                for path, n in sorted(
                    path_totals.items(), key=lambda kv: kv[1], reverse=True
                )[:20]
            ]
            referrers = [
                {"referrer": ref, "pageviews": int(n)}
                for ref, n in self.conn.execute(
                    """
                    SELECT referrer, SUM(pageviews)
                    FROM daily_referrers
                    WHERE host = ? AND day >= ?
                    GROUP BY referrer
                    ORDER BY SUM(pageviews) DESC
                    LIMIT 20
                    """,
                    (host, start_day),
                )
            ]
            utm = [
                _utm_json(source, medium, campaign, n)
                for source, medium, campaign, n in self.conn.execute(
                    """
                    SELECT utm_source, utm_medium, utm_campaign, SUM(pageviews)
                    FROM daily_utm
                    WHERE host = ? AND day >= ?
                    GROUP BY utm_source, utm_medium, utm_campaign
                    ORDER BY SUM(pageviews) DESC
                    LIMIT 20
                    """,
                    (host, start_day),
                )
            ]
            events = [
                {"name": name, "count": int(n)}
                for name, n in self.conn.execute(
                    """
                    SELECT name, SUM(count)
                    FROM daily_events
                    WHERE host = ? AND day >= ?
                    GROUP BY name
                    ORDER BY SUM(count) DESC, name
                    LIMIT 20
                    """,
                    (host, start_day),
                )
            ]
            visit_rows = self.conn.execute(
                """
                SELECT referrer, utm_source, utm_medium, utm_campaign, SUM(pageviews)
                FROM daily_attribution
                WHERE host = ? AND day >= ?
                GROUP BY referrer, utm_source, utm_medium, utm_campaign
                """,
                (host, start_day),
            ).fetchall()
            event_rows = self.conn.execute(
                """
                SELECT name, referrer, utm_source, utm_medium, utm_campaign, SUM(count)
                FROM daily_events
                WHERE host = ? AND day >= ?
                GROUP BY name, referrer, utm_source, utm_medium, utm_campaign
                """,
                (host, start_day),
            ).fetchall()
            landing_visit_rows = self.conn.execute(
                """
                SELECT landing, SUM(visits)
                FROM daily_landing_visits
                WHERE host = ? AND day >= ?
                GROUP BY landing
                """,
                (host, start_day),
            ).fetchall()
            landing_event_rows = self.conn.execute(
                """
                SELECT landing, name, SUM(count)
                FROM daily_landing_events
                WHERE host = ? AND day >= ?
                GROUP BY landing, name
                """,
                (host, start_day),
            ).fetchall()
        previous = self._previous_rollup_for_host(host, now_ts, days * 2, days)
        return {
            "pageviews": int(pageviews or 0),
            "uniques": int(uniques or 0),
            "series": series,
            "paths": paths,
            "referrers": referrers,
            "utm": utm,
            "events": events,
            "funnel": _build_funnel(visit_rows, event_rows),
            "landings": _build_landing_funnel(landing_visit_rows, landing_event_rows),
            "previous": previous,
            "alerts": alerts or [],
        }

    def _previous_rollup_for_host(self, host, now_ts, older_days, newer_days):
        start_day = _day_ago(now_ts, older_days)
        end_day = _day_ago(now_ts, newer_days)
        with self._lock:
            row = self.conn.execute(
                """
                SELECT COALESCE(SUM(pageviews), 0), COALESCE(SUM(unique_visitors), 0)
                FROM daily_totals
                WHERE host = ? AND day >= ? AND day < ?
                """,
                (host, start_day, end_day),
            ).fetchone()
        return {"pageviews": int(row[0] or 0), "uniques": int(row[1] or 0)}

    def rollup_and_prune(self, now_ts):
        now_ts = int(now_ts)
        with self._lock:
            self._rollup(now_ts)
            raw_cutoff = now_ts - RAW_DAYS * 86400
            self.conn.execute("DELETE FROM hits WHERE ts < ?", (raw_cutoff,))
            rollup_day = (
                datetime.fromtimestamp(now_ts, tz=timezone.utc)
                - timedelta(days=ROLLUP_DAYS)
            ).strftime("%Y-%m-%d")
            for table in (
                "daily_totals",
                "daily_paths",
                "daily_referrers",
                "daily_utm",
                "daily_attribution",
                "daily_events",
                "daily_landing_visits",
                "daily_landing_events",
            ):
                self.conn.execute(f"DELETE FROM {table} WHERE day < ?", (rollup_day,))
            self.conn.commit()
            self._trim_if_oversized()

    def close(self):
        if self.conn is not None:
            self.conn.close()
            self.conn = None

    def _fresh_day(self, now_ts):
        cutoff = datetime.fromtimestamp(
            now_ts - RAW_DAYS * 86400, tz=timezone.utc
        )
        return cutoff.strftime("%Y-%m-%d")

    def _rollup(self, now_ts):
        # Refresh only days fully inside the raw window (day > date(now-7d)).
        # Older days: insert-if-missing, never update (a split UTC day would
        # otherwise clobber 90d totals with the remaining partial raw count).
        fresh_after = self._fresh_day(now_ts)
        self.conn.execute(
            """
            INSERT INTO daily_totals (day, host, pageviews, unique_visitors)
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   COUNT(*),
                   COUNT(DISTINCT visitor_hash)
            FROM hits
            WHERE name = 'pageview'
            GROUP BY day, host
            ON CONFLICT(day, host) DO UPDATE SET
              pageviews = excluded.pageviews,
              unique_visitors = excluded.unique_visitors
            WHERE excluded.day > ?
            """,
            (fresh_after,),
        )
        self.conn.execute(
            """
            INSERT INTO daily_paths (day, host, path, pageviews)
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   CASE WHEN norm_path != '' THEN norm_path ELSE path END AS path,
                   COUNT(*)
            FROM hits
            WHERE name = 'pageview'
            GROUP BY day, host, path
            ON CONFLICT(day, host, path) DO UPDATE SET
              pageviews = excluded.pageviews
            WHERE excluded.day > ?
            """,
            (fresh_after,),
        )
        self.conn.execute(
            """
            INSERT INTO daily_referrers (day, host, referrer, pageviews)
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   referrer,
                   COUNT(*)
            FROM hits
            WHERE name = 'pageview'
            GROUP BY day, host, referrer
            ON CONFLICT(day, host, referrer) DO UPDATE SET
              pageviews = excluded.pageviews
            WHERE excluded.day > ?
            """,
            (fresh_after,),
        )
        self.conn.execute(
            """
            INSERT INTO daily_utm (
              day, host, utm_source, utm_medium, utm_campaign, pageviews
            )
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   utm_source,
                   utm_medium,
                   utm_campaign,
                   COUNT(*)
            FROM hits
            WHERE name = 'pageview'
            GROUP BY day, host, utm_source, utm_medium, utm_campaign
            ON CONFLICT(day, host, utm_source, utm_medium, utm_campaign) DO UPDATE SET
              pageviews = excluded.pageviews
            WHERE excluded.day > ?
            """,
            (fresh_after,),
        )
        self.conn.execute(
            """
            INSERT INTO daily_attribution (
              day, host, referrer, utm_source, utm_medium, utm_campaign, pageviews
            )
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   referrer,
                   utm_source,
                   utm_medium,
                   utm_campaign,
                   COUNT(*)
            FROM hits
            WHERE name = 'pageview'
            GROUP BY day, host, referrer, utm_source, utm_medium, utm_campaign
            ON CONFLICT(day, host, referrer, utm_source, utm_medium, utm_campaign)
            DO UPDATE SET pageviews = excluded.pageviews
            WHERE excluded.day > ?
            """,
            (fresh_after,),
        )
        self.conn.execute(
            """
            INSERT INTO daily_events (
              day, host, name, referrer, utm_source, utm_medium, utm_campaign, count
            )
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   name,
                   referrer,
                   utm_source,
                   utm_medium,
                   utm_campaign,
                   COUNT(*)
            FROM hits
            WHERE name != 'pageview'
            GROUP BY day, host, name, referrer, utm_source, utm_medium, utm_campaign
            ON CONFLICT(day, host, name, referrer, utm_source, utm_medium, utm_campaign)
            DO UPDATE SET count = excluded.count
            WHERE excluded.day > ?
            """,
            (fresh_after,),
        )
        self.conn.execute(
            """
            INSERT INTO daily_landing_visits (day, host, landing, visits)
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   CASE WHEN norm_path != '' THEN norm_path ELSE path END AS landing,
                   COUNT(*)
            FROM hits
            WHERE name = 'pageview'
              AND (utm_source != '' OR utm_medium != '' OR utm_campaign != ''
                   OR (referrer != '' AND referrer != ?))
            GROUP BY day, host, landing
            ON CONFLICT(day, host, landing) DO UPDATE SET
              visits = excluded.visits
            WHERE excluded.day > ?
            """,
            (INTERNAL_REFERRER, fresh_after),
        )
        self.conn.execute(
            """
            INSERT INTO daily_landing_events (day, host, landing, name, count)
            SELECT strftime('%Y-%m-%d', ts, 'unixepoch') AS day,
                   host,
                   landing,
                   name,
                   COUNT(*)
            FROM hits
            WHERE name IN ('signup_started', 'signup_completed', 'signup_failed')
              AND landing != ''
            GROUP BY day, host, landing, name
            ON CONFLICT(day, host, landing, name) DO UPDATE SET
              count = excluded.count
            WHERE excluded.day > ?
            """,
            (fresh_after,),
        )

    def _db_size(self):
        size = 0
        for suffix in ("", "-wal", "-shm"):
            path = self.path + suffix
            if os.path.exists(path):
                size += os.path.getsize(path)
        return size

    def _trim_if_oversized(self):
        if self._db_size() <= DB_MAX_BYTES:
            return
        while self._db_size() > DB_TARGET_BYTES:
            day = self.conn.execute(
                "SELECT MIN(strftime('%Y-%m-%d', ts, 'unixepoch')) FROM hits"
            ).fetchone()[0]
            if not day:
                break
            self.conn.execute(
                "DELETE FROM hits WHERE strftime('%Y-%m-%d', ts, 'unixepoch') = ?",
                (day,),
            )
            self.conn.commit()
            self.conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")


def _utm_json(source, medium, campaign, n):
    return {
        "source": source,
        "medium": medium,
        "campaign": campaign,
        "pageviews": int(n),
    }


def _build_funnel(visit_rows, event_rows):
    data = {}

    def row_for(key):
        row = data.get(key)
        if row is None:
            row = {
                "referrer": key[0],
                "source": key[1],
                "medium": key[2],
                "campaign": key[3],
                "visits": 0,
                "signup_started": 0,
                "signup_completed": 0,
                "signup_failed": 0,
            }
            data[key] = row
        return row

    for referrer, source, medium, campaign, n in visit_rows:
        key = (
            referrer or "",
            source or "",
            medium or "",
            campaign or "",
        )
        row_for(key)["visits"] += int(n or 0)
    for name, referrer, source, medium, campaign, n in event_rows:
        if name not in ("signup_started", "signup_completed", "signup_failed"):
            continue
        key = (
            referrer or "",
            source or "",
            medium or "",
            campaign or "",
        )
        row_for(key)[name] += int(n or 0)
    rows = [
        row
        for row in data.values()
        if row["visits"] > 0
        or row["signup_started"] > 0
        or row["signup_completed"] > 0
        or row["signup_failed"] > 0
    ]
    rows.sort(
        key=lambda row: (
            row["signup_completed"],
            row["signup_started"],
            row["visits"],
        ),
        reverse=True,
    )
    return rows[:20]


def _build_landing_funnel(visit_rows, event_rows):
    data = {}

    def row_for(landing):
        row = data.get(landing)
        if row is None:
            row = {
                "landing": landing,
                "visits": 0,
                "signup_started": 0,
                "signup_completed": 0,
                "signup_failed": 0,
            }
            data[landing] = row
        return row

    for landing, n in visit_rows:
        landing = landing or ""
        if not landing:
            continue
        row_for(landing)["visits"] += int(n or 0)
    for landing, name, n in event_rows:
        landing = landing or ""
        if not landing or name not in (
            "signup_started",
            "signup_completed",
            "signup_failed",
        ):
            continue
        row_for(landing)[name] += int(n or 0)
    rows = [
        row
        for row in data.values()
        if row["visits"] > 0
        or row["signup_started"] > 0
        or row["signup_completed"] > 0
        or row["signup_failed"] > 0
    ]
    rows.sort(
        key=lambda row: (
            row["signup_completed"],
            row["signup_started"],
            row["visits"],
            row["landing"],
        ),
        reverse=True,
    )
    return rows[:20]


def _range_days(range_key):
    if range_key == "7d":
        return 7
    if range_key == "28d":
        return 28
    if range_key == "90d":
        return 90
    return 1


def _range_seconds(range_key):
    return _range_days(range_key) * 86400


def _day_ago(now_ts, days):
    return (
        datetime.fromtimestamp(int(now_ts), tz=timezone.utc) - timedelta(days=days)
    ).strftime("%Y-%m-%d")


def _query_range(query):
    values = parse_qs(query).get("range") or ["24h"]
    key = values[0]
    if key not in ("24h", "7d", "28d", "90d"):
        return "24h"
    return key


def _query_limit(query, default=20, maximum=200):
    values = parse_qs(query).get("limit") or []
    if not values:
        return default
    try:
        limit = int(values[0])
    except (TypeError, ValueError):
        return default
    if limit < 1:
        return default
    return min(limit, maximum)


def load_hosts(path, previous=None):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        if isinstance(data, dict):
            return data
    except (OSError, TypeError, ValueError):
        pass
    if previous is not None:
        return previous
    return {}


class LimitedReader:
    """Read at most `remaining` bytes from a file-like, in chunks."""

    def __init__(self, fp, remaining):
        self._fp = fp
        self._remaining = max(0, int(remaining))

    def read(self, amt=-1):
        if self._remaining <= 0:
            return b""
        if amt is None or amt < 0:
            amt = self._remaining
        amt = min(int(amt), self._remaining)
        data = self._fp.read(amt)
        self._remaining -= len(data)
        return data


def split_upstream(upstream):
    raw = (upstream or "").strip()
    if not raw:
        return None
    if raw.startswith("http://") or raw.startswith("https://"):
        parsed = urlparse(raw)
        if not parsed.hostname:
            return None
        port = parsed.port or (443 if parsed.scheme == "https" else 80)
        return parsed.hostname, port
    if raw.startswith("["):
        end = raw.find("]")
        if end == -1:
            return None
        host = raw[1:end]
        rest = raw[end + 1 :]
        if rest.startswith(":") and rest[1:].isdigit():
            return host, int(rest[1:])
        return host, 80
    if ":" in raw:
        host, port_s = raw.rsplit(":", 1)
        if not port_s.isdigit():
            return None
        return host, int(port_s)
    return raw, 80


def load_salt(path):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except OSError:
        return b""


def default_db_path():
    env = os.environ.get("CLEAT_ANALYTICS_DB")
    if env:
        return env
    state = os.environ.get("STATE_DIRECTORY")
    if state:
        return os.path.join(state.split(":")[0], "analytics.db")
    return DEFAULT_DB


def _rollup_loop(store, stop_event):
    while not stop_event.wait(ROLLUP_INTERVAL):
        try:
            store.rollup_and_prune(now_ts=int(time.time()))
        except Exception as exc:
            sys.stderr.write(f"cleat-analytics rollup failed: {exc}\n")


class AnalyticsServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 64


class AnalyticsHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        return

    def _hosts(self):
        previous = getattr(self.server, "hosts", None)
        hosts = load_hosts(self.server.hosts_path, previous)
        self.server.hosts = hosts
        return hosts

    def _salt(self):
        salt = load_salt(self.server.salt_path)
        return salt or self.server.salt

    def _client_ip(self):
        xff = self.headers.get("X-Forwarded-For")
        if xff:
            return xff.split(",")[0].strip()
        return self.client_address[0]

    def _read_body(self, limit=MAX_BODY):
        length_hdr = self.headers.get("Content-Length")
        if length_hdr is None:
            data = self.rfile.read(limit + 1)
            if len(data) > limit:
                return None
            return data
        try:
            length = int(length_hdr)
        except ValueError:
            return None
        if length < 0:
            return None
        if length > limit:
            remaining = length
            while remaining > 0:
                chunk = self.rfile.read(min(remaining, 65536))
                if not chunk:
                    break
                remaining -= len(chunk)
            return None
        return self.rfile.read(length)

    def _send(self, status, body=b"", content_type="text/plain", extra=None):
        if not isinstance(body, (bytes, bytearray)):
            body = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if extra:
            for key, value in extra.items():
                self.send_header(key, value)
        self.end_headers()
        if status != 204 and self.command != "HEAD":
            self.wfile.write(body)

    def _send_204(self):
        self.send_response(204)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _send_json(self, payload):
        self._send(200, json.dumps(payload).encode(), "application/json")

    def _is_loopback_host(self):
        return canonical_host(self.headers.get("Host")) in ("127.0.0.1", "localhost")

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path
        if path == "/cleat/a.js":
            hosts = self._hosts()
            domain = cookie_domain_for(self.headers.get("Host"), hosts)
            self._send(
                200,
                script_js(domain),
                "application/javascript",
                extra={"Cache-Control": "public, max-age=3600"},
            )
            return
        loopback = self._is_loopback_host()
        if loopback and path == "/healthz":
            self._send(200, b"ok")
            return
        if loopback and path == "/v1/visited":
            try:
                hosts = self._hosts()
                payload = self.server.store.visited(
                    now_ts=int(time.time()),
                    range_key=_query_range(parsed.query),
                    hosts=hosts,
                    limit=_query_limit(parsed.query),
                )
                self._send_json(payload)
            except Exception:
                self._send_json([])
            return
        if loopback and path.startswith("/v1/apps/"):
            host = unquote(path[len("/v1/apps/") :])
            try:
                hosts = self._hosts()
                payload = self.server.store.app_summary(
                    host=host,
                    range_key=_query_range(parsed.query),
                    now_ts=int(time.time()),
                    hosts=hosts,
                )
                self._send_json(payload)
            except Exception:
                self._send_json(
                    {
                        "pageviews": 0,
                        "uniques": 0,
                        "series": [],
                        "paths": [],
                        "referrers": [],
                        "utm": [],
                        "events": [],
                        "funnel": [],
                        "landings": [],
                        "previous": {"pageviews": 0, "uniques": 0},
                        "alerts": [],
                    }
                )
            return
        self._proxy()

    def do_POST(self):
        parsed = urlparse(self.path)
        if parsed.path == "/cleat/a":
            try:
                body = self._read_body()
            except Exception:
                self._send_204()
                return
            try:
                if body is not None:
                    hosts = self._hosts()
                    salt = self._salt()
                    now = datetime.now(timezone.utc)
                    row = parse_event(
                        host=self.headers.get("Host"),
                        payload=body,
                        hosts=hosts,
                        salt=salt,
                        ip=self._client_ip(),
                        ua=self.headers.get("User-Agent") or "",
                        day=now.strftime("%Y-%m-%d"),
                    )
                    if row:
                        self.server.store.insert_hit(ts=int(now.timestamp()), **row)
            except Exception:
                pass
            self._send_204()
            return
        self._proxy()

    def do_HEAD(self):
        self._proxy()

    def do_PUT(self):
        self._proxy()

    def do_DELETE(self):
        self._proxy()

    def do_PATCH(self):
        self._proxy()

    def _proxy(self):
        hosts = self._hosts()
        resolved = resolve_host(self.headers.get("Host"), hosts)
        info = hosts.get(resolved) if resolved else None
        target = split_upstream((info or {}).get("upstream") if isinstance(info, dict) else "")
        if not target:
            self._send(502, b"")
            return
        host, port = target
        try:
            headers = {}
            for key, value in self.headers.items():
                # Upstream gzip (Phoenix Bandit, Next) hides </body> from
                # inject_html; ask the origin for identity and let Caddy's
                # encode gzip compress the injected page for the browser.
                if key.lower() in HOP_BY_HOP or key.lower() == "accept-encoding":
                    continue
                headers[key] = value
            body = self._proxy_request_body()
            if body is False:
                return
            conn = http.client.HTTPConnection(host, port, timeout=PROXY_TIMEOUT)
            try:
                conn.request(self.command, self.path, body=body, headers=headers)
                self._relay(conn.getresponse())
            finally:
                conn.close()
        except Exception:
            try:
                self._send(502, b"")
            except Exception:
                pass

    def _proxy_request_body(self):
        if self.command in METHODS_WITH_BODY:
            te = (self.headers.get("Transfer-Encoding") or "").lower()
            length_hdr = self.headers.get("Content-Length")
            if "chunked" in te or length_hdr in (None, ""):
                self.close_connection = True
                self._send(411, b"")
                return False
            try:
                length = int(length_hdr)
            except ValueError:
                self.close_connection = True
                self._send(502, b"")
                return False
            if length < 0:
                self.close_connection = True
                self._send(502, b"")
                return False
            return LimitedReader(self.rfile, length)
        length_hdr = self.headers.get("Content-Length")
        if length_hdr:
            try:
                return LimitedReader(self.rfile, int(length_hdr))
            except ValueError:
                return None
        return None

    def _relay(self, resp):
        content_type = (resp.getheader("Content-Type") or "").lower()
        filtered = [
            (key, value)
            for key, value in resp.getheaders()
            if key.lower() not in HOP_BY_HOP
        ]
        if content_type.startswith("text/html"):
            data = resp.read(HTML_MAX + 1)
            if len(data) <= HTML_MAX:
                data = inject_html(data)
                self.send_response(resp.status, resp.reason)
                for key, value in filtered:
                    if key.lower() == "content-length":
                        continue
                    self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(data)
                return
            self.send_response(resp.status, resp.reason)
            for key, value in filtered:
                if key.lower() == "content-length":
                    continue
                self.send_header(key, value)
            self.send_header("Connection", "close")
            self.close_connection = True
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(data)
                while True:
                    chunk = resp.read(65536)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            return
        self.send_response(resp.status, resp.reason)
        has_length = False
        for key, value in filtered:
            if key.lower() == "content-length":
                has_length = True
            self.send_header(key, value)
        if not has_length:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        if self.command == "HEAD":
            return
        while True:
            chunk = resp.read(65536)
            if not chunk:
                break
            self.wfile.write(chunk)


def make_httpd():
    port = int(os.environ.get("CLEAT_ANALYTICS_PORT") or DEFAULT_PORT)
    db_path = default_db_path()
    hosts_path = os.environ.get("CLEAT_ANALYTICS_HOSTS") or DEFAULT_HOSTS
    salt_path = os.environ.get("CLEAT_ANALYTICS_SALT") or DEFAULT_SALT
    salt = load_salt(salt_path)
    if not salt:
        raise SystemExit("cleat-analytics salt missing")
    parent = os.path.dirname(db_path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    store = Store(db_path)
    httpd = AnalyticsServer(("127.0.0.1", port), AnalyticsHandler)
    httpd.store = store
    httpd.hosts_path = hosts_path
    httpd.hosts = load_hosts(hosts_path)
    httpd.salt_path = salt_path
    httpd.salt = salt
    httpd.stop_event = threading.Event()
    httpd.rollup_thread = threading.Thread(
        target=_rollup_loop, args=(store, httpd.stop_event), daemon=True
    )
    httpd.rollup_thread.start()
    return httpd


def main():
    httpd = make_httpd()
    try:
        httpd.serve_forever()
    finally:
        stop = getattr(httpd, "stop_event", None)
        if stop is not None:
            stop.set()
        httpd.server_close()
        store = getattr(httpd, "store", None)
        if store is not None:
            store.close()


if __name__ == "__main__":
    main()


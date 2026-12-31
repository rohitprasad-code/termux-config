#!/usr/bin/env python3
"""HTTP API for the phone's hardware, through Termux:API.

Every request except GET /health and GET /camera needs:  Authorization: Bearer <token>
(GET requests may pass ?token=<token> instead, for browsers, <img> and VLC.)
Only endpoints listed in SENSORS_ALLOW are served (SMS is off unless you add it).

  GET  /                 list endpoints and which are enabled
  GET  /health           "ok" (no token; for uptime checks)
  GET  /battery          battery level, temperature, charging state
  GET  /location         ?provider=network|gps|passive
  GET  /photo            ?camera=0 (back) | 1 (front)  -> image/jpeg
  GET  /stream           live video from the IP Webcam app (SENSORS_STREAM_URL), as MJPEG
  GET  /camera           web page: live view, photos, torch, recent motion (asks for the token)
  GET  /motion           ?limit=24   names of the newest motion-alert photos, and which have a clip
  GET  /motion/photo     ?name=YYYY-MM-DD/HHMMSS.jpg  -> image/jpeg
  GET  /motion/clip      ?name=YYYY-MM-DD/HHMMSS.mp4  -> video/mp4
  POST /torch            {"on": true}
  POST /say              {"text": "hello"}
  POST /notify           {"title": "...", "text": "..."}
  POST /vibrate          {"ms": 500}
  GET  /sms              ?limit=10   (needs sms_read in SENSORS_ALLOW)
  POST /sms/send         {"to": "+15551234567", "text": "..."}   (needs sms_send)

POST bodies may be JSON or form-encoded; query parameters also work.
Settings come from the environment (set by `tx sensors start`).
"""
import hmac
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

TOKEN_FILE = os.environ.get("SENSORS_TOKEN_FILE", "")
ALLOW = set(os.environ.get("SENSORS_ALLOW", "").split())
TIMEOUT = int(os.environ.get("SENSORS_TIMEOUT", "30"))
BIND = os.environ.get("SENSORS_BIND", "0.0.0.0")
PORT = int(os.environ.get("SENSORS_PORT", "8765"))
STREAM_URL = os.environ.get("SENSORS_STREAM_URL", "http://127.0.0.1:8090/video")
MOTION_DIR = os.environ.get("MOTION_DIR") or os.path.expanduser("~/motion")
CAMERA_PAGE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "camera.html")

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "camera"))
import camlib  # noqa: E402  (shared camera lock with motion alerts and timelapse)


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def token():
    try:
        with open(TOKEN_FILE) as f:
            return f.read().strip()
    except OSError:
        return ""


def run(cmd, timeout=None):
    try:
        r = subprocess.run(cmd, capture_output=True, timeout=timeout or TIMEOUT)
    except FileNotFoundError:
        raise ApiError(501, f"{cmd[0]} not found: install the termux-api package and the Termux:API app")
    except subprocess.TimeoutExpired:
        raise ApiError(504, f"{cmd[0]} timed out (is the Termux:API app installed and allowed?)")
    if r.returncode != 0:
        raise ApiError(502, (r.stderr or r.stdout).decode(errors="replace").strip() or f"{cmd[0]} failed")
    return r.stdout


def run_json(cmd, timeout=None):
    out = run(cmd, timeout).decode(errors="replace").strip()
    try:
        return json.loads(out) if out else {}
    except ValueError:
        return {"output": out}


# ---------- parameter checks ----------
def p_int(params, key, default, lo, hi):
    v = params.get(key, default)
    try:
        v = int(v)
    except (TypeError, ValueError):
        raise ApiError(400, f"{key} must be a whole number")
    if not lo <= v <= hi:
        raise ApiError(400, f"{key} must be between {lo} and {hi}")
    return v


def p_text(params, key, limit):
    v = str(params.get(key, "")).strip()
    if not v:
        raise ApiError(400, f"{key} is required")
    if len(v) > limit:
        raise ApiError(400, f"{key} is longer than {limit} characters")
    return v


def p_bool(params, key):
    v = params.get(key)
    if isinstance(v, bool):
        return v
    if str(v).lower() in ("1", "true", "on", "yes"):
        return True
    if str(v).lower() in ("0", "false", "off", "no"):
        return False
    raise ApiError(400, f"{key} must be true or false")


# ---------- endpoints: (method, path) -> (permission, handler) ----------
def battery(p):
    return run_json(["termux-battery-status"])


def location(p):
    provider = p.get("provider", "network")
    if provider not in ("gps", "network", "passive"):
        raise ApiError(400, "provider must be gps, network or passive")
    return run_json(["termux-location", "-p", provider, "-r", "once"], timeout=max(TIMEOUT, 60))


def photo(p):
    camera = p_int(p, "camera", 0, 0, 9)
    fd, path = tempfile.mkstemp(suffix=".jpg")
    os.close(fd)
    try:
        try:
            camlib.capture(path, camera, timeout=TIMEOUT)
        except camlib.CameraError as e:
            raise ApiError(502, str(e))
        with open(path, "rb") as f:
            data = f.read()
    finally:
        if os.path.exists(path):
            os.unlink(path)
    if not data:
        raise ApiError(502, "camera returned no image (is the camera permission granted to Termux:API?)")
    return ("image/jpeg", data)


MOTION_DAY = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
MOTION_FILE = re.compile(r"[0-9]{6}\.jpg")


def motion_list(p):
    """Newest first. Names look like 2026-01-31/235959.jpg."""
    limit = p_int(p, "limit", 24, 1, 200)
    photos = []
    try:
        days = sorted(filter(MOTION_DAY.fullmatch, os.listdir(MOTION_DIR)), reverse=True)
    except OSError:
        days = []   # motion alerts never ran
    for day in days:
        try:
            files = sorted(filter(MOTION_FILE.fullmatch, os.listdir(os.path.join(MOTION_DIR, day))), reverse=True)
        except OSError:
            continue
        photos += [f"{day}/{f}" for f in files]
        if len(photos) >= limit:
            break
    photos = photos[:limit]
    clips = [n[:-4] + ".mp4" for n in photos]
    return {"photos": photos, "clips": [c for c in clips if os.path.exists(os.path.join(MOTION_DIR, c))]}


def motion_file(p, ext, ctype):
    day, _, name = str(p.get("name", "")).partition("/")
    if not (MOTION_DAY.fullmatch(day) and re.fullmatch(r"[0-9]{6}\." + ext, name)):   # also keeps ../ out
        raise ApiError(400, f"name must look like 2026-01-31/235959.{ext} (GET /motion lists them)")
    try:
        with open(os.path.join(MOTION_DIR, day, name), "rb") as f:
            return (ctype, f.read())
    except OSError:
        raise ApiError(404, "no such motion file")


def motion_photo(p):
    return motion_file(p, "jpg", "image/jpeg")


def motion_clip(p):
    return motion_file(p, "mp4", "video/mp4")


def torch(p):
    on = p_bool(p, "on")
    run(["termux-torch", "on" if on else "off"])
    return {"torch": "on" if on else "off"}


def say(p):
    text = p_text(p, "text", 500)
    run(["termux-tts-speak", text], timeout=max(TIMEOUT, 60))
    return {"said": text}


def notify(p):
    title = p_text(p, "title", 100)
    text = str(p.get("text", ""))[:500]
    run(["termux-notification", "--title", title, "--content", text])
    return {"notified": title}


def vibrate(p):
    ms = p_int(p, "ms", 500, 1, 5000)
    run(["termux-vibrate", "-d", str(ms), "-f"])
    return {"vibrated_ms": ms}


def sms_list(p):
    limit = p_int(p, "limit", 10, 1, 100)
    return run_json(["termux-sms-list", "-l", str(limit)])


PHONE_RE = re.compile(r"^\+?[0-9][0-9 ()-]{2,19}$")


def sms_send(p):
    to = p_text(p, "to", 25)
    if not PHONE_RE.match(to):
        raise ApiError(400, "to must be a phone number like +15551234567")
    text = p_text(p, "text", 1000)
    run(["termux-sms-send", "-n", to, text])
    return {"sent_to": to, "length": len(text)}


ROUTES = {
    ("GET", "/battery"): ("battery", battery),
    ("GET", "/location"): ("location", location),
    ("GET", "/photo"): ("photo", photo),
    ("GET", "/stream"): ("stream", None),   # handled in Handler.stream
    ("GET", "/motion"): ("motion", motion_list),
    ("GET", "/motion/photo"): ("motion", motion_photo),
    ("GET", "/motion/clip"): ("motion", motion_clip),
    ("POST", "/torch"): ("torch", torch),
    ("POST", "/say"): ("say", say),
    ("POST", "/notify"): ("notify", notify),
    ("POST", "/vibrate"): ("vibrate", vibrate),
    ("GET", "/sms"): ("sms_read", sms_list),
    ("POST", "/sms/send"): ("sms_send", sms_send),
}


PAGE_HEADERS = (
    ("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
                                "img-src 'self' blob:; media-src blob:; connect-src 'self'; form-action 'none'; "
                                "base-uri 'none'; frame-ancestors 'none'"),
    ("Referrer-Policy", "no-referrer"),
)


class Handler(BaseHTTPRequestHandler):
    server_version = "tx-sensors"
    timeout = 30   # drop connections that go quiet, so they can't pile up

    def log_message(self, fmt, *args):  # to the service log, without query strings
        sys.stderr.write("%s %s %s\n" % (self.command, urlparse(self.path).path, args[1] if len(args) > 1 else ""))

    def send(self, status, body, ctype="application/json", headers=()):
        if not isinstance(body, bytes):
            body = (json.dumps(body, indent=2) + "\n").encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def authorized(self, query=""):
        expected = token()
        given = self.headers.get("Authorization", "")
        if given.startswith("Bearer "):
            given = given[7:].strip()
        elif self.command == "GET":
            given = parse_qs(query).get("token", [""])[-1]
        return bool(expected) and hmac.compare_digest(given.encode(), expected.encode())

    def params(self, query):
        p = {k: v[-1] for k, v in parse_qs(query).items()}
        if self.command == "POST":
            n = int(self.headers.get("Content-Length") or 0)
            if n > 64 * 1024:
                raise ApiError(413, "request body too large")
            raw = self.rfile.read(n) if n else b""
            if raw:
                ctype = self.headers.get("Content-Type", "")
                if "json" in ctype or raw.lstrip()[:1] in (b"{",):
                    try:
                        body = json.loads(raw)
                    except ValueError:
                        raise ApiError(400, "body is not valid JSON")
                    if not isinstance(body, dict):
                        raise ApiError(400, "JSON body must be an object")
                    p.update(body)
                else:
                    p.update({k: v[-1] for k, v in parse_qs(raw.decode(errors="replace")).items()})
        return p

    def handle_any(self):
        url = urlparse(self.path)
        path = url.path.rstrip("/") or "/"
        try:
            if path == "/health" and self.command == "GET":
                return self.send(200, b"ok\n", "text/plain")
            if path == "/camera" and self.command == "GET":
                # Just the page: it holds no data and asks for the token itself
                with open(CAMERA_PAGE, "rb") as f:
                    return self.send(200, f.read(), "text/html; charset=utf-8", PAGE_HEADERS)
            if not self.authorized(url.query):
                time.sleep(1)  # slow down token guessing
                raise ApiError(401, "missing or wrong token (Authorization: Bearer <token>)")
            if path == "/" and self.command == "GET":
                return self.send(200, {
                    "endpoints": {f"{m} {p}": ("enabled" if perm in ALLOW else f"disabled (add {perm} to SENSORS_ALLOW)")
                                  for (m, p), (perm, _) in ROUTES.items()}})
            route = ROUTES.get((self.command, path))
            if route is None:
                if any(p == path for (_, p) in ROUTES):
                    raise ApiError(405, f"{self.command} not supported on {path}")
                raise ApiError(404, f"no endpoint {path}; GET / lists them")
            perm, fn = route
            if perm not in ALLOW:
                raise ApiError(403, f"{path} is disabled; add {perm} to SENSORS_ALLOW and run: tx sensors restart")
            if fn is None:
                return self.stream()
            result = fn(self.params(url.query))
            if isinstance(result, tuple):
                return self.send(200, result[1], result[0])
            return self.send(200, result)
        except ApiError as e:
            return self.send(e.status, {"error": str(e)})
        except Exception as e:  # never crash the server on one bad request
            return self.send(500, {"error": f"{type(e).__name__}: {e}"})

    def stream(self):
        """Relays the IP Webcam app's MJPEG stream, so it's only reachable with the token."""
        try:
            upstream = camlib.open_stream(STREAM_URL)
        except (urllib.error.URLError, OSError, ValueError) as e:
            if getattr(e, "code", 0) == 401:
                raise ApiError(502, "the camera app refused the login. Set SENSORS_STREAM_URL to "
                                    "http://user:password@127.0.0.1:8090/video and run: tx sensors restart")
            raise ApiError(502, "no video at %s (%s). Start the IP Webcam app's server on port 8090, "
                                "or set SENSORS_STREAM_URL" % (camlib.split_login(STREAM_URL)[0], getattr(e, "reason", e)))
        with upstream:
            self.send_response(200)
            self.send_header("Content-Type", upstream.headers.get("Content-Type", "multipart/x-mixed-replace"))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                while True:
                    chunk = upstream.read(64 * 1024)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass  # viewer closed the stream

    do_GET = handle_any
    do_POST = handle_any


def main():
    if not token():
        sys.exit(f"No token in {TOKEN_FILE!r}. Run: tx sensors start")
    srv = ThreadingHTTPServer((BIND, PORT), Handler)
    sys.stderr.write(f"tx-sensors on {BIND}:{PORT}, enabled: {' '.join(sorted(ALLOW)) or 'nothing'}\n")
    srv.serve_forever()


if __name__ == "__main__":
    main()

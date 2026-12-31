"""Shared camera helpers for the sensors API, motion alerts and timelapse.

Only one program can use the camera at a time, so every capture takes a file
lock: a timelapse and motion alerts can run together and simply take turns.
"""
import fcntl
import os
import subprocess
import time
import urllib.request
from urllib.parse import unquote, urlsplit, urlunsplit

STATE_DIR = os.environ.get("STATE_DIR") or os.path.join(
    os.environ.get("TMPDIR") or os.environ.get("PREFIX", "") + "/tmp", "termux-config")
LOCK_PATH = os.path.join(STATE_DIR, "camera.lock")


class CameraError(Exception):
    pass


def capture(path, camera=0, timeout=30, lock_wait=60):
    """Takes a photo with termux-camera-photo into path. Raises CameraError."""
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(LOCK_PATH, "w") as lock:
        deadline = time.time() + lock_wait
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.time() > deadline:
                    raise CameraError("camera busy (another capture is running)")
                time.sleep(0.3)
        try:
            r = subprocess.run(["termux-camera-photo", "-c", str(camera), path],
                               capture_output=True, timeout=timeout)
        except FileNotFoundError:
            raise CameraError("termux-camera-photo not found: install termux-api and the Termux:API app")
        except subprocess.TimeoutExpired:
            raise CameraError("camera timed out (is the Termux:API app installed and allowed?)")
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)
    if r.returncode != 0:
        raise CameraError((r.stderr or r.stdout).decode(errors="replace").strip() or "camera failed")
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        raise CameraError("camera returned no image (camera permission for Termux:API?)")
    return path


def split_login(url):
    """http://user:pass@host/x -> (http://host/x, user, pass); user is None without a login."""
    parts = urlsplit(url)
    if "@" not in parts.netloc:
        return url, None, None
    login, _, host = parts.netloc.rpartition("@")
    user, _, password = login.partition(":")
    return urlunsplit(parts._replace(netloc=host)), unquote(user), unquote(password)


def open_stream(url, timeout=10):
    """Opens the camera app's video, signing in when the URL has a login."""
    url, user, password = split_login(url)
    if user is None:
        return urllib.request.urlopen(url, timeout=timeout)
    logins = urllib.request.HTTPPasswordMgrWithDefaultRealm()
    logins.add_password(None, url, user, password)
    return urllib.request.build_opener(urllib.request.HTTPBasicAuthHandler(logins),
                                       urllib.request.HTTPDigestAuthHandler(logins)).open(url, timeout=timeout)


def difference(a, b, size=(64, 48)):
    """Percent of pixels that changed noticeably between two images (0-100),
    given as paths or open files.

    Both are shrunk and blurred to grey thumbnails first, so sensor noise and
    small JPEG differences don't count; a pixel counts as changed when its
    brightness moved by more than 25 of 255.
    """
    from PIL import Image, ImageFilter  # python-pillow; imported here so other features work without it

    def thumb(p):
        with Image.open(p) as im:
            return im.convert("L").resize(size).filter(ImageFilter.GaussianBlur(1))

    ta, tb = thumb(a), thumb(b)
    pa, pb = ta.getdata(), tb.getdata()
    changed = sum(1 for x, y in zip(pa, pb) if abs(x - y) > 25)
    return 100.0 * changed / (size[0] * size[1])

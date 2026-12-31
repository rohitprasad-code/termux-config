#!/usr/bin/env python3
"""Motion alerts: takes a photo every MOTION_INTERVAL seconds, compares it with
the previous one, and when enough of the picture changed it saves the photo,
shows a phone notification with it, and (optionally) posts it to MOTION_WEBHOOK.

Run by `tx motion start` as a service. Settings come from the environment:
  MOTION_INTERVAL   seconds between photos (default 10)
  MOTION_THRESHOLD  percent of the picture that must change (default 3)
  MOTION_CAMERA     0 = back, 1 = front
  MOTION_COOLDOWN   minimum seconds between alerts (default 60)
  MOTION_DIR        where alert photos are saved (by day)
  MOTION_KEEP_DAYS  days of photos to keep (default 7)
  MOTION_WEBHOOK    URL that gets the photo as a POST (works with ntfy.sh topics)
  MOTION_MAX_MB     delete the oldest photos and clips above this size (default 2000)
  MOTION_ROUNDS     stop after this many photos (tests; default: run forever)

With MOTION_VIDEO=on it watches the IP Webcam app's live video instead, and saves
a clip of each movement next to its photo (see motionvideo.py):
  SENSORS_STREAM_URL  the video
  MOTION_CLIP_BEFORE  seconds kept from before the movement (default 3)
  MOTION_CLIP_AFTER   stop after this many seconds without movement (default 5)
  MOTION_CLIP_MAX     longest clip in seconds; a new one starts after it (default 60)
In this mode MOTION_COOLDOWN limits alerts, not recording.
"""
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.request
from datetime import datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import camlib  # noqa: E402
import motionvideo  # noqa: E402

E = os.environ.get
INTERVAL = float(E("MOTION_INTERVAL", "10"))
THRESHOLD = float(E("MOTION_THRESHOLD", "3"))
CAMERA = int(E("MOTION_CAMERA", "0"))
COOLDOWN = float(E("MOTION_COOLDOWN", "60"))
OUT = E("MOTION_DIR") or os.path.expanduser("~/motion")
KEEP_DAYS = int(E("MOTION_KEEP_DAYS", "7"))
WEBHOOK = E("MOTION_WEBHOOK", "")
ROUNDS = int(E("MOTION_ROUNDS", "0"))
MAX_MB = float(E("MOTION_MAX_MB", "2000"))
VIDEO = E("MOTION_VIDEO", "off").lower() in ("on", "1", "true", "yes")
STREAM_URL = E("SENSORS_STREAM_URL", "http://127.0.0.1:8090/video")
CLIP_BEFORE = float(E("MOTION_CLIP_BEFORE", "3"))
CLIP_AFTER = float(E("MOTION_CLIP_AFTER", "5"))
CLIP_MAX = float(E("MOTION_CLIP_MAX", "60"))
WORK = os.path.join(OUT, ".work")


def log(msg):
    print(datetime.now().strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


def notify(photo, pct):
    try:
        subprocess.run(["termux-notification", "--id", "tx-motion", "--title", "Motion detected",
                        "--content", "%.1f%% of the picture changed at %s" % (pct, datetime.now().strftime("%H:%M:%S")),
                        "--image-path", photo, "--priority", "high"],
                       capture_output=True, timeout=15)
    except (OSError, subprocess.TimeoutExpired):
        pass


def post(photo, pct):
    if not WEBHOOK:
        return
    try:
        with open(photo, "rb") as f:
            req = urllib.request.Request(WEBHOOK, data=f.read(), method="POST", headers={
                "Content-Type": "image/jpeg",
                "Title": "Motion detected",                 # ntfy.sh uses these headers
                "Filename": os.path.basename(photo),
                "Message": "%.1f%% of the picture changed" % pct,
                "Tags": "camera"})
        urllib.request.urlopen(req, timeout=20).read()
    except Exception as e:  # an unreachable webhook mustn't stop the camera
        log("webhook failed: %s" % e)


def prune():
    cutoff = (datetime.now() - timedelta(days=KEEP_DAYS)).strftime("%Y-%m-%d")
    for d in os.listdir(OUT):
        if len(d) == 10 and d[4] == "-" and d < cutoff:
            shutil.rmtree(os.path.join(OUT, d), ignore_errors=True)
    # Then the oldest files until the rest fits; only names this program makes
    files = []
    for d in filter(re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}").fullmatch, os.listdir(OUT)):
        for f in filter(re.compile(r"[0-9]{6}\.(jpg|mp4)").fullmatch, os.listdir(os.path.join(OUT, d))):
            files.append(os.path.join(OUT, d, f))
    files.sort()
    sizes = [os.path.getsize(f) for f in files]
    total = sum(sizes)
    for f, size in zip(files, sizes):
        if total <= MAX_MB * 1e6:
            break
        os.unlink(f)
        total -= size


def new_path(ext):
    now = datetime.now()
    day = os.path.join(OUT, now.strftime("%Y-%m-%d"))
    os.makedirs(day, exist_ok=True)
    return os.path.join(day, now.strftime("%H%M%S") + ext)


def video_main():
    for f in os.listdir(WORK):
        os.unlink(os.path.join(WORK, f))   # unfinished clips from a crash
    state = {"alert": 0.0, "prune": 0.0}

    def alert(photo, pct):
        notify(photo, pct)
        post(photo, pct)

    def on_start(jpeg, pct):
        photo = new_path(".jpg")
        with open(photo, "wb") as f:
            f.write(jpeg)
        log("motion: %.1f%% changed -> %s, recording" % (pct, photo))
        if time.time() - state["alert"] >= COOLDOWN:
            state["alert"] = time.time()
            threading.Thread(target=alert, args=(photo, pct), daemon=not ROUNDS).start()
        return photo[:-4] + ".mp4"

    def tick():
        state["ok"] = True
        if time.time() - state["prune"] > 600:
            state["prune"] = time.time()
            prune()

    # `sv stop` sends TERM: leave normally, so the clip being recorded is saved
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    encoder = motionvideo.Encoder(log)
    recorder = motionvideo.Recorder(WORK, THRESHOLD, CLIP_BEFORE, CLIP_AFTER, CLIP_MAX, on_start, encoder, log)
    errors = rounds = 0
    log("watching the live video, recording above %g%% changed" % THRESHOLD)
    try:
        while True:
            state["ok"] = False
            try:
                motionvideo.watch(STREAM_URL, recorder, tick)
                reason = "it ended"
            except ImportError:
                sys.exit("Pillow is missing. On the phone: pkg install python-pillow")
            except (OSError, ValueError) as e:
                reason = str(getattr(e, "reason", e))
            errors = 1 if state["ok"] else errors + 1
            rounds += 1
            if ROUNDS and rounds >= ROUNDS:
                return
            wait = min(60, 5 * 2 ** min(errors - 1, 4))
            log("video error: %s (%s); is IP Webcam's server on? Trying again in %ds" % (reason, camlib.split_login(STREAM_URL)[0], wait))
            time.sleep(wait)
    finally:
        recorder.finish()
        encoder.jobs.join()


def main():
    os.makedirs(WORK, exist_ok=True)
    if VIDEO:
        return video_main()
    prev, cur = os.path.join(WORK, "prev.jpg"), os.path.join(WORK, "cur.jpg")
    if os.path.exists(prev):
        os.unlink(prev)  # a stale picture from a previous run isn't a fair comparison
    last_alert, last_prune, errors, rounds = 0.0, 0.0, 0, 0
    log("watching camera %d every %gs, alert above %g%% changed" % (CAMERA, INTERVAL, THRESHOLD))
    while True:
        started = time.time()
        try:
            camlib.capture(cur, CAMERA)
            errors = 0
            if os.path.exists(prev):
                pct = camlib.difference(prev, cur)
                if pct >= THRESHOLD and time.time() - last_alert >= COOLDOWN:
                    saved = new_path(".jpg")
                    shutil.copyfile(cur, saved)
                    log("motion: %.1f%% changed -> %s" % (pct, saved))
                    notify(saved, pct)
                    post(saved, pct)
                    last_alert = time.time()
            os.replace(cur, prev)
        except camlib.CameraError as e:
            errors += 1
            log("camera error: %s" % e)
        except ImportError:
            sys.exit("Pillow is missing. On the phone: pkg install python-pillow")
        rounds += 1
        if ROUNDS and rounds >= ROUNDS:
            return
        if time.time() - last_prune > 3600:
            prune()
            last_prune = time.time()
        # back off while the camera keeps failing (up to 5 minutes)
        wait = INTERVAL if errors == 0 else min(300, INTERVAL * (2 ** min(errors, 5)))
        time.sleep(max(0, wait - (time.time() - started)))


if __name__ == "__main__":
    main()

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
  MOTION_ROUNDS     stop after this many photos (tests; default: run forever)
"""
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import camlib  # noqa: E402

E = os.environ.get
INTERVAL = float(E("MOTION_INTERVAL", "10"))
THRESHOLD = float(E("MOTION_THRESHOLD", "3"))
CAMERA = int(E("MOTION_CAMERA", "0"))
COOLDOWN = float(E("MOTION_COOLDOWN", "60"))
OUT = E("MOTION_DIR") or os.path.expanduser("~/motion")
KEEP_DAYS = int(E("MOTION_KEEP_DAYS", "7"))
WEBHOOK = E("MOTION_WEBHOOK", "")
ROUNDS = int(E("MOTION_ROUNDS", "0"))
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


def main():
    os.makedirs(WORK, exist_ok=True)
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
                    now = datetime.now()
                    day = os.path.join(OUT, now.strftime("%Y-%m-%d"))
                    os.makedirs(day, exist_ok=True)
                    saved = os.path.join(day, now.strftime("%H%M%S") + ".jpg")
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

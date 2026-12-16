#!/usr/bin/env python3
"""Takes a photo every <interval> seconds into <dir>/frames/00001.jpg, ...
until <duration> seconds have passed (0 = until stopped). Resumes numbering if
the folder already has frames. Usage: timelapse.py <dir> <interval> <duration> <camera>
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import camlib  # noqa: E402


def main():
    out, interval, duration, camera = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), int(sys.argv[4])
    frames = os.path.join(out, "frames")
    os.makedirs(frames, exist_ok=True)
    n = len([f for f in os.listdir(frames) if f.endswith(".jpg")])
    end = time.time() + duration if duration > 0 else None
    print("timelapse: every %gs, camera %d, %s" % (interval, camera,
          "for %gs" % duration if end else "until stopped"), flush=True)
    while end is None or time.time() < end:
        started = time.time()
        try:
            camlib.capture(os.path.join(frames, "%05d.jpg" % (n + 1)), camera)
            n += 1
        except camlib.CameraError as e:
            print("camera error:", e, flush=True)
        time.sleep(max(0, interval - (time.time() - started)))
    print("timelapse: done, %d frames" % n, flush=True)


if __name__ == "__main__":
    main()

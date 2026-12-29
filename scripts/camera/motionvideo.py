"""Record on motion (`tx motion start --video`): watches the live video from the
IP Webcam app and saves an MP4 clip of each movement, starting a few seconds
before it. Used by motion.py.

The camera app holds the camera all the time in this mode, so frames come from
its stream (SENSORS_STREAM_URL) and never from termux-camera-photo.
"""
import collections
import io
import os
import queue
import re
import subprocess
import threading
import time
import urllib.request

import camlib

CHECK_EVERY = 0.5   # seconds between comparisons
MAX_FRAME = 20 * 1024 * 1024
LENGTH = re.compile(rb"content-length:\s*(\d+)", re.I)


def frames(stream):
    """Yields each JPEG of an MJPEG (multipart/x-mixed-replace) stream."""
    while True:
        size, header = None, False
        while True:                      # boundary and part headers, up to the blank line
            line = stream.readline(1024)
            if not line:
                return
            if line.strip():
                header = True
                m = LENGTH.match(line)
                if m:
                    size = int(m.group(1))
            elif header:
                break
        if size is None or not 0 < size <= MAX_FRAME:
            raise ValueError("not a video stream this can read (frames have no Content-Length)")
        data = stream.read(size)
        if len(data) < size:
            return
        yield data


class Encoder(threading.Thread):
    """Turns recorded frames into MP4s one at a time, without holding up the stream."""

    def __init__(self, log):
        super().__init__(daemon=True)
        self.jobs, self.log = queue.Queue(), log
        self.start()

    def run(self):
        while True:
            raw, fps, out, seconds = self.jobs.get()
            try:
                self.encode(raw, fps, out)
                self.log("clip: %.0fs -> %s" % (seconds, out))
            except (OSError, subprocess.SubprocessError) as e:
                detail = (getattr(e, "stderr", None) or b"").decode(errors="replace").strip().splitlines()
                self.log("clip error: %s" % (detail[-1] if detail else e))
            finally:
                if os.path.exists(raw):
                    os.unlink(raw)
                self.jobs.task_done()

    @staticmethod
    def encode(raw, fps, out):
        part = raw + ".mp4"              # moved into place when complete
        try:
            subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-f", "mjpeg", "-framerate", "%.3f" % fps,
                            "-i", raw, "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-c:v", "libx264",
                            "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", part],
                           check=True, capture_output=True, timeout=900)
            os.replace(part, out)
        finally:
            if os.path.exists(part):
                os.unlink(part)


class Recorder:
    def __init__(self, work, threshold, before, after, longest, on_start, encoder, log):
        self.work, self.threshold = work, threshold
        self.before, self.after, self.longest = before, after, longest
        self.on_start, self.encoder, self.log = on_start, encoder, log
        self.recent = collections.deque()   # (time, jpeg) of the last `before` seconds
        self.base, self.checked = None, 0.0
        self.file = None

    def add(self, jpeg, now):
        if self.file:
            self.write(jpeg, now)
        else:
            self.recent.append((now, jpeg))
            while now - self.recent[0][0] > self.before:
                self.recent.popleft()
        if now - self.checked >= CHECK_EVERY:
            pct = camlib.difference(io.BytesIO(self.base), io.BytesIO(jpeg)) if self.base else 0
            self.base, self.checked = jpeg, now
            if pct >= self.threshold:
                self.moved = now
                if not self.file:
                    self.begin(jpeg, pct)
        if self.file and (now - self.moved >= self.after or now - self.first >= self.longest):
            self.finish()

    def begin(self, jpeg, pct):
        self.out = self.on_start(jpeg, pct)
        self.raw = os.path.join(self.work, os.path.basename(self.out) + ".mjpeg")
        self.file, self.count = open(self.raw, "wb"), 0
        self.first = self.recent[0][0]
        for t, f in self.recent:
            self.write(f, t)
        self.recent.clear()

    def write(self, jpeg, t):
        self.file.write(jpeg)
        self.count, self.last = self.count + 1, t

    def finish(self):
        if not self.file:
            return
        self.file.close()
        self.file = None
        seconds = self.last - self.first
        # The real frame rate, so the clip plays at normal speed
        fps = min(60, max(1, (self.count - 1) / seconds)) if seconds > 0 else 1
        self.encoder.jobs.put((self.raw, fps, self.out, seconds))


def watch(url, recorder, tick):
    """Feeds the stream to the recorder until it ends or fails."""
    try:
        with urllib.request.urlopen(url, timeout=10) as stream:
            for jpeg in frames(stream):
                try:
                    recorder.add(jpeg, time.monotonic())
                except (SyntaxError, ValueError) as e:   # Pillow: one damaged frame
                    recorder.log("skipped a bad frame: %s" % e)
                except OSError as e:
                    if e.errno:                          # a real one, like a full disk
                        raise
                    recorder.log("skipped a bad frame: %s" % e)
                tick()
    finally:
        recorder.finish()
        recorder.base = None
        recorder.recent.clear()

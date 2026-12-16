#!/usr/bin/env python3
"""Builds the public status page (index.html + status.json) from the watchdog's
uptime history. Shows app names and up/down only: no ports, commands or IPs.

Usage: build.py <output index.html>
Reads: UPTIME_DIR, APPS_DIR, STATUS_APP, STATUS_TITLE, STATUS_DAYS, STATUS_APPS,
       WATCHDOG_INTERVAL from the environment.
"""
import html
import json
import os
import sys
import time
from datetime import datetime, timezone

UPTIME_DIR = os.environ.get("UPTIME_DIR", os.path.expanduser("~/.local/share/termux-config/uptime"))
APPS_DIR = os.environ.get("APPS_DIR", os.path.expanduser("~/apps"))
SELF = os.environ.get("STATUS_APP", "status")
TITLE = os.environ.get("STATUS_TITLE", "") or "Status"
DAYS = max(1, min(90, int(os.environ.get("STATUS_DAYS", "30") or 30)))
ONLY = os.environ.get("STATUS_APPS", "").split()
INTERVAL = int(os.environ.get("WATCHDOG_INTERVAL", "60") or 60)
NOW = int(os.environ.get("STATUS_NOW", "0")) or int(time.time())


def apps():
    names = ONLY or sorted(
        d for d in os.listdir(APPS_DIR)
        if os.path.isfile(os.path.join(APPS_DIR, d, ".tx-app"))) if os.path.isdir(APPS_DIR) else ONLY
    return [n for n in names if n != SELF]


def history(name):
    rows = []
    try:
        with open(os.path.join(UPTIME_DIR, name + ".log")) as f:
            for line in f:
                parts = line.split()
                if len(parts) == 2 and parts[0].isdigit() and parts[1] in ("up", "down"):
                    rows.append((int(parts[0]), parts[1] == "up"))
    except OSError:
        pass
    return rows


def day_start(ts):
    d = datetime.fromtimestamp(ts, timezone.utc)
    return int(datetime(d.year, d.month, d.day, tzinfo=timezone.utc).timestamp())


def summarize(name):
    rows = history(name)
    today = day_start(NOW)
    first_day = today - (DAYS - 1) * 86400
    days = []
    for i in range(DAYS):
        start = first_day + i * 86400
        checks = [up for ts, up in rows if start <= ts < start + 86400]
        pct = round(100.0 * sum(checks) / len(checks), 2) if checks else None
        days.append({"date": datetime.fromtimestamp(start, timezone.utc).strftime("%Y-%m-%d"),
                     "uptime": pct, "checks": len(checks)})
    recent = [up for ts, up in rows if ts >= first_day]
    total = round(100.0 * sum(recent) / len(recent), 2) if recent else None
    if not rows:
        state = "unknown"
    elif NOW - rows[-1][0] > INTERVAL * 5:
        state = "unknown"            # watchdog hasn't checked for a while
    else:
        state = "up" if rows[-1][1] else "down"
    return {"name": name, "state": state, "uptime": total, "days": days,
            "last_check": rows[-1][0] if rows else None}


def color(pct):
    if pct is None:
        return "none"
    if pct >= 99.5:
        return "good"
    if pct >= 95:
        return "warn"
    return "bad"


def render(data):
    states = [a["state"] for a in data["apps"]]
    if not states:
        banner, cls = "No apps yet", "none"
    elif all(s == "up" for s in states):
        banner, cls = "All systems operational", "good"
    elif all(s == "down" for s in states):
        banner, cls = "Major outage", "bad"
    elif any(s == "down" for s in states):
        banner, cls = "Partial outage", "warn"
    else:
        banner, cls = "Status unknown", "none"

    rows = []
    for a in data["apps"]:
        bars = "".join(
            '<i class="%s" title="%s: %s"></i>' % (
                color(d["uptime"]), d["date"],
                "no data" if d["uptime"] is None else "%g%% up" % d["uptime"])
            for d in a["days"])
        label = {"up": "Operational", "down": "Down", "unknown": "Unknown"}[a["state"]]
        pct = "—" if a["uptime"] is None else "%g%%" % a["uptime"]
        rows.append(
            '<section><div class="row"><h2>%s</h2><span class="pill %s">%s</span></div>'
            '<div class="bars">%s</div>'
            '<div class="meta"><span>%d days ago</span><span>%s uptime</span><span>Today</span></div></section>'
            % (html.escape(a["name"]), a["state"], label, bars, DAYS, pct))

    updated = datetime.fromtimestamp(NOW, timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    return """<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="60">
<title>%(title)s</title>
<style>
:root{--bg:#f7f7f8;--card:#fff;--fg:#18181b;--mute:#71717a;--line:#e4e4e7;
--good:#16a34a;--warn:#d97706;--bad:#dc2626;--none:#d4d4d8}
@media (prefers-color-scheme:dark){:root{--bg:#0b0b0d;--card:#151518;--fg:#f4f4f5;--mute:#a1a1aa;--line:#27272a;--none:#3f3f46}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);
font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
main{max-width:760px;margin:0 auto;padding:48px 20px}
h1{font-size:26px;margin:0 0 24px}
.banner{padding:16px 20px;border-radius:12px;color:#fff;font-weight:600;margin-bottom:28px}
.banner.good{background:var(--good)}.banner.warn{background:var(--warn)}.banner.bad{background:var(--bad)}
.banner.none{background:var(--none);color:var(--fg)}
section{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:18px 20px;margin-bottom:14px}
.row{display:flex;justify-content:space-between;align-items:center;margin-bottom:12px}
h2{font-size:16px;margin:0}
.pill{font-size:13px;font-weight:600}.pill.up{color:var(--good)}.pill.down{color:var(--bad)}.pill.unknown{color:var(--mute)}
.bars{display:flex;gap:2px;height:34px}.bars i{flex:1;border-radius:3px;background:var(--none)}
.bars i.good{background:var(--good)}.bars i.warn{background:var(--warn)}.bars i.bad{background:var(--bad)}
.meta{display:flex;justify-content:space-between;color:var(--mute);font-size:12px;margin-top:8px}
footer{color:var(--mute);font-size:12px;text-align:center;margin-top:28px}
</style></head><body><main>
<h1>%(title)s</h1>
<div class="banner %(cls)s">%(banner)s</div>
%(rows)s
<footer>Updated %(updated)s · checked every %(interval)ss · <a href="status.json" style="color:inherit">JSON</a></footer>
</main></body></html>
""" % {"title": html.escape(TITLE), "cls": cls, "banner": banner, "rows": "\n".join(rows),
       "updated": updated, "interval": INTERVAL}


def main():
    if len(sys.argv) != 2:
        sys.exit("Usage: build.py <output index.html>")
    out = sys.argv[1]
    data = {"title": TITLE, "updated": NOW, "days": DAYS, "apps": [summarize(n) for n in apps()]}
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    for path, text in ((out, render(data)),
                       (os.path.join(os.path.dirname(os.path.abspath(out)), "status.json"),
                        json.dumps(data, indent=2))):
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            f.write(text)
        os.replace(tmp, path)   # never serve a half-written page


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Serves a folder of files over HTTP, for `tx app` (static sites) and `tx server serve`.

Unlike `python -m http.server` it never serves or lists hidden files (.env, .git,
.tx-app...), nor links that lead outside the folder.

Usage: static.py [folder]     PORT and HOST come from the environment
"""
import html
import os
import sys
import urllib.parse
from functools import partial
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer


class Handler(SimpleHTTPRequestHandler):
    timeout = 60   # drop connections that go quiet

    def allowed(self, path):
        root = os.path.realpath(self.directory)
        real = os.path.realpath(path)
        if real != root and not real.startswith(root.rstrip(os.sep) + os.sep):
            return False
        # Check the name asked for and the file it leads to
        asked = os.path.relpath(path, self.directory)
        return not any(part.startswith(".") and part != "."
                       for p in (asked, os.path.relpath(real, root)) for part in p.split(os.sep))

    def send_head(self):   # used by GET and HEAD
        path = self.translate_path(self.path)
        index = next((i for i in (os.path.join(path, n) for n in ("index.html", "index.htm"))
                      if os.path.lexists(i)), path) if os.path.isdir(path) else path
        if not self.allowed(path) or not self.allowed(index):
            self.send_error(HTTPStatus.NOT_FOUND, "File not found")
            return None
        return super().send_head()

    def list_directory(self, path):
        try:
            names = sorted(os.listdir(path), key=str.lower)
        except OSError:
            self.send_error(HTTPStatus.NOT_FOUND, "No permission to list directory")
            return None
        rows = []
        for n in names:
            full = os.path.join(path, n)
            if self.allowed(full):
                n += "/" if os.path.isdir(full) else ""
                rows.append('<li><a href="./%s">%s</a></li>' % (urllib.parse.quote(n, errors="surrogatepass"),
                                                             html.escape(n)))
        title = html.escape(urllib.parse.unquote(urllib.parse.urlsplit(self.path).path))
        body = ('<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
                "<title>%s</title><h1>%s</h1><ul>%s</ul>" % (title, title, "".join(rows))).encode("utf-8", "replace")
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
        return None


if __name__ == "__main__":
    folder = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
    address = (os.environ.get("HOST", "0.0.0.0"), int(os.environ.get("PORT", "8080")))
    try:
        ThreadingHTTPServer(address, partial(Handler, directory=folder)).serve_forever()
    except KeyboardInterrupt:
        pass

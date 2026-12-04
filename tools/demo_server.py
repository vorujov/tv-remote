"""Serves the phone page with a fake Mac behind it, for UI work and screenshots.

No Mac control happens: actions are accepted and ignored, the "TV picture" is a
made-up image (docs/demo), and the content uses the reserved .example domain.

    python3 -I tools/demo_server.py            # then open http://127.0.0.1:8766/r/home/

The part after /r/ picks a scene instead of a secret:
    home    Home screen, browsing
    remote  Remote screen
    tabs    Tabs screen
    player  Now Playing (a video is full screen on the TV)
    typing  a text box on the TV has focus; the typing bar is open
"""
import json
import pathlib
import re
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = pathlib.Path(__file__).resolve().parent.parent
PORT = 8766
SCENES = {"home", "remote", "tabs", "player", "typing"}

SITES = [
    {"name": "YouTube", "url": "https://www.youtube.com/"},
    {"name": "Vimeo", "url": "https://vimeo.com/"},
    {"name": "Archive", "url": "https://archive.org/"},
    {"name": "Wikipedia", "url": "https://www.wikipedia.org/"},
]
TABS = [
    {"title": "Coastline — Demo Films", "selected": True},
    {"title": "Nature Videos", "selected": False},
    {"title": "Encyclopedia", "selected": False},
]

# Runs after the page's own script: opens the screen the scene shows.
DEMO_SCRIPT = """
<script>
(function () {
  const scene = location.pathname.split('/')[2];
  const click = sel => { const el = document.querySelector(sel); if (el) el.click(); };
  setTimeout(() => {
    if (scene === 'remote' || scene === 'typing') click('.tabbar [data-view="remote"]');
    if (scene === 'tabs') click('.tabbar [data-view="tabs"]');
    if (scene === 'typing') setTimeout(() => {
      click('#typeCta');
      const i = document.getElementById('typeInput');
      i.value = 'nature documentaries';
    }, 400);
  }, 600);
})();
</script>
"""


def build_page() -> bytes:
    with tempfile.TemporaryDirectory() as tmp:
        out = pathlib.Path(tmp) / "remote.html"
        subprocess.run([sys.executable, "-I", str(ROOT / "tools/make_page.py"),
                        str(ROOT / "vendor/reicon/icons.json"), str(ROOT / "web/remote.src.html"), str(out)],
                       check=True, stdout=subprocess.DEVNULL)
        html = out.read_text(encoding="utf-8")
    return html.replace("</body>", DEMO_SCRIPT + "</body>").encode("utf-8")


def mode_for(scene: str) -> str:
    return {"player": "player", "typing": "typing"}.get(scene, "browse")


class Handler(BaseHTTPRequestHandler):
    page = b""

    def send(self, status, ctype, body, extra=None):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def scene_and_rest(self):
        m = re.match(r"^/r/([a-z]+)(/.*)?$", self.path.split("?")[0])
        if not m or m.group(1) not in SCENES:
            return None, None
        return m.group(1), (m.group(2) or "/").lstrip("/")

    def do_GET(self):
        scene, rest = self.scene_and_rest()
        if scene is None:
            return self.send(404, "text/plain", b"Try /r/home/\n")
        mode = mode_for(scene)
        if rest == "":
            return self.send(200, "text/html; charset=utf-8", Handler.page)
        if rest == "state":
            body = {"sites": SITES, "accessibility": True, "screen": True, "tv": True, "browser": "Firefox"}
            return self.send(200, "application/json", json.dumps(body).encode())
        if rest == "tv":
            body = {"running": True, "tabs": TABS, "title": TABS[0]["title"],
                    "url": "https://films.example/watch/coastline", "mode": mode,
                    "text": mode == "typing", "full": mode == "player", "playing": mode == "player"}
            return self.send(200, "application/json", json.dumps(body).encode())
        if rest == "screen.jpg":
            img = ROOT / "docs/demo" / ("tv-player.jpg" if mode == "player" else "tv-browse.jpg")
            return self.send(200, "image/jpeg", img.read_bytes(),
                             {"X-Mode": mode, "X-Display": "1", "X-Playing": "1" if mode == "player" else "0"})
        if rest == "icon.png":
            return self.send(200, "image/png", (ROOT / "web/icon.png").read_bytes())
        return self.send(404, "text/plain", b"Not found\n")

    def do_POST(self):
        scene, rest = self.scene_and_rest()
        length = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(min(length, 65536))
        if scene is None or rest != "api":
            return self.send(404, "text/plain", b"Not found\n")
        mode = mode_for(scene)
        return self.send(200, "application/json", json.dumps({"mode": mode, "text": mode == "typing"}).encode())

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    Handler.page = build_page()
    print(f"Demo: http://127.0.0.1:{PORT}/r/home/  (scenes: {', '.join(sorted(SCENES))})")
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()

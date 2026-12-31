#!/usr/bin/env python3
"""A tiny stand-in for pebble, to try the app by hand. Needs only Python.

    python3 scripts/fake_pebble.py [port] [--login]      then use http://localhost:8099

--login logs in whoever opens the page.

The page has buttons for links, files, microphone and camera, and for requests
to the Mac over the WebSocket of docs/PROTOCOL.md. Listens on localhost only.
"""

import base64
import datetime
import hashlib
import json
import struct
import sys
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

COOKIE = "turnstone_auth_console=test-login"
device = None  # the handler of the connected app
log = []
lock = threading.Lock()

PAGE = """<!doctype html><meta charset=utf-8><title>fake pebble</title>
<style>body{font:15px system-ui;margin:2rem;max-width:50rem}button,a,input{margin:.3rem}pre{background:#8882;padding:1rem;white-space:pre-wrap}</style>
<h1>fake pebble</h1><p id=login>%s <a href=/login>log in</a> <a href=/logout>log out</a></p>
<p><a href=https://example.com/>other site</a> <a href=https://example.com/ target=_blank>other site, new window</a>
<a href=/ target=_blank>pebble, new window</a> <a href=/file>download</a> <a href=/down>error 502</a>
<button onclick="save()">blob download</button></p>
<p><input type=file multiple onchange="note([...this.files].map(f=>f.name+' '+f.size).join(', '))">
<button onclick="media({audio:true})">microphone</button><button onclick="media({video:true})">camera</button>
<button onclick="note(confirm('Really?'))">confirm</button><button onclick="note(prompt('Name?','x'))">prompt</button></p>
<p>Chat <input id=chat value=chat-1 size=8> app <input id=app value=com.apple.calculator>
<button onclick="ask('list_apps')">list_apps</button><button onclick="ask('observe')">observe</button>
<button onclick="ask('click')">click</button><button onclick="ask('end')">end</button></p>
<p><button onclick="ask('calendar_list')">calendar_list</button><button onclick="ask('calendar_events')">calendar_events</button>
<button onclick="ask('reminder_lists')">reminder_lists</button><button onclick="ask('reminder_items')">reminder_items</button></p><p id=note></p><pre id=log></pre>
<script>
const $=i=>document.getElementById(i), note=t=>$('note').textContent=t;
const media=c=>navigator.mediaDevices.getUserMedia(c).then(s=>{note('got '+s.getTracks()[0].label);s.getTracks().forEach(t=>t.stop())},e=>note(e.name));
const ask=a=>fetch('/ask',{method:'POST',body:JSON.stringify({action:a,chat:$('chat').value,app:$('app').value})});
function save(){const a=document.createElement('a');a.href=URL.createObjectURL(new Blob(['hello']));a.download='hello.txt';a.click()}
setInterval(()=>fetch('/log').then(r=>r.text()).then(t=>$('log').textContent=t),700);
</script>"""


def note(direction, text):
    with lock:
        log.append(f"{direction} {text}")
        del log[:-20]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, body, status=200, kind="text/html; charset=utf-8", **headers):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.end_headers()
        self.wfile.write(data)

    def logged_in(self):
        return COOKIE in self.headers.get("Cookie", "")

    def log_in(self):
        cookie = f"{COOKIE}; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400"
        self.reply("", 303, Location="/", Set_Cookie=cookie)

    def do_GET(self):
        if self.path == "/v1/api/devices/connect":
            return self.socket()
        if self.path == "/login":
            return self.log_in()
        if self.path == "/logout":
            cookie = "turnstone_auth_console=; Path=/; HttpOnly; Max-Age=0"
            return self.reply("", 303, Location="/", Set_Cookie=cookie)
        if self.path == "/file":
            return self.reply("a file", kind="text/plain", Content_Disposition='attachment; filename="note.txt"')
        if self.path == "/down":
            return self.reply("bad gateway", 502)
        if self.path == "/log":
            with lock:
                return self.reply("\n".join(log), kind="text/plain")
        if self.path == "/":
            if "--login" in sys.argv and not self.logged_in():
                return self.log_in()
            return self.reply(PAGE % ("Logged in." if self.logged_in() else "Logged out."))
        self.reply("not found", 404)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        params = {"app": body["app"], "screenshot": True} if body["action"] == "observe" else {}
        if body["action"] == "click":
            params = {"capture_id": "demo", "ref": "e1", "reason": "It sends a message."}
        if body["action"] == "calendar_events":
            today = datetime.date.today()
            params = {"start": today.isoformat(), "end": (today + datetime.timedelta(7)).isoformat()}
        frame = {
            "type": "request",
            "id": str(uuid.uuid4()),
            "session": {"id": body["chat"], "title": f"Test {body['chat']}"},
            "action": body["action"],
            "params": params,
            "timeout_ms": 30000,
        }
        if device:
            device.send(json.dumps(frame))
        else:
            note("--", "no app connected")
        self.reply("ok")

    # The WebSocket: text, ping and close frames are all the app uses.

    def socket(self):
        global device
        key = self.headers.get("Sec-WebSocket-Key")
        if not self.logged_in() or not key or self.headers.get("Origin"):
            return self.reply("login needed", 403)
        accept = hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(accept).decode())
        self.end_headers()
        self.close_connection = True
        device = self
        note("--", "app connected")
        try:
            while True:
                opcode, data = self.frame()
                if opcode == 8:
                    break
                if opcode == 9:
                    self.send(data, opcode=10)
                if opcode == 1:
                    text = data.decode()
                    note("<-", text)
                    if json.loads(text).get("type") == "hello":
                        self.send(json.dumps({"type": "welcome", "protocol": 1}))
        except (OSError, EOFError):
            pass
        if device is self:
            device = None
        note("--", "app disconnected")

    def read(self, count):
        data = self.rfile.read(count)
        if len(data) < count:
            raise EOFError
        return data

    def frame(self):
        first, second = self.read(2)
        length = second & 127
        if length == 126:
            length = struct.unpack(">H", self.read(2))[0]
        elif length == 127:
            length = struct.unpack(">Q", self.read(8))[0]
        mask = self.read(4)
        return first & 15, bytes(b ^ mask[i % 4] for i, b in enumerate(self.read(length)))

    def send(self, data, opcode=1):
        if isinstance(data, str):
            note("->", data)
            data = data.encode()
        size = bytes([len(data)]) if len(data) < 126 else b"\x7e" + struct.pack(">H", len(data))
        self.wfile.write(bytes([128 | opcode]) + size + data)
        self.wfile.flush()


if __name__ == "__main__":
    port = next((int(a) for a in sys.argv[1:] if a.isdigit()), 8099)
    print(f"http://localhost:{port}")
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()

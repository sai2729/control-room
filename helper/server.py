#!/usr/bin/env python3
"""Control Room helper for a Mac or Linux computer: stats, screens (VNC over noVNC) and a login terminal.

Listens on 127.0.0.1 only. `tailscale serve` publishes it to the tailnet, and only paired devices get an answer
(see pairing.py). It stores no passwords: Screen Sharing, VNC and the login ask each time.
"""
import base64, fcntl, getpass, hashlib, json, os, pty, re, select, socket, struct, subprocess, sys
import termios, threading, time, urllib.request, uuid
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
from limits import Limits
from pairing import Pairing, is_tailscale, write_private

MAC = sys.platform == "darwin"
if MAC:
    from macstats import snapshot
    from sleepwatch import KEEP_HOURS, Push, SleepWatch
else: import linuxstats

ROOT = os.path.dirname(os.path.abspath(__file__))
PUBLIC = os.path.join(ROOT, "public")
with open(os.path.join(ROOT, "config.json")) as f:
    CFG = json.load(f)
PORT = int(CFG.get("port", 8795))
HOSTNAME = CFG["host"]                      # e.g. my-mac.tailnet.ts.net:9443
LOCAL_HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}
if not CFG.get("id"):                       # lets the app recognize this computer when it is paired again
    CFG["id"] = uuid.uuid4().hex
    write_private(os.path.join(ROOT, "config.json"), CFG)
pairing = Pairing(ROOT, CFG.get("allowed", {}).values())    # "allowed": optional fixed addresses, {"iphone": "100.x.y.z"}
# this computer's own screens; on Linux list your VNC servers: {"desktop": {"label": "Desktop", "port": 5901}}
OWN = {k: {"label": v.get("label", k), "host": "127.0.0.1", "port": int(v["port"])}
       for k, v in CFG.get("own_screens", {"desktop": {"label": "Screen", "port": 5900}} if MAC else {}).items()}
VNC = dict(OWN)
# other computers' screens, reached from this Mac: {"id": {"label": "...", "host": "100.x.y.z", "port": 5900, "stats": "http://..."}}
# "stats" is optional: the address of a page on that computer that answers like /api/stats
OTHERS = CFG.get("screens", {})
VNC.update(OTHERS)
MAX_LIVE = 8
CSP = ("connect-src 'self' " + " ".join([f"wss://{HOSTNAME}"] + sorted(f"ws://{h}" for h in LOCAL_HOSTS))
       + "; frame-ancestors 'self'; base-uri 'self'; form-action 'self'; object-src 'none'")
live = threading.BoundedSemaphore(MAX_LIVE)


def log(*a):
    print(time.strftime("%F %T"), *a, flush=True)


def computer_name():
    if CFG.get("name"): return CFG["name"]
    if MAC:
        r = subprocess.run(["/usr/sbin/scutil", "--get", "ComputerName"], capture_output=True, text=True)
        if r.stdout.strip(): return r.stdout.strip()
    return socket.gethostname().split(".")[0]


if MAC:
    push = Push(ROOT, CFG.get("push", {}), log, pairing.allowed)
    watch = SleepWatch(push, log, CFG.get("name") or "Your Mac", CFG["id"])
else: push = watch = None
limits = Limits(log)


def numbers():
    if MAC: return {**snapshot(), "sleep": watch.status()}
    return linuxstats.snapshot(CFG.get("services", []))


def used():
    """Someone is typing or pointing from afar, so don't let the Mac fall asleep under them."""
    if watch: watch.used_remotely()


def info():
    """What the app needs to know to add this computer."""
    return {"id": CFG["id"], "name": computer_name(), "kind": "mac" if MAC else "linux",
            "laptop": bool(numbers().get("battery")), "screens": [{"id": k, "label": v["label"]} for k, v in OWN.items()],
            "terminal": CFG.get("terminal", True), "limits": limits.available(), "version": 1}


# ---------------------------------------------------------------- other screens
_up = {"t": -99.0, "busy": False, "data": {}}
_up_lock = threading.Lock()
_direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def _answers(v):
    try: socket.create_connection((v["host"], v["port"]), timeout=4).close()
    except OSError: return False
    return True


def reachable():
    """Which of the other screens answer. Checked in the background, at most every 8 seconds and only while asked."""
    def check():
        try: _up["data"] = {k: _answers(v) for k, v in OTHERS.items()}
        finally: _up.update(t=time.monotonic(), busy=False)
    with _up_lock:
        if OTHERS and not _up["busy"] and time.monotonic() - _up["t"] > 8:
            _up["busy"] = True
            threading.Thread(target=check, daemon=True).start()
    return _up["data"] if time.monotonic() - _up["t"] < 30 else {}     # old answers say nothing about now


def relayed(name):
    """What the app shows for another computer: whether its screen answers (None: not checked yet), and its numbers."""
    stats = None
    if OTHERS[name].get("stats"):
        try:
            with _direct.open(OTHERS[name]["stats"], timeout=4) as r: stats = json.loads(r.read(1 << 20))
        except (OSError, ValueError): pass
    return {"screen": reachable().get(name), "stats": stats}


# ---------------------------------------------------------------- websocket
GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
WS_RE = re.compile(r"/ws/([\w-]+)/?$")      # noVNC resolves its path under /novnc/
MAX_FRAME = 4 * 1024 * 1024


class WS:
    def __init__(self, sock, rfile, peer=None):
        self.peer = peer                    # its Tailscale address; None for a program on this computer
        self.sock, self.rfile, self.lock = sock, rfile, threading.Lock()
        self.heard, self.done = time.monotonic(), threading.Event()
        # a stalled client must not block a sender forever
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDTIMEO, struct.pack("@qq", 30, 0))
        threading.Thread(target=self._keepalive, daemon=True).start()

    def _keepalive(self):
        """Close sessions whose phone has vanished or was removed, so no logged-in shell is left behind."""
        ping = time.monotonic() + 25
        while not self.done.wait(3):
            if time.monotonic() - self.heard > 90 or not (self.peer is None or pairing.allowed(self.peer)): return self.shutdown()
            if time.monotonic() < ping: continue
            ping = time.monotonic() + 25
            try: self.send(b"", 0x9)
            except OSError: return self.shutdown()

    def _need(self, n):
        b = self.rfile.read(n)
        if len(b) < n:
            raise ConnectionError
        return b

    def recv(self):
        """Next data payload; handles ping and close."""
        while True:
            b1, b2 = self._need(2)
            self.heard = time.monotonic()
            op, ln = b1 & 0x0F, b2 & 0x7F
            if ln == 126: ln = struct.unpack(">H", self._need(2))[0]
            elif ln == 127: ln = struct.unpack(">Q", self._need(8))[0]
            if ln > MAX_FRAME or not b2 & 0x80:
                raise ConnectionError       # clients must mask
            mask = self._need(4)
            data = self._need(ln)
            if ln:
                key = (mask * (ln // 4 + 1))[:ln]
                data = (int.from_bytes(data, "big") ^ int.from_bytes(key, "big")).to_bytes(ln, "big")
            if op == 0x8: raise ConnectionError
            if op == 0x9: self.send(data, 0xA); continue
            if op in (0, 1, 2): return data

    def send(self, data, op=0x2):
        n = len(data)
        h = struct.pack(">BB", 0x80 | op, n) if n < 126 else \
            struct.pack(">BBH", 0x80 | op, 126, n) if n < 65536 else struct.pack(">BBQ", 0x80 | op, 127, n)
        with self.lock:
            self.sock.sendall(h + data)

    def shutdown(self):
        self.done.set()
        try: self.sock.shutdown(socket.SHUT_RDWR)
        except OSError: pass


def bridge_vnc(ws, v):
    tcp = socket.create_connection((v["host"], v["port"]), timeout=5)
    tcp.settimeout(None)
    tcp.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def down():
        try:
            while True:
                d = tcp.recv(65536)
                if not d: break
                ws.send(d)
        except OSError: pass
        finally: ws.shutdown()
    t = threading.Thread(target=down, daemon=True); t.start()
    try:
        while True:
            d = ws.recv()
            if d[:1] in (b"\x04", b"\x05"): used()     # a key or the pointer, not just watching
            tcp.sendall(d)
    except OSError: pass
    finally:
        try: tcp.shutdown(socket.SHUT_RDWR)
        except OSError: pass
        t.join(5); tcp.close()


# runs in the child: make the pty its controlling terminal, then become login(1) or su(1), which ask for the password
CHILD = ("import fcntl,os,signal,sys,termios;fcntl.ioctl(0,termios.TIOCSCTTY,0);os.umask(0o022);"
         "[signal.signal(s,signal.SIG_DFL) for s in (signal.SIGPIPE,signal.SIGXFSZ)];os.execv(sys.argv[1],sys.argv[2:])")
SHELL = ["/usr/bin/login", "login", getpass.getuser()] if MAC else ["/usr/bin/su", "su", "-l", getpass.getuser()]


MAX_PENDING = 1 << 20


def bridge_term(ws):
    master, slave = pty.openpty()
    try:
        env = {"TERM": "xterm-256color", "LANG": "en_US.UTF-8" if MAC else os.environ.get("LANG", "C.UTF-8"), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
        child = subprocess.Popen([sys.executable, "-I", "-c", CHILD, *SHELL], stdin=slave, stdout=slave,
                                 stderr=slave, start_new_session=True, close_fds=True, env=env, cwd="/")
    finally:
        os.close(slave)
    os.set_blocking(master, False)
    wake_r, wake_w = os.pipe()
    pending, lock, stop = bytearray(), threading.Lock(), threading.Event()

    def pump():
        """Owns the pty. Never blocks on input, so a program that isn't reading can't wedge the session."""
        try:
            while not stop.is_set():
                with lock: want = bool(pending)
                r, w, _ = select.select([master, wake_r], [master] if want else [], [])
                if wake_r in r: os.read(wake_r, 4096)
                if master in w:
                    with lock:
                        try: del pending[:os.write(master, pending[:1024])]
                        except BlockingIOError: pass
                if master in r:
                    try: d = os.read(master, 65536)
                    except BlockingIOError: continue
                    if not d: break
                    ws.send(d)
        except OSError: pass
        finally: ws.shutdown()
    t = threading.Thread(target=pump, daemon=True); t.start()
    try:
        while True:
            d = ws.recv()
            if not d: continue
            if d[0] == 0:
                used()
                with lock:
                    if d[1:] == b"\x03":            # Ctrl-C jumps the queue
                        pending.clear()
                        termios.tcflush(master, termios.TCIOFLUSH)
                    if len(pending) + len(d) > MAX_PENDING: break
                    pending += d[1:]
                os.write(wake_w, b"x")
            elif d[0] == 1:
                size = re.fullmatch(rb"(\d{1,4})x(\d{1,4})", d[1:])
                if size:
                    c, r = (min(1000, max(1, int(x))) for x in size.groups())
                    fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", r, c, 0, 0))
    except (OSError, termios.error): pass
    finally:
        stop.set(); ws.shutdown(); os.write(wake_w, b"x"); t.join()
        os.close(master); os.close(wake_r); os.close(wake_w)   # closing the pty hangs up the shell
        threading.Thread(target=child.wait, daemon=True).start()


# ---------------------------------------------------------------- http
_asking, _asking_lock = {}, threading.Lock()


class Handler(SimpleHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 60

    def __init__(self, *a, **kw):
        super().__init__(*a, directory=PUBLIC, **kw)

    def log_message(self, *a): pass
    def list_directory(self, path): self.send_error(404)

    def end_headers(self):
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "SAMEORIGIN")
        # noVNC takes a server address from the URL; never let a crafted link connect it anywhere else
        self.send_header("Content-Security-Policy", CSP)
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def peer(self):
        """The caller's Tailscale address, or None for a program on this computer."""
        ip = self.headers.get("X-Forwarded-For")
        return None if ip is None else ip.strip()

    def body(self, n, seconds=8):
        """The request's body, with one deadline for all of it so slow senders can't hold connections."""
        end, got = time.monotonic() + seconds, b""
        while len(got) < n:
            self.connection.settimeout(max(0.01, end - time.monotonic()))
            d = self.rfile.read1(n - len(got))
            if not d: raise ValueError
            got += d
        self.connection.settimeout(self.timeout)
        return got

    def refused(self):
        """Why this request isn't allowed, or None."""
        host, peer = self.headers.get("Host", ""), self.peer()
        if host in LOCAL_HOSTS and peer is None:
            return None                     # a program on this Mac
        if host != HOSTNAME:
            return "unknown host"
        # tailscale serve sets this header itself, replacing anything the client sent
        if not pairing.allowed(peer):
            return f"device {peer} is not paired"
        return None

    def do_GET(self):
        why = self.refused()
        if why:
            log("refused", self.path.split("?")[0], why)
            return self.send_error(403, "This device isn't paired with this computer")
        path = urlsplit(self.path).path
        m = WS_RE.search(path)
        if m: return self.websocket(m.group(1))
        if path == "/api/stats":
            return self.reply(json.dumps({**numbers(), "vnc": {k: v["label"] for k, v in VNC.items()}}).encode())
        if path == "/api/info": return self.reply(json.dumps(info()).encode())
        if path == "/api/limits": return self.reply(json.dumps(limits.status()).encode())
        if path.startswith("/api/relayed/"):
            name = path.rsplit("/", 1)[1]
            if name not in OTHERS: return self.send_error(404)
            return self.reply(json.dumps(relayed(name)).encode())
        super().do_GET()

    def reply(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.close_connection = True        # an unread body must not be taken for the next request
        pair = self.path == "/api/pair"
        # a device that isn't paired yet may only offer a code, and only through tailscale serve
        why = self.refused() if not pair else None if self.headers.get("Host") == HOSTNAME and self.headers.get("X-Forwarded-For") else "not through Tailscale"
        # web pages can't add this header to another site's request, so only the app gets through
        if why or self.headers.get("X-Control-Room") != "1" or self.headers.get("Origin"):
            log("refused", self.path.split("?")[0], why or "not the app")
            return self.send_error(403)
        if not pair: return self.post(False)
        # only while a code is showing, and two at a time from one address
        ip = self.peer()
        if not is_tailscale(ip) or not pairing.waiting(): return self.send_error(403)
        with _asking_lock:
            if _asking.get(ip, 0) >= 2: return self.send_error(429)
            _asking[ip] = _asking.get(ip, 0) + 1
        try: self.post(True)
        finally:
            with _asking_lock:
                _asking[ip] -= 1
                if not _asking[ip]: del _asking[ip]

    def post(self, pair):
        try:
            n = int(self.headers.get("Content-Length", "0"))
            if not 0 < n <= 4096: return self.send_error(400)
            q = json.loads(self.body(n))
            if pair:
                who = self.peer()
                name = pairing.claim(q["code"], who)
                log("paired" if name else "refused a pairing code from", name or who)
                if not name: return self.send_error(403)
                return self.reply(json.dumps(info()).encode())
            if self.path == "/api/unpair":
                who = self.peer()
                log("unpaired", pairing.remove(lambda d: who in d.get("ips", [])))
            elif self.path == "/api/awake" and watch:
                hours = float(q.get("hours", KEEP_HOURS))
                if not 0 < hours <= 12: return self.send_error(400)
                watch.keep(hours)
            elif self.path == "/api/push/register" and push:
                device, token, name = str(q["device"]), str(q["token"]), str(q.get("name", "device"))
                if not re.fullmatch(r"[\w-]{8,64}", device) or not re.fullmatch(r"[0-9a-f]{64,200}", token): return self.send_error(400)
                push.register(device, token, re.sub(r"[^\w .-]", "", name)[:40], self.peer())
            else: return self.send_error(404)
        except (ValueError, KeyError, AttributeError, TypeError): return self.send_error(400)
        self.reply(b'{"ok":true}')

    def do_HEAD(self):
        if self.refused(): return self.send_error(403)
        super().do_HEAD()

    def websocket(self, name):
        key, origin = self.headers.get("Sec-WebSocket-Key"), self.headers.get("Origin")
        ok_origin = origin == f"https://{HOSTNAME}" or origin in {f"http://{h}" for h in LOCAL_HOSTS}
        if name not in VNC and not (name == "term" and CFG.get("terminal", True)): return self.send_error(404)
        if not key or "websocket" not in self.headers.get("Upgrade", "").lower(): return self.send_error(400)
        if not ok_origin:
            log("refused ws", name, "origin", origin)
            return self.send_error(403)
        if not live.acquire(blocking=False): return self.send_error(503)
        who = self.headers.get("X-Forwarded-For", "this computer")
        self.close_connection = True
        try:
            if name in VNC:                 # say so before upgrading if Screen Sharing is off
                if not _answers(VNC[name]):
                    log("Screen Sharing is off or unreachable:", name)
                    return self.send_error(503, "Screen Sharing is off")
            accept = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
            self.wfile.write(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                              f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
            self.wfile.flush()
            self.connection.settimeout(None)
            self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            log("open", name, who)
            ws = WS(self.connection, self.rfile, self.peer())
            try:
                if name == "term": bridge_term(ws)
                else: bridge_vnc(ws, VNC[name])
            finally: ws.shutdown()
        except OSError as e:
            log("error", name, e)
        finally:
            live.release()
            log("closed", name, who)


if __name__ == "__main__":
    os.umask(0o077)
    numbers()
    if watch: watch.start()
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.daemon_threads = True
    log(f"listening on 127.0.0.1:{PORT}")
    srv.serve_forever()

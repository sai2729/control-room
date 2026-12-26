"""Starts the helper from a temporary copy and checks who gets an answer. Run with the Python that runs the helper."""
import base64, json, os, shutil, socket, subprocess, sys, tempfile, time, urllib.error, urllib.request
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE); sys.dont_write_bytecode = True
from pairing import Pairing
with socket.socket() as s: s.bind(("127.0.0.1", 0)); PORT = s.getsockname()[1]
HOST, PHONE, OTHER = "test.example.ts.net:9443", "100.127.255.1", "100.127.255.2"
op = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def call(path, body=None, ip=PHONE, host=HOST, **h):
    r = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", None if body is None else json.dumps(body).encode(), {"Host": host, **h})
    if ip: r.add_header("X-Forwarded-For", ip)
    if body is not None and "app" not in h: r.add_header("X-Control-Room", "1")
    try:
        with op.open(r, timeout=20) as a: t = a.read(); return a.status, json.loads(t) if path.startswith("/api") else t
    except urllib.error.HTTPError as e: return e.code, None


with tempfile.TemporaryDirectory() as d:
    for f in os.listdir(HERE):
        if f.endswith(".py"): shutil.copy(os.path.join(HERE, f), d)
    os.mkdir(d + "/public"); open(d + "/public/index.html", "w").write("page")
    json.dump({"port": PORT, "host": HOST, "name": "Test", **({} if sys.platform == "darwin" else {"own_screens": {"desktop": {"label": "Desktop", "port": 1}}})}, open(d + "/config.json", "w"))
    p = subprocess.Popen([sys.executable, "-B", d + "/server.py"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        for _ in range(60):
            try: socket.create_connection(("127.0.0.1", PORT), 1).close(); break
            except OSError: time.sleep(0.25)
        for path in ("/", "/api/stats", "/api/info", "/api/limits", "/ws/term"): assert call(path)[0] == 403, path
        assert call("/api/unpair", {})[0] == 403 and call("/api/pair", {"code": "x"})[0] == 403
        code = Pairing(d).start()
        assert call("/api/pair", {"code": code}, host="evil.example")[0] == 403
        assert call("/api/pair", {"code": code}, ip=None)[0] == 403
        assert call("/api/pair", {"code": code}, Origin="https://evil.example")[0] == 403      # a web page
        assert call("/api/pair", [1])[0] in (400, 403) and call("/api/pair", {"code": 5})[0] == 403
        assert call("/api/pair", {"code": code}, ip="8.8.8.8")[0] == 403
        st, i = call("/api/pair", {"code": code}); assert st == 200 and i["name"] == "Test" and i["terminal"] and len(i["screens"]) == 1, i
        for path in ("/", "/api/stats", "/api/info"): assert call(path)[0] == 200 and call(path, ip=OTHER)[0] == 403, path
        s = call("/api/stats")[1]; assert s["mem"]["total"] > 0 and "agents" in s and s["vnc"]
        assert call("/api/info", host="evil.example")[0] == 403 and call("/api/info")[1]["id"] == i["id"]
        assert call("/server.py")[0] == 404 and call("/../paired.json")[0] == 404 and call("/config.json")[0] == 404
        c = socket.create_connection(("127.0.0.1", PORT), 5)        # the terminal opens and asks for a password
        c.sendall((f"GET /ws/term HTTP/1.1\r\nHost: {HOST}\r\nOrigin: https://{HOST}\r\nX-Forwarded-For: {PHONE}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                   f"Sec-WebSocket-Key: {base64.b64encode(os.urandom(16)).decode()}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        c.settimeout(8); got = b""
        while b"assword" not in got: got += c.recv(4096) or b"(closed) assword"
        assert b"101 Switching" in got and b"(closed)" not in got, got
        send = lambda op, b: c.sendall(bytes([0x80 | op, 0x80 | len(b)]) + b"\0\0\0\0" + b)
        send(2, b"\0x"); send(9, b"hi"); got = b""                   # typing keeps it open
        while b"\x8a\x02hi" not in got: d2 = c.recv(4096); assert d2, "closed after a key"; got += d2
        q = Pairing(d); q.remove(lambda x: True); end = time.time() + 7    # removing the phone ends it
        while c.recv(4096): assert time.time() < end
        c.close()
        assert call("/api/pair", {"code": q.start()}, ip="8.8.8.8")[0] == 403 and call("/api/stats")[0] == 403
        assert call("/api/pair", {"code": Pairing(d).start()})[0] == 200
        assert call("/api/unpair", {})[0] == 200 and call("/api/stats")[0] == 403
        print("ok", sys.platform, i["kind"], "limits" if i["limits"] else "no limits", [a["name"] for a in s["agents"]])
    finally:
        p.terminate(); out = p.communicate(timeout=10)[0]
        assert "Traceback" not in out, out[-1500:]

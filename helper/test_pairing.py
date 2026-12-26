"""Run with: python3 test_pairing.py"""
import json, os, stat, tempfile, time
from pairing import Pairing, is_tailscale
A, A6, B = "100.64.0.9", "fd7a:115c:a1e0::9", "100.64.0.10"
who = {A: ("ipad", [A, A6]), A6: ("ipad", [A, A6]), B: ("iphone\n", [B])}
with tempfile.TemporaryDirectory() as d:
    p = Pairing(d, extra=["100.64.0.1"], whois=lambda ip: who.get(ip, (None, [])))
    assert p.allowed("100.64.0.1") and not p.allowed(A) and not p.allowed("") and not p.allowed(None)
    assert p.claim("anything", A) is None                               # no code is active
    c = p.start()
    assert stat.S_IMODE(os.stat(p.code_file).st_mode) == 0o600 and c not in open(p.code_file).read()
    assert p.claim(c + "x", A) is None and p.claim(None, A) is None and p.claim(c, "8.8.8.8") is None and p.claim(c, "nonsense") is None
    assert p.claim(c, A) == "ipad" and p.allowed(A) and p.allowed(A6) and not p.allowed(B)
    assert p.claim(c, B) == "iphone" and p.allowed(B)                   # the same code adds a second device
    assert p.claim(c, A6) == "ipad" and len(p.devices()) == 2           # pairing again doesn't list it twice
    assert p.remove(lambda x: x["name"] == "ipad") == ["ipad"] and not p.allowed(A) and p.allowed(B)
    p.stop(); assert p.claim(c, A) is None
    c = p.start(); x = json.load(open(p.code_file)); x["until"] = time.time() - 1; json.dump(x, open(p.code_file, "w"))
    assert p.claim(c, A) is None and not p.waiting() and not p.active()    # expired
    c = p.start()
    for _ in range(50): assert p.claim("wrong", A) is None
    assert p.claim(c, A) == "ipad"                                      # wrong guesses don't use the code up
    q = Pairing(d, whois=lambda ip: (p.stop(), ("late", [ip]))[1])      # cancelled while the helper asks who it is
    p.remove(lambda x: True); assert q.claim(c, A) is None and not q.allowed(A)
    old = Pairing(d); old.start(); c = p.start(); assert not old.active()
    old.stop(); assert p.active() and p.claim(c, B)                     # closing an older command keeps the newer code
    c = p.start(); assert p.claim(c, "100.64.0.77") == "Device" and p.allowed("100.64.0.77")     # whois failed: only that address
    open(p.file, "w").write("broken"); assert not p.allowed(B) and p.allowed("100.64.0.1")
assert is_tailscale(A6) and not is_tailscale("100.128.0.1") and not is_tailscale("192.168.1.2")
print("ok")

"""Warns the iPhone and iPad five minutes before this Mac goes to sleep, and can keep it awake on request.

macOS turns the display off after the time set in Battery settings and sleeps seconds later. The time
left comes from `pmset -g assertions`: every keypress or click renews a UserIsActive entry with a countdown.
"""
import base64, json, os, re, subprocess, threading, time

WARN = 300              # seconds of notice
GRACE = 15              # macOS sleeps about this long after the countdown ends (seen in pmset -g log)
QUIET = 120             # after a busy program stops, wait this long before alerting: it may start again
TICK = 10
LONG_BLOCK = 600        # something kept the Mac awake this long after an alert: that alert is out of date
KEEP_HOURS = 2
SYSTEM = {"PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep"}
DISPLAY = {"PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"}
ENTRY = re.compile(r"^\s+pid (\d+)\((.*?)\): \[\w+\] [\d:]+ (\w+) named: \"(.*)\"")
TIMEOUT = re.compile(r"Timeout will fire in (\d+) secs")


def parse(text, own=()):
    """(seconds until the display turns off, names of programs keeping the Mac awake)"""
    left, blockers, kind = 0, [], None
    for line in text.splitlines():
        m = ENTRY.match(line)
        if m:
            pid, who, kind, name = int(m[1]), m[2], m[3], m[4]
            if pid in own or (who == "powerd" and "while display is on" in name): kind = None
            elif kind in SYSTEM | DISPLAY and who not in blockers: blockers.append(who)
            continue
        t = TIMEOUT.search(line)
        if t and kind == "UserIsActive": left = max(left, int(t[1]))
    return left, blockers


class Decider:
    """Pure timing logic, so it can be tested without waiting for hours. `now` is wall time, `mono` stops in sleep."""

    def __init__(self):
        self.state = "awake"        # awake, warned (alert sent, holding), released (letting it sleep)
        self.keep_until = 0.0
        self.warned_at = 0.0
        self.blocked_since = None
        self.last_blocked = None
        self.last = None
        self.last_left = 0
        self.dark = False           # asleep, or briefly awake in the background with nobody using it
        self.hold = False
        self.sleep_in = None

    def keep(self, now, seconds):
        self.keep_until = now + seconds
        self.state, self.dark = "awake", False

    def step(self, now, mono, display_left, blockers, remote_until=0.0):
        """Returns True when the alert should be sent now. Afterwards `hold` says whether to keep the Mac awake."""
        if self.last is not None and (now - self.last[0]) - (mono - self.last[1]) > 5: self.dark = True
        # only real use sets the countdown back up; it keeps running down through background wake-ups
        if display_left > self.last_left: self.dark = False
        self.last, self.last_left = (now, mono), display_left
        if self.dark:
            self.state, self.hold, self.sleep_in, self.blocked_since, self.last_blocked = "released", False, 0, None, None
            return False
        extra = max(self.keep_until, remote_until) - now
        left = max(display_left, extra, 0) + GRACE
        self.blocked_since = (self.blocked_since if self.blocked_since is not None else mono) if blockers else None
        if left > WARN: self.last_blocked = None
        elif blockers: self.last_blocked = mono
        warn = False
        if left > WARN:
            self.state = "awake"
        elif self.state == "released" and blockers and mono - self.blocked_since > LONG_BLOCK:
            self.state = "awake"
        elif self.state == "awake" and not blockers and (self.last_blocked is None or mono - self.last_blocked >= QUIET):
            self.state, self.warned_at, warn = "warned", mono, True
        elif self.state == "warned" and mono - self.warned_at >= WARN - GRACE:
            self.state = "released"
        if self.state == "awake":
            # hold when a request or remote use outlasts macOS's own countdown, or when another program is all that
            # keeps it awake: without the hold it could sleep the moment that program finishes, with no alert
            self.hold = extra > display_left or left <= WARN
            self.sleep_in = None if blockers and left <= WARN else max(left, WARN) if self.last_blocked is not None else left
        else:
            self.hold = self.state == "warned"
            self.sleep_in = max(0, WARN - (mono - self.warned_at)) if self.hold else 0
        return warn


class Push:
    """Sends alerts through Apple's push service with the key in apns/AuthKey_<id>.p8."""

    def __init__(self, root, cfg, log, allowed=lambda ip: True):
        self.allowed = allowed              # whether the device at an address is still paired
        self.dir, self.file = os.path.join(root, "apns"), os.path.join(root, "devices.json")
        self.team, self.topic = cfg.get("team"), cfg.get("topic")
        self.host = cfg.get("server", "api.sandbox.push.apple.com")
        self.log, self.lock, self.jwt = log, threading.Lock(), (None, 0.0, None)
        try:
            with open(self.file) as f: self.devices = json.load(f)
        except (OSError, ValueError): self.devices = {}

    def key(self):
        try: names = sorted(os.listdir(self.dir))
        except OSError: return None
        for n in names:
            m = re.fullmatch(r"AuthKey_(\w{10})\.p8", n)
            if m: return m[1], os.path.join(self.dir, n)
        return None

    @property
    def ready(self): return bool(self.team and self.topic and self.key())

    def _save(self):
        tmp = self.file + ".tmp"
        with open(tmp, "w") as f: json.dump(self.devices, f, indent=1)
        os.replace(tmp, self.file)

    def register(self, device, token, name, ip=None):
        with self.lock:
            old = self.devices.get(device, {})
            if old.get("token") == token and old.get("ip") == ip: return
            if device not in self.devices and len(self.devices) >= 20: self.devices.pop(next(iter(self.devices)))
            self.devices[device] = {"token": token, "name": name, **({"ip": ip} if ip else {})}
            self._save()
        self.log("alerts registered for", name)

    def _token(self):
        kid, path = self.key()
        if self.jwt[0] == kid and time.time() - self.jwt[1] < 2400: return self.jwt[2]
        b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=")
        iat = int(time.time())
        msg = b64(json.dumps({"alg": "ES256", "kid": kid}).encode()) + b"." + b64(json.dumps({"iss": self.team, "iat": iat}).encode())
        der = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", path], input=msg, capture_output=True, check=True, timeout=10).stdout
        # DER SEQUENCE { INTEGER r, INTEGER s } to the fixed 64 bytes a JWT needs
        i, out = 2, b""
        for _ in range(2):
            n = der[i + 1]
            out += int.from_bytes(der[i + 2:i + 2 + n], "big").to_bytes(32, "big")
            i += 2 + n
        self.jwt = (kid, iat, (msg + b"." + b64(out)).decode())
        return self.jwt[2]

    def send(self, payload, ttl):
        """Number of devices Apple accepted the alert for."""
        if not self.ready:
            self.log("alert not sent: no key in the apns folder"); return 0
        with self.lock:
            gone = [k for k, d in self.devices.items() if d.get("ip") and not self.allowed(d["ip"])]      # removed from this Mac
            for k in gone: del self.devices[k]
            if gone: self._save()
            targets = dict(self.devices)
        ok = 0
        for device, d in targets.items():
            try:
                # the token goes in on stdin so it never shows in the process list
                cfg = (f'header = "authorization: bearer {self._token()}"\nheader = "apns-topic: {self.topic}"\n'
                       f'header = "apns-push-type: alert"\nheader = "apns-priority: 10"\nheader = "apns-collapse-id: mac-sleep"\n'
                       f'header = "apns-expiration: {int(time.time()) + ttl}"\nurl = "https://{self.host}/3/device/{d["token"]}"\n')
                r = subprocess.run(["/usr/bin/curl", "-s", "--http2", "--max-time", "15", "-K", "-", "-w", "\n%{http_code}",
                                    "--data-binary", json.dumps(payload)], input=cfg, capture_output=True, text=True, timeout=20)
                body, _, code = r.stdout.rpartition("\n")
            except (OSError, subprocess.SubprocessError, IndexError, OverflowError) as e:
                self.log("alert failed for", d["name"], type(e).__name__); continue
            if code == "200": ok += 1; continue
            self.log("alert refused for", d["name"], code, body[:120])
            if code == "410" or "BadDeviceToken" in body:       # app removed, or the token was replaced
                with self.lock:
                    if self.devices.get(device) == d: del self.devices[device]; self._save()
        return ok


def alert(name, id_):
    return {"aps": {"alert": {"title": f"{name} goes to sleep in 5 minutes", "body": "Hold this alert to keep it awake."},
                    "sound": "default", "category": "MAC_SLEEP", "thread-id": "mac-sleep"}, "device": id_}


class SleepWatch:
    def __init__(self, push, log, name="Your Mac", id_="mac"):
        self.alert = alert(name, id_)
        self.push, self.log, self.d, self.lock = push, log, Decider(), threading.Lock()
        self.caff, self.remote, self.blockers, self.wake = None, 0.0, [], threading.Event()
        self.idle_limit = 1200

    def start(self): threading.Thread(target=self._run, daemon=True).start()

    def used_remotely(self): self.remote = time.time()

    def keep(self, hours):
        with self.lock: self.d.keep(time.time(), hours * 3600)
        self.log(f"keep awake for {hours} h")
        self.wake.set()

    def status(self):
        with self.lock:
            s = self.d.sleep_in
            return {"in": None if s is None else round(s), "kept_by": self.blockers[:3] if s is None else [],
                    "keep_until": self.d.keep_until if self.d.keep_until > time.time() else None,
                    "alerts": self.push.ready}

    def _hold(self, on):
        alive = self.caff is not None and self.caff.poll() is None
        if on and not alive:
            # -w: let go if this helper ever stops
            self.caff = subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])
        elif not on and alive:
            self.caff.terminate(); self.caff.wait(5)

    def _tick(self):
        run = lambda *a: subprocess.run(["/usr/bin/pmset", *a], capture_output=True, text=True, errors="replace", timeout=10, check=True).stdout
        own = {self.caff.pid} if self.caff else set()
        left, blockers = parse(run("-g", "assertions"), own)
        limits = {k: int(v) for k, v in re.findall(r"^\s*(displaysleep|sleep)\s+(\d+)", run("-g"), re.M)}
        self.idle_limit = limits.get("displaysleep", 0) * 60
        never = not self.idle_limit or not limits.get("sleep")      # set to never sleep by itself
        with self.lock:
            remote = self.remote + self.idle_limit if self.remote else 0
            warn = self.d.step(time.time(), time.monotonic(), left, blockers + (["the display setting"] if never else []), remote)
            self.blockers, hold = blockers, self.d.hold
        self._hold(hold and not never)
        if warn:
            n = self.push.send(self.alert, WARN)
            self.log(f"sleep in 5 minutes, alert sent to {n} device(s)")

    def _run(self):
        while True:
            try: self._tick()
            except Exception as e: self.log("sleep watch", type(e).__name__, e)
            self.wake.wait(TICK); self.wake.clear()

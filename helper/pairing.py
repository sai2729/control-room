"""Which phones and tablets may use this computer, and the one-time codes that add them.

A device is known by its Tailscale addresses. `tailscale serve` reports the caller's address itself, and an address
belongs to one signed-in device, so there are no passwords or keys to keep. A code only works from inside the tailnet.
"""
import contextlib, fcntl, hashlib, hmac, ipaddress, json, os, secrets, shutil, subprocess, threading, time

MINUTES = 10
NETS = (ipaddress.ip_network("100.64.0.0/10"), ipaddress.ip_network("fd7a:115c:a1e0::/48"))
_lock = threading.Lock()


def tailscale_cli():
    places = [shutil.which("tailscale"), "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
              "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale", "/usr/bin/tailscale"]
    return next((p for p in places if p and os.path.exists(p)), None)


def tailscale(*args, timeout=10):
    cli = tailscale_cli()
    if not cli: return None
    try: r = subprocess.run([cli, *args], capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError): return None
    return r.stdout if r.returncode == 0 else None


def is_tailscale(ip):
    try: a = ipaddress.ip_address(ip)
    except ValueError: return False
    return any(a in n for n in NETS if n.version == a.version)


def write_private(path, data):
    tmp = path + ".tmp"
    with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f: json.dump(data, f, indent=1)
    os.replace(tmp, path)


class Pairing:
    def __init__(self, root, extra=(), whois=None):
        self.file, self.code_file = os.path.join(root, "paired.json"), os.path.join(root, "pair-code.json")
        self.extra, self.whois = set(extra), whois or self._whois
        self.lock_file = os.path.join(root, "pair.lock")
        self.cache, self.mine = (None, set()), None

    @contextlib.contextmanager
    def _locked(self):
        """One change at a time, also between the helper and the `controlroom` command."""
        with _lock, open(self.lock_file, "a") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            yield

    # ---- devices
    def devices(self):
        try:
            with open(self.file) as f: d = json.load(f)
            return d if isinstance(d, list) else []
        except (OSError, ValueError): return []

    def allowed(self, ip):
        """Read again whenever the file changes, so removing a device works at once."""
        try: st = os.stat(self.file); now = (st.st_mtime_ns, st.st_ino)
        except OSError: now = None
        seen, ips = self.cache
        if now != seen:
            ips = {i for d in self.devices() for i in d.get("ips", [])}
            self.cache = (now, ips)             # stored together, so two threads can't mix old and new
        return bool(ip) and (ip in ips or ip in self.extra)

    def remove(self, match):
        """Removes every device for which match(device) is true, and returns their names."""
        with self._locked():
            all_ = self.devices()
            gone = [d for d in all_ if match(d)]
            if gone: write_private(self.file, [d for d in all_ if d not in gone])
        return [d["name"] for d in gone]

    @staticmethod
    def _whois(ip):
        """(name, all addresses) of a device in the tailnet."""
        try:
            n = json.loads(tailscale("whois", "--json", ip) or "{}")["Node"]
            ips = [a.split("/")[0] for a in n["Addresses"]]
            return n.get("ComputedName") or n["Name"].split(".")[0], [i for i in ips if is_tailscale(i)]
        except (KeyError, TypeError, ValueError): return None, []

    # ---- codes
    # A code has 128 random bits, so wrong guesses aren't counted: a limit would only let others use it up.
    def _code(self):
        """The code's hash while there is one that hasn't expired."""
        try:
            with open(self.code_file) as f: c = json.load(f)
            return str(c["hash"]) if time.time() < c["until"] else None
        except (OSError, ValueError, KeyError, TypeError): return None

    def waiting(self): return self._code() is not None

    def start(self):
        """A new code, kept only as a hash. It replaces an older one."""
        code = secrets.token_urlsafe(16)
        self.mine = hashlib.sha256(code.encode()).hexdigest()
        with self._locked(): write_private(self.code_file, {"hash": self.mine, "until": time.time() + MINUTES * 60})
        return code

    def active(self): return self.mine is not None and self._code() == self.mine

    def stop(self):
        """Ends the code made here, but not a newer one."""
        with self._locked():
            try:
                with open(self.code_file) as f: ours = json.load(f)["hash"] == self.mine
            except (OSError, ValueError, KeyError, TypeError): return
            if ours: os.remove(self.code_file)

    def claim(self, code, ip):
        """Adds the device at this address if the code is right. Returns its name, or None."""
        if not isinstance(code, str) or not is_tailscale(ip): return None
        now, given = self._code(), hashlib.sha256(code.encode(errors="replace")).hexdigest()
        if not now or not hmac.compare_digest(now, given): return None
        name, ips = self.whois(ip)              # can take a while, so the lock is taken after it
        ips = sorted({ip, *ips})
        name = "".join(ch for ch in (name or "Device") if ch.isprintable())[:60]
        with self._locked():
            if self._code() != given: return None           # cancelled or replaced in the meantime
            keep = [d for d in self.devices() if not set(d.get("ips", [])) & set(ips)]
            write_private(self.file, keep + [{"name": name, "ips": ips, "added": int(time.time())}])
        return name
